import UIKit

final class LibraryPasswordController: UIViewController {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }
    var onSubmit: ((ProfileID) -> Void)?
    var onCancel: (() -> Void)?
    /// App entry has no way around the code. The library prompt can still be closed.
    var allowsCancel = true
    private let access: AccessSession
    private var entry = ""
    private var throttleTimer: Timer?
    private let titleLabel = UILabel()
    private var didFinish = false
    private var isRejecting = false
    private var keypadReady = false
    private var didPresentKeypad = false
    private var keypadDistance: CGFloat = 280
    private var orientationTransitions = 0
    private let dotRow = UIStackView()
    private let dots = (0..<4).map { _ in UIView() }
    private let prompt = UIStackView()
    private let keypad = UIStackView()

    init(access: AccessSession) {
        self.access = access
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("Use init(access:)") }

    deinit {
        throttleTimer?.invalidate()
    }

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

        let title = titleLabel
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

        prompt.addArrangedSubview(title)
        prompt.addArrangedSubview(dotRow)
        prompt.axis = .vertical
        prompt.alignment = .center
        prompt.spacing = 22
        prompt.translatesAutoresizingMaskIntoConstraints = false
        prompt.alpha = 0
        view.addSubview(prompt)

        buildKeypad()
        updateThrottle()
        keypad.translatesAutoresizingMaskIntoConstraints = false
        keypad.alpha = 0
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
        guard orientationTransitions == 0 else { return }
        revealKeypadIfLandscape()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        orientationTransitions += 1
        if size.width < size.height || !didPresentKeypad {
            keypad.alpha = 0
            prompt.alpha = 0
            if size.width < size.height {
                keypadReady = false
                didPresentKeypad = false
            }
        }
        coordinator.animate(alongsideTransition: nil) { _ in
            self.orientationTransitions = max(0, self.orientationTransitions - 1)
            self.revealKeypadIfLandscape()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        revealKeypadIfLandscape()
    }

    /// Portrait stays in Info.plist for the photo picker, so the first layout can still be portrait.
    /// The keypad waits until the scene itself is landscape and no rotation is running.
    private func revealKeypadIfLandscape() {
        let sceneIsLandscape = view.window?.windowScene?.effectiveGeometry.interfaceOrientation.isLandscape == true
        guard orientationTransitions == 0, sceneIsLandscape,
              view.bounds.width > view.bounds.height, keypad.bounds.height > 1 else { return }
        if !keypadReady {
            keypadReady = true
            keypadDistance = keypad.bounds.height + view.safeAreaInsets.bottom + 28
            keypad.transform = CGAffineTransform(translationX: 0, y: keypadDistance)
        }
        keypad.alpha = 1
        prompt.alpha = 1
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
        guard !didFinish, !isRejecting, entry.count < 4, access.retryDate() == nil else { return }
        entry.append(digit)
        updateDots()
        guard entry.count == 4 else { return }
        let pin = entry
        isRejecting = true
        Task { [weak self] in
            guard let self else { return }
            let result = await access.submit(pin: pin)
            isRejecting = false
            switch result {
            case .granted(let profile):
                dismissKeypad(user: profile)
            case .rejected:
                rejectEntry()
            case .throttled:
                rejectEntry()
                updateThrottle()
            }
        }
    }

    /// While wrong codes are throttled, the title counts down and the keypad ignores input.
    private func updateThrottle() {
        throttleTimer?.invalidate()
        throttleTimer = nil
        guard let until = access.retryDate() else {
            titleLabel.text = "Введите пароль"
            return
        }
        let seconds = Int(ceil(until.timeIntervalSinceNow))
        titleLabel.text = seconds >= 60
            ? "Повторите через \(Int(ceil(Double(seconds) / 60))) мин"
            : "Повторите через \(max(1, seconds)) с"
        throttleTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in
            DispatchQueue.main.async { self?.updateThrottle() }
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

    private func dismissKeypad(user: ProfileID) {
        guard !didFinish else { return }
        didFinish = true
        UIView.animate(withDuration: 0.34, delay: 0.14, options: [.curveEaseIn]) {
            self.keypad.transform = CGAffineTransform(translationX: 0, y: self.keypadDistance)
        } completion: { _ in
            self.close(user: user)
        }
    }

    private func finish(user: ProfileID?) {
        guard !didFinish else { return }
        didFinish = true
        close(user: user)
    }

    private func close(user: ProfileID?) {
        let submit = onSubmit
        let cancel = onCancel
        if let user {
            submit?(user)
        }
        closeAppOverlay {
            if user == nil { cancel?() }
        }
    }
}
