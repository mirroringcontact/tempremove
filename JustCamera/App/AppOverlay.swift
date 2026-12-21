import UIKit

extension UIViewController {
    /// Shows `controller` above everything in this scene. Does nothing once this
    /// controller has left the screen (for example after the app locked).
    func showAppOverlay(_ controller: UIViewController, animated: Bool = true) {
        AppCoordinator.of(self)?.showOverlay(controller, animated: animated)
    }

    func closeAppOverlay(animated: Bool = true, completion: (() -> Void)? = nil) {
        AppCoordinator.of(self)?.closeOverlay(self, animated: animated, completion: completion)
    }
}

struct AppAlertAction {
    enum Style { case `default`, cancel, destructive }
    let title: String
    let style: Style
    let handler: ((AppAlertAction) -> Void)?

    init(title: String, style: Style, handler: ((AppAlertAction) -> Void)? = nil) {
        self.title = title
        self.style = style
        self.handler = handler
    }
}

/// An alert shown as an app overlay, so locking closes it and the screen orientation rules see it.
/// Over the library (and the viewer and editors on top of it) it shows the system `UIAlertController`.
/// Over the camera it draws its own card: the camera turns its view 180° by hand (`updateCameraFlip`),
/// and a system alert would stay upside down there.
final class AppAlertController: UIViewController {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
    private let message: String?
    private var actions: [AppAlertAction] = []
    private var isSetUp = false
    /// The button the user tapped. Over the library the alert then grows out of it as a system action sheet.
    weak var sourceView: UIView?

    init(title: String?, message: String?) {
        self.message = message
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError("Use init(title:message:)") }

    func addAction(_ action: AppAlertAction) { actions.append(action) }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard !isSetUp else { return }
        isSetUp = true
        if AppCoordinator.of(self)?.isLibraryOpen == true {
            view.backgroundColor = .clear
            // The view enters the window right after this call; present once it is there.
            DispatchQueue.main.async { [weak self] in self?.presentSystemAlert() }
        } else {
            buildCard()
        }
    }

    private func presentSystemAlert() {
        guard viewIfLoaded?.window != nil, presentedViewController == nil else { return }
        let source = sourceView.flatMap { $0.window != nil && !$0.isHidden ? $0 : nil }
        let alert = UIAlertController(title: title, message: message,
                                      preferredStyle: source == nil ? .alert : .actionSheet)
        if let source {
            alert.popoverPresentationController?.sourceItem = source
        }
        var actions = actions
        if source != nil, !actions.contains(where: { $0.style == .cancel }) {
            // A tap outside the sheet runs the cancel action; without one the empty overlay would stay.
            actions.append(AppAlertAction(title: "Отмена", style: .cancel))
        }
        for action in actions {
            let style: UIAlertAction.Style
            switch action.style {
            case .default: style = .default
            case .cancel: style = .cancel
            case .destructive: style = .destructive
            }
            // UIKit calls the handler after the alert is gone; then the empty overlay goes too.
            alert.addAction(UIAlertAction(title: action.title, style: style) { [weak self] _ in
                guard let self else { return }
                self.closeAppOverlay(animated: false) { action.handler?(action) }
            })
        }
        present(alert, animated: true)
    }

    private func buildCard() {
        view.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        let card = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterialDark))
        card.layer.cornerRadius = 24
        card.clipsToBounds = true
        card.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(card)
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(stack)
        for text in [title, message].compactMap({ $0 }) {
            let label = UILabel()
            label.text = text
            label.textColor = .white
            label.textAlignment = .center
            label.numberOfLines = 8
            label.font = .preferredFont(forTextStyle: .body)
            stack.addArrangedSubview(label)
        }
        for action in actions {
            var config = UIButton.Configuration.glass()
            config.title = action.title
            config.baseForegroundColor = action.style == .destructive ? .systemRed : .white
            let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
                self?.closeAppOverlay { action.handler?(action) }
            })
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            stack.addArrangedSubview(button)
        }
        let width = card.widthAnchor.constraint(equalToConstant: 340)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            width,
            card.widthAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.widthAnchor, constant: -32),
            stack.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -20)
        ])
    }
}
