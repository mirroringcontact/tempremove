import AVFoundation
import UIKit

/// Lets the user scrub through a video and pick one frame as its cover.
final class VideoCoverPickerController: UIViewController {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }

    private let url: URL
    private let onPick: (UIImage) -> Void
    private let asset: AVURLAsset
    private let generator: AVAssetImageGenerator
    private let imageView = UIImageView()
    private let slider = UISlider()
    private let timeLabel = UILabel()
    private let chooseButton = UIButton(configuration: .filled())
    private var duration: Double = 0
    private var currentImage: UIImage?
    private var generation: Task<Void, Never>?

    init(url: URL, onPick: @escaping (UIImage) -> Void) {
        self.url = url
        self.onPick = onPick
        asset = AVURLAsset(url: url)
        generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1280, height: 1280)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) { fatalError("Use init(url:onPick:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black

        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false

        var cancel = UIButton.Configuration.glass()
        cancel.title = "Отмена"
        let cancelButton = UIButton(configuration: cancel)
        cancelButton.addAction(UIAction { [weak self] _ in
            ButtonHaptics.shared.play()
            self?.dismiss(animated: true)
        }, for: .touchUpInside)

        chooseButton.configuration?.title = "Сделать обложкой"
        chooseButton.isEnabled = false
        chooseButton.addAction(UIAction { [weak self] _ in self?.choose() }, for: .touchUpInside)

        timeLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        timeLabel.textColor = .white
        timeLabel.textAlignment = .center

        slider.isEnabled = false
        slider.addAction(UIAction { [weak self] _ in self?.sliderChanged() }, for: .valueChanged)

        let buttons = UIStackView(arrangedSubviews: [cancelButton, UIView(), chooseButton])
        buttons.axis = .horizontal
        let controls = UIStackView(arrangedSubviews: [timeLabel, slider, buttons])
        controls.axis = .vertical
        controls.spacing = 8
        controls.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(imageView)
        view.addSubview(controls)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
            imageView.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            imageView.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            imageView.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -8),
            controls.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 24),
            controls.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -24),
            controls.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -8)
        ])

        Task { [weak self] in
            guard let self else { return }
            let seconds = (try? await asset.load(.duration).seconds) ?? 0
            guard seconds.isFinite, seconds > 0 else { return }
            duration = seconds
            slider.isEnabled = true
            show(at: 0)
        }
    }

    private func sliderChanged() {
        show(at: Double(slider.value) * duration)
    }

    private func show(at seconds: Double) {
        timeLabel.text = Self.format(seconds)
        generation?.cancel()
        let generator = generator
        generation = Task { [weak self] in
            let time = CMTime(seconds: min(seconds, max(0, (self?.duration ?? 0) - 0.05)), preferredTimescale: 600)
            guard let frame = try? await generator.image(at: time).image, !Task.isCancelled, let self else { return }
            let image = UIImage(cgImage: frame)
            currentImage = image
            imageView.image = image
            chooseButton.isEnabled = true
        }
    }

    private func choose() {
        guard let image = currentImage else { return }
        ButtonHaptics.shared.play()
        dismiss(animated: true) { [onPick] in onPick(image) }
    }

    private static func format(_ seconds: Double) -> String {
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
