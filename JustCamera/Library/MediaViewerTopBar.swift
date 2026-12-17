import UIKit

/// The media viewer's top bar. It stays in place while the media under it pages.
final class MediaViewerTopBar: UIView {
    static let height: CGFloat = 48

    let backButton = UIButton()
    let shareButton = MediaViewerTopBar.iconButton("square.and.arrow.up", label: "Поделиться")
    let editButton = MediaViewerTopBar.iconButton("slider.horizontal.3", label: "Редактировать")
    let infoButton = MediaViewerTopBar.iconButton("info.circle", label: "Информация о файле")
    let rotateButton = MediaViewerTopBar.iconButton("rotate.right", label: "Повернуть")
    let deleteButton = MediaViewerTopBar.iconButton("trash", label: "Удалить")
    let moreButton = MediaViewerTopBar.iconButton("ellipsis", label: "Ещё")
    private var regularConstraints: [NSLayoutConstraint] = []
    private var compactConstraints: [NSLayoutConstraint] = []
    private var buttonWidths: [NSLayoutConstraint] = []
    private var isCompact: Bool?
    private let dateLabel = UILabel()
    private let timeLabel = UILabel()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("dMMMM")
        return formatter
    }()
    private static let dayWithYearFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("dMMMMyyyy")
        return formatter
    }()
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        var back = UIButton.Configuration.glass()
        back.image = UIImage(systemName: "chevron.left",
                             withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .semibold))
        back.cornerStyle = .capsule
        backButton.configuration = back
        backButton.accessibilityLabel = "Назад"
        backButton.translatesAutoresizingMaskIntoConstraints = false
        moreButton.showsMenuAsPrimaryAction = true

        let left = Self.group([shareButton])
        let right = Self.group([editButton, infoButton, rotateButton, deleteButton, moreButton])
        let datePill = makeDatePill()
        for item in [backButton, left, datePill, right] { addSubview(item) }

        buttonWidths = [shareButton, editButton, infoButton, rotateButton, deleteButton, moreButton]
            .map { $0.widthAnchor.constraint(equalToConstant: 48) }
        NSLayoutConstraint.activate(buttonWidths + [
            backButton.leadingAnchor.constraint(equalTo: leadingAnchor),
            backButton.widthAnchor.constraint(equalToConstant: Self.height),
            backButton.heightAnchor.constraint(equalToConstant: Self.height),
            left.leadingAnchor.constraint(equalTo: backButton.trailingAnchor, constant: 12),
            datePill.centerXAnchor.constraint(equalTo: centerXAnchor),
            right.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        // Wide screens: one row with the date in the middle. Narrow (portrait): the buttons take the
        // first row and the date moves to a second row under them.
        regularConstraints = [
            backButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            left.centerYAnchor.constraint(equalTo: centerYAnchor),
            right.centerYAnchor.constraint(equalTo: centerYAnchor),
            datePill.centerYAnchor.constraint(equalTo: centerYAnchor),
            datePill.leadingAnchor.constraint(greaterThanOrEqualTo: left.trailingAnchor, constant: 12),
            right.leadingAnchor.constraint(greaterThanOrEqualTo: datePill.trailingAnchor, constant: 12),
            heightAnchor.constraint(equalToConstant: Self.height)
        ]
        compactConstraints = [
            backButton.centerYAnchor.constraint(equalTo: topAnchor, constant: Self.height / 2),
            left.centerYAnchor.constraint(equalTo: topAnchor, constant: Self.height / 2),
            right.centerYAnchor.constraint(equalTo: topAnchor, constant: Self.height / 2),
            datePill.topAnchor.constraint(equalTo: topAnchor, constant: Self.height + 10),
            right.leadingAnchor.constraint(greaterThanOrEqualTo: left.trailingAnchor, constant: 8),
            heightAnchor.constraint(equalToConstant: Self.height + 10 + Self.height)
        ]
    }

    /// Switches between the one-row and the two-row layout. Cheap to call on every layout pass.
    func setCompact(_ compact: Bool) {
        guard compact != isCompact else { return }
        isCompact = compact
        NSLayoutConstraint.deactivate(compact ? regularConstraints : compactConstraints)
        NSLayoutConstraint.activate(compact ? compactConstraints : regularConstraints)
        buttonWidths.forEach { $0.constant = compact ? 40 : 48 }
    }

    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }

    /// Only the buttons and the date take touches. Taps between them reach the media.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        subviews.contains { !$0.isHidden && $0.alpha > 0.01 && $0.frame.contains(point) }
    }

    func show(date: Date) {
        let sameYear = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
        dateLabel.text = (sameYear ? Self.dayFormatter : Self.dayWithYearFormatter).string(from: date)
        timeLabel.text = Self.timeFormatter.string(from: date)
    }

    private func makeDatePill() -> UIView {
        let pill = UIVisualEffectView(effect: UIGlassEffect())
        pill.layer.cornerRadius = Self.height / 2
        pill.clipsToBounds = true
        pill.translatesAutoresizingMaskIntoConstraints = false
        dateLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        timeLabel.font = .systemFont(ofSize: 12, weight: .regular)
        for label in [dateLabel, timeLabel] {
            label.textColor = .white
            label.textAlignment = .center
        }
        let stack = UIStackView(arrangedSubviews: [dateLabel, timeLabel])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        pill.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            pill.heightAnchor.constraint(equalToConstant: Self.height),
            pill.widthAnchor.constraint(greaterThanOrEqualToConstant: 150),
            stack.centerXAnchor.constraint(equalTo: pill.contentView.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: pill.contentView.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: pill.contentView.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: pill.contentView.trailingAnchor, constant: -24)
        ])
        return pill
    }

    private static func group(_ buttons: [UIButton]) -> UIView {
        let glass = UIVisualEffectView(effect: UIGlassEffect())
        glass.layer.cornerRadius = height / 2
        glass.clipsToBounds = true
        glass.translatesAutoresizingMaskIntoConstraints = false
        let stack = UIStackView(arrangedSubviews: buttons)
        stack.axis = .horizontal
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            glass.heightAnchor.constraint(equalToConstant: height),
            stack.topAnchor.constraint(equalTo: glass.contentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor, constant: -8)
        ])
        return glass
    }

    private static func iconButton(_ symbol: String, label: String) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: symbol)
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 19, weight: .medium)
        configuration.baseForegroundColor = .white
        let button = UIButton(configuration: configuration)
        button.accessibilityLabel = label
        return button
    }
}
