import CoreGraphics
import Testing
@testable import TestCamera

struct CameraDisplayGeometryTests {
    @Test func stageIsLargestCentered16x9() {
        #expect(CameraDisplayView.stageRect(in: CGRect(x: 0, y: 0, width: 1920, height: 1080))
                == CGRect(x: 0, y: 0, width: 1920, height: 1080))
        let tall = CameraDisplayView.stageRect(in: CGRect(x: 0, y: 0, width: 1600, height: 1200))
        #expect(tall == CGRect(x: 0, y: 150, width: 1600, height: 900))
        let wide = CameraDisplayView.stageRect(in: CGRect(x: 0, y: 0, width: 2560, height: 1080))
        #expect(wide == CGRect(x: 320, y: 0, width: 1920, height: 1080))
    }

    @Test func sanitizedViewportClampsToUnitAndFallsBack() {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        #expect(CameraDisplayView.sanitizedViewport(CGRect(x: -0.5, y: 0.5, width: 1, height: 1))
                == CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5))
        #expect(CameraDisplayView.sanitizedViewport(CGRect(x: 2, y: 2, width: 1, height: 1)) == unit)
        #expect(CameraDisplayView.sanitizedViewport(CGRect(x: 0, y: 0, width: 0.0001, height: 1)) == unit)
    }

    @Test func fullViewportAspectFits() {
        let bounds = CGRect(x: 0, y: 0, width: 1600, height: 900)
        let frame = CameraDisplayView.frame(for: CGSize(width: 1000, height: 1000),
                                            viewport: CGRect(x: 0, y: 0, width: 1, height: 1), in: bounds)
        #expect(frame == CGRect(x: 350, y: 0, width: 900, height: 900))
    }

    @Test func zoomedViewportScalesUpAndOffsets() {
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
        // Right half of a 200x100 image, visible part 100x100.
        let frame = CameraDisplayView.frame(for: CGSize(width: 100, height: 100),
                                            viewport: CGRect(x: 0.5, y: 0, width: 0.5, height: 1), in: bounds)
        #expect(frame == CGRect(x: -100, y: 0, width: 200, height: 100))
    }

    @Test func emptySizesReturnBounds() {
        let bounds = CGRect(x: 0, y: 0, width: 10, height: 10)
        #expect(CameraDisplayView.frame(for: .zero, viewport: bounds, in: bounds) == bounds)
    }
}
