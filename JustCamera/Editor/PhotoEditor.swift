import UIKit

final class PhotoEditorViewController: UIViewController {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
    private enum Mode { case crop, rotate }

    private let sourceURL: URL
    /// The profile that owns the source file, captured when the editor opens.
    private let profile: ProfileID?
    private let media: MediaStore
    private let edits: EditService
    private var sourceImage: UIImage?
    private var quarterTurns = 0
    private var mode: Mode = .crop
    private var isSaving = false
    private var saveTask: Task<Void, Never>?

    private let preview = UIView()
    private let imageView = UIImageView()
    private let cropOverlay = CropOverlayView()
    private let aspectControl = UISegmentedControl(items: ["Оригинал", "Свободно", "Экран", "16:9", "9:16", "1:1", "4:3", "3:4"])
    private lazy var aspectStrip = AspectRatioStrip(control: aspectControl)
    private let cropContainer = UIStackView()
    private let rotateContainer = UIStackView()
    private let angleLabel = UILabel()
    private var toolbarButtons: [Mode: UIButton] = [:]
    private let doneButton = UIButton(type: .system)
    private let savingOverlay = UIView()

    init(url: URL, media: MediaStore, edits: EditService) {
        sourceURL = url
        self.media = media
        self.edits = edits
        profile = media.profile(owning: url)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("Use init(url:media:edits:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black
        buildInterface()
        Task { [weak self, sourceURL] in
            let image = await Task.detached { MediaImage.load(sourceURL, maximumDimension: 4096) }.value
            guard let self else { return }
            if let image {
                sourceImage = image
                showCurrentImage()
            } else {
                showMessage("Не удалось открыть фото")
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        imageView.transform = .identity
        imageView.frame = preview.bounds
        cropOverlay.frame = preview.bounds
        if let image = imageView.image {
            cropOverlay.videoRect = VideoEditorViewController.aspectFitRect(image.size, in: preview.bounds)
        }
        if !cropOverlay.isHidden { imageView.transform = cropOverlay.contentTransform }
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

        doneButton.setTitle("Готово", for: .normal)
        doneButton.setTitleColor(.systemYellow, for: .normal)
        doneButton.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        doneButton.contentHorizontalAlignment = .right
        doneButton.addAction(UIAction { [weak self] action in self?.save(from: action.sender as? UIView) }, for: .touchUpInside)

        let topSpacer = UIView()
        topSpacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        let topBar = UIStackView(arrangedSubviews: [cancel, topSpacer, doneButton])
        topBar.alignment = .center
        topBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topBar)

        preview.backgroundColor = .black
        preview.clipsToBounds = true
        imageView.contentMode = .scaleAspectFit
        preview.addSubview(imageView)
        preview.addSubview(cropOverlay)
        cropOverlay.onChange = { [weak self] in self?.view.setNeedsLayout() }
        preview.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(preview)

        let bottomPanel = UIView()
        bottomPanel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bottomPanel)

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
        cropContainer.axis = .vertical
        cropContainer.spacing = 8
        cropContainer.addArrangedSubview(aspectStrip)
        cropContainer.addArrangedSubview(cropHint)

        let rotate = UIButton(type: .system)
        rotate.setTitle("Повернуть на 90°", for: .normal)
        rotate.setImage(UIImage(systemName: "rotate.left"), for: .normal)
        rotate.setTitleColor(.white, for: .normal)
        rotate.addAction(UIAction { [weak self] _ in self?.rotateByQuarter() }, for: .touchUpInside)
        angleLabel.text = "Сейчас: 0°"
        angleLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        angleLabel.textColor = .secondaryLabel
        angleLabel.textAlignment = .center
        let reset = UIButton(type: .system)
        reset.setTitle("Сбросить всё", for: .normal)
        reset.setTitleColor(.systemRed, for: .normal)
        reset.addAction(UIAction { [weak self] _ in self?.resetAll() }, for: .touchUpInside)
        rotateContainer.axis = .vertical
        rotateContainer.spacing = 6
        rotateContainer.alignment = .center
        rotateContainer.addArrangedSubview(rotate)
        rotateContainer.addArrangedSubview(angleLabel)
        rotateContainer.addArrangedSubview(reset)

        let controls = UIView()
        controls.translatesAutoresizingMaskIntoConstraints = false
        bottomPanel.addSubview(controls)
        for container in [cropContainer, rotateContainer] {
            container.translatesAutoresizingMaskIntoConstraints = false
            controls.addSubview(container)
            NSLayoutConstraint.activate([
                container.leadingAnchor.constraint(equalTo: controls.leadingAnchor),
                container.trailingAnchor.constraint(equalTo: controls.trailingAnchor),
                container.centerYAnchor.constraint(equalTo: controls.centerYAnchor)
            ])
        }
        rotateContainer.isHidden = true

        let toolbar = UIStackView()
        toolbar.axis = .horizontal
        toolbar.distribution = .fillEqually
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        bottomPanel.addSubview(toolbar)
        toolbarButtons[.crop] = toolbarButton(mode: .crop, title: "Кадр", symbol: "crop")
        toolbarButtons[.rotate] = toolbarButton(mode: .rotate, title: "Поворот", symbol: "rotate.left")
        for arrangedMode in [Mode.crop, .rotate] {
            if let button = toolbarButtons[arrangedMode] { toolbar.addArrangedSubview(button) }
        }
        updateToolbar()

        savingOverlay.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        savingOverlay.isHidden = true
        savingOverlay.translatesAutoresizingMaskIntoConstraints = false
        let spinner = UIActivityIndicatorView(style: .large)
        spinner.startAnimating()
        let savingLabel = UILabel()
        savingLabel.text = "Сохранение фото…"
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
        cropContainer.isHidden = newMode != .crop
        rotateContainer.isHidden = newMode != .rotate
        cropOverlay.isHidden = newMode != .crop
        updateToolbar()
        view.setNeedsLayout()
    }

    private func updateToolbar() {
        for (item, button) in toolbarButtons {
            button.configuration?.baseForegroundColor = item == mode
                ? .systemYellow : UIColor.white.withAlphaComponent(0.55)
        }
    }

    // MARK: - Editing

    private func showCurrentImage() {
        guard let sourceImage else { return }
        imageView.image = Self.rotated(sourceImage, quarters: quarterTurns)
        if let image = imageView.image {
            cropOverlay.aspectRatio = image.size.height > 0 ? image.size.width / image.size.height : nil
        }
        angleLabel.text = "Сейчас: \(quarterTurns * 90)°"
        view.setNeedsLayout()
    }

    private func rotateByQuarter() {
        ButtonHaptics.shared.play()
        quarterTurns = (quarterTurns + 1) % 4
        cropOverlay.setNormalizedCrop(CGRect(x: 0, y: 0, width: 1, height: 1))
        aspectStrip.selectOriginal()
        showCurrentImage()
    }

    private func resetAll() {
        ButtonHaptics.shared.play()
        quarterTurns = 0
        cropOverlay.setNormalizedCrop(CGRect(x: 0, y: 0, width: 1, height: 1))
        aspectStrip.selectOriginal()
        showCurrentImage()
    }

    @objc private func aspectChanged() {
        ButtonHaptics.shared.play()
        guard let image = imageView.image, image.size.height > 0 else { return }
        let screen = view.window?.windowScene?.screen.bounds.size ?? view.bounds.size
        let ratios: [CGFloat?] = [image.size.width / image.size.height, nil,
                                 CropGeometry.screenRatio(screen: screen, matching: image.size), 16.0 / 9.0, 9.0 / 16.0, 1, 4.0 / 3.0, 3.0 / 4.0]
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

    private static func rotated(_ image: UIImage, quarters: Int) -> UIImage {
        let turns = ((quarters % 4) + 4) % 4
        guard turns != 0 else { return image }
        let swaps = turns % 2 == 1
        let size = CGSize(width: swaps ? image.size.height : image.size.width,
                          height: swaps ? image.size.width : image.size.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            switch turns {
            case 1:
                cg.translateBy(x: size.width, y: 0)
                cg.rotate(by: .pi / 2)
            case 2:
                cg.translateBy(x: size.width, y: size.height)
                cg.rotate(by: .pi)
            default:
                cg.translateBy(x: 0, y: size.height)
                cg.rotate(by: -.pi / 2)
            }
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }

    /// The edit as drawn on screen; `EditService` applies it to the full-resolution original.
    private var currentEdit: PhotoEdit {
        PhotoEdit(quarterTurns: quarterTurns, crop: cropOverlay.normalizedCrop())
    }

    // MARK: - Saving

    private func save(from source: UIView?) {
        guard !isSaving, sourceImage != nil else { return }
        ButtonHaptics.shared.play()
        let alert = AppAlertController(title: nil, message: "Сохранить как новое фото или заменить исходное?")
        alert.sourceView = source
        alert.addAction(AppAlertAction(title: "Сохранить как новое фото", style: .default) { [weak self] _ in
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
        guard !isSaving, sourceImage != nil else { return }
        isSaving = true
        savingOverlay.isHidden = false
        let edit = currentEdit
        saveTask = Task { [weak self, sourceURL, profile, edits] in
            do {
                guard let profile else { throw CocoaError(.fileReadUnknown) }
                try await edits.savePhoto(source: sourceURL, edit: edit, profile: profile,
                                          replacingOriginal: replacingOriginal)
                guard let self else { return }
                isSaving = false
                ButtonHaptics.shared.play()
                closeAppOverlay()
            } catch {
                guard let self else { return }
                isSaving = false
                savingOverlay.isHidden = true
                guard !(error is CancellationError) else { return }
                showMessage("Не удалось сохранить фото.\n" + error.localizedDescription)
            }
        }
    }

    private func showMessage(_ text: String) {
        let alert = AppAlertController(title: nil, message: text)
        alert.addAction(AppAlertAction(title: "OK", style: .default) { _ in ButtonHaptics.shared.play() })
        showAppOverlay(alert)
    }
}

extension PhotoEditorViewController: PendingWorkCancelling {
    func cancelPendingWork() {
        saveTask?.cancel()
    }
}
