import CoreGraphics
import Testing
@testable import Editing
@testable import TestCamera

struct TrimGeometryTests {
    let trim = TrimGeometry(duration: 10, stripRect: TrimGeometry.stripRect(in: CGRect(x: 0, y: 0, width: 240, height: 48)))

    @Test func stripRectLeavesRoomForHandles() {
        #expect(trim.stripRect == CGRect(x: 20, y: 4, width: 200, height: 40))
        #expect(TrimGeometry.stripRect(in: .zero).width == 1)
    }

    @Test func timeAndXAreInverse() {
        #expect(trim.x(for: 0) == 20)
        #expect(trim.x(for: 5) == 120)
        #expect(trim.x(for: 10) == 220)
        #expect(trim.time(forX: 120) == 5)
        #expect(trim.time(forX: -50) == 0)
        #expect(trim.time(forX: 999) == 10)
    }

    @Test func zeroDurationIsSafe() {
        let empty = TrimGeometry(duration: 0, stripRect: trim.stripRect)
        #expect(empty.x(for: 3) == 20)
        #expect(empty.time(forX: 100) == 0)
    }

    @Test func dragTranslationMapsToSeconds() {
        #expect(trim.timeDelta(forTranslation: 40) == 2)
    }

    @Test func handlesKeepMinimumRange() {
        #expect(trim.clampedStart(-1, end: 8) == 0)
        #expect(trim.clampedStart(9, end: 8) == 7.5)
        #expect(trim.clampedEnd(12, start: 2) == 10)
        #expect(trim.clampedEnd(1, start: 2) == 2.5)
    }
}
