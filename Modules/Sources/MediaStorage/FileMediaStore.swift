import Access
import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// `MediaStore` on the file system: `<root>/Accounts/<profile>/`, staging in `<root>/RecordingStaging/`.
/// Thread-safe; file work runs on the caller's thread, so call it off the main thread.
public final class FileMediaStore: MediaStore, @unchecked Sendable {
    let root: URL
    let fileManager = FileManager.default
    let broadcaster = MediaChangeBroadcaster()
    let orderLock = NSLock()

    public init(root: URL) {
        self.root = root
    }

    static func live() throws -> FileMediaStore {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        return FileMediaStore(root: support)
    }

    // MARK: Folders

    /// New files inherit the folder's protection: unreadable while the phone is locked,
    /// and the folder stays part of the device backup so media survives a restore.
    func protect(_ url: URL) {
        try? fileManager.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen],
                                       ofItemAtPath: url.path)
        var folder = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = false
        try? folder.setResourceValues(values)
    }

    func directory(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        protect(url)
        return url
    }

    func stagingDirectory() throws -> URL {
        try directory("RecordingStaging")
    }

    func libraryDirectory(for profile: ProfileID) throws -> URL { 
        let folder = try directory("Accounts").appendingPathComponent(profile.storageName, isDirectory: true)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        protect(folder)
        return folder
    }

    public func prepare() {
        for profile in ProfileID.allCases {
            _ = try? libraryDirectory(for: profile)
        }
    }
    
    public func isLibraryFile(_ url: URL, of profile: ProfileID) -> Bool {
        guard let library = try? libraryDirectory(for: profile) else { return false }
        return url.standardizedFileURL.deletingLastPathComponent() == library.standardizedFileURL
    }

    public func profile(owning url: URL) -> ProfileID? {
        ProfileID.allCases.first { isLibraryFile(url, of: $0) }
    }

    // MARK: Files

    public func changes() -> AsyncStream<MediaChange> {
        broadcaster.stream()
    }

    func publishChange(for profile: ProfileID, replaced: [URL: URL] = [:]) {
        broadcaster.publish(MediaChange(profile: profile, replaced: replaced))
    }

    public func recordingURL(for profile: ProfileID) throws -> URL {
        try stagingDirectory().appendingPathComponent(StagingRecovery.recordingFileName(for: profile))
    }

    public func saveRecording(_ source: URL, to profile: ProfileID) throws {
        let destination = try libraryDirectory(for: profile).appendingPathComponent(source.lastPathComponent)
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.moveItem(at: source, to: destination)
        protect(destination)
        publishChange(for: profile)
    }

    /// Moves or copies a file into `profile`'s folder under a new name and stamps it as newly added.
    /// With `publish: false` the caller announces the change itself.
    @discardableResult
    func addToLibrary(_ source: URL, profile: ProfileID, copy: Bool, publish: Bool = true) throws -> URL {
        let ext = source.pathExtension.isEmpty ? "dat" : source.pathExtension
        let destination = try libraryDirectory(for: profile).appendingPathComponent(UUID().uuidString + "." + ext)
        if copy {
            try fileManager.copyItem(at: source, to: destination)
        } else {
            try fileManager.moveItem(at: source, to: destination)
        }
        let added = Date()
        try fileManager.setAttributes([.creationDate: added, .modificationDate: added],
                                      ofItemAtPath: destination.path)
        protect(destination)
        if publish { publishChange(for: profile) }
        return destination
    }

    public func items(in profile: ProfileID) throws -> [SavedMedia] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .creationDateKey, .isRegularFileKey, .fileSizeKey]
        let folder = try libraryDirectory(for: profile)
        let sorted = try fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)
            .compactMap { url -> SavedMedia? in
                let values = try? url.resourceValues(forKeys: Set(keys))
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
        return applyingCustomOrder(to: sorted, in: folder)
    }

    public func delete(_ urls: [URL], from profile: ProfileID) -> [URL: String] {
        var failures: [URL: String] = [:]
        for url in urls {
            guard isLibraryFile(url, of: profile) else {
                failures[url] = "Файл не принадлежит этой медиатеке."
                continue
            }
            do {
                try fileManager.removeItem(at: url)
                CoverStore.remove(for: url)
                ThumbnailCache.remove(for: url)
            } catch {
                failures[url] = error.localizedDescription
            }
        }
        publishChange(for: profile)
        return failures
    }

    // MARK: Staging recovery

    public func recoverStaging() async -> StagingRecovery.Report {
        // Snapshot now: anything created after this call belongs to work started after launch.
        let files = (try? fileManager.contentsOfDirectory(at: stagingDirectory(), includingPropertiesForKeys: nil)) ?? []
        var report = StagingRecovery.Report()
        for file in files {
            switch StagingRecovery.action(forFileNamed: file.lastPathComponent) {
            case .recoverRecording(let profile):
                if await Self.isPlayableVideo(file), (try? addToLibrary(file, profile: profile, copy: false)) != nil {
                    report.recovered += 1
                } else {
                    try? fileManager.removeItem(at: file)
                    report.deleted += 1
                }
            case .delete:
                try? fileManager.removeItem(at: file)
                report.deleted += 1
            }
        }
        return report
    }

    public static func isPlayableVideo(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let (playable, duration) = try? await asset.load(.isPlayable, .duration) else { return false }
        return playable && duration.seconds.isFinite && duration.seconds > 0.1
    }
}
