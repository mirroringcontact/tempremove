import UIKit

/// The media viewer's bottom bar in portrait, like Photos: share in a round glass button on the left,
/// rotate, info and edit in a glass capsule in the middle, delete on the right.
/// In landscape these actions stay in `MediaViewerTopBar` and this bar is hidden.
final class MediaViewerBottomBar: UIView {
    let shareButton = MediaViewerBottomBar.glassButton("square.and.arrow.up", label: "Поделиться")
    let rotateButton = MediaViewerBottomBar.capsuleButton("rotate.right", label: "Повернуть")
    let infoButton = MediaViewerBottomBar.capsuleButton("info.circle", label: "Информация о файле")
    let editButton = MediaViewerBottomBar.capsuleButton("slider.horizontal.3", label: "Редактировать")
    let deleteButton = MediaViewerBottomBar.glassButton("trash", label: "Удалить")

    override init(frame: CGRect) {
        super.init(frame: frame)
        let side = MediaViewerTopBar.height
        let capsule = makeCapsule([rotateButton, infoButton, editButton])
        for item in [shareButton, capsule, deleteButton] { addSubview(item) }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: side),
            shareButton.widthAnchor.constraint(equalToConstant: side),
            shareButton.heightAnchor.constraint(equalToConstant: side),
            deleteButton.widthAnchor.constraint(equalToConstant: side),
            deleteButton.heightAnchor.constraint(equalToConstant: side),
            shareButton.leadingAnchor.constraint(equalTo: leadingAnchor),
            shareButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            capsule.centerXAnchor.constraint(equalTo: centerXAnchor),
            capsule.centerYAnchor.constraint(equalTo: centerYAnchor),
            deleteButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            deleteButton.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }

    /// Only the buttons take touches. Taps between them reach the media.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        subviews.contains { !$0.isHidden && $0.alpha > 0.01 && $0.frame.contains(point) }
    }

    private func makeCapsule(_ buttons: [UIButton]) -> UIView {
        let side = MediaViewerTopBar.height
        let glass = UIVisualEffectView(effect: UIGlassEffect())
        glass.layer.cornerRadius = side / 2
        glass.clipsToBounds = true
        glass.translatesAutoresizingMaskIntoConstraints = false
        let stack = UIStackView(arrangedSubviews: buttons)
        stack.axis = .horizontal
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView.addSubview(stack)
        NSLayoutConstraint.activate(buttons.map { $0.widthAnchor.constraint(equalToConstant: side) } + [
            glass.heightAnchor.constraint(equalToConstant: side),
            stack.topAnchor.constraint(equalTo: glass.contentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor, constant: -10)
        ])
        return glass
    }

    /// A round glass button, the same as the viewer's back button.
    private static func glassButton(_ symbol: String, label: String) -> UIButton {
        var configuration = UIButton.Configuration.glass()
        configuration.image = UIImage(systemName: symbol)
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 19, weight: .medium)
        configuration.baseForegroundColor = .white
        configuration.cornerStyle = .capsule
        let button = UIButton(configuration: configuration)
        button.accessibilityLabel = label
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }

    /// A plain icon button that sits inside the shared glass capsule.
    private static func capsuleButton(_ symbol: String, label: String) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: symbol)
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 19, weight: .medium)
        configuration.baseForegroundColor = .white
        let button = UIButton(configuration: configuration)
        button.accessibilityLabel = label
        return button
    }
}
