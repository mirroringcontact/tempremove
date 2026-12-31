import UIKit

/// Swipe back from the left edge, like the system pop gesture. Reports finger movement to its owner.
@MainActor
final class LibraryEdgeSwipe: NSObject {
    enum Phase { case began, moved(CGFloat), ended(offset: CGFloat, velocity: CGFloat), cancelled }

    var canBegin: () -> Bool = { true }
    var onPhase: ((Phase) -> Void)?
    private let recognizer = UIScreenEdgePanGestureRecognizer()

    init(view: UIView) {
        super.init()
        recognizer.edges = .left
        recognizer.addTarget(self, action: #selector(handle(_:)))
        recognizer.delegate = self
        view.addGestureRecognizer(recognizer)
    }

    @objc private func handle(_ gesture: UIScreenEdgePanGestureRecognizer) {
        let x = max(0, gesture.translation(in: gesture.view).x)
        switch gesture.state {
        case .began: onPhase?(.began)
        case .changed: onPhase?(.moved(x))
        case .ended: onPhase?(.ended(offset: x, velocity: gesture.velocity(in: gesture.view).x))
        case .cancelled, .failed: onPhase?(.cancelled)
        default: break
        }
    }
}

extension LibraryEdgeSwipe: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool { canBegin() }
}
