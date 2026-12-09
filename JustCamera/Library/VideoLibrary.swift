import AVFoundation
import Photos
import UIKit
import UniformTypeIdentifiers

enum VideoLibrary {
    static let didChange = Notification.Name("VideoLibraryDidChange")
    private static let lock = NSLock()
    private static var didMigrateLegacyLibrary = false

    /// New files inherit the folder's protection: unreadable while the phone is locked,
    /// and the folder stays part of the device backup so media survives a restore.
    private static func protect(_ url: URL) {
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen],
                                               ofItemAtPath: url.path)
        var folder = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = false
        try? folder.setResourceValues(values)
    }

    private static func directory(_ name: String) throws -> URL {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        protect(url)
        return url
    }

    private static func libraryDirectory(for profile: ProfileID) throws -> URL {
        lock.lock()
        let shouldMigrate = !didMigrateLegacyLibrary
        if shouldMigrate { didMigrateLegacyLibrary = true }
        lock.unlock()
        if shouldMigrate { try migrateLegacyLibrary() }
        let folder = try directory("Accounts").appendingPathComponent(profile.storageName, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        protect(folder)
        return folder
    }

    /// Files saved before accounts existed belong to the owner.
    private static func migrateLegacyLibrary() throws {
        let legacy = try directory("Videos")
        let owner = try directory("Accounts").appendingPathComponent(ProfileID.owner.storageName, isDirectory: true)
        try FileManager.default.createDirectory(at: owner, withIntermediateDirectories: true)
        protect(owner)
        let files = try FileManager.default.contentsOfDirectory(at: legacy, includingPropertiesForKeys: [.isRegularFileKey])
        for file in files {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true else { continue }
            let destination = owner.appendingPathComponent(file.lastPathComponent)
            if FileManager.default.fileExists(atPath: destination.path) { continue }
            try FileManager.default.moveItem(at: file, to: destination)
        }
    }

    static func recordingURL() throws -> URL {
        try directory("RecordingStaging").appendingPathComponent(UUID().uuidString + ".mp4")
    }

    private static func isLibraryFile(_ url: URL, of profile: ProfileID) -> Bool {
        guard let library = try? libraryDirectory(for: profile) else { return false }
        return url.standardizedFileURL.deletingLastPathComponent() == library.standardizedFileURL
    }

    /// The profile whose folder holds `url`, or nil for files outside the library.
    static func profile(owning url: URL) -> ProfileID? {
        ProfileID.allCases.first { isLibraryFile(url, of: $0) }
    }

    /// Copies a file into the signed-in account folder and stamps it as newly added.
    private static func copyIntoLibrary(_ source: URL, profile: ProfileID) throws {
        let ext = source.pathExtension.isEmpty ? "dat" : source.pathExtension
        let destination = try libraryDirectory(for: profile).appendingPathComponent(UUID().uuidString + "." + ext)
        try FileManager.default.copyItem(at: source, to: destination)
        let added = Date()
        try FileManager.default.setAttributes([.creationDate: added, .modificationDate: added],
                                              ofItemAtPath: destination.path)
        protect(destination)
    }

    private static func moveIntoLibrary(_ source: URL, profile: ProfileID) throws {
        let ext = source.pathExtension.isEmpty ? "dat" : source.pathExtension
        let destination = try libraryDirectory(for: profile).appendingPathComponent(UUID().uuidString + "." + ext)
        try FileManager.default.moveItem(at: source, to: destination)
        let added = Date()
        try FileManager.default.setAttributes([.creationDate: added, .modificationDate: added],
                                              ofItemAtPath: destination.path)
        protect(destination)
    }

    static func prepareStorage() {
        for profile in ProfileID.allCases {
            _ = try? libraryDirectory(for: profile)
        }
    }

    static func save(_ source: URL, to profile: ProfileID) throws {
        let destination = try libraryDirectory(for: profile).appendingPathComponent(source.lastPathComponent)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: source, to: destination)
        protect(destination)
        DispatchQueue.main.async { NotificationCenter.default.post(name: didChange, object: nil) }
    }

    static func videos(in profile: ProfileID) throws -> [SavedMedia] {
        return try FileManager.default.contentsOfDirectory(
            at: libraryDirectory(for: profile),
            includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey, .isRegularFileKey, .fileSizeKey]
        )
        .compactMap { url -> SavedMedia? in
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey, .isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true,
                  let type = UTType(filenameExtension: url.pathExtension),
                  type.conforms(to: .movie) || type.conforms(to: .image) else { return nil }
            let added = values?.contentModificationDate ?? values?.creationDate ?? .distantPast
            return SavedMedia(url: url, date: added, byteCount: Int64(values?.fileSize ?? 0))
        }
        .sorted {
            if $0.date != $1.date { return $0.date > $1.date }
            return $0.url.lastPathComponent > $1.url.lastPathComponent
        }
    }

    static func importItem(from asset: PHAsset, into profile: ProfileID,
                           reportProgress: @escaping @Sendable (Progress) -> Void) async throws {
        try await importResource(asset, into: profile, reportProgress: reportProgress)
    }

    /// Copies the stored Photos file. `.video` / `.photo` are that file.
    /// `.fullSizeVideo` and `.fullSizePhoto` are rendered renditions Photos makes by transcoding,
    /// and `requestAVAsset` often returns the same kind of playback proxy.
    private static func importResource(_ asset: PHAsset, into profile: ProfileID,
                                       reportProgress: @escaping @Sendable (Progress) -> Void) async throws {
        let resources = PHAssetResource.assetResources(for: asset)
        let preferredTypes: [PHAssetResourceType] = asset.mediaType == .video
            ? [.video, .fullSizeVideo, .fullSizePairedVideo, .pairedVideo]
            : [.photo, .fullSizePhoto]
        guard let resource = preferredTypes.compactMap({ type in resources.first(where: { $0.type == type }) }).first
            else { throw CocoaError(.fileReadUnknown) }
        let type = UTType(resource.uniformTypeIdentifier)
        let ext = type?.preferredFilenameExtension ?? URL(fileURLWithPath: resource.originalFilename).pathExtension
        let filename = UUID().uuidString + "." + ext
        let staging = try directory("RecordingStaging").appendingPathComponent(filename)
        let progress = Progress(totalUnitCount: 1000)
        reportProgress(progress)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        options.progressHandler = { value in
            progress.completedUnitCount = Int64(min(1, max(0, value)) * 1000)
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHAssetResourceManager.default().writeData(for: resource, toFile: staging, options: options) { error in
                do {
                    defer { try? FileManager.default.removeItem(at: staging) }
                    if let error { throw error }
                    try moveIntoLibrary(staging, profile: profile)
                    progress.completedUnitCount = 1000
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    /// Copies a file the provider already has. Asking for a type that merely conforms
    /// makes Photos transcode: `public.mpeg-4` next to QuickTime, or JPEG next to HEIC.
    static func importProvider(_ provider: NSItemProvider, into profile: ProfileID,
                               reportProgress: @escaping @Sendable (Progress) -> Void) async throws {
        let identifiers = Self.providerTypeIdentifiers(for: provider)
        var lastError: Error?
        for type in identifiers {
            do {
                try await loadProvider(provider, type: type, profile: profile, reportProgress: reportProgress)
                return
            } catch {
                lastError = error
            }
        }
        throw lastError ?? CocoaError(.fileReadUnknown)
    }

    private static func providerTypeIdentifiers(for provider: NSItemProvider) -> [String] {
        let degraded: Set<String> = [
            UTType.item.identifier,
            UTType.data.identifier,
            UTType.content.identifier,
            UTType.movie.identifier,
            UTType.image.identifier,
            UTType.audiovisualContent.identifier,
            "com.apple.private.photos.mail-movie-export"
        ]
        let registered = provider.registeredTypeIdentifiers.filter { !degraded.contains($0) }
        func contains(_ type: UTType) -> Bool { registered.contains(type.identifier) }
        if let image = [UTType.heic, .heif, .rawImage, .tiff, .png, .jpeg, .gif].first(where: contains) {
            return [image.identifier]
        }
        if contains(.quickTimeMovie) { return [UTType.quickTimeMovie.identifier] }
        if contains(.mpeg4Movie) { return [UTType.mpeg4Movie.identifier] }
        return registered
    }

    private static func loadProvider(_ provider: NSItemProvider, type: String, profile: ProfileID,
                                     reportProgress: @escaping @Sendable (Progress) -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let progress = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                do {
                    if let error { throw error }
                    guard let url else { throw CocoaError(.fileReadUnknown) }
                    try copyProviderFile(url, profile: profile, accessingSecurityScope: true)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            reportProgress(progress)
        }
    }

    private static func copyProviderFile(_ url: URL, profile: ProfileID, accessingSecurityScope: Bool) throws {
        let scoped = accessingSecurityScope && url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try copyIntoLibrary(url, profile: profile)
    }

    static func saveEditedVideo(source: URL, profile: ProfileID, start: Double, end: Double, crop: CGRect?, muted: Bool,
                                replacingOriginal: Bool = false,
                                reportProgress: @escaping @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0.2 else { throw CocoaError(.fileReadUnknown) }
        let clipStart = max(0, min(start, duration - 0.1))
        let clipEnd = max(clipStart + 0.1, min(end, duration))
        let range = CMTimeRange(start: CMTime(seconds: clipStart, preferredTimescale: 600),
                                end: CMTime(seconds: clipEnd, preferredTimescale: 600))
        let composition = AVMutableComposition()
        guard let sourceVideo = try await asset.loadTracks(withMediaType: .video).first,
              let videoTrack = composition.addMutableTrack(withMediaType: .video,
                                                           preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw CocoaError(.fileReadUnknown) }
        try videoTrack.insertTimeRange(range, of: sourceVideo, at: .zero)
        if !muted, let sourceAudio = try await asset.loadTracks(withMediaType: .audio).first,
           let audioTrack = composition.addMutableTrack(withMediaType: .audio,
                                                         preferredTrackID: kCMPersistentTrackID_Invalid) {
            try? audioTrack.insertTimeRange(range, of: sourceAudio, at: .zero)
        }

        let naturalSize = try await sourceVideo.load(.naturalSize)
        let preferred = try await sourceVideo.load(.preferredTransform)
        let displayRect = CGRect(origin: .zero, size: naturalSize).applying(preferred)
        let displaySize = CGSize(width: abs(displayRect.width), height: abs(displayRect.height))
        guard displaySize.width > 1, displaySize.height > 1 else { throw CocoaError(.fileReadUnknown) }
        func even(_ value: CGFloat) -> CGFloat { CGFloat(max(2, Int(value.rounded()) & ~1)) }

        var renderSize = CGSize(width: even(displaySize.width), height: even(displaySize.height))
        var transform = preferred.concatenating(CGAffineTransform(translationX: -displayRect.minX,
                                                                  y: -displayRect.minY))
        if let crop {
            let pixels = CGRect(x: crop.minX * displaySize.width, y: crop.minY * displaySize.height,
                                width: crop.width * displaySize.width, height: crop.height * displaySize.height)
                .intersection(CGRect(origin: .zero, size: displaySize))
            if !pixels.isNull, pixels.width > 1, pixels.height > 1 {
                renderSize = CGSize(width: even(pixels.width), height: even(pixels.height))
                transform = transform.concatenating(CGAffineTransform(translationX: -pixels.minX,
                                                                      y: -pixels.minY))
            }
        }

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: range.duration)
        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTrack)
        layerInstruction.setTransform(transform, at: .zero)
        instruction.layerInstructions = [layerInstruction]
        let videoComposition = AVMutableVideoComposition()
        videoComposition.instructions = [instruction]
        videoComposition.renderSize = renderSize
        let frameRate = try await sourceVideo.load(.nominalFrameRate)
        videoComposition.frameDuration = CMTime(value: 1, timescale: frameRate > 1 ? Int32(frameRate.rounded()) : 30)

        let destination = try directory("RecordingStaging")
            .appendingPathComponent(".editing-\(UUID().uuidString).mp4")
        let replacing = replacingOriginal && isLibraryFile(source, of: profile)
        guard let session = AVAssetExportSession(asset: composition,
                                                 presetName: AVAssetExportPresetHighestQuality)
        else { throw CocoaError(.fileWriteUnknown) }
        session.outputURL = destination
        session.outputFileType = .mp4
        session.videoComposition = videoComposition
        let polling = Task {
            while !Task.isCancelled {
                reportProgress(Double(session.progress))
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                session.exportAsynchronously {
                    switch session.status {
                    case .completed:
                        continuation.resume()
                    case .cancelled:
                        continuation.resume(throwing: CancellationError())
                    default:
                        continuation.resume(throwing: session.error ?? CocoaError(.fileWriteUnknown))
                    }
                }
            }
        } catch {
            polling.cancel()
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        polling.cancel()
        reportProgress(1)
        let added = Date()
        if replacing {
            let original = try? source.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            _ = try FileManager.default.replaceItemAt(source, withItemAt: destination)
            try FileManager.default.setAttributes(
                [.creationDate: original?.creationDate ?? added,
                 .modificationDate: original?.contentModificationDate ?? added],
                ofItemAtPath: source.path)
            ThumbnailCache.images.removeObject(forKey: source as NSURL)
        } else {
            try moveIntoLibrary(destination, profile: profile)
        }
        DispatchQueue.main.async { NotificationCenter.default.post(name: didChange, object: nil) }
    }

    static func saveEditedPhoto(_ image: UIImage, profile: ProfileID, replacing original: URL? = nil) throws {
        guard let data = image.jpegData(compressionQuality: 0.92) else { throw CocoaError(.fileWriteUnknown) }
        let staging = try directory("RecordingStaging")
            .appendingPathComponent(".editing-\(UUID().uuidString).jpg")
        try data.write(to: staging, options: .atomic)
        defer { try? FileManager.default.removeItem(at: staging) }
        if let original, isLibraryFile(original, of: profile) {
            let added = Date()
            let values = try? original.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            _ = try FileManager.default.replaceItemAt(original, withItemAt: staging)
            try FileManager.default.setAttributes(
                [.creationDate: values?.creationDate ?? added,
                 .modificationDate: values?.contentModificationDate ?? added],
                ofItemAtPath: original.path)
            ThumbnailCache.images.removeObject(forKey: original as NSURL)
        } else {
            try moveIntoLibrary(staging, profile: profile)
        }
        DispatchQueue.main.async { NotificationCenter.default.post(name: didChange, object: nil) }
    }

    static func exportToHiddenPhotos(_ url: URL) async throws {
        try await exportToHiddenPhotos([url])
    }

    static func exportToHiddenPhotos(_ urls: [URL]) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw NSError(domain: "VideoLibrary", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Разрешите добавление фото и видео в Фото в настройках iPhone."])
        }
        try await PHPhotoLibrary.shared().performChanges {
            for url in urls {
                let request = PHAssetCreationRequest.forAsset()
                let isVideo = UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) == true
                request.addResource(with: isVideo ? .video : .photo, fileURL: url, options: nil)
                request.isHidden = true
            }
        }
    }
}
