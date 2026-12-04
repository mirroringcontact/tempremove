import PhotosUI
import UIKit

/// PHPickerViewController cannot be subclassed (Photos asserts in init).
/// Host it so Hidden-album Face ID can rotate to portrait.
final class ImportPhotoPickerHost: UIViewController {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }

    let picker: PHPickerViewController

    init(configuration: PHPickerConfiguration, delegate: PHPickerViewControllerDelegate) {
        picker = PHPickerViewController(configuration: configuration)
        picker.delegate = delegate
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) { fatalError("Use init(configuration:delegate:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(picker)
        picker.view.frame = view.bounds
        picker.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(picker.view)
        picker.didMove(toParent: self)
    }
}
