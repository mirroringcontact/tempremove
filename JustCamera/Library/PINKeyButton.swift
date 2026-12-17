import UIKit

/// Key of the PIN pad drawn like the iOS passcode screen: a translucent round key that lights up
/// while pressed and fades back, or a plain text key (Cancel / Delete) without a fill.
final class PINKeyButton: UIButton {
    private static let restColor = UIColor.white.withAlphaComponent(0.13)
    private static let pressedColor = UIColor.white.withAlphaComponent(0.85)
    private static let letters = [
        "2": ("АБВГ", "ABC"), "3": ("ДЕЖЗ", "DEF"), "4": ("ИЙКЛ", "GHI"), "5": ("МНОП", "JKL"),
        "6": ("РСТУ", "MNO"), "7": ("ФХЦЧ", "PQRS"), "8": ("ШЩЪЫ", "TUV"), "9": ("ЬЭЮЯ", "WXYZ")
    ]

    private let isText: Bool
    private let digit = UILabel()
    private let caption = UILabel()
    /// Light sheen along the top edge that makes the dark key read as glass.
    private let gloss = CAGradientLayer()

    private init(isText: Bool) {
        self.isText = isText
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError("Use make(title:action:)") }

    static func make(title: String, action: @escaping () -> Void) -> PINKeyButton {
        let key = PINKeyButton(isText: false)
        key.backgroundColor = restColor
        key.layer.borderWidth = 0.75
        key.layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
        key.layer.masksToBounds = true
        key.gloss.colors = [UIColor.white.withAlphaComponent(0.16).cgColor, UIColor.white.withAlphaComponent(0).cgColor]
        key.gloss.locations = [0, 0.6]
        key.layer.addSublayer(key.gloss)
        key.digit.text = title
        key.caption.numberOfLines = 2
        key.caption.textAlignment = .center
        // Keys without letters keep two empty lines so every digit sits at the same height.
        let pair = letters[title]
        key.caption.attributedText = NSAttributedString(
            string: pair.map { "\($0.0)\n\($0.1)" } ?? " \n ",
            attributes: [.kern: 1.6, .paragraphStyle: { () -> NSMutableParagraphStyle in
                let style = NSMutableParagraphStyle()
                style.alignment = .center
                style.maximumLineHeight = 12
                return style
            }()]
        )
        for label in [key.digit, key.caption] { label.textColor = .white }
        let stack = UIStackView(arrangedSubviews: [key.digit, key.caption])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = -4
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        key.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: key.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: key.centerYAnchor, constant: 2)
        ])
        key.accessibilityLabel = title
        // Digits fire on touch down, like the system keypad, and tap with a light impact that has no audio-session round trip.
        key.addAction(UIAction { _ in
            feedback.impactOccurred(intensity: 0.7)
            feedback.prepare()
            action()
        }, for: .touchDown)
        return key
    }

    private static let feedback = UIImpactFeedbackGenerator(style: .light)

    static func makeText(title: String, action: @escaping () -> Void) -> PINKeyButton {
        let key = PINKeyButton(isText: true)
        key.titleLabel?.font = .systemFont(ofSize: 20, weight: .regular)
        key.setTitle(title, for: .normal)
        key.setTitleColor(.white, for: .normal)
        key.setTitleColor(UIColor.white.withAlphaComponent(0.5), for: .highlighted)
        key.addAction(UIAction { _ in
            feedback.impactOccurred(intensity: 0.7)
            action()
        }, for: .touchUpInside)
        return key
    }

    /// Text keys change their words: Cancel while nothing is typed, Delete after that.
    func setText(_ text: String) {
        guard isText else { return }
        setTitle(text, for: .normal)
        isHidden = text.isEmpty
        accessibilityLabel = text
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !isText else { return }
        layer.cornerRadius = min(bounds.width, bounds.height) / 2
        gloss.frame = bounds
        // Digits and letters scale with the key, so the small landscape pad keeps the same look.
        digit.font = .systemFont(ofSize: bounds.width * 0.46, weight: .regular)
        let captionSize = bounds.width * 0.125
        if let text = caption.attributedText?.mutableCopy() as? NSMutableAttributedString, text.length > 0 {
            text.addAttribute(.font, value: UIFont.systemFont(ofSize: captionSize, weight: .bold), range: NSRange(location: 0, length: text.length))
            caption.attributedText = text
        }
    }

    override var isHighlighted: Bool {
        didSet {
            guard !isText, isHighlighted != oldValue else { return }
            let color: UIColor = isHighlighted ? .black : .white
            if isHighlighted {
                backgroundColor = Self.pressedColor
                digit.textColor = color
                caption.textColor = color
            } else {
                UIView.animate(withDuration: 0.45, delay: 0, options: [.allowUserInteraction, .curveEaseOut]) {
                    self.backgroundColor = Self.restColor
                    self.digit.textColor = color
                    self.caption.textColor = color
                }
            }
        }
    }
}
