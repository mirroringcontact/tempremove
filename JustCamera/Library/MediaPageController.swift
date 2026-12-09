import AVFoundation
import UIKit

private final class PlayerSurfaceView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

/// One file in the media viewer: a photo or a video that zooms, pans and rotates.
/// Only the page on screen gets `display`, so only it drives the TV.
final class MediaPageController: UIViewController, UIScrollViewDelegate {
    private(set) var url: URL
    let date: Date
    let isVideo: Bool
    /// Single tap on the media. Double tap zooms.
    var onTap: (() -> Void)?
    var display: ExternalDisplayService? {
        didSet { publishToDisplay() }
    }
    private(set) var player: AVPlayer?
    var isZoomed: Bool { scrollView.zoomScale > 1.01 }

    private let scrollView = UIScrollView()
    private let content = UIView()
    private let imageView = UIImageView()
    private let playerView = PlayerSurfaceView()
    private let failureLabel = UILabel()
    private var sourceImage: UIImage?
    /// Upright size of the media, before the user's rotation.
    private var mediaSize: CGSize = .zero
    private var quarterTurns = 0
    private var laidOutViewport: CGSize = .zero
    private var loadTask: Task<Void, Never>?
    private var loopObserver: NSObjectProtocol?
    private var readyObservation: NSKeyValueObservation?
    private var sizeObservation: NSKeyValueObservation?

    init(item: SavedMedia) {
        url = item.url
        date = item.date
        isVideo = item.isVideo
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("Use init(item:)") }

    deinit {
        loadTask?.cancel()
        if let loopObserver { NotificationCenter.default.removeObserver(loopObserver) }
        player?.pause()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        scrollView.delegate = self
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 6
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.isScrollEnabled = false
        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(scrollView)
        scrollView.addSubview(content)
        imageView.contentMode = .scaleAspectFit
        if isVideo {
            playerView.playerLayer.videoGravity = .resizeAspect
            content.addSubview(playerView)
            // The first frame stays on screen until the player draws its own.
            playerView.addSubview(imageView)
        } else {
            content.addSubview(imageView)
        }
        failureLabel.text = "Не удалось открыть файл"
        failureLabel.textColor = .secondaryLabel
        failureLabel.isHidden = true
        failureLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(failureLabel)
        NSLayoutConstraint.activate([
            failureLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            failureLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
        doubleTap.numberOfTapsRequired = 2
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(doubleTap)
        scrollView.addGestureRecognizer(singleTap)
        load()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let viewport = scrollView.bounds.size
        guard mediaSize.width > 0, mediaSize.height > 0, viewport.width > 0, viewport.height > 0,
              viewport != laidOutViewport else { return }
        laidOutViewport = viewport
        scrollView.setZoomScale(1, animated: false)
        let turned = quarterTurns % 2 == 1
        let oriented = turned ? CGSize(width: mediaSize.height, height: mediaSize.width) : mediaSize
        let scale = min(viewport.width / oriented.width, viewport.height / oriented.height)
        let fitted = CGSize(width: oriented.width * scale, height: oriented.height * scale)
        content.frame = CGRect(origin: .zero, size: fitted)
        scrollView.contentSize = fitted
        if isVideo {
            let upright = turned ? CGSize(width: fitted.height, height: fitted.width) : fitted
            playerView.transform = .identity
            playerView.bounds = CGRect(origin: .zero, size: upright)
            playerView.center = CGPoint(x: fitted.width / 2, y: fitted.height / 2)
            playerView.transform = CGAffineTransform(rotationAngle: CGFloat(quarterTurns) * .pi / 2)
            imageView.frame = playerView.bounds
        } else {
            imageView.frame = content.bounds
        }
        centerContent()
        restOffset()
        publishViewport()
    }

    // MARK: Loading

    private func load() {
        let url = url
        let isVideo = isVideo
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            let image: UIImage?
            if isVideo {
                image = await Self.firstFrame(of: url)
            } else {
                image = await Task.detached { MediaImage.load(url, maximumDimension: 4096) }.value
            }
            guard !Task.isCancelled, let self else { return }
            guard let image else {
                failureLabel.isHidden = isVideo
                return
            }
            sourceImage = image
            mediaSize = image.size
            showContent()
        }
    }

    private static func firstFrame(of url: URL) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1600, height: 1600)
        guard let frame = try? await generator.image(at: .zero).image else { return nil }
        return UIImage(cgImage: frame)
    }

    private func showContent() {
        if let sourceImage {
            imageView.image = isVideo ? sourceImage : Self.rotated(sourceImage, quarters: quarterTurns)
        }
        laidOutViewport = .zero
        view.setNeedsLayout()
        publishToDisplay()
    }

    /// Shows the file at `newURL` after an edit replaced this one.
    func reload(from newURL: URL) {
        url = newURL
        quarterTurns = 0
        if isVideo, let player {
            player.replaceCurrentItem(with: AVPlayerItem(url: newURL))
            observeEnd()
            observeSize()
        }
        load()
    }

    // MARK: Video

    /// The player for this video, created on first use. Call once capture gave up the audio session.
    func preparePlayer(muted: Bool) -> AVPlayer {
        if let player {
            player.isMuted = muted
            return player
        }
        let player = AVPlayer(url: url)
        player.isMuted = muted
        player.allowsExternalPlayback = true
        // The TV scene draws this player itself. External playback would replace that scene.
        player.usesExternalPlaybackWhileExternalScreenIsActive = false
        player.externalPlaybackVideoGravity = .resizeAspect
        player.actionAtItemEnd = .none
        self.player = player
        playerView.playerLayer.player = player
        readyObservation = playerView.playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            let ready = layer.isReadyForDisplay
            DispatchQueue.main.async {
                guard ready else { return }
                UIView.animate(withDuration: 0.15) { self?.imageView.alpha = 0 }
            }
        }
        observeEnd()
        observeSize()
        publishToDisplay()
        return player
    }

    /// Plays again from the start when the video ends, as the library always did.
    private func observeEnd() {
        if let loopObserver { NotificationCenter.default.removeObserver(loopObserver) }
        loopObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: player?.currentItem, queue: .main
        ) { [weak self] _ in
            guard let player = self?.player else { return }
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { finished in
                DispatchQueue.main.async { if finished { player.play() } }
            }
        }
    }

    /// Without a first frame the size comes from the player.
    private func observeSize() {
        sizeObservation = player?.currentItem?.observe(\.presentationSize, options: [.new]) { [weak self] item, _ in
            let size = item.presentationSize
            DispatchQueue.main.async {
                guard let self, self.mediaSize == .zero, size.width > 0, size.height > 0 else { return }
                self.mediaSize = size
                self.showContent()
            }
        }
    }

    /// Stops what this page does once it leaves the screen.
    func deactivate() {
        player?.pause()
        display = nil
        if scrollView.zoomScale > 1.01 { scrollView.setZoomScale(1, animated: false) }
    }

    // MARK: Rotation and zoom

    func rotate() {
        quarterTurns = (quarterTurns + 1) % 4
        showContent()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        mediaSize == .zero ? nil : content
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        publishViewport()
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        let zoomed = scrollView.zoomScale > 1.01
        scrollView.isScrollEnabled = zoomed
        centerContent()
        if !zoomed { restOffset() }
        publishViewport()
    }

    @objc private func tapped() {
        onTap?()
    }

    @objc private func toggleZoom(_ gesture: UITapGestureRecognizer) {
        guard mediaSize != .zero else { return }
        if scrollView.zoomScale > scrollView.minimumZoomScale {
            scrollView.setZoomScale(scrollView.minimumZoomScale, animated: true)
        } else {
            let scale: CGFloat = 3
            let point = gesture.location(in: content)
            let size = CGSize(width: scrollView.bounds.width / scale, height: scrollView.bounds.height / scale)
            scrollView.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                       width: size.width, height: size.height), animated: true)
        }
    }

    private func centerContent() {
        let horizontal = max(0, (scrollView.bounds.width - content.frame.width) / 2)
        let vertical = max(0, (scrollView.bounds.height - content.frame.height) / 2)
        scrollView.contentInset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
    }

    private func restOffset() {
        scrollView.contentOffset = CGPoint(
            x: max(0, (content.frame.width - scrollView.bounds.width) / 2) - scrollView.contentInset.left,
            y: max(0, (content.frame.height - scrollView.bounds.height) / 2) - scrollView.contentInset.top
        )
    }

    // MARK: TV

    private func publishToDisplay() {
        guard let display else { return }
        if isVideo {
            guard let player else { return }
            display.showVideo(player)
            display.updateVideoRotation(quarterTurns)
        } else {
            guard let image = imageView.image else { return }
            display.showPhoto(image)
        }
        publishViewport()
    }

    private func publishViewport() {
        guard let display, content.frame.width > 0, content.frame.height > 0 else { return }
        let visible = CGRect(origin: scrollView.contentOffset, size: scrollView.bounds.size)
        let intersection = visible.intersection(content.frame)
        guard !intersection.isNull else { return }
        display.updateViewport(CGRect(
            x: (intersection.minX - content.frame.minX) / content.frame.width,
            y: (intersection.minY - content.frame.minY) / content.frame.height,
            width: intersection.width / content.frame.width,
            height: intersection.height / content.frame.height
        ))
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
}
