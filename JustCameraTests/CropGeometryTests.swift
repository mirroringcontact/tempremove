import CoreGraphics
import Testing
@testable import Editing
@testable import TestCamera

struct CropGeometryTests {
    let media = CGRect(x: 10, y: 20, width: 200, height: 100)

    @Test func sanitizedNormalizedClampsOriginAndSize() {
        let result = CropGeometry.sanitizedNormalized(CGRect(x: -0.2, y: 1.4, width: 0.01, height: 3))
        #expect(result == CGRect(x: 0, y: 1, width: 0.05, height: 1))
    }

    @Test func viewRectAndNormalizedAreInverse() {
        let crop = CGRect(x: 0.25, y: 0.1, width: 0.5, height: 0.6)
        let view = CropGeometry.viewRect(for: crop, in: media)
        #expect(view == CGRect(x: 60, y: 30, width: 100, height: 60))
        #expect(CropGeometry.normalized(view, in: media) == crop)
    }

    @Test func normalizedIsNilBeforeLayout() {
        #expect(CropGeometry.normalized(.zero, in: CGRect(x: 0, y: 0, width: 1, height: 1)) == nil)
    }

    @Test func clampedSlidesAndShrinksInsideMedia() {
        let moved = CropGeometry.clamped(CGRect(x: 180, y: 0, width: 50, height: 40), to: media)
        #expect(moved == CGRect(x: 160, y: 20, width: 50, height: 40))
        let shrunk = CropGeometry.clamped(CGRect(x: 0, y: 0, width: 500, height: 500), to: media)
        #expect(shrunk == media)
    }

    @Test func aspectRectFitsRatioAroundCenter() {
        let square = CropGeometry.aspectRect(ratio: 1, center: CGPoint(x: media.midX, y: media.midY), in: media)
        #expect(square == CGRect(x: 60, y: 20, width: 100, height: 100))
        let wide = CropGeometry.aspectRect(ratio: 4, center: CGPoint(x: 10, y: 20), in: media)
        #expect(wide == CGRect(x: 10, y: 20, width: 200, height: 50))
    }

    @Test func cornersAreInDocumentedOrder() {
        let rect = CGRect(x: 1, y: 2, width: 3, height: 4)
        #expect(CropGeometry.corners(of: rect) == [CGPoint(x: 1, y: 2), CGPoint(x: 4, y: 2),
                                                  CGPoint(x: 1, y: 6), CGPoint(x: 4, y: 6)])
    }

    @Test func freeResizeKeepsOppositeCornerAndMinimumSize() {
        let start = CGRect(x: 50, y: 40, width: 100, height: 60)
        // Drag bottom-right by (+20, +10): top-left stays.
        let grown = CropGeometry.resized(start, corner: 3, translation: CGPoint(x: 20, y: 10),
                                         aspectRatio: nil, in: media)
        #expect(grown == CGRect(x: 50, y: 40, width: 120, height: 70))
        // Drag top-left far inward: never smaller than 50 points.
        let tiny = CropGeometry.resized(start, corner: 0, translation: CGPoint(x: 95, y: 55),
                                        aspectRatio: nil, in: media)
        #expect(tiny.width == 50 && tiny.height == 50)
        #expect(tiny.maxX == start.maxX && tiny.maxY == start.maxY)
    }

    @Test func freeResizeChangesOneSideIndependently() {
        let start = CGRect(x: 50, y: 40, width: 100, height: 60)
        // Drag top-right sideways only: height stays, width follows, still inside media.
        let wider = CropGeometry.resized(start, corner: 1, translation: CGPoint(x: 10_000, y: 0),
                                         aspectRatio: nil, in: media)
        #expect(wider.height == 60 && wider.minY == 40)
        #expect(wider.width > 100)
        #expect(media.contains(wider))
    }

    @Test func ratioResizeKeepsAspectAndStaysInside() {
        let start = CGRect(x: 60, y: 30, width: 60, height: 60)
        let result = CropGeometry.resized(start, corner: 3, translation: CGPoint(x: 200, y: 0),
                                          aspectRatio: 1, in: media)
        #expect(abs(result.width - result.height) < 0.001)
        #expect(media.contains(result))
    }
}
