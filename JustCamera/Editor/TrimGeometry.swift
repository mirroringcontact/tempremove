import CoreGraphics

/// Pure timeline math for `TrimControlView`: time ↔ x mapping and handle clamping.
struct TrimGeometry: Equatable {
    static let handleInset: CGFloat = 20
    static let minimumRange: Double = 0.5

    var duration: Double
    var stripRect: CGRect

    static func stripRect(in bounds: CGRect, inset: CGFloat = handleInset) -> CGRect {
        CGRect(x: inset, y: 4, width: max(1, bounds.width - inset * 2), height: max(1, bounds.height - 8))
    }

    func x(for time: Double) -> CGFloat {
        guard duration > 0 else { return stripRect.minX }
        return stripRect.minX + stripRect.width * CGFloat(time / duration)
    }

    func time(forX x: CGFloat) -> Double {
        guard stripRect.width > 0, duration > 0 else { return 0 }
        return Double(min(1, max(0, (x - stripRect.minX) / stripRect.width))) * duration
    }

    /// Seconds a horizontal drag of `translation` points represents.
    func timeDelta(forTranslation translation: CGFloat) -> Double {
        Double(translation / max(1, stripRect.width)) * duration
    }

    func clampedStart(_ proposed: Double, end: Double) -> Double {
        min(max(0, proposed), end - Self.minimumRange)
    }

    func clampedEnd(_ proposed: Double, start: Double) -> Double {
        max(min(duration, proposed), start + Self.minimumRange)
    }
}
