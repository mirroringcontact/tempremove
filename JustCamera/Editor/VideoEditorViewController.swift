import AVFoundation
import UIKit

final class VideoEditorViewController: UIViewController {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
    private enum Mode { case trim, crop, sound }

    private let sourceURL: URL
    /// The profile that owns the source file, captured when the editor opens.
    private let profile: ProfileID?
    private let media: MediaStore
    private let edits: EditService
    private let asset: AVURLAsset
    private let player = AVPlayer()
    private var timeObserver: Any?
    private var sizeObservation: NSKeyValueObservation?
    private var playbackObservation: NSKeyValueObservation?
    private var duration: Double = 0
    private var trimStart: Double = 0
    private var trimEnd: Double = 0
    private var displaySize: CGSize = .zero
    /// Counter-clockwise quarter turns chosen in the «Кадр» tool (0...3).
    private var quarterTurns = 0
    private let rotateButton = UIButton()
    /// The frame as shown and saved: `displaySize` after `quarterTurns`.
    private var orientedSize: CGSize {
        quarterTurns % 2 == 0 ? displaySize : CGSize(width: displaySize.height, height: displaySize.width)
    }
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
    private let aspectControl = UISegmentedControl(items: ["Оригинал", "Свободно", "Экран", "16:9", "9:16", "1:1", "4:3", "3:4"])
    private lazy var aspectStrip = AspectRatioStrip(control: aspectControl)
    private let soundSwitch = UISwitch()
    private let trimContainer = UIStackView()
    private let cropContainer = UIStackView()
    private let soundContainer = UIStackView()
    private var toolbarButtons: [Mode: UIButton] = [:]
    private let savingOverlay = UIView()
    private let savingLabel = UILabel()

    init(url: URL, media: MediaStore, edits: EditService) {
        sourceURL = url
        self.media = media
        self.edits = edits
        profile = media.profile(owning: url)
        asset = AVURLAsset(url: url)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("Use init(url:media:edits:)") }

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
        cropOverlay.frame = preview.bounds
        if displaySize.width > 1, displaySize.height > 1 {
            cropOverlay.videoRect = Self.aspectFitRect(orientedSize, in: preview.bounds)
        }
        layoutPlayerLayer()
    }

    /// Fills the preview with the player turned by `quarterTurns`; odd turns swap the layer's sides.
    private func layoutPlayerLayer() {
        let bounds = preview.bounds
        let size = quarterTurns % 2 == 0 ? bounds.size : CGSize(width: bounds.height, height: bounds.width)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.setAffineTransform(.identity)
        playerLayer.bounds = CGRect(origin: .zero, size: size)
        playerLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        let rotation = CGAffineTransform(rotationAngle: -CGFloat(quarterTurns) * .pi / 2)
        playerLayer.setAffineTransform(cropOverlay.isHidden ? rotation : rotation.concatenating(cropOverlay.contentTransform))
        CATransaction.commit()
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
        done.addAction(UIAction { [weak self] action in self?.save(from: action.sender as? UIView) }, for: .touchUpInside)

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
        cropOverlay.onChange = { [weak self] in self?.view.setNeedsLayout() }
        preview.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(preview)

        // Play/pause sits in its own segment at the left of the frame strip, like Photos.
        var playConfiguration = UIButton.Configuration.plain()
        playConfiguration.image = UIImage(systemName: "play.fill",
                                          withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold))
        playConfiguration.baseForegroundColor = .white
        playButton.configuration = playConfiguration
        playButton.accessibilityLabel = "Играть"
        playButton.addAction(UIAction { [weak self] _ in self?.togglePlay() }, for: .touchUpInside)
        playButton.translatesAutoresizingMaskIntoConstraints = false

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
        let trimRow = UIView()
        trimRow.backgroundColor = UIColor(white: 0.17, alpha: 1)
        trimRow.layer.cornerRadius = 8
        trimRow.layer.cornerCurve = .continuous
        trimRow.clipsToBounds = true
        let playDivider = UIView()
        playDivider.backgroundColor = .black
        playDivider.translatesAutoresizingMaskIntoConstraints = false
        for subview in [playButton, playDivider, trimControl] {
            trimRow.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            playButton.leadingAnchor.constraint(equalTo: trimRow.leadingAnchor),
            playButton.topAnchor.constraint(equalTo: trimRow.topAnchor),
            playButton.bottomAnchor.constraint(equalTo: trimRow.bottomAnchor),
            playButton.widthAnchor.constraint(equalToConstant: 44),
            playDivider.leadingAnchor.constraint(equalTo: playButton.trailingAnchor),
            playDivider.topAnchor.constraint(equalTo: trimRow.topAnchor),
            playDivider.bottomAnchor.constraint(equalTo: trimRow.bottomAnchor),
            playDivider.widthAnchor.constraint(equalToConstant: 2),
            trimControl.leadingAnchor.constraint(equalTo: playDivider.trailingAnchor),
            trimControl.trailingAnchor.constraint(equalTo: trimRow.trailingAnchor),
            trimControl.topAnchor.constraint(equalTo: trimRow.topAnchor),
            trimControl.bottomAnchor.constraint(equalTo: trimRow.bottomAnchor)
        ])
        trimContainer.addArrangedSubview(trimRow)
        trimContainer.addArrangedSubview(rangeLabel)

        aspectControl.selectedSegmentIndex = 0
        aspectControl.apportionsSegmentWidthsByContent = true
        aspectControl.selectedSegmentTintColor = .white
        aspectControl.setTitleTextAttributes([.foregroundColor: UIColor.black], for: .selected)
        aspectControl.setTitleTextAttributes([.foregroundColor: UIColor.white], for: .normal)
        aspectControl.addTarget(self, action: #selector(aspectChanged), for: .valueChanged)
        let cropHint = UILabel()
        cropHint.text = "Рамку двигайте и тяните за углы. Щипок приближает картинку, двумя пальцами или за рамкой её можно сдвинуть."
        cropHint.font = .preferredFont(forTextStyle: .caption1)
        cropHint.textColor = .secondaryLabel
        cropHint.textAlignment = .center
        cropHint.numberOfLines = 2
        cropHint.adjustsFontSizeToFitWidth = true
        cropHint.minimumScaleFactor = 0.7
        var rotateConfiguration = UIButton.Configuration.plain()
        rotateConfiguration.image = UIImage(systemName: "rotate.left")
        rotateConfiguration.baseForegroundColor = .white
        rotateButton.configuration = rotateConfiguration
        rotateButton.accessibilityLabel = "Повернуть на 90°"
        rotateButton.addAction(UIAction { [weak self] _ in self?.rotateByQuarter() }, for: .touchUpInside)
        rotateButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        rotateButton.setContentHuggingPriority(.required, for: .horizontal)
        let cropRow = UIStackView(arrangedSubviews: [rotateButton, aspectStrip])
        cropRow.axis = .horizontal
        cropRow.alignment = .center
        cropRow.spacing = 8
        cropContainer.axis = .vertical
        cropContainer.spacing = 8
        cropContainer.addArrangedSubview(cropRow)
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
        var cancelConfiguration = UIButton.Configuration.glass()
        cancelConfiguration.title = "Отменить"
        cancelConfiguration.baseForegroundColor = .white
        let cancelSaving = UIButton(configuration: cancelConfiguration, primaryAction: UIAction { [weak self] _ in
            ButtonHaptics.shared.play()
            self?.exportTask?.cancel()
        })
        let savingStack = UIStackView(arrangedSubviews: [spinner, savingLabel, cancelSaving])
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

            timeLabel.trailingAnchor.constraint(equalTo: preview.trailingAnchor, constant: -12),
            timeLabel.bottomAnchor.constraint(equalTo: preview.bottomAnchor, constant: -12),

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
                self.cropOverlay.aspectRatio = self.orientedSize.width / self.orientedSize.height
                self.view.setNeedsLayout()
            }
        }
        // Keeps the icon true to the player, also when scrubbing or the app pauses it.
        playbackObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.updatePlayButton() }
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
        playButton.configuration?.image = UIImage(systemName: playing ? "pause.fill" : "play.fill",
                                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold))
        playButton.accessibilityLabel = playing ? "Пауза" : "Играть"
    }

    private func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Size of the screen this editor is shown on, for the «Экран» crop preset.
    private var screenSize: CGSize { view.window?.windowScene?.screen.bounds.size ?? view.bounds.size }

    @objc private func aspectChanged() {
        ButtonHaptics.shared.play()
        let ratios: [CGFloat?] = [
            orientedSize.height > 0 ? orientedSize.width / orientedSize.height : 1,
            nil, // free-form rectangle
            CropGeometry.screenRatio(screen: screenSize, matching: orientedSize),
            16.0 / 9.0, 9.0 / 16.0, 1, 4.0 / 3.0, 3.0 / 4.0
        ]
        let index = aspectControl.selectedSegmentIndex
        guard ratios.indices.contains(index) else { return }
        if index == 0 {
            cropOverlay.aspectRatio = ratios[0]
            cropOverlay.setNormalizedCrop(CGRect(x: 0, y: 0, width: 1, height: 1))
        } else if let ratio = ratios[index] {
            cropOverlay.setAspectRatioKeepingCenter(ratio)
        } else {
            cropOverlay.aspectRatio = nil  // keep the frame, corners now move freely
        }
    }

    /// Turns the frame 90° counter-clockwise. The crop goes back to the whole (turned) frame.
    private func rotateByQuarter() {
        guard displaySize.width > 1, displaySize.height > 1 else { return }
        ButtonHaptics.shared.play()
        quarterTurns = (quarterTurns + 1) % 4
        aspectStrip.selectOriginal()
        cropOverlay.aspectRatio = orientedSize.width / orientedSize.height
        view.setNeedsLayout()
        view.layoutIfNeeded()
        cropOverlay.setNormalizedCrop(CGRect(x: 0, y: 0, width: 1, height: 1))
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

    private func save(from source: UIView?) {
        guard !isExporting, duration > 0 else { return }
        ButtonHaptics.shared.play()
        let alert = AppAlertController(title: nil, message: "Сохранить как новое видео или заменить исходное?")
        alert.sourceView = source
        alert.addAction(AppAlertAction(title: "Сохранить как новое видео", style: .default) { [weak self] _ in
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
        let profile = profile
        let edits = edits
        let edit = EditService.VideoEdit(start: start, end: end, crop: fullCrop ? nil : crop, muted: muted,
                                         quarterTurns: quarterTurns)
        exportTask = Task { [weak self] in
            do {
                guard let profile else { throw CocoaError(.fileReadUnknown) }
                try await edits.saveVideo(source: url, edit: edit, profile: profile,
                                          replacingOriginal: replacingOriginal) { progress in
                    DispatchQueue.main.async {
                        self?.savingLabel.text = "Сохранение видео… \(Int(progress * 100))%"
                    }
                }
                guard let self else { return }
                isExporting = false
                ButtonHaptics.shared.play()
                closeAppOverlay()
            } catch is CancellationError {
                guard let self else { return }
                isExporting = false
                exportTask = nil
                savingOverlay.isHidden = true
            } catch {
                guard let self else { return }
                isExporting = false
                exportTask = nil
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

extension VideoEditorViewController: PendingWorkCancelling {
    func cancelPendingWork() {
        exportTask?.cancel()
        player.pause()
    }
}
