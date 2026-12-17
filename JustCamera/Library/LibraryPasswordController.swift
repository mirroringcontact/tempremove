import UIKit

final class LibraryPasswordController: UIViewController {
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
    private var keys: [UIView] = []
    private let trailingKey = PINKeyButton.makeText(title: "") {}
    private var portraitConstraints: [NSLayoutConstraint] = []
    private var landscapeConstraints: [NSLayoutConstraint] = []
    private var keyLines: [UIStackView] = []
    private lazy var trailingCenterX = trailingKey.centerXAnchor.constraint(equalTo: keypad.trailingAnchor, constant: -44)
    private var isPortraitLayout = true
    private var keySizeConstraints: [NSLayoutConstraint] = []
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

        let title = titleLabel
        title.text = "Введите код-пароль"
        title.font = .systemFont(ofSize: 21, weight: .regular)
        title.textColor = .white
        title.textAlignment = .center

        dotRow.axis = .horizontal
        dotRow.spacing = 24
        dotRow.alignment = .center
        for dot in dots {
            dot.layer.cornerRadius = 6.5
            dot.layer.borderWidth = 1.5
            dot.layer.borderColor = UIColor.white.cgColor
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.widthAnchor.constraint(equalToConstant: 13).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 13).isActive = true
            dotRow.addArrangedSubview(dot)
        }

        prompt.addArrangedSubview(title)
        prompt.addArrangedSubview(dotRow)
        prompt.axis = .vertical
        prompt.alignment = .center
        prompt.spacing = 18
        prompt.translatesAutoresizingMaskIntoConstraints = false
        prompt.alpha = 0
        view.addSubview(prompt)

        buildKeypad()
        updateDots()
        updateThrottle()
        keypad.translatesAutoresizingMaskIntoConstraints = false
        keypad.alpha = 0
        view.addSubview(keypad)

        view.addSubview(trailingKey)
        trailingKey.alpha = 0
        NSLayoutConstraint.activate([
            keypad.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            prompt.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            trailingCenterX
        ])
        // Positions measured from the system passcode screen, as fractions of the screen height.
        func fraction(_ item: UIView, _ attribute: NSLayoutConstraint.Attribute, _ multiplier: CGFloat) -> NSLayoutConstraint {
            NSLayoutConstraint(item: item, attribute: attribute, relatedBy: .equal, toItem: view,
                               attribute: .bottom, multiplier: multiplier, constant: 0)
        }
        portraitConstraints = [
            fraction(prompt, .centerY, 0.224),
            fraction(keypad, .top, 0.354),
            fraction(trailingKey, .centerY, 0.91)
        ]
        landscapeConstraints = [
            prompt.bottomAnchor.constraint(equalTo: keypad.topAnchor, constant: -12),
            keypad.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
            trailingKey.centerYAnchor.constraint(equalTo: keypad.bottomAnchor, constant: -28)
        ]
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let isPortrait = view.bounds.height > view.bounds.width
        let size: CGFloat = isPortrait ? min(view.bounds.width * 0.2, 92) : 56
        for constraint in keySizeConstraints where constraint.constant != size { constraint.constant = size }
        keypad.spacing = isPortrait ? 20 : 10
        trailingCenterX.constant = -size / 2
        keyLines.forEach { $0.spacing = isPortrait ? 24 : 14 }
        if isPortrait != isPortraitLayout || !portraitConstraints.first!.isActive && !landscapeConstraints.first!.isActive {
            isPortraitLayout = isPortrait
            NSLayoutConstraint.deactivate(isPortrait ? landscapeConstraints : portraitConstraints)
            NSLayoutConstraint.activate(isPortrait ? portraitConstraints : landscapeConstraints)
        }
        guard orientationTransitions == 0 else { return }
        revealKeypadIfSettled()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        orientationTransitions += 1
        if !didPresentKeypad {
            keypad.alpha = 0
            prompt.alpha = 0
        }
        coordinator.animate(alongsideTransition: nil) { _ in
            self.orientationTransitions = max(0, self.orientationTransitions - 1)
            self.revealKeypadIfSettled()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        revealKeypadIfSettled()
    }

    /// The keypad waits until the view's shape matches the scene's orientation and no rotation is running,
    /// so a launch that still has to rotate to portrait does not flash the keypad sideways.
    private func revealKeypadIfSettled() {
        guard let orientation = view.window?.windowScene?.effectiveGeometry.interfaceOrientation else { return }
        let shapeMatches = orientation.isLandscape == (view.bounds.width > view.bounds.height)
        guard orientationTransitions == 0, shapeMatches, keypad.bounds.height > 1 else { return }
        if !keypadReady {
            keypadReady = true
            for key in keys {
                key.alpha = 0
                key.transform = CGAffineTransform(translationX: 0, y: 60).scaledBy(x: 0.5, y: 0.5)
            }
            prompt.transform = CGAffineTransform(translationX: 0, y: -24)
        }
        keypad.alpha = 1
        presentKeypad()
    }

    private func presentKeypad() {
        guard keypadReady, !didPresentKeypad else { return }
        didPresentKeypad = true
        UIView.animate(withDuration: 0.6, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0.4,
                       options: [.allowUserInteraction]) {
            self.prompt.alpha = 1
            self.prompt.transform = .identity
        }
        // Keys rise one after another, row by row, each with a small overshoot.
        for (index, key) in keys.enumerated() {
            UIView.animate(withDuration: 0.65, delay: 0.08 + Double(index) * 0.045, usingSpringWithDamping: 0.62,
                           initialSpringVelocity: 0.9, options: [.allowUserInteraction]) {
                key.alpha = 1
                key.transform = .identity
            }
        }
        for (index, dot) in dots.enumerated() {
            dot.transform = CGAffineTransform(scaleX: 0.1, y: 0.1)
            UIView.animate(withDuration: 0.5, delay: 0.15 + Double(index) * 0.07, usingSpringWithDamping: 0.5,
                           initialSpringVelocity: 0.8, options: [.allowUserInteraction]) { dot.transform = .identity }
        }
    }

    private func buildKeypad() {
        let rows = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], ["", "0", ""]]
        keypad.axis = .vertical
        keypad.spacing = 20
        keypad.alignment = .center
        for row in rows {
            let line = UIStackView()
            line.axis = .horizontal
            line.spacing = 24
            keyLines.append(line)
            for item in row {
                let view: UIView
                if item.isEmpty {
                    view = UIView()
                    view.translatesAutoresizingMaskIntoConstraints = false
                } else {
                    view = PINKeyButton.make(title: item) { [weak self] in self?.append(item) }
                    keys.append(view)
                }
                keySizeConstraints.append(view.widthAnchor.constraint(equalToConstant: 88))
                keySizeConstraints.append(view.heightAnchor.constraint(equalToConstant: 88))
                line.addArrangedSubview(view)
            }
            keypad.addArrangedSubview(line)
        }
        trailingKey.addAction(UIAction { [weak self] _ in self?.trailingTapped() }, for: .touchUpInside)
        keys.append(trailingKey)
        keySizeConstraints.append(trailingKey.widthAnchor.constraint(equalToConstant: 88))
        keySizeConstraints.append(trailingKey.heightAnchor.constraint(equalToConstant: 88))
        NSLayoutConstraint.activate(keySizeConstraints)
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
            titleLabel.text = "Введите код-пароль"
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

    /// Like the iOS passcode screen: Cancel while nothing is typed, Delete once there are digits.
    private func trailingTapped() {
        if entry.isEmpty {
            if allowsCancel { finish(user: nil) }
        } else {
            deleteDigit()
        }
    }

    private func deleteDigit() {
        guard !didFinish, !isRejecting, !entry.isEmpty else { return }
        entry.removeLast()
        updateDots()
    }

    private func updateDots() {
        trailingKey.setText(entry.isEmpty ? (allowsCancel ? "Отменить" : "") : "Удалить")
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
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        tintDots(.systemRed)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) { [weak self] in
            guard let self, !self.didFinish else { return }
            self.entry = ""
            self.tintDots(.white)
            self.updateDots()
            self.isRejecting = false
        }
    }

    private func tintDots(_ color: UIColor) {
        for (index, dot) in dots.enumerated() {
            dot.layer.borderColor = color.cgColor
            if index < entry.count { dot.backgroundColor = color }
        }
    }

    /// Dots turn green and pop in a wave, then the keys drop away from the bottom row up.
    private func dismissKeypad(user: ProfileID) {
        guard !didFinish else { return }
        didFinish = true
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        tintDots(.systemGreen)
        for (index, dot) in dots.enumerated() {
            UIView.animate(withDuration: 0.18, delay: Double(index) * 0.05, options: [.curveEaseOut]) {
                dot.transform = CGAffineTransform(scaleX: 1.5, y: 1.5)
            } completion: { _ in
                UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.5, initialSpringVelocity: 0.8) {
                    dot.transform = .identity
                }
            }
        }
        for (index, key) in keys.reversed().enumerated() {
            UIView.animate(withDuration: 0.32, delay: 0.12 + Double(index) * 0.025, options: [.curveEaseIn]) {
                key.alpha = 0
                key.transform = CGAffineTransform(translationX: 0, y: 80).scaledBy(x: 0.6, y: 0.6)
            }
        }
        UIView.animate(withDuration: 0.3, delay: 0.3, options: [.curveEaseIn]) {
            self.prompt.alpha = 0
            self.prompt.transform = CGAffineTransform(translationX: 0, y: -20)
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
