import AVFoundation
import UIKit

/// Grid thumbnails: kept in memory and as files in `Caches/Thumbnails/<profile>/<file name>.jpg`, so a photo or
/// video is decoded once and not on every launch. Imports make the file ahead, others get it when first shown.
/// iOS may clear Caches when space runs out; missing thumbnails are made again.
public enum ThumbnailCache {
    /// `NSCache` locks itself.
    nonisolated(unsafe) private static let images: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.totalCostLimit = 200_000_000
        return cache
    }()
    /// Long side of the saved thumbnails: enough for the largest cells (landscape).
    private static let fileDimension: CGFloat = 1024

    public static func inMemory(_ media: URL) -> UIImage? {
        images.object(forKey: media as NSURL)
    }

    /// From memory, else the chosen cover or the saved file, else made from the media and saved.
    /// Nil when the media cannot be read or the task was cancelled before the work began.
    public static func image(for media: URL, isVideo: Bool, maximumDimension: CGFloat) async -> UIImage? {
        if let image = inMemory(media) { return image }
        guard !Task.isCancelled else { return nil }
        let ready = (isVideo ? CoverStore.image(for: media) : nil)
            ?? MediaImage.load(fileURL(for: media), maximumDimension: maximumDimension)
        var image = ready
        if image == nil { image = await make(for: media, isVideo: isVideo) }
        guard let image else { return nil }
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        images.setObject(image, forKey: media as NSURL, cost: cost)
        return image
    }

    /// Makes the thumbnail from the media and saves it.
    @discardableResult
    static func make(for media: URL, isVideo: Bool) async -> UIImage? {
        let made = isVideo ? await firstFrame(of: media) : MediaImage.load(media, maximumDimension: fileDimension)
        guard let made else { return nil }
        if let data = made.jpegData(compressionQuality: 0.7) {
            let target = fileURL(for: media)
            try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? data.write(to: target, options: [.atomic, .completeFileProtectionUnlessOpen])
        }
        return made
    }

    /// Call when the file is deleted or its content or cover changes.
    static func remove(for media: URL) {
        images.removeObject(forKey: media as NSURL)
        try? FileManager.default.removeItem(at: fileURL(for: media))
    }

    static func fileURL(for media: URL) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Thumbnails", isDirectory: true)
            .appendingPathComponent(media.deletingLastPathComponent().lastPathComponent, isDirectory: true)
            .appendingPathComponent(media.lastPathComponent + ".jpg")
    }

    private static func firstFrame(of video: URL) async -> UIImage? {
        nonisolated(unsafe) let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: fileDimension, height: fileDimension)
        let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        return await withTaskCancellationHandler {
            (try? await generator.image(at: .zero).image).map { UIImage(cgImage: $0) }
        } onCancel: {
            generator.cancelAllCGImageGeneration()
        }
    }
}
