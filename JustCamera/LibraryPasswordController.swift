import UIKit

final class LibraryPasswordController: UIViewController {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscapeRight }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }
    var onSubmit: ((LibraryUser) -> Void)?
    var onCancel: (() -> Void)?
    /// App entry has no way around the code. The library prompt can still be closed.
    var allowsCancel = true
    private var entry = ""
    private var didFinish = false
    private var isRejecting = false
    private var keypadReady = false
    private var didPresentKeypad = false
    private var keypadDistance: CGFloat = 280
    private let dotRow = UIStackView()
    private let dots = (0..<4).map { _ in UIView() }
    private let keypad = UIStackView()

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black

        var closeConfiguration = UIButton.Configuration.glass()
        closeConfiguration.image = UIImage(systemName: "xmark")
        closeConfiguration.cornerStyle = .capsule
        closeConfiguration.baseForegroundColor = .white
        let close = UIButton(configuration: closeConfiguration, primaryAction: UIAction { [weak self] _ in
            ButtonHaptics.shared.play()
            self?.finish(user: nil)
        })
        close.accessibilityLabel = "Закрыть"
        close.isHidden = !allowsCancel
        close.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(close)

        let title = UILabel()
        title.text = "Введите пароль"
        title.font = .preferredFont(forTextStyle: .headline)
        title.textColor = .white
        title.textAlignment = .center

        dotRow.axis = .horizontal
        dotRow.spacing = 16
        dotRow.alignment = .center
        for dot in dots {
            dot.layer.cornerRadius = 7
            dot.layer.borderWidth = 1.5
            dot.layer.borderColor = UIColor.white.cgColor
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.widthAnchor.constraint(equalToConstant: 14).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 14).isActive = true
            dotRow.addArrangedSubview(dot)
        }

        let prompt = UIStackView(arrangedSubviews: [title, dotRow])
        prompt.axis = .vertical
        prompt.alignment = .center
        prompt.spacing = 22
        prompt.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(prompt)

        buildKeypad()
        keypad.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(keypad)

        NSLayoutConstraint.activate([
            close.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            close.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            close.widthAnchor.constraint(equalToConstant: 44),
            close.heightAnchor.constraint(equalToConstant: 44),
            keypad.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            keypad.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
            prompt.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            prompt.bottomAnchor.constraint(equalTo: keypad.topAnchor, constant: -28),
            prompt.topAnchor.constraint(greaterThanOrEqualTo: close.bottomAnchor, constant: 8)
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !keypadReady, keypad.bounds.height > 1 else { return }
        keypadReady = true
        keypadDistance = keypad.bounds.height + view.safeAreaInsets.bottom + 28
        keypad.transform = CGAffineTransform(translationX: 0, y: keypadDistance)
        if view.window != nil { presentKeypad() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        presentKeypad()
    }

    private func presentKeypad() {
        guard keypadReady, !didPresentKeypad else { return }
        didPresentKeypad = true
        UIView.animate(withDuration: 0.55, delay: 0.02, usingSpringWithDamping: 0.84, initialSpringVelocity: 0.45,
                       options: [.allowUserInteraction, .curveEaseOut]) {
            self.keypad.transform = .identity
        }
    }

    private func buildKeypad() {
        let rows = [
            ["1", "2", "3"],
            ["4", "5", "6"],
            ["7", "8", "9"],
            ["", "0", "delete"]
        ]
        keypad.axis = .vertical
        keypad.spacing = 10
        keypad.alignment = .center
        for row in rows {
            let line = UIStackView()
            line.axis = .horizontal
            line.spacing = 12
            for item in row {
                if item.isEmpty {
                    let spacer = UIView()
                    spacer.translatesAutoresizingMaskIntoConstraints = false
                    spacer.widthAnchor.constraint(equalToConstant: 84).isActive = true
                    spacer.heightAnchor.constraint(equalToConstant: 50).isActive = true
                    line.addArrangedSubview(spacer)
                } else if item == "delete" {
                    line.addArrangedSubview(key(symbol: "delete.left") { [weak self] in self?.deleteDigit() })
                } else {
                    line.addArrangedSubview(key(title: item) { [weak self] in self?.append(item) })
                }
            }
            keypad.addArrangedSubview(line)
        }
    }

    private func key(title: String? = nil, symbol: String? = nil, action: @escaping () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.glass()
        configuration.title = title
        configuration.image = symbol.flatMap { UIImage(systemName: $0) }
        configuration.cornerStyle = .capsule
        configuration.baseForegroundColor = .white
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = .monospacedDigitSystemFont(ofSize: 24, weight: .medium)
            return outgoing
        }
        let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in
            ButtonHaptics.shared.play()
            action()
        })
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 84).isActive = true
        button.heightAnchor.constraint(equalToConstant: 50).isActive = true
        return button
    }

    private func append(_ digit: String) {
        guard !didFinish, !isRejecting, entry.count < 4 else { return }
        entry.append(digit)
        updateDots()
        guard entry.count == 4 else { return }
        if entry == "1301" {
            dismissKeypad(user: .owner)
        } else if entry == "7447" {
            dismissKeypad(user: .guest)
        } else {
            rejectEntry()
        }
    }

    private func deleteDigit() {
        guard !didFinish, !isRejecting, !entry.isEmpty else { return }
        entry.removeLast()
        updateDots()
    }

    private func updateDots() {
        for (index, dot) in dots.enumerated() {
            let filled = index < entry.count
            let fill = { dot.backgroundColor = filled ? UIColor.white : .clear }
            guard filled, index == entry.count - 1 else {
                UIView.animate(withDuration: 0.15, animations: fill)
                continue
            }
            dot.transform = CGAffineTransform(scaleX: 0.35, y: 0.35)
            UIView.animate(withDuration: 0.38, delay: 0, usingSpringWithDamping: 0.52, initialSpringVelocity: 0.8) {
                fill()
                dot.transform = .identity
            }
        }
    }

    private func rejectEntry() {
        isRejecting = true
        let animation = CAKeyframeAnimation(keyPath: "transform.translation.x")
        animation.values = [0, -16, 16, -10, 10, -4, 4, 0]
        animation.duration = 0.42
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        dotRow.layer.add(animation, forKey: "shake")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) { [weak self] in
            guard let self, !self.didFinish else { return }
            self.entry = ""
            self.updateDots()
            self.isRejecting = false
        }
    }

    private func dismissKeypad(user: LibraryUser) {
        guard !didFinish else { return }
        didFinish = true
        UIView.animate(withDuration: 0.34, delay: 0.14, options: [.curveEaseIn]) {
            self.keypad.transform = CGAffineTransform(translationX: 0, y: self.keypadDistance)
        } completion: { _ in
            self.close(user: user)
        }
    }

    private func finish(user: LibraryUser?) {
        guard !didFinish else { return }
        didFinish = true
        close(user: user)
    }

    private func close(user: LibraryUser?) {
        let submit = onSubmit
        let cancel = onCancel
        closeAppOverlay {
            if let user {
                submit?(user)
            } else {
                cancel?()
            }
        }
    }
}
