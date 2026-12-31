import Access
import SwiftUI
import UIKit

/// Hosts `PINEntryView` as an app overlay. The coordinator shows it on lock. There is no way around the code.
final class LibraryPasswordController: UIViewController {
    /// The code is accepted. Closing is left to the coordinator: it hides the code screen behind the cover of the turn to landscape.
    var onSubmit: ((ProfileID) -> Void)?
    private let access: AccessSession
    private var model: PINEntryModel?
    private var didFinish = false
    private var orientationTransitions = 0
    private var revealDeadline: Date?
    private var revealRetryScheduled = false

    init(access: AccessSession) {
        self.access = access
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("Use init(access:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black

        let model = PINEntryModel(access: access)
        model.onGranted = { [weak self] profile in
            self?.didFinish = true
            self?.onSubmit?(profile)
        }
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
    /// The scene's orientation can settle after the last layout pass (a launch with the phone held sideways
    /// turns to portrait), so an unsettled check tries again shortly, and the keypad never stays hidden for long.
    private func revealIfSettled() {
        guard let model, !model.isRevealed, !didFinish, view.window != nil else { return }
        let deadline = revealDeadline ?? Date().addingTimeInterval(1.5)
        revealDeadline = deadline
        let orientation = view.window?.windowScene?.effectiveGeometry.interfaceOrientation
        // The lock is portrait only: its keypad never shows sideways while the screen still turns.
        let shapeMatches = orientation?.isPortrait == true && view.bounds.width <= view.bounds.height
        if (orientationTransitions == 0 && shapeMatches) || Date() >= deadline {
            model.isRevealed = true
            return
        }
        guard !revealRetryScheduled else { return }
        revealRetryScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.revealRetryScheduled = false
            self?.revealIfSettled()
        }
    }
}
