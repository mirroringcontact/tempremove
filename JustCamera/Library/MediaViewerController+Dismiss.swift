import UIKit

/// Swipe down to close, like Photos: the media follows the finger and shrinks, the background fades,
/// and on release it either flies into its grid cell or springs back.
extension MediaViewerController: UIGestureRecognizerDelegate {
    func installDismissGesture() {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleDismissPan(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
              currentPage?.isZoomed == false else { return false }
        let point = pan.location(in: view)
        // The bars keep their own touches, the scrubber above all.
        if topBar.alpha > 0, topBar.frame.contains(point) { return false }
        if !bottomBar.isHidden, bottomBar.alpha > 0, bottomBar.frame.contains(point) { return false }
        if !progressBar.isHidden, progressBar.alpha > 0, progressBar.frame.insetBy(dx: -8, dy: -16).contains(point) {
            return false
        }
        let velocity = pan.velocity(in: view)
        return velocity.y > 0 && abs(velocity.y) > abs(velocity.x) * 1.2
    }

    @objc private func handleDismissPan(_ pan: UIPanGestureRecognizer) {
        let translation = pan.translation(in: view)
        let height = max(view.bounds.height, 1)
        switch pan.state {
        case .began:
            isDismissDragging = true
            UIView.animate(withDuration: 0.15) {
                self.topBar.alpha = 0
                self.progressBar.alpha = 0
                self.bottomBar.alpha = 0
            }
        case .changed:
            let progress = min(max(translation.y / height, 0), 1)
            let scale = 1 - progress * 0.5
            pager.view.transform = CGAffineTransform(translationX: translation.x, y: translation.y)
                .scaledBy(x: scale, y: scale)
            view.backgroundColor = UIColor.black.withAlphaComponent(1 - min(progress * 2, 1))
        case .ended:
            let velocity = pan.velocity(in: view).y
            if translation.y > height * 0.2 || velocity > 900 {
                finishDismiss()
            } else {
                cancelDismiss()
            }
        case .cancelled, .failed:
            cancelDismiss()
        default:
            break
        }
    }

    private func cancelDismiss() {
        UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0,
                       options: [.allowUserInteraction]) {
            self.pager.view.transform = .identity
            self.view.backgroundColor = .black
            self.topBar.alpha = self.chromeVisible ? 1 : 0
            self.progressBar.alpha = self.chromeVisible ? 1 : 0
            self.bottomBar.alpha = self.chromeVisible ? 1 : 0
        } completion: { _ in
            self.isDismissDragging = false
        }
    }

    private func finishDismiss() {
        ButtonHaptics.shared.play()
        let target = currentPage.flatMap { sourceFrame?($0.url) }.map { view.convert($0, from: nil) }
        let transform: CGAffineTransform
        if let target {
            let scale = min(target.width / view.bounds.width, target.height / view.bounds.height)
            transform = CGAffineTransform(translationX: target.midX - view.bounds.midX, y: target.midY - view.bounds.midY)
                .scaledBy(x: scale, y: scale)
        } else {
            transform = pager.view.transform.scaledBy(x: 0.8, y: 0.8)
        }
        UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseOut]) {
            self.pager.view.transform = transform
            self.pager.view.alpha = 0
            self.view.backgroundColor = .clear
        } completion: { _ in
            self.closeAppOverlay(animated: false)
        }
    }
}
