import AVFoundation
import UIKit

/// Lets the user scrub through a video and pick one frame as its cover.
final class VideoCoverPickerController: UIViewController {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }

    private let url: URL
    private let onPick: (UIImage) -> Void
    private let asset: AVURLAsset
    /// Used by one `generation` task at a time.
    nonisolated(unsafe) private let generator: AVAssetImageGenerator
    private let imageView = UIImageView()
    private let slider = ScrubSlider()
    private let timeLabel = UILabel()
    private let chooseButton = UIButton()
    private var duration: Double = 0
    private var currentImage: UIImage?
    private var generation: Task<Void, Never>?
    private var pendingSeconds: Double?
    private var pendingExact = false

    init(url: URL, onPick: @escaping (UIImage) -> Void) {
        self.url = url
        self.onPick = onPick
        asset = AVURLAsset(url: url)
        generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1280, height: 1280)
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
        cancel.baseForegroundColor = .white
        let cancelButton = UIButton(configuration: cancel, primaryAction: UIAction { [weak self] _ in
            ButtonHaptics.shared.play()
            self?.dismiss(animated: true)
        })
        var choose = UIButton.Configuration.glass()
        choose.title = "Сделать обложкой"
        choose.baseForegroundColor = .white
        chooseButton.configuration = choose
        chooseButton.isEnabled = false
        chooseButton.addAction(UIAction { [weak self] _ in self?.choose() }, for: .touchUpInside)
        for button in [cancelButton, chooseButton] {
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        }

        timeLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        timeLabel.textColor = .white
        timeLabel.textAlignment = .center
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)
        timeLabel.widthAnchor.constraint(equalToConstant: 56).isActive = true

        slider.minimumTrackTintColor = .white
        slider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.3)
        slider.setThumbImage(VideoProgressBar.thumb, for: .normal)
        slider.accessibilityLabel = "Позиция кадра"
        slider.isEnabled = false
        slider.onChange = { [weak self] in self?.sliderChanged() }
        slider.onEnd = { [weak self] in self?.sliderChanged(exact: true) }

        let panel = UIVisualEffectView(effect: UIGlassEffect())
        panel.layer.cornerRadius = VideoProgressBar.height / 2
        panel.clipsToBounds = true
        panel.translatesAutoresizingMaskIntoConstraints = false
        let row = UIStackView(arrangedSubviews: [timeLabel, slider])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            panel.heightAnchor.constraint(equalToConstant: VideoProgressBar.height),
            row.topAnchor.constraint(equalTo: panel.contentView.topAnchor),
            row.bottomAnchor.constraint(equalTo: panel.contentView.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: panel.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: panel.contentView.trailingAnchor, constant: -20)
        ])

        let buttons = UIStackView(arrangedSubviews: [cancelButton, UIView(), chooseButton])
        buttons.axis = .horizontal
        let controls = UIStackView(arrangedSubviews: [panel, buttons])
        controls.axis = .vertical
        controls.spacing = 12
        controls.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(imageView)
        view.addSubview(controls)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
            imageView.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            imageView.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            imageView.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -8),
            controls.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            controls.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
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

    private func sliderChanged(exact: Bool = false) {
        show(at: Double(slider.value) * duration, exact: exact)
    }

    /// While dragging, frames are generated one at a time and only the latest requested one is kept,
    /// so the picture follows the thumb instead of waiting for the drag to end.
    private func show(at seconds: Double, exact: Bool = false) {
        timeLabel.text = Self.format(seconds)
        pendingSeconds = seconds
        pendingExact = exact
        guard generation == nil else { return }
        generation = Task { [weak self] in
            while let self, let target = pendingSeconds {
                let isExact = pendingExact
                pendingSeconds = nil
                let tolerance = isExact ? CMTime.zero : CMTime(seconds: 0.4, preferredTimescale: 600)
                generator.requestedTimeToleranceBefore = tolerance
                generator.requestedTimeToleranceAfter = tolerance
                let time = CMTime(seconds: min(target, max(0, duration - 0.05)), preferredTimescale: 600)
                if let frame = try? await generator.image(at: time).image {
                    let image = UIImage(cgImage: frame)
                    currentImage = image
                    imageView.image = image
                    chooseButton.isEnabled = true
                }
            }
            self?.generation = nil
        }
    }

    private func choose() {
        guard let image = currentImage else { return }
        ButtonHaptics.shared.play()
        dismiss(animated: true) { [onPick] in onPick(image) }
    }

    private static func format(_ seconds: Double) -> String {
        VideoProgressBar.timeText(seconds, centiseconds: true)
    }
}
