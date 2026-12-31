import UIKit

/// The crop presets of the editors. Fills the row in landscape; in portrait it is wider than the screen and scrolls.
final class AspectRatioStrip: UIScrollView {
    private let control: UISegmentedControl

    init(control: UISegmentedControl) {
        self.control = control
        super.init(frame: .zero)
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        control.translatesAutoresizingMaskIntoConstraints = false
        addSubview(control)
        let fill = control.widthAnchor.constraint(equalTo: frameLayoutGuide.widthAnchor)
        fill.priority = .defaultLow
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            control.topAnchor.constraint(equalTo: contentLayoutGuide.topAnchor),
            control.bottomAnchor.constraint(equalTo: contentLayoutGuide.bottomAnchor),
            control.leadingAnchor.constraint(equalTo: contentLayoutGuide.leadingAnchor),
            control.trailingAnchor.constraint(equalTo: contentLayoutGuide.trailingAnchor),
            control.widthAnchor.constraint(greaterThanOrEqualTo: frameLayoutGuide.widthAnchor),
            fill,
            heightAnchor.constraint(equalTo: control.heightAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("Use init(control:)") }

    /// Lets a swipe that starts on a segment scroll the strip.
    override func touchesShouldCancel(in view: UIView) -> Bool { true }

    /// Back to the first preset, scrolled into view.
    func selectOriginal() {
        control.selectedSegmentIndex = 0
        setContentOffset(.zero, animated: true)
    }
}
