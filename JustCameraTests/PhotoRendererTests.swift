import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Editing
@testable import TestCamera

struct PhotoRendererTests {
    /// A `width`×`height` image, black except for a red pixel in the top-left corner.
    static func markedImage(width: Int, height: Int) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: height - 2, width: 2, height: 2)) // top-left in image space
        return context.makeImage()!
    }

    /// Whether the pixel at `x`, `y` (from the top-left) is mostly red.
    static func isRed(_ image: CGImage, x: Int, y: Int) -> Bool {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return pixel[0] > 180 && pixel[1] < 80
    }

    @Test(arguments: [(0, 0, 0), (1, 19, 0), (2, 39, 19), (3, 0, 39)])
    func quarterTurnsAreClockwise(turns: Int, redX: Int, redY: Int) throws {
        let image = Self.markedImage(width: 40, height: 20)
        let rotated = try #require(PhotoRenderer.rotate(image, quarterTurns: turns))
        #expect(rotated.width == (turns % 2 == 0 ? 40 : 20))
        #expect(Self.isRed(rotated, x: redX, y: redY))
    }

    @Test func cropIsNormalizedToTheRotatedImage() throws {
        let image = Self.markedImage(width: 40, height: 20)
        let edit = PhotoEdit(quarterTurns: 1, crop: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.25))
        let rendered = try #require(PhotoRenderer.render(image, edit: edit))
        #expect(rendered.width == 10)
        #expect(rendered.height == 10)
        #expect(Self.isRed(rendered, x: 9, y: 0))
    }

    @Test func writableOriginalTypesAreKept() {
        #expect(PhotoRenderer.outputType(forOriginal: URL(fileURLWithPath: "/a/photo.png")) == .png)
        #expect(PhotoRenderer.outputType(forOriginal: URL(fileURLWithPath: "/a/photo.JPG")) == .jpeg)
        #expect(PhotoRenderer.outputType(forOriginal: URL(fileURLWithPath: "/a/photo")) == .jpeg)
    }

    @Test func metadataIsKeptAndOrientationReset() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoRenderer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("in.jpg")
        let exif: [CFString: Any] = [kCGImagePropertyExifDateTimeOriginal: "2020:01:02 03:04:05"]
        try PhotoRenderer.write(Self.markedImage(width: 40, height: 20), type: .jpeg,
                                metadata: [kCGImagePropertyExifDictionary: exif, kCGImagePropertyOrientation: 6],
                                to: source)
        let output = folder.appendingPathComponent("out.jpg")
        try PhotoRenderer.renderFile(source: source, edit: .identity, type: .jpeg, to: output)

        let written = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(written, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyOrientation] as? Int ?? 1 == 1)
        // Orientation 6 was applied to the pixels: the 40×20 source is now upright 20×40.
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == 20)
        #expect(properties[kCGImagePropertyPixelHeight] as? Int == 40)
        let writtenExif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(writtenExif?[kCGImagePropertyExifDateTimeOriginal] as? String == "2020:01:02 03:04:05")
    }
}
