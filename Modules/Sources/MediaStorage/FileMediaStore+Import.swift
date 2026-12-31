import Access
import Foundation
import Photos
import UniformTypeIdentifiers

/// PhotoKit import into a profile and export to the hidden album.
extension FileMediaStore {

    @discardableResult
    public func importAsset(_ asset: PHAsset, into profile: ProfileID,
                           reportProgress: @escaping @Sendable (Progress) -> Void) async throws -> URL {
        let file = try await importResource(asset, into: profile, reportProgress: reportProgress)
        await finishImport(of: file, into: profile)
        return file
    }

    /// Saves the thumbnail before the library shows the file, so the grid does not decode it again.
    private func finishImport(of file: URL, into profile: ProfileID) async {
        let isVideo = UTType(filenameExtension: file.pathExtension)?.conforms(to: .movie) == true
        await ThumbnailCache.make(for: file, isVideo: isVideo)
        publishChange(for: profile)
    }

    /// Copies the stored Photos file. `.video` / `.photo` are that file.
    /// `.fullSizeVideo` and `.fullSizePhoto` are rendered renditions Photos makes by transcoding,
    /// and `requestAVAsset` often returns the same kind of playback proxy.
    private func importResource(_ asset: PHAsset, into profile: ProfileID,
                                       reportProgress: @escaping @Sendable (Progress) -> Void) async throws -> URL {
        let resources = PHAssetResource.assetResources(for: asset)
        let preferredTypes: [PHAssetResourceType] = asset.mediaType == .video
            ? [.video, .fullSizeVideo, .fullSizePairedVideo, .pairedVideo]
            : [.photo, .fullSizePhoto]
        guard let resource = preferredTypes.compactMap({ type in resources.first(where: { $0.type == type }) }).first
            else { throw CocoaError(.fileReadUnknown) }
        let type = UTType(resource.uniformTypeIdentifier)
        let ext = type?.preferredFilenameExtension ?? URL(fileURLWithPath: resource.originalFilename).pathExtension
        let filename = UUID().uuidString + "." + ext
        let staging = try stagingDirectory().appendingPathComponent(filename)
        let progress = Progress(totalUnitCount: 1000)
        reportProgress(progress)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        options.progressHandler = { value in
            progress.completedUnitCount = Int64(min(1, max(0, value)) * 1000)
        }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            PHAssetResourceManager.default().writeData(for: resource, toFile: staging, options: options) { error in
                do {
                    defer { try? self.fileManager.removeItem(at: staging) }
                    if let error { throw error }
                    let added = try self.addToLibrary(staging, profile: profile, copy: false, publish: false)
                    progress.completedUnitCount = 1000
                    continuation.resume(returning: added)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    /// Copies a file the provider already has. Asking for a type that merely conforms
    /// makes Photos transcode: `public.mpeg-4` next to QuickTime, or JPEG next to HEIC.
    @discardableResult
    public func importProvider(_ provider: NSItemProvider, into profile: ProfileID,
                               reportProgress: @escaping @Sendable (Progress) -> Void) async throws -> URL {
        let identifiers = Self.providerTypeIdentifiers(for: provider)
        var lastError: Error?
        for type in identifiers {
            do {
                let file = try await loadProvider(provider, type: type, profile: profile, reportProgress: reportProgress)
                await finishImport(of: file, into: profile)
                return file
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

    private func loadProvider(_ provider: NSItemProvider, type: String, profile: ProfileID,
                                     reportProgress: @escaping @Sendable (Progress) -> Void) async throws -> URL {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            let progress = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                do {
                    if let error { throw error }
                    guard let url else { throw CocoaError(.fileReadUnknown) }
                    let added = try self.copyProviderFile(url, profile: profile, accessingSecurityScope: true)
                    continuation.resume(returning: added)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            reportProgress(progress)
        }
    }

    private func copyProviderFile(_ url: URL, profile: ProfileID, accessingSecurityScope: Bool) throws -> URL {
        let scoped = accessingSecurityScope && url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try addToLibrary(url, profile: profile, copy: true, publish: false)
    }

    public func exportToHiddenPhotos(_ urls: [URL]) async throws {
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
