import UIKit
import AVFoundation

final class VideoEditorViewController: UIViewController {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscapeRight }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }
    private enum Mode { case trim, crop, sound }

    private let sourceURL: URL
    private let asset: AVURLAsset
    private let player = AVPlayer()
    private var timeObserver: Any?
    private var sizeObservation: NSKeyValueObservation?
    private var duration: Double = 0
    private var trimStart: Double = 0
    private var trimEnd: Double = 0
    private var displaySize: CGSize = .zero
    private var mode: Mode = .trim
    private var isExporting = false
    private var exportTask: Task<Void, Never>?

    private let preview = UIView()
    private let playerLayer = AVPlayerLayer()
    private let cropOverlay = CropOverlayView()
    private let playButton = UIButton()
    private let timeLabel = UILabel()
    private let trimControl = TrimControlView()
    private let rangeLabel = UILabel()
    private let aspectControl = UISegmentedControl(items: ["Оригинал", "16:9", "9:16", "1:1", "4:3", "3:4"])
    private let soundSwitch = UISwitch()
    private let trimContainer = UIStackView()
    private let cropContainer = UIStackView()
    private let soundContainer = UIStackView()
    private var toolbarButtons: [Mode: UIButton] = [:]
    private let savingOverlay = UIView()
    private let savingLabel = UILabel()

    init(url: URL) {
        sourceURL = url
        asset = AVURLAsset(url: url)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("Use init(url:)") }

    deinit {
        exportTask?.cancel()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black
        buildInterface()
        configurePlayer()
        loadAsset()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        playerLayer.frame = preview.bounds
        cropOverlay.frame = preview.bounds
        if displaySize.width > 1, displaySize.height > 1 {
            cropOverlay.videoRect = Self.aspectFitRect(displaySize, in: preview.bounds)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        player.pause()
    }

    static func aspectFitRect(_ size: CGSize, in bounds: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(x: bounds.midX - fitted.width / 2, y: bounds.midY - fitted.height / 2,
                      width: fitted.width, height: fitted.height)
    }

    // MARK: - Interface

    private func buildInterface() {
        let cancel = UIButton(type: .system)
        cancel.setTitle("Отменить", for: .normal)
        cancel.setTitleColor(.white, for: .normal)
        cancel.titleLabel?.font = .systemFont(ofSize: 17)
        cancel.addAction(UIAction { [weak self] _ in
            ButtonHaptics.shared.play()
            self?.closeAppOverlay()
        }, for: .touchUpInside)

        let done = UIButton(type: .system)
        done.setTitle("Готово", for: .normal)
        done.setTitleColor(.systemYellow, for: .normal)
        done.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        done.contentHorizontalAlignment = .right
        done.addAction(UIAction { [weak self] _ in self?.save() }, for: .touchUpInside)

        let topSpacer = UIView()
        topSpacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        let topBar = UIStackView(arrangedSubviews: [cancel, topSpacer, done])
        topBar.alignment = .center
        topBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topBar)

        preview.backgroundColor = .black
        preview.clipsToBounds = true
        preview.layer.addSublayer(playerLayer)
        playerLayer.videoGravity = .resizeAspect
        preview.addSubview(cropOverlay)
        cropOverlay.isHidden = true
        preview.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(preview)

        var playConfiguration = UIButton.Configuration.glass()
        playConfiguration.image = UIImage(systemName: "pause.fill")
        playConfiguration.cornerStyle = .capsule
        playConfiguration.baseForegroundColor = .white
        playButton.configuration = playConfiguration
        playButton.accessibilityLabel = "Пауза"
        playButton.addAction(UIAction { [weak self] _ in self?.togglePlay() }, for: .touchUpInside)
        playButton.translatesAutoresizingMaskIntoConstraints = false
        preview.addSubview(playButton)

        timeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        timeLabel.textColor = .white
        timeLabel.text = "0:00.0 / 0:00.0"
        timeLabel.layer.shadowColor = UIColor.black.cgColor
        timeLabel.layer.shadowOpacity = 0.8
        timeLabel.layer.shadowRadius = 3
        timeLabel.layer.shadowOffset = .zero
        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        preview.addSubview(timeLabel)

        // Bottom area, like Photos: the active tool on top, tool icons below.
        let bottomPanel = UIView()
        bottomPanel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bottomPanel)

        trimControl.translatesAutoresizingMaskIntoConstraints = false
        trimControl.heightAnchor.constraint(equalToConstant: 54).isActive = true
        rangeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        rangeLabel.textColor = .secondaryLabel
        rangeLabel.textAlignment = .center
        rangeLabel.text = "—"
        trimControl.onRangeChanged = { [weak self] start, end in
            self?.trimStart = start
            self?.trimEnd = end
            self?.updateRangeLabel()
        }
        trimControl.onScrub = { [weak self] time in
            self?.player.pause()
            self?.updatePlayButton()
            self?.seek(to: time)
        }
        trimControl.onSeek = { [weak self] time in self?.seek(to: time) }
        trimContainer.axis = .vertical
        trimContainer.spacing = 6
        trimContainer.addArrangedSubview(trimControl)
        trimContainer.addArrangedSubview(rangeLabel)

        aspectControl.selectedSegmentIndex = 0
        aspectControl.selectedSegmentTintColor = .white
        aspectControl.setTitleTextAttributes([.foregroundColor: UIColor.black], for: .selected)
        aspectControl.setTitleTextAttributes([.foregroundColor: UIColor.white], for: .normal)
        aspectControl.addTarget(self, action: #selector(aspectChanged), for: .valueChanged)
        let cropHint = UILabel()
        cropHint.text = "Тяните рамку, чтобы двигать, и углы — чтобы изменить размер."
        cropHint.font = .preferredFont(forTextStyle: .caption1)
        cropHint.textColor = .secondaryLabel
        cropHint.textAlignment = .center
        cropContainer.axis = .vertical
        cropContainer.spacing = 8
        cropContainer.addArrangedSubview(aspectControl)
        cropContainer.addArrangedSubview(cropHint)

        soundSwitch.isOn = true
        soundSwitch.addTarget(self, action: #selector(soundChanged), for: .valueChanged)
        let soundLabel = UILabel()
        soundLabel.text = "Звук"
        soundLabel.textColor = .white
        soundLabel.font = .preferredFont(forTextStyle: .body)
        let soundSpacer = UIView()
        soundSpacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        soundContainer.axis = .horizontal
        soundContainer.alignment = .center
        soundContainer.addArrangedSubview(soundLabel)
        soundContainer.addArrangedSubview(soundSpacer)
        soundContainer.addArrangedSubview(soundSwitch)

        let controls = UIView()
        controls.translatesAutoresizingMaskIntoConstraints = false
        bottomPanel.addSubview(controls)
        for container in [trimContainer, cropContainer, soundContainer] {
            container.translatesAutoresizingMaskIntoConstraints = false
            controls.addSubview(container)
            NSLayoutConstraint.activate([
                container.leadingAnchor.constraint(equalTo: controls.leadingAnchor),
                container.trailingAnchor.constraint(equalTo: controls.trailingAnchor),
                container.centerYAnchor.constraint(equalTo: controls.centerYAnchor)
            ])
        }
        cropContainer.isHidden = true
        soundContainer.isHidden = true

        let toolbar = UIStackView()
        toolbar.axis = .horizontal
        toolbar.distribution = .fillEqually
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        bottomPanel.addSubview(toolbar)
        toolbarButtons[.trim] = toolbarButton(mode: .trim, title: "Обрезка", symbol: "scissors")
        toolbarButtons[.crop] = toolbarButton(mode: .crop, title: "Кадр", symbol: "crop")
        toolbarButtons[.sound] = toolbarButton(mode: .sound, title: "Звук", symbol: "speaker.wave.2.fill")
        for arrangedMode in [Mode.trim, .crop, .sound] {
            if let button = toolbarButtons[arrangedMode] { toolbar.addArrangedSubview(button) }
        }
        updateToolbar()

        savingOverlay.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        savingOverlay.isHidden = true
        savingOverlay.translatesAutoresizingMaskIntoConstraints = false
        let spinner = UIActivityIndicatorView(style: .large)
        spinner.startAnimating()
        savingLabel.text = "Сохранение видео…"
        savingLabel.textColor = .white
        savingLabel.font = .preferredFont(forTextStyle: .headline)
        let savingStack = UIStackView(arrangedSubviews: [spinner, savingLabel])
        savingStack.axis = .vertical
        savingStack.alignment = .center
        savingStack.spacing = 12
        savingStack.translatesAutoresizingMaskIntoConstraints = false
        savingOverlay.addSubview(savingStack)
        view.addSubview(savingOverlay)

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
            topBar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            topBar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            topBar.heightAnchor.constraint(equalToConstant: 44),

            preview.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            preview.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            preview.bottomAnchor.constraint(equalTo: bottomPanel.topAnchor),

            bottomPanel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomPanel.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomPanel.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            controls.topAnchor.constraint(equalTo: bottomPanel.topAnchor, constant: 10),
            controls.leadingAnchor.constraint(equalTo: bottomPanel.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            controls.trailingAnchor.constraint(equalTo: bottomPanel.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            controls.heightAnchor.constraint(equalToConstant: 84),

            toolbar.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 6),
            toolbar.leadingAnchor.constraint(equalTo: bottomPanel.safeAreaLayoutGuide.leadingAnchor, constant: 40),
            toolbar.trailingAnchor.constraint(equalTo: bottomPanel.safeAreaLayoutGuide.trailingAnchor, constant: -40),
            toolbar.bottomAnchor.constraint(equalTo: bottomPanel.safeAreaLayoutGuide.bottomAnchor, constant: -4),
            toolbar.heightAnchor.constraint(equalToConstant: 54),

            playButton.leadingAnchor.constraint(equalTo: preview.leadingAnchor, constant: 12),
            playButton.bottomAnchor.constraint(equalTo: preview.bottomAnchor, constant: -12),
            playButton.widthAnchor.constraint(equalToConstant: 44),
            playButton.heightAnchor.constraint(equalToConstant: 44),
            timeLabel.trailingAnchor.constraint(equalTo: preview.trailingAnchor, constant: -12),
            timeLabel.centerYAnchor.constraint(equalTo: playButton.centerYAnchor),

            savingOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            savingOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            savingOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            savingOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            savingStack.centerXAnchor.constraint(equalTo: savingOverlay.centerXAnchor),
            savingStack.centerYAnchor.constraint(equalTo: savingOverlay.centerYAnchor)
        ])
    }

    private func toolbarButton(mode: Mode, title: String, symbol: String) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: symbol)
        configuration.title = title
        configuration.imagePlacement = .top
        configuration.imagePadding = 3
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = .systemFont(ofSize: 10)
            return outgoing
        }
        let button = UIButton(configuration: configuration)
        button.accessibilityLabel = title
        button.addAction(UIAction { [weak self] _ in self?.setMode(mode) }, for: .touchUpInside)
        return button
    }

    private func setMode(_ newMode: Mode) {
        guard mode != newMode else { return }
        mode = newMode
        ButtonHaptics.shared.play()
        trimContainer.isHidden = newMode != .trim
        cropContainer.isHidden = newMode != .crop
        soundContainer.isHidden = newMode != .sound
        cropOverlay.isHidden = newMode != .crop
        updateToolbar()
        view.setNeedsLayout()
    }

    private func updateToolbar() {
        for (item, button) in toolbarButtons {
            let selected = item == mode
            button.configuration?.baseForegroundColor = selected ? .systemYellow : UIColor.white.withAlphaComponent(0.55)
        }
    }

    // MARK: - Player

    private func configurePlayer() {
        let item = AVPlayerItem(asset: asset)
        playerLayer.player = player
        player.replaceCurrentItem(with: item)
        player.allowsExternalPlayback = false
        player.actionAtItemEnd = .none
        sizeObservation = item.observe(\.presentationSize, options: [.new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self, item.presentationSize.width > 1, item.presentationSize.height > 1 else { return }
                self.displaySize = item.presentationSize
                self.cropOverlay.aspectRatio = self.displaySize.width / self.displaySize.height
                self.view.setNeedsLayout()
            }
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.05, preferredTimescale: 600),
                                                      queue: .main) { [weak self] time in
            guard let self, self.duration > 0 else { return }
            let seconds = time.seconds
            guard seconds.isFinite else { return }
            self.trimControl.setCurrentTime(seconds)
            self.timeLabel.text = Self.format(seconds) + " / " + Self.format(self.duration)
            if seconds >= self.trimEnd - 0.04, self.player.rate != 0 {
                self.seek(to: self.trimStart)
            }
        }
    }

    private func loadAsset() {
        Task { [weak self] in
            guard let self else { return }
            do {
                let loadedDuration = try await asset.load(.duration).seconds
                guard loadedDuration.isFinite, loadedDuration > 0 else { return }
                if let track = try await asset.loadTracks(withMediaType: .video).first {
                    let natural = try await track.load(.naturalSize)
                    let transform = try await track.load(.preferredTransform)
                    let rect = CGRect(origin: .zero, size: natural).applying(transform)
                    let oriented = CGSize(width: abs(rect.width), height: abs(rect.height))
                    if oriented.width > 1, oriented.height > 1, displaySize == .zero {
                        displaySize = oriented
                        cropOverlay.aspectRatio = oriented.width / oriented.height
                    }
                }
                duration = loadedDuration
                trimStart = 0
                trimEnd = loadedDuration
                trimControl.configure(duration: loadedDuration)
                updateRangeLabel()
                view.setNeedsLayout()
                player.play()
                updatePlayButton()
                generateThumbnails()
            } catch {
                showMessage("Не удалось открыть видео")
            }
        }
    }

    private func generateThumbnails() {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 160, height: 160)
        let tolerance = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        let count = 10
        let times = (0..<count).map { index in
            NSValue(time: CMTime(seconds: duration * (Double(index) + 0.5) / Double(count), preferredTimescale: 600))
        }
        var images: [Int: UIImage] = [:]
        var finished = 0
        let lock = NSLock()
        generator.generateCGImagesAsynchronously(forTimes: times) { requested, cgImage, _, result, _ in
            lock.lock()
            finished += 1
            if result == .succeeded, let cgImage {
                let index = min(count - 1, max(0, Int(requested.seconds / max(self.duration, 0.01) * Double(count))))
                images[index] = UIImage(cgImage: cgImage)
            }
            let done = finished == times.count
            let ordered = (0..<count).compactMap { images[$0] }
            lock.unlock()
            if done {
                DispatchQueue.main.async { self.trimControl.setThumbnails(ordered) }
            }
        }
    }

    private func togglePlay() {
        ButtonHaptics.shared.play()
        if player.rate != 0 {
            player.pause()
        } else {
            if player.currentTime().seconds >= trimEnd - 0.05 {
                seek(to: trimStart)
            }
            player.play()
        }
        updatePlayButton()
    }

    private func updatePlayButton() {
        let playing = player.rate != 0
        playButton.configuration?.image = UIImage(systemName: playing ? "pause.fill" : "play.fill")
        playButton.accessibilityLabel = playing ? "Пауза" : "Играть"
    }

    private func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }

    @objc private func aspectChanged() {
        ButtonHaptics.shared.play()
        let ratios: [CGFloat] = [
            displaySize.height > 0 ? displaySize.width / displaySize.height : 1,
            16.0 / 9.0, 9.0 / 16.0, 1, 4.0 / 3.0, 3.0 / 4.0
        ]
        let index = aspectControl.selectedSegmentIndex
        guard ratios.indices.contains(index) else { return }
        if index == 0 {
            cropOverlay.aspectRatio = ratios[0]
            cropOverlay.setNormalizedCrop(CGRect(x: 0, y: 0, width: 1, height: 1))
        } else {
            cropOverlay.setAspectRatioKeepingCenter(ratios[index])
        }
    }

    @objc private func soundChanged() {
        player.isMuted = !soundSwitch.isOn
    }

    private func updateRangeLabel() {
        rangeLabel.text = Self.format(trimStart) + " — " + Self.format(trimEnd)
            + "  ·  " + Self.format(max(0, trimEnd - trimStart))
    }

    static func format(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00.0" }
        let whole = Int(seconds)
        let tenth = Int((seconds - Double(whole)) * 10)
        return String(format: "%d:%02d.%d", whole / 60, whole % 60, tenth)
    }

    // MARK: - Saving

    private func save() {
        guard !isExporting, duration > 0 else { return }
        ButtonHaptics.shared.play()
        let alert = AppAlertController(title: "Сохранить видео?",
                                       message: "Сохранить как новое видео или заменить исходное?")
        alert.addAction(AppAlertAction(title: "Как новое видео", style: .default) { [weak self] _ in
            ButtonHaptics.shared.play()
            self?.performSave(replacingOriginal: false)
        })
        alert.addAction(AppAlertAction(title: "Заменить исходное", style: .destructive) { [weak self] _ in
            ButtonHaptics.shared.play()
            self?.performSave(replacingOriginal: true)
        })
        alert.addAction(AppAlertAction(title: "Отмена", style: .cancel) { _ in
            ButtonHaptics.shared.play()
        })
        showAppOverlay(alert)
    }

    private func performSave(replacingOriginal: Bool) {
        guard !isExporting, duration > 0 else { return }
        isExporting = true
        player.pause()
        updatePlayButton()
        savingOverlay.isHidden = false
        savingLabel.text = "Сохранение видео…"
        let crop = cropOverlay.normalizedCrop()
        let fullCrop = crop.minX < 0.001 && crop.minY < 0.001 && crop.width > 0.999 && crop.height > 0.999
        let start = trimStart
        let end = trimEnd
        let muted = !soundSwitch.isOn
        let url = sourceURL
        exportTask = Task { [weak self] in
            do {
                try await VideoLibrary.saveEditedVideo(source: url, start: start, end: end,
                                                       crop: fullCrop ? nil : crop, muted: muted,
                                                       replacingOriginal: replacingOriginal) { progress in
                    DispatchQueue.main.async {
                        self?.savingLabel.text = "Сохранение видео… \(Int(progress * 100))%"
                    }
                }
                guard let self else { return }
                isExporting = false
                ButtonHaptics.shared.play()
                closeAppOverlay()
            } catch {
                guard let self else { return }
                isExporting = false
                savingOverlay.isHidden = true
                showMessage("Не удалось сохранить видео.\n" + error.localizedDescription)
            }
        }
    }

    private func showMessage(_ text: String) {
        let alert = AppAlertController(title: nil, message: text)
        alert.addAction(AppAlertAction(title: "OK", style: .default) { _ in ButtonHaptics.shared.play() })
        showAppOverlay(alert)
    }
}

// MARK: - Trim control

private final class TrimControlView: UIView {
    var onRangeChanged: ((Double, Double) -> Void)?
    var onScrub: ((Double) -> Void)?
    var onSeek: ((Double) -> Void)?

    private var duration: Double = 0
    private var startValue: Double = 0
    private var endValue: Double = 0
    private var currentTime: Double = 0
    private let minimumRange: Double = 0.5

    private let strip = UIView()
    private var thumbnails: [UIImageView] = []
    private let dimLeft = UIView()
    private let dimRight = UIView()
    private let selection = UIView()
    private let playhead = UIView()
    private let leftHandle = TrimHandleView(direction: .left)
    private let rightHandle = TrimHandleView(direction: .right)
    private var dragStartValue: Double = 0
    private var dragEndValue: Double = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        strip.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        strip.layer.cornerRadius = 4
        strip.clipsToBounds = true
        addSubview(strip)
        for _ in 0..<10 {
            let imageView = UIImageView()
            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            thumbnails.append(imageView)
            strip.addSubview(imageView)
        }
        for dim in [dimLeft, dimRight] {
            dim.backgroundColor = UIColor.black.withAlphaComponent(0.65)
            addSubview(dim)
        }
        selection.layer.borderColor = UIColor.systemYellow.cgColor
        selection.layer.borderWidth = 2
        selection.layer.cornerRadius = 4
        selection.isUserInteractionEnabled = false
        addSubview(selection)
        playhead.backgroundColor = .white
        addSubview(playhead)
        addSubview(leftHandle)
        addSubview(rightHandle)

        let leftPan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        leftHandle.addGestureRecognizer(leftPan)
        leftHandle.tag = 1
        let rightPan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        rightHandle.addGestureRecognizer(rightPan)
        rightHandle.tag = 2
        let seekPan = UIPanGestureRecognizer(target: self, action: #selector(seekPan(_:)))
        strip.addGestureRecognizer(seekPan)
        let seekTap = UITapGestureRecognizer(target: self, action: #selector(seekTap(_:)))
        strip.addGestureRecognizer(seekTap)
    }

    required init?(coder: NSCoder) { fatalError("Use init()") }

    func configure(duration: Double) {
        self.duration = duration
        startValue = 0
        endValue = duration
        currentTime = 0
        setNeedsLayout()
    }

    func setThumbnails(_ images: [UIImage]) {
        for (index, imageView) in thumbnails.enumerated() {
            imageView.image = index < images.count ? images[index] : nil
        }
    }

    func setCurrentTime(_ time: Double) {
        currentTime = time
        setNeedsLayout()
    }

    private var inset: CGFloat { 20 }
    private var stripRect: CGRect {
        CGRect(x: inset, y: 4, width: max(1, bounds.width - inset * 2), height: max(1, bounds.height - 8))
    }

    private func x(for time: Double) -> CGFloat {
        let rect = stripRect
        guard duration > 0 else { return rect.minX }
        return rect.minX + rect.width * CGFloat(time / duration)
    }

    private func time(forX x: CGFloat) -> Double {
        let rect = stripRect
        guard rect.width > 0, duration > 0 else { return 0 }
        return Double(min(1, max(0, (x - rect.minX) / rect.width))) * duration
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let rect = stripRect
        strip.frame = rect
        let cellWidth = rect.width / CGFloat(max(1, thumbnails.count))
        for (index, imageView) in thumbnails.enumerated() {
            imageView.frame = CGRect(x: CGFloat(index) * cellWidth, y: 0, width: cellWidth, height: rect.height)
        }
        let startX = x(for: startValue)
        let endX = x(for: endValue)
        dimLeft.frame = CGRect(x: rect.minX, y: rect.minY, width: max(0, startX - rect.minX), height: rect.height)
        dimRight.frame = CGRect(x: endX, y: rect.minY, width: max(0, rect.maxX - endX), height: rect.height)
        selection.frame = CGRect(x: startX, y: rect.minY, width: max(0, endX - startX), height: rect.height)
        playhead.frame = CGRect(x: x(for: currentTime) - 1, y: rect.minY - 2, width: 2, height: rect.height + 4)
        leftHandle.frame = CGRect(x: startX - inset, y: 0, width: inset, height: bounds.height)
        rightHandle.frame = CGRect(x: endX, y: 0, width: inset, height: bounds.height)
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard duration > 0, let handle = gesture.view else { return }
        if gesture.state == .began {
            dragStartValue = startValue
            dragEndValue = endValue
        }
        guard gesture.state == .began || gesture.state == .changed else { return }
        let delta = Double(gesture.translation(in: self).x / max(1, stripRect.width)) * duration
        if handle.tag == 1 {
            startValue = min(max(0, dragStartValue + delta), endValue - minimumRange)
            onScrub?(startValue)
        } else {
            endValue = max(min(duration, dragEndValue + delta), startValue + minimumRange)
            onScrub?(endValue)
        }
        onRangeChanged?(startValue, endValue)
        setNeedsLayout()
    }

    @objc private func seekPan(_ gesture: UIPanGestureRecognizer) {
        guard gesture.state == .began || gesture.state == .changed else { return }
        let time = time(forX: gesture.location(in: self).x)
        currentTime = time
        onSeek?(time)
        setNeedsLayout()
    }

    @objc private func seekTap(_ gesture: UITapGestureRecognizer) {
        let time = time(forX: gesture.location(in: self).x)
        currentTime = time
        onSeek?(time)
        setNeedsLayout()
    }
}

private final class TrimHandleView: UIView {
    enum Direction { case left, right }
    init(direction: Direction) {
        super.init(frame: .zero)
        backgroundColor = .systemYellow
        layer.cornerRadius = 4
        let imageView = UIImageView(image: UIImage(systemName: direction == .left ? "chevron.left" : "chevron.right"))
        imageView.tintColor = .black
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: centerYAnchor),
            imageView.widthAnchor.constraint(equalToConstant: 10),
            imageView.heightAnchor.constraint(equalToConstant: 16)
        ])
    }

    required init?(coder: NSCoder) { fatalError("Use init(direction:)") }
}

// MARK: - Crop overlay (shared with the photo editor)

final class CropOverlayView: UIView {
    var videoRect: CGRect = .zero {
        didSet { setNeedsDisplay() }
    }
    var aspectRatio: CGFloat?
    var onChange: (() -> Void)?
    private var crop = CGRect(x: 0, y: 0, width: 1, height: 1)

    private enum Drag {
        case none, move
        case corner(Int) // 0 top-left, 1 top-right, 2 bottom-left, 3 bottom-right
    }
    private var drag: Drag = .none
    private var startCropRect: CGRect = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = true
        let pan = UIPanGestureRecognizer(target: self, action: #selector(pan(_:)))
        addGestureRecognizer(pan)
    }

    required init?(coder: NSCoder) { fatalError("Use init()") }

    func normalizedCrop() -> CGRect { crop }

    func setNormalizedCrop(_ value: CGRect) {
        crop = CGRect(x: min(1, max(0, value.minX)), y: min(1, max(0, value.minY)),
                      width: min(1, max(0.05, value.width)), height: min(1, max(0.05, value.height)))
        setNeedsDisplay()
        onChange?()
    }

    func setAspectRatioKeepingCenter(_ ratio: CGFloat) {
        aspectRatio = ratio
        guard videoRect.width > 1, videoRect.height > 1 else { return }
        let current = cropRectInView()
        let center = CGPoint(x: current.midX, y: current.midY)
        var width = videoRect.width
        var height = width / ratio
        if height > videoRect.height {
            height = videoRect.height
            width = height * ratio
        }
        let rect = CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
        setCropRectInView(clamped(rect))
    }

    private func cropRectInView() -> CGRect {
        CGRect(x: videoRect.minX + crop.minX * videoRect.width,
               y: videoRect.minY + crop.minY * videoRect.height,
               width: crop.width * videoRect.width,
               height: crop.height * videoRect.height)
    }

    private func setCropRectInView(_ rect: CGRect) {
        guard videoRect.width > 1, videoRect.height > 1 else { return }
        crop = CGRect(x: (rect.minX - videoRect.minX) / videoRect.width,
                      y: (rect.minY - videoRect.minY) / videoRect.height,
                      width: rect.width / videoRect.width,
                      height: rect.height / videoRect.height)
        setNeedsDisplay()
        onChange?()
    }

    private func clamped(_ rect: CGRect) -> CGRect {
        var result = rect
        result.size.width = min(result.width, videoRect.width)
        result.size.height = min(result.height, videoRect.height)
        result.origin.x = min(max(result.minX, videoRect.minX), videoRect.maxX - result.width)
        result.origin.y = min(max(result.minY, videoRect.minY), videoRect.maxY - result.height)
        return result
    }

    override func draw(_ rect: CGRect) {
        guard videoRect.width > 1, videoRect.height > 1 else { return }
        let cropRect = cropRectInView()
        let outside = UIBezierPath(rect: bounds)
        outside.append(UIBezierPath(rect: cropRect))
        outside.usesEvenOddFillRule = true
        UIColor.black.withAlphaComponent(0.55).setFill()
        outside.fill()

        let border = UIBezierPath(rect: cropRect)
        UIColor.white.setStroke()
        border.lineWidth = 1.5
        border.stroke()

        UIColor.white.withAlphaComponent(0.35).setStroke()
        let grid = UIBezierPath()
        grid.lineWidth = 0.75
        for fraction in [CGFloat(1) / 3, CGFloat(2) / 3] {
            grid.move(to: CGPoint(x: cropRect.minX + cropRect.width * fraction, y: cropRect.minY))
            grid.addLine(to: CGPoint(x: cropRect.minX + cropRect.width * fraction, y: cropRect.maxY))
            grid.move(to: CGPoint(x: cropRect.minX, y: cropRect.minY + cropRect.height * fraction))
            grid.addLine(to: CGPoint(x: cropRect.maxX, y: cropRect.minY + cropRect.height * fraction))
        }
        grid.stroke()

        UIColor.white.setStroke()
        let corners = UIBezierPath()
        corners.lineWidth = 3
        let length: CGFloat = 18
        let points = [cropRect.origin,
                      CGPoint(x: cropRect.maxX, y: cropRect.minY),
                      CGPoint(x: cropRect.minX, y: cropRect.maxY),
                      CGPoint(x: cropRect.maxX, y: cropRect.maxY)]
        let signs: [(CGFloat, CGFloat)] = [(1, 1), (-1, 1), (1, -1), (-1, -1)]
        for (point, sign) in zip(points, signs) {
            corners.move(to: CGPoint(x: point.x + length * sign.0, y: point.y))
            corners.addLine(to: point)
            corners.addLine(to: CGPoint(x: point.x, y: point.y + length * sign.1))
        }
        corners.stroke()
    }

    @objc private func pan(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began:
            startCropRect = cropRectInView()
            let corners = [startCropRect.origin,
                           CGPoint(x: startCropRect.maxX, y: startCropRect.minY),
                           CGPoint(x: startCropRect.minX, y: startCropRect.maxY),
                           CGPoint(x: startCropRect.maxX, y: startCropRect.maxY)]
            if let index = corners.firstIndex(where: { hypot($0.x - point.x, $0.y - point.y) < 36 }) {
                drag = .corner(index)
            } else if startCropRect.contains(point) {
                drag = .move
            } else {
                drag = .none
            }
        case .changed:
            let translation = gesture.translation(in: self)
            switch drag {
            case .none:
                break
            case .move:
                var moved = startCropRect
                moved.origin.x += translation.x
                moved.origin.y += translation.y
                setCropRectInView(clamped(moved))
            case .corner(let index):
                setCropRectInView(resized(corner: index, translation: translation))
            }
        default:
            drag = .none
        }
    }

    private func resized(corner: Int, translation: CGPoint) -> CGRect {
        let start = startCropRect
        let anchor: CGPoint
        var cornerPoint: CGPoint
        switch corner {
        case 0:
            anchor = CGPoint(x: start.maxX, y: start.maxY)
            cornerPoint = start.origin
        case 1:
            anchor = CGPoint(x: start.minX, y: start.maxY)
            cornerPoint = CGPoint(x: start.maxX, y: start.minY)
        case 2:
            anchor = CGPoint(x: start.maxX, y: start.minY)
            cornerPoint = CGPoint(x: start.minX, y: start.maxY)
        default:
            anchor = start.origin
            cornerPoint = CGPoint(x: start.maxX, y: start.maxY)
        }
        cornerPoint.x += translation.x
        cornerPoint.y += translation.y
        var width = max(50, abs(cornerPoint.x - anchor.x))
        var height = max(50, abs(cornerPoint.y - anchor.y))
        if let ratio = aspectRatio, ratio > 0 {
            if width / ratio > height {
                height = width / ratio
            } else {
                width = height * ratio
            }
            let scale = min(1, videoRect.width / width, videoRect.height / height)
            width *= scale
            height *= scale
        } else {
            width = min(width, videoRect.width)
            height = min(height, videoRect.height)
        }
        let originX = cornerPoint.x < anchor.x ? anchor.x - width : anchor.x
        let originY = cornerPoint.y < anchor.y ? anchor.y - height : anchor.y
        return clamped(CGRect(x: originX, y: originY, width: width, height: height))
    }
}
