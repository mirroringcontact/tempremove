import UIKit

/// Header, footer buttons and their layout over the grid.
extension VideoLibraryViewController {
    func setupPanels() {
        func configure(_ button: UIButton, title: String? = nil, symbol: String? = nil, action: Selector) {
            var configuration = UIButton.Configuration.glass()
            configuration.title = title
            configuration.image = symbol.flatMap { UIImage(systemName: $0) }
            configuration.cornerStyle = .capsule
            configuration.baseForegroundColor = .white
            button.configuration = configuration
            button.addTarget(self, action: action, for: .touchUpInside)
            button.heightAnchor.constraint(equalToConstant: 44).isActive = true
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.setContentHuggingPriority(.required, for: .horizontal)
        }
        configure(closeButton, symbol: "chevron.backward", action: #selector(closeLibrary))
        closeButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        closeButton.accessibilityLabel = "Назад"
        configure(importButton, symbol: "photo.badge.plus", action: #selector(importMedia))
        importButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        importButton.accessibilityLabel = "Импорт"
        configure(selectButton, title: "Выбрать", action: #selector(selectionButtonClicked))
        configure(saveButton, symbol: "square.and.arrow.down", action: #selector(saveSelection))
        saveButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        saveButton.accessibilityLabel = "Сохранить в скрытый альбом Фото"
        addHiddenBadge(to: saveButton)
        configure(shareButton, symbol: "square.and.arrow.up", action: #selector(shareSelection))
        shareButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        shareButton.accessibilityLabel = "Поделиться"
        configure(deleteButton, symbol: "trash", action: #selector(confirmDeletion))
        deleteButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        deleteButton.configuration?.baseForegroundColor = .systemRed
        deleteButton.accessibilityLabel = "Удалить выбранные файлы"

        titleLabel.text = "Медиатека"
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.textAlignment = .left
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        subtitleLabel.font = .systemFont(ofSize: 13, weight: .regular)
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.accessibilityTraits = .updatesFrequently
        let titles = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        titles.axis = .vertical
        titles.alignment = .leading
        titles.spacing = 0
        titles.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        shadeGradient.colors = [UIColor.black.withAlphaComponent(0.9).cgColor, UIColor.clear.cgColor]
        topShade.layer.addSublayer(shadeGradient)
        topShade.isUserInteractionEnabled = false
        view.addSubview(topShade)
        header.axis = .vertical
        header.addArrangedSubview(titles)
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        selectButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(closeButton)
        view.addSubview(selectButton)
        importButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(importButton)
        footer.spacing = 12
        footer.alignment = .center
        footer.addArrangedSubview(saveButton)
        footer.addArrangedSubview(UIView())
        footer.addArrangedSubview(deleteButton)
        footer.isHidden = true
        footer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(footer)
        // Outside the stack view so it stays exactly in the middle of the screen.
        shareButton.isHidden = true
        shareButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(shareButton)
        NSLayoutConstraint.activate([
            closeButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            closeButton.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            header.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            header.leadingAnchor.constraint(equalTo: closeButton.trailingAnchor, constant: 10),
            header.trailingAnchor.constraint(lessThanOrEqualTo: selectButton.leadingAnchor, constant: -12),
            selectButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            selectButton.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            importButton.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            importButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
            footer.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            footer.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            footer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
            footer.heightAnchor.constraint(equalToConstant: 44),
            shareButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            shareButton.centerYAnchor.constraint(equalTo: footer.centerYAnchor)
        ])
        refreshSubtitle()
    }

    /// A small crossed-out eye in the corner: a hint that the save goes to the Hidden album.
    private func addHiddenBadge(to button: UIButton) {
        let configuration = UIImage.SymbolConfiguration(pointSize: 9, weight: .bold)
        let badge = UIImageView(image: UIImage(systemName: "eye.slash.fill", withConfiguration: configuration))
        badge.tintColor = .white
        badge.isUserInteractionEnabled = false
        badge.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(badge)
        NSLayoutConstraint.activate([
            badge.topAnchor.constraint(equalTo: button.topAnchor, constant: 7),
            badge.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -6)
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let oldTop = collectionView.contentInset.top
        let wasAtTop = abs(collectionView.contentOffset.y + oldTop) < 1
        let top = header.frame.maxY + 8
        let chrome = footer.isHidden ? importButton.frame.minY : footer.frame.minY
        let bottom = view.bounds.height - chrome + 12
        let insets = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
        if collectionView.contentInset != insets {
            let delta = insets.top - oldTop
            collectionView.contentInset = insets
            if wasAtTop {
                collectionView.contentOffset.y = -top
            } else if delta != 0 {
                collectionView.contentOffset.y += delta
            }
        }
        collectionView.scrollIndicatorInsets = UIEdgeInsets(
            top: header.frame.maxY,
            left: 0,
            bottom: view.safeAreaInsets.bottom,
            right: 0
        )
        if lastGridWidth != collectionView.bounds.width {
            lastGridWidth = collectionView.bounds.width
            collectionView.collectionViewLayout.invalidateLayout()
        }
        topShade.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: top + 16)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shadeGradient.frame = topShade.bounds
        CATransaction.commit()
        updateHeaderShade()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateHeaderShade()
    }

    func updateHeaderShade() {
        let distance = max(0, collectionView.contentOffset.y + collectionView.contentInset.top)
        topShade.alpha = 0.35 + min(1, distance / 60) * 0.65
    }
}
