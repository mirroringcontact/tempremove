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

final class AppAlertController: UIViewController {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }
    private let message: String?
    private var actions: [AppAlertAction] = []
    /// Shown above the text, for alerts that need a picture. Set before the alert is shown.
    var accessoryView: UIView?

    init(title: String?, message: String?) {
        self.message = message
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError("Use init(title:message:)") }

    func addAction(_ action: AppAlertAction) { actions.append(action) }

    override func viewDidLoad() {
        super.viewDidLoad()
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
        if let accessoryView { stack.addArrangedSubview(accessoryView) }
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
