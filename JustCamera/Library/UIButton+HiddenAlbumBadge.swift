import UIKit

extension UIButton {
    /// A small crossed-out eye in the corner: a hint that the save goes to the Hidden album.
    func addHiddenAlbumBadge() {
        let configuration = UIImage.SymbolConfiguration(pointSize: 9, weight: .bold)
        let badge = UIImageView(image: UIImage(systemName: "eye.slash.fill", withConfiguration: configuration))
        badge.tintColor = .white
        badge.isUserInteractionEnabled = false
        badge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(badge)
        NSLayoutConstraint.activate([
            badge.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6)
        ])
    }
}
