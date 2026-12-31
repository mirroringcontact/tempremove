import UIKit

/// Covers chosen by the user for videos: `<root>/Covers/<profile>/<video file name>.jpg`.
/// They live beside the library, not in it, so they never show up as files of their own.
enum CoverStore {
    private static func coverURL(for video: URL) -> URL {
        let profileFolder = video.deletingLastPathComponent()
        let root = profileFolder.deletingLastPathComponent().deletingLastPathComponent()
        return root.appendingPathComponent("Covers", isDirectory: true)
            .appendingPathComponent(profileFolder.lastPathComponent, isDirectory: true)
            .appendingPathComponent(video.lastPathComponent + ".jpg")
    }

    /// The chosen cover, or nil when the user chose none.
    static func image(for video: URL) -> UIImage? {
        guard let data = try? Data(contentsOf: coverURL(for: video)) else { return nil }
        return UIImage(data: data)
    }

    static func save(_ image: UIImage, for video: URL) throws {
        guard let data = image.jpegData(compressionQuality: 0.85) else { throw CocoaError(.fileWriteUnknown) }
        let target = coverURL(for: video)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try data.write(to: target, options: [.atomic, .completeFileProtectionUnlessOpen])
    }

    static func remove(for video: URL) {
        try? FileManager.default.removeItem(at: coverURL(for: video))
    }
}
