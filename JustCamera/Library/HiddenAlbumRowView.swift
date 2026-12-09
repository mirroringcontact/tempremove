import UIKit

/// A picture of where the Hidden album sits in Photos («Фото › Другое › Скрытые»),
/// drawn like the album's row there, for the save confirmation.
final class HiddenAlbumRowView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        let path = UILabel()
        path.text = "Фото › Другое"
        path.font = .systemFont(ofSize: 13, weight: .semibold)
        path.textColor = .secondaryLabel

        let row = UIView()
        row.backgroundColor = UIColor(white: 0.17, alpha: 1)
        row.layer.cornerRadius = 14
        row.layer.borderColor = UIColor.systemRed.cgColor
        row.layer.borderWidth = 2
        let symbols = UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)
        let eye = UIImageView(image: UIImage(systemName: "eye.slash", withConfiguration: symbols))
        eye.tintColor = .secondaryLabel
        let name = UILabel()
        name.text = "Скрытые"
        name.font = .systemFont(ofSize: 19, weight: .regular)
        name.textColor = .white
        let lock = UIImageView(image: UIImage(systemName: "lock.fill",
                                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .regular)))
        lock.tintColor = .secondaryLabel
        let content = UIStackView(arrangedSubviews: [eye, name, UIView(), lock])
        content.axis = .horizontal
        content.alignment = .center
        content.spacing = 12
        content.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(content)

        let stack = UIStackView(arrangedSubviews: [path, row])
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        isAccessibilityElement = true
        accessibilityLabel = "Альбом «Скрытые» в приложении Фото"
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.heightAnchor.constraint(equalToConstant: 50),
            content.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16),
            content.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }
}
