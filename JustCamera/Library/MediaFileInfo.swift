import AVFoundation
import ImageIO

/// What the viewer's info button shows about a file: resolution, file size, format, video length.
struct MediaFileInfo: Sendable {
    var pixelSize: CGSize?
    var byteCount: Int64?
    var format: String
    var duration: Double?

    static func load(_ url: URL, isVideo: Bool) async -> MediaFileInfo {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) }
        let format = url.pathExtension.uppercased()
        guard isVideo else {
            return MediaFileInfo(pixelSize: imageSize(url), byteCount: bytes, format: format, duration: nil)
        }
        let asset = AVURLAsset(url: url)
        var size: CGSize?
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let loaded = try? await track.load(.naturalSize, .preferredTransform) {
            let turned = CGRect(origin: .zero, size: loaded.0).applying(loaded.1)
            size = CGSize(width: abs(turned.width), height: abs(turned.height))
        }
        let duration = try? await asset.load(.duration).seconds
        return MediaFileInfo(pixelSize: size, byteCount: bytes, format: format, duration: duration)
    }

    /// Pixel size as shown, with EXIF rotation applied.
    private static func imageSize(_ url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    var lines: [String] {
        var lines: [String] = []
        if let pixelSize {
            lines.append("Размер: \(Int(pixelSize.width)) × \(Int(pixelSize.height))")
        }
        if let byteCount {
            lines.append("Вес: " + ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file))
        }
        lines.append("Формат: \(format)")
        if let duration, duration.isFinite, duration > 0 {
            let seconds = Int(duration.rounded())
            lines.append(String(format: "Длительность: %d:%02d", seconds / 60, seconds % 60))
        }
        return lines
    }
}
