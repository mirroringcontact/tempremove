import CoreGraphics
import Testing
@testable import TestCamera

struct TVPictureInPictureTests {
    let tv = CGRect(x: 0, y: 0, width: 1920, height: 1080)

    @Test func landscapeVideoSitsBottomRightAtItsAspect() {
        let frame = TVPictureInPicture.frame(videoSize: CGSize(width: 1920, height: 1080), in: tv)
        #expect(abs(frame.width - 1920 * TVPictureInPicture.maxWidthFraction) < 0.5)
        #expect(abs(frame.width / frame.height - 16.0 / 9.0) < 0.01)
        let margin = 1080 * TVPictureInPicture.marginFraction
        #expect(abs(tv.maxX - frame.maxX - margin) < 0.5)
        #expect(abs(tv.maxY - frame.maxY - margin) < 0.5)
    }

    @Test func portraitVideoIsLimitedByHeight() {
        let frame = TVPictureInPicture.frame(videoSize: CGSize(width: 1080, height: 1920), in: tv)
        #expect(abs(frame.height - 1080 * TVPictureInPicture.maxHeightFraction) < 0.5)
        #expect(frame.height > frame.width)
    }

    @Test func unknownSizeGivesEmptyFrame() {
        #expect(TVPictureInPicture.frame(videoSize: .zero, in: tv).isEmpty)
    }
}
