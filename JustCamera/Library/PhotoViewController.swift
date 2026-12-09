import UIKit

final class PhotoViewController: UIViewController, UIScrollViewDelegate {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }
    private var currentURL: URL
    /// Set by the library before the viewer is shown.
    var media: MediaStore!
    var display: ExternalDisplayService!
    var edits: EditService!
    var isReadyToPage: Bool { scrollView.zoomScale <= 1.01 }
    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private let closeButton = UIButton()
    private let rotateButton = UIButton()
    private let editButton = UIButton()
    private var imageTask: Task<Void, Never>?
    private var imageViewportSize: CGSize = .zero
    private var sourceImage: UIImage?
    private var quarterTurns = 0
    private var chromeVisible = true
    private var hideChromeWork: DispatchWorkItem?

    init(url: URL) {
        currentURL = url
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("Use init(url:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        scrollView.delegate = self
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 6
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.isScrollEnabled = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        imageView.contentMode = .scaleAspectFit
        scrollView.addSubview(imageView)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
        doubleTap.numberOfTapsRequired = 2
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(toggleChrome))
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(doubleTap)
        scrollView.addGestureRecognizer(singleTap)
        configureChrome()
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        scheduleHideChrome()
        imageTask = Task { [weak self, currentURL] in
            let image = await Task.detached { MediaImage.load(currentURL, maximumDimension: 4096) }.value
            guard !Task.isCancelled, let self else { return }
            if let image {
                sourceImage = image
                showRotatedImage()
            } else {
                let alert = AppAlertController(title: "Не удалось открыть фото", message: nil)
                alert.addAction(AppAlertAction(title: "Закрыть", style: .default) { [weak self] _ in
                    ButtonHaptics.shared.play()
                    self?.closeAppOverlay()
                })
                showAppOverlay(alert)
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        view.bringSubviewToFront(closeButton)
        view.bringSubviewToFront(rotateButton)
        view.bringSubviewToFront(editButton)
        let viewport = scrollView.bounds.size
        guard let image = imageView.image, viewport.width > 0, viewport.height > 0,
              viewport != imageViewportSize else { return }
        imageViewportSize = viewport
        scrollView.setZoomScale(1, animated: false)
        let scale = min(viewport.width / image.size.width, viewport.height / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        imageView.frame = CGRect(origin: .zero, size: size)
        scrollView.contentSize = size
        centerImage()
        scrollView.contentOffset = CGPoint(
            x: max(0, (size.width - viewport.width) / 2) - scrollView.contentInset.left,
            y: max(0, (size.height - viewport.height) / 2) - scrollView.contentInset.top
        )
        scrollView.isScrollEnabled = false
    }

    var displayedURL: URL { currentURL }

    /// Shows the file at `url` again after an edit replaced its content.
    func reloadImage(from url: URL) {
        imageTask?.cancel()
        currentURL = url
        imageTask = Task { [weak self] in
            let image = await Task.detached { MediaImage.load(url, maximumDimension: 4096) }.value
            guard !Task.isCancelled, let self, let image else { return }
            showPagedImage(image, url: url)
        }
    }

    func showPagedImage(_ image: UIImage, url: URL) {
        imageTask?.cancel()
        currentURL = url
        quarterTurns = 0
        sourceImage = image
        scrollView.setZoomScale(1, animated: false)
        scrollView.isScrollEnabled = false
        showRotatedImage()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView.image == nil ? nil : imageView
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        publishViewport()
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        let zoomed = scrollView.zoomScale > 1.01
        scrollView.isScrollEnabled = zoomed
        centerImage()
        if !zoomed {
            scrollView.contentOffset = CGPoint(
                x: max(0, (imageView.frame.width - scrollView.bounds.width) / 2) - scrollView.contentInset.left,
                y: max(0, (imageView.frame.height - scrollView.bounds.height) / 2) - scrollView.contentInset.top
            )
        }
        publishViewport()
    }

    private func publishViewport() {
        guard imageView.image != nil, imageView.frame.width > 0, imageView.frame.height > 0 else { return }
        let visible = CGRect(origin: scrollView.contentOffset, size: scrollView.bounds.size)
        let intersection = visible.intersection(imageView.frame)
        guard !intersection.isNull else { return }
        let normalized = CGRect(
            x: (intersection.minX - imageView.frame.minX) / imageView.frame.width,
            y: (intersection.minY - imageView.frame.minY) / imageView.frame.height,
            width: intersection.width / imageView.frame.width,
            height: intersection.height / imageView.frame.height
        )
        display?.updateViewport(normalized)
    }

    private func configureChrome() {
        var closeConfiguration = UIButton.Configuration.glass()
        closeConfiguration.image = UIImage(systemName: "xmark")
        closeConfiguration.cornerStyle = .capsule
        closeButton.configuration = closeConfiguration
        closeButton.accessibilityLabel = "Закрыть"
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.addAction(UIAction { [weak self] _ in
            ButtonHaptics.shared.play()
            self?.closeAppOverlay()
        }, for: .touchUpInside)

        var rotateConfiguration = UIButton.Configuration.glass()
        rotateConfiguration.image = UIImage(systemName: "rotate.right")
        rotateConfiguration.cornerStyle = .capsule
        rotateButton.configuration = rotateConfiguration
        rotateButton.accessibilityLabel = "Повернуть"
        rotateButton.translatesAutoresizingMaskIntoConstraints = false
        rotateButton.addAction(UIAction { [weak self] _ in self?.rotateContent() }, for: .touchUpInside)

        var editConfiguration = UIButton.Configuration.glass()
        editConfiguration.image = UIImage(systemName: "slider.horizontal.3")
        editConfiguration.cornerStyle = .capsule
        editButton.configuration = editConfiguration
        editButton.accessibilityLabel = "Редактировать фото"
        editButton.translatesAutoresizingMaskIntoConstraints = false
        editButton.addAction(UIAction { [weak self] _ in
            ButtonHaptics.shared.play()
            guard let self else { return }
            showAppOverlay(PhotoEditorViewController(url: currentURL, media: media, edits: edits))
        }, for: .touchUpInside)

        view.addSubview(closeButton)
        view.addSubview(rotateButton)
        view.addSubview(editButton)
        NSLayoutConstraint.activate([
            closeButton.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            closeButton.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),
            rotateButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            rotateButton.leadingAnchor.constraint(equalTo: closeButton.trailingAnchor, constant: 12),
            rotateButton.widthAnchor.constraint(equalToConstant: 44),
            rotateButton.heightAnchor.constraint(equalToConstant: 44),
            editButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            editButton.leadingAnchor.constraint(equalTo: rotateButton.trailingAnchor, constant: 12),
            editButton.widthAnchor.constraint(equalToConstant: 44),
            editButton.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    private func rotateContent() {
        ButtonHaptics.shared.play()
        quarterTurns = (quarterTurns + 1) % 4
        showRotatedImage()
        setChrome(visible: true)
    }

    private func showRotatedImage() {
        guard let sourceImage else { return }
        let shown = Self.rotated(sourceImage, quarters: quarterTurns)
        imageView.image = shown
        imageViewportSize = .zero
        scrollView.setZoomScale(1, animated: false)
        view.setNeedsLayout()
        guard viewIfLoaded?.window != nil else { return }
        display?.showPhoto(shown)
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

    @objc private func toggleChrome() {
        setChrome(visible: !chromeVisible)
    }

    private func setChrome(visible: Bool) {
        chromeVisible = visible
        hideChromeWork?.cancel()
        UIView.animate(withDuration: 0.2) {
            self.closeButton.alpha = visible ? 1 : 0
            self.rotateButton.alpha = visible ? 1 : 0
            self.editButton.alpha = visible ? 1 : 0
        }
        closeButton.isUserInteractionEnabled = visible
        rotateButton.isUserInteractionEnabled = visible
        editButton.isUserInteractionEnabled = visible
        if visible { scheduleHideChrome() }
    }

    private func scheduleHideChrome() {
        hideChromeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.setChrome(visible: false) }
        hideChromeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    private func centerImage() {
        let horizontal = max(0, (scrollView.bounds.width - imageView.frame.width) / 2)
        let vertical = max(0, (scrollView.bounds.height - imageView.frame.height) / 2)
        scrollView.contentInset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
    }

    @objc private func toggleZoom(_ gesture: UITapGestureRecognizer) {
        guard imageView.image != nil else { return }
        if scrollView.zoomScale > scrollView.minimumZoomScale {
            scrollView.setZoomScale(scrollView.minimumZoomScale, animated: true)
        } else {
            let scale: CGFloat = 3
            let point = gesture.location(in: imageView)
            let size = CGSize(width: scrollView.bounds.width / scale, height: scrollView.bounds.height / scale)
            scrollView.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                       width: size.width, height: size.height), animated: true)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        hideChromeWork?.cancel()
        imageTask?.cancel()
        display?.showCamera()
    }
}

extension PhotoViewController: PendingWorkCancelling {
    func cancelPendingWork() {
        imageTask?.cancel()
    }
}
