import AVFoundation
import UIKit

/// The skin-smoothing filter on the camera screen: a double tap turns it on and off. While it is on,
/// the preview shows the filtered frames (drawn over the plain camera preview); the TV and the recording get them too.
extension ViewController {

    func installSkinFilter() {
        skinFilterLayer.videoGravity = .resizeAspectFill
        skinFilterLayer.masksToBounds = false
        skinFilterLayer.isHidden = true
        skinSmoother.previewFrames.setRenderer(skinFilterLayer.sampleBufferRenderer)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(skinFilterToggled))
        doubleTap.numberOfTapsRequired = 2
        view.addGestureRecognizer(doubleTap)

        skinFilterLabel.font = .systemFont(ofSize: 22, weight: .semibold)
        skinFilterLabel.textColor = .white
        skinFilterLabel.alpha = 0
        skinFilterLabel.isUserInteractionEnabled = false
        skinFilterLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(skinFilterLabel)
        NSLayoutConstraint.activate([
            skinFilterLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            skinFilterLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16)
        ])
    }

    @objc func skinFilterToggled() {
        guard !isAppLocked else { return }
        ButtonHaptics.shared.play()
        let enabled = !skinSmoother.isEnabled
        skinSmoother.isEnabled = enabled
        skinFilterLayer.isHidden = !enabled
        if !enabled { skinFilterLayer.sampleBufferRenderer.flush() }
        skinFilterLabel.layer.removeAllAnimations()
        skinFilterLabel.text = enabled ? "Улучшение кожи: вкл" : "Улучшение кожи: выкл"
        skinFilterLabel.alpha = 0
        UIView.animate(withDuration: 0.15, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            self.skinFilterLabel.alpha = 1
        } completion: { finished in
            guard finished else { return }
            UIView.animate(withDuration: 0.25, delay: 1, options: [.curveEaseIn, .allowUserInteraction]) {
                self.skinFilterLabel.alpha = 0
            }
        }
    }

    /// Places the filtered picture exactly where the camera preview is: same size, same quarter turns as the TV picture.
    func layoutSkinFilterLayer() {
        // The preview keeps its turn while the screen is flipped; the recorded picture does not.
        let radians = (recordingRotationDegrees + (cameraFlipped ? 180 : 0)) * .pi / 180
        let bounds = videoView.bounds
        let size = bounds.applying(CGAffineTransform(rotationAngle: -radians)).standardized.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        skinFilterLayer.bounds = CGRect(origin: .zero, size: size)
        skinFilterLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        skinFilterLayer.setAffineTransform(CGAffineTransform(rotationAngle: radians))
        CATransaction.commit()
    }
}
