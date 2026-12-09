import CoreGraphics
import Testing
@testable import TestCamera

struct RecordingFrameSizeTests {
    @Test func landscape4KAtSixteenByNineKeepsFullFrame() {
        let size = RecordingFrameSize(sourceWidth: 3840, sourceHeight: 2160, rotationRadians: 0, previewAspect: 16.0 / 9.0)
        #expect(size == RecordingFrameSize(width: 3840, height: 2160))
    }

    @Test func quarterTurnSwapsAxes() {
        let size = RecordingFrameSize(sourceWidth: 1920, sourceHeight: 1080, rotationRadians: -.pi / 2, previewAspect: 9.0 / 16.0)
        #expect(size == RecordingFrameSize(width: 1080, height: 1920))
    }

    @Test func narrowerPreviewCropsWidth() {
        // Portrait-ish preview on a landscape frame: full height, cropped width.
        let size = RecordingFrameSize(sourceWidth: 1920, sourceHeight: 1080, rotationRadians: 0, previewAspect: 1)
        #expect(size == RecordingFrameSize(width: 1080, height: 1080))
    }

    @Test func widerPreviewCropsHeightAndSidesAreEven() {
        let size = RecordingFrameSize(sourceWidth: 1920, sourceHeight: 1080, rotationRadians: .pi, previewAspect: 2.39)
        #expect(size.width == 1920)
        #expect(size.height == 802) // 1920 / 2.39 = 803.3 → 803 → even 802
        #expect(size.width % 2 == 0 && size.height % 2 == 0)
    }

    @Test func degenerateAspectStillGivesValidSize() {
        let size = RecordingFrameSize(sourceWidth: 1920, sourceHeight: 1080, rotationRadians: 0, previewAspect: 0)
        #expect(size.width >= 2 && size.height >= 2)
        #expect(size.height <= 1080)
    }
}
