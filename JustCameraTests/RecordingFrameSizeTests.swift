import CoreGraphics
import Testing
@testable import TestCamera

struct RecordingFrameSizeTests {
    @Test func viewWiderThanFrameCropsToCentre() {
        // 19.5:9 view over a 16:9 4K picture: the frame covers 16/19.5 of the picture.
        let size = RecordingFrameSize(sourceWidth: 3840, sourceHeight: 2160, rotationRadians: 0, viewAspect: 19.5 / 9.0)
        #expect(size.width == 3150 && size.height == 1772)
        #expect(size.width % 2 == 0 && size.height % 2 == 0)
    }

    @Test func viewOfFrameAspectKeepsFullFrame() {
        let size = RecordingFrameSize(sourceWidth: 3840, sourceHeight: 2160, rotationRadians: .pi, viewAspect: 16.0 / 9.0)
        #expect(size == RecordingFrameSize(width: 3840, height: 2160))
    }

    @Test func quarterTurnSwapsAxes() {
        let size = RecordingFrameSize(sourceWidth: 1920, sourceHeight: 1080, rotationRadians: -.pi / 2, viewAspect: 9.0 / 16.0)
        #expect(size == RecordingFrameSize(width: 1080, height: 1920))
    }

    @Test func degenerateAspectStillGivesValidSize() {
        let size = RecordingFrameSize(sourceWidth: 1920, sourceHeight: 1080, rotationRadians: 0, viewAspect: 0)
        #expect(size.width >= 2 && size.height >= 2)
    }
}
