import SwiftUI
import UIKit

/// Hosts `PINEntryView` as an app overlay. The coordinator shows it on lock and before the library.
final class LibraryPasswordController: UIViewController {
    var onSubmit: ((ProfileID) -> Void)?
    var onCancel: (() -> Void)?
    /// App entry has no way around the code. The library prompt can still be closed.
    var allowsCancel = true
    private let access: AccessSession
    private var model: PINEntryModel?
    private var didFinish = false
    private var orientationTransitions = 0

    init(access: AccessSession) {
        self.access = access
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("Use init(access:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black

        let model = PINEntryModel(access: access, allowsCancel: allowsCancel)
        model.onGranted = { [weak self] profile in self?.finish(user: profile) }
        model.onCancel = { [weak self] in self?.finish(user: nil) }
        self.model = model

        let hosting = UIHostingController(rootView: PINEntryView(model: model))
        hosting.view.backgroundColor = .clear
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(hosting)
        view.addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        hosting.didMove(toParent: self)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard orientationTransitions == 0 else { return }
        revealIfSettled()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        orientationTransitions += 1
        coordinator.animate(alongsideTransition: nil) { _ in
            self.orientationTransitions = max(0, self.orientationTransitions - 1)
            self.revealIfSettled()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        revealIfSettled()
    }

    /// The keypad waits until the view's shape matches the scene's orientation and no rotation is running,
    /// so a launch that still has to rotate to portrait does not flash the keypad sideways.
    private func revealIfSettled() {
        guard let model, !model.isRevealed, !didFinish,
              let orientation = view.window?.windowScene?.effectiveGeometry.interfaceOrientation else { return }
        let shapeMatches = orientation.isLandscape == (view.bounds.width > view.bounds.height)
        guard orientationTransitions == 0, shapeMatches else { return }
        model.isRevealed = true
    }

    private func finish(user: ProfileID?) {
        guard !didFinish else { return }
        didFinish = true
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
