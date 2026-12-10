import Testing
@testable import TestCamera

struct VideoProgressBarTests {
    @Test(arguments: [
        (0.0, "0:00.00"),
        (0.009, "0:00.00"),
        (0.60, "0:00.60"),
        (15 * 60 + 0.60, "15:00.60"),
        (59.999, "0:59.99"),
        (60.0, "1:00.00"),
        (119.99, "1:59.99"),
        (3600.0, "1:00:00.00"),
        (3661.259, "1:01:01.25"),
        (-1.0, "0:00.00")
    ])
    func currentTimeUsesCentisecondsRoundedDown(seconds: Double, text: String) {
        #expect(VideoProgressBar.timeText(seconds, centiseconds: true) == text)
    }

    @Test(arguments: [
        (0.0, "0:00"),
        (0.99, "0:00"),
        (15 * 60 + 0.60, "15:00"),
        (61.9, "1:01"),
        (119.99, "1:59"),
        (3600.0, "1:00:00"),
        (3661.259, "1:01:01"),
        (-3.0, "0:00")
    ])
    func totalTimeOmitsFraction(seconds: Double, text: String) {
        #expect(VideoProgressBar.timeText(seconds, centiseconds: false) == text)
    }
}
