import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A photo edit, independent of screen size: quarter turns clockwise, then a crop
/// normalized (0...1) to the rotated image.
public struct PhotoEdit: Equatable, Sendable {
    var quarterTurns: Int
    var crop: CGRect

    public init(quarterTurns: Int, crop: CGRect) {
        self.quarterTurns = quarterTurns
        self.crop = crop
    }

    static let identity = PhotoEdit(quarterTurns: 0, crop: CGRect(x: 0, y: 0, width: 1, height: 1))

    var isFullCrop: Bool {
        crop.minX < 0.001 && crop.minY < 0.001 && crop.width > 0.999 && crop.height > 0.999
    }
}

/// Full-resolution photo rendering and encoding with ImageIO. No UIKit, safe off the main thread.
enum PhotoRenderer {
    /// The whole image at its native size with its EXIF orientation applied.
    static func loadFullImage(_ source: CGImageSource) -> CGImage? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Applies `edit` to `image`. Returns `image` itself when the edit changes nothing.
    static func render(_ image: CGImage, edit: PhotoEdit) -> CGImage? {
        let rotated = rotate(image, quarterTurns: edit.quarterTurns)
        guard let rotated, !edit.isFullCrop else { return rotated }
        let width = CGFloat(rotated.width), height = CGFloat(rotated.height)
        let pixels = CGRect(x: edit.crop.minX * width, y: edit.crop.minY * height,
                            width: edit.crop.width * width, height: edit.crop.height * height)
            .integral
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !pixels.isNull, pixels.width >= 1, pixels.height >= 1 else { return rotated }
        return rotated.cropping(to: pixels)
    }

    static func rotate(_ image: CGImage, quarterTurns: Int) -> CGImage? {
        let turns = ((quarterTurns % 4) + 4) % 4
        guard turns != 0 else { return image }
        let swaps = turns % 2 == 1
        let width = swaps ? image.height : image.width
        let height = swaps ? image.width : image.height
        let space = (image.colorSpace?.model == .rgb ? image.colorSpace : nil) ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let hasAlpha = ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let alpha: CGImageAlphaInfo = hasAlpha ? .premultipliedLast : .noneSkipLast
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: alpha.rawValue) else { return nil }
        // Core Graphics has its origin at the bottom left, so a clockwise turn on screen
        // is a negative rotation here.
        switch turns {
        case 1:
            context.translateBy(x: 0, y: CGFloat(height))
            context.rotate(by: -.pi / 2)
        case 2:
            context.translateBy(x: CGFloat(width), y: CGFloat(height))
            context.rotate(by: .pi)
        default:
            context.translateBy(x: CGFloat(width), y: 0)
            context.rotate(by: .pi / 2)
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    /// The type to write an edit of `original` as: the original's own type when ImageIO
    /// can write it, otherwise JPEG.
    static func outputType(forOriginal original: URL) -> UTType {
        let writable = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
        if let type = UTType(filenameExtension: original.pathExtension),
           type.conforms(to: .image), writable.contains(type.identifier) {
            return type
        }
        return .jpeg
    }

    /// The source's metadata (EXIF, GPS, TIFF…) for an image that is now upright and `size` pixels.
    static func metadata(from source: CGImageSource, size: CGSize) -> [CFString: Any] {
        var properties = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        properties[kCGImagePropertyOrientation] = 1
        properties[kCGImagePropertyPixelWidth] = nil
        properties[kCGImagePropertyPixelHeight] = nil
        properties[kCGImagePropertyFileSize] = nil
        if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            properties[kCGImagePropertyTIFFDictionary] = tiff
        }
        if var exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = Int(size.width)
            exif[kCGImagePropertyExifPixelYDimension] = Int(size.height)
            properties[kCGImagePropertyExifDictionary] = exif
        }
        return properties
    }

    static func write(_ image: CGImage, type: UTType, metadata: [CFString: Any], to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        var properties = metadata
        properties[kCGImageDestinationLossyCompressionQuality] = 0.92
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Renders `edit` of the photo at `source` at full resolution into `destination`,
    /// keeping its metadata. `destination`'s extension should come from `outputType`.
    static func renderFile(source: URL, edit: PhotoEdit, type: UTType, to destination: URL) throws {
        guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil),
              let full = loadFullImage(imageSource),
              let rendered = render(full, edit: edit) else { throw CocoaError(.fileReadCorruptFile) }
        let size = CGSize(width: rendered.width, height: rendered.height)
        try write(rendered, type: type, metadata: metadata(from: imageSource, size: size), to: destination)
    }
}
