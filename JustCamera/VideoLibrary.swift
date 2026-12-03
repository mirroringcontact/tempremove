import UIKit
import AVFoundation
import AVKit
import Photos
import UniformTypeIdentifiers
import ImageIO

struct SavedMedia: Sendable {
    let url: URL
    let date: Date

    var isVideo: Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) == true
    }
}

enum VideoLibrary {
    static let didChange = Notification.Name("VideoLibraryDidChange")

    private static func directory(_ name: String) throws -> URL {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func recordingURL() throws -> URL {
        try directory("RecordingStaging").appendingPathComponent(UUID().uuidString + ".mp4")
    }

    static func save(_ source: URL) throws {
        let destination = try directory("Videos").appendingPathComponent(source.lastPathComponent)
        try FileManager.default.moveItem(at: source, to: destination)
        DispatchQueue.main.async { NotificationCenter.default.post(name: didChange, object: nil) }
    }

    static func videos() throws -> [SavedMedia] {
        try FileManager.default.contentsOfDirectory(at: directory("Videos"),
                                                    includingPropertiesForKeys: [.creationDateKey, .isRegularFileKey])
            .filter { url in
                guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
                return type.conforms(to: .movie) || type.conforms(to: .image)
            }
            .compactMap { url in
                let values = try url.resourceValues(forKeys: [.creationDateKey, .isRegularFileKey])
                guard values.isRegularFile == true else { return nil }
                return SavedMedia(url: url, date: values.creationDate ?? .distantPast)
            }
            .sorted { $0.date > $1.date }
    }

    static func importItem(from asset: PHAsset,
                           reportProgress: @escaping @Sendable (Progress) -> Void) async throws {
        let resources = PHAssetResource.assetResources(for: asset)
        let preferred: PHAssetResourceType = asset.mediaType == .video ? .fullSizeVideo : .fullSizePhoto
        let fallback: PHAssetResourceType = asset.mediaType == .video ? .video : .photo
        guard let resource = resources.first(where: { $0.type == preferred })
            ?? resources.first(where: { $0.type == fallback }) else { throw CocoaError(.fileReadUnknown) }
        let type = UTType(resource.uniformTypeIdentifier)
        let ext = type?.preferredFilenameExtension ?? URL(fileURLWithPath: resource.originalFilename).pathExtension
        let filename = UUID().uuidString + "." + ext
        let staging = try directory("RecordingStaging").appendingPathComponent(filename)
        let destination = try directory("Videos").appendingPathComponent(filename)
        let progress = Progress(totalUnitCount: 1000)
        reportProgress(progress)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        options.progressHandler = { value in
            progress.completedUnitCount = Int64(min(1, max(0, value)) * 1000)
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHAssetResourceManager.default().writeData(for: resource, toFile: staging, options: options) { error in
                do {
                    defer { try? FileManager.default.removeItem(at: staging) }
                    if let error { throw error }
                    if let date = asset.creationDate {
                        try FileManager.default.setAttributes([.creationDate: date], ofItemAtPath: staging.path)
                    }
                    try FileManager.default.moveItem(at: staging, to: destination)
                    progress.completedUnitCount = 1000
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    static func exportToHiddenPhotos(_ url: URL) async throws {
        try await exportToHiddenPhotos([url])
    }

    static func exportToHiddenPhotos(_ urls: [URL]) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw NSError(domain: "VideoLibrary", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Разрешите добавление фото и видео в Фото в настройках iPhone."])
        }
        try await PHPhotoLibrary.shared().performChanges {
            for url in urls {
                let request = PHAssetCreationRequest.forAsset()
                let isVideo = UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) == true
                request.addResource(with: isVideo ? .video : .photo, fileURL: url, options: nil)
                request.isHidden = true
            }
        }
    }
}

final class VideoLibraryViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UIGestureRecognizerDelegate {
    var onClose: (() -> Void)?
    private let collectionView: UICollectionView
    private let header = UIStackView()
    private let footer = UIStackView()
    private let titleLabel = UILabel()
    private let closeButton = UIButton()
    private let importButton = UIButton()
    private let selectButton = UIButton()
    private let saveButton = UIButton()
    private let deleteButton = UIButton()
    private let importStatus = UIStackView()
    private let topShade = UIView()
    private let shadeGradient = CAGradientLayer()
    private var lastGridWidth: CGFloat = 0
    private var videos: [SavedMedia] = []
    private var loadingTask: Task<Void, Never>?
    private var isApplyingItems = false
    private var pendingItems: [SavedMedia]?
    private var loopingPlayer: AVPlayer?
    private weak var playbackCamera: ViewController?
    private var playbackEndObserver: NSObjectProtocol?
    private var playerLayoutObservations: [NSKeyValueObservation] = []
    private let message = UILabel()
    private var isSelectingVideos = false
    private var selectedURLs: Set<URL> = []
    private var isPerformingAction = false
    private var actionTask: Task<Void, Never>?
    private var importTask: Task<Void, Never>?
    private var isImporting = false
    private var importProgressObservation: NSKeyValueObservation?
    private var importFileIndex = 0
    private let importLabel = UILabel()
    private let importProgressBar = UIProgressView(progressViewStyle: .bar)
    private let importSpinner = UIActivityIndicatorView(style: .medium)
    private var dragAnchor: Int?
    private var selectionBeforeDrag: Set<URL> = []
    private var dragSelectsVideos = true
    private var autoScrollTimer: Timer?
    private lazy var selectionPan = UIPanGestureRecognizer(target: self, action: #selector(dragSelection(_:)))

    init() {
        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 2
        layout.minimumLineSpacing = 2
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("Use init()") }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        setupPanels()
        collectionView.topEdgeEffect.style = .soft
        collectionView.allowsMultipleSelection = true
        selectionPan.maximumNumberOfTouches = 1
        selectionPan.delegate = self
        collectionView.addGestureRecognizer(selectionPan)
        collectionView.panGestureRecognizer.require(toFail: selectionPan)
        updateSelectionControls()
        collectionView.backgroundColor = .systemBackground
        collectionView.register(VideoCell.self, forCellWithReuseIdentifier: "Video")
        message.textAlignment = .center
        message.numberOfLines = 0
        message.textColor = .secondaryLabel
        collectionView.backgroundView = message
        NotificationCenter.default.addObserver(self, selector: #selector(reloadVideos),
                                               name: VideoLibrary.didChange, object: nil)
        reloadVideos()
    }

    private func setupPanels() {
        func configure(_ button: UIButton, title: String? = nil, symbol: String? = nil, action: Selector) {
            var configuration = UIButton.Configuration.glass()
            configuration.title = title
            configuration.image = symbol.flatMap { UIImage(systemName: $0) }
            configuration.cornerStyle = .capsule
            configuration.baseForegroundColor = .white
            button.configuration = configuration
            button.addTarget(self, action: action, for: .touchUpInside)
            button.heightAnchor.constraint(equalToConstant: 44).isActive = true
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.setContentHuggingPriority(.required, for: .horizontal)
        }
        configure(closeButton, symbol: "xmark", action: #selector(closeLibrary))
        closeButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        closeButton.accessibilityLabel = "Закрыть библиотеку"
        configure(importButton, title: "Импорт", action: #selector(importMedia))
        configure(selectButton, title: "Выбрать", action: #selector(selectionButtonClicked))
        configure(saveButton, title: "Сохранить", symbol: "square.and.arrow.down", action: #selector(saveSelection))
        configure(deleteButton, symbol: "trash", action: #selector(confirmDeletion))
        deleteButton.configuration?.baseForegroundColor = .systemRed
        deleteButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        deleteButton.accessibilityLabel = "Удалить выбранные файлы"
        titleLabel.font = .systemFont(ofSize: 24, weight: .bold)
        titleLabel.textColor = .white
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.minimumScaleFactor = 0.65
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        shadeGradient.colors = [UIColor.black.withAlphaComponent(0.9).cgColor, UIColor.clear.cgColor]
        topShade.layer.addSublayer(shadeGradient)
        topShade.isUserInteractionEnabled = false
        view.addSubview(topShade)
        let row = UIStackView(arrangedSubviews: [closeButton, titleLabel, importButton, selectButton])
        row.spacing = 12
        row.alignment = .center
        let progressRow = UIStackView(arrangedSubviews: [importSpinner, importLabel])
        progressRow.spacing = 8
        importLabel.font = .preferredFont(forTextStyle: .caption1)
        importLabel.textColor = .white
        importLabel.accessibilityTraits = .updatesFrequently
        importStatus.axis = .vertical
        importStatus.spacing = 4
        importStatus.addArrangedSubview(progressRow)
        importStatus.addArrangedSubview(importProgressBar)
        importStatus.isHidden = true
        header.axis = .vertical
        header.spacing = 8
        header.addArrangedSubview(row)
        header.addArrangedSubview(importStatus)
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)
        footer.spacing = 12
        footer.alignment = .center
        footer.addArrangedSubview(saveButton)
        footer.addArrangedSubview(UIView())
        footer.addArrangedSubview(deleteButton)
        footer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(footer)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            header.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            header.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            footer.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            footer.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            footer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
            footer.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    @objc private func closeLibrary() {
        guard !isPerformingAction else { return }
        ButtonHaptics.shared.play()
        stopVideoPlayback()
        onClose?()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let oldTop = collectionView.contentInset.top
        let wasAtTop = abs(collectionView.contentOffset.y + oldTop) < 1
        let top = header.frame.maxY + 12
        let bottom = footer.isHidden ? view.safeAreaInsets.bottom : view.bounds.height - footer.frame.minY + 12
        let insets = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
        if collectionView.contentInset != insets {
            collectionView.contentInset = insets
            collectionView.scrollIndicatorInsets = insets
            if wasAtTop { collectionView.contentOffset.y = -top }
        }
        if lastGridWidth != collectionView.bounds.width {
            lastGridWidth = collectionView.bounds.width
            collectionView.collectionViewLayout.invalidateLayout()
        }
        topShade.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: top + 16)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shadeGradient.frame = topShade.bounds
        CATransaction.commit()
        updateHeaderShade()
        LayoutDiagnostics.view(view, label: "Library.root")
        LayoutDiagnostics.view(collectionView, label: "Library.collection")
        LayoutDiagnostics.view(header, label: "Library.header")
        LayoutDiagnostics.view(footer, label: "Library.footer")
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateHeaderShade()
    }

    private func updateHeaderShade() {
        let distance = max(0, collectionView.contentOffset.y + collectionView.contentInset.top)
        topShade.alpha = 0.35 + min(1, distance / 60) * 0.65
    }

    @objc private func reloadVideos() {
        loadingTask?.cancel()
        loadingTask = Task { [weak self] in
            do {
                let items = try await Task.detached { try VideoLibrary.videos() }.value
                guard !Task.isCancelled, let self else { return }
                applyItems(items)
            } catch {
                guard !Task.isCancelled else { return }
                self?.message.text = "Не удалось открыть библиотеку.\n" + error.localizedDescription
            }
        }
    }

    private func applyItems(_ items: [SavedMedia]) {
        guard !isApplyingItems else {
            // Keep the latest library state while the previous insertion is animating.
            pendingItems = items
            return
        }
        let difference = items.map(\.url).difference(from: videos.map(\.url))
        message.text = items.isEmpty ? "Сохранённых фото и видео пока нет" : nil
        guard !difference.isEmpty else { return }
        finishDrag()
        selectionPan.isEnabled = false
        selectionPan.isEnabled = true
        selectedURLs.formIntersection(items.map(\.url))
        var deletions: [IndexPath] = []
        var insertions: [IndexPath] = []
        for change in difference {
            switch change {
            case .remove(let offset, _, _):
                deletions.append(IndexPath(item: offset, section: 0))
            case .insert(let offset, _, _):
                insertions.append(IndexPath(item: offset, section: 0))
            }
        }
        collectionView.layoutIfNeeded()
        isApplyingItems = true
        collectionView.performBatchUpdates {
            self.videos = items
            self.collectionView.deleteItems(at: deletions)
            self.collectionView.insertItems(at: insertions)
        } completion: { [weak self] _ in
            guard let self else { return }
            isApplyingItems = false
            restoreSelection()
            updateSelectionControls()
            if let items = pendingItems {
                pendingItems = nil
                applyItems(items)
            }
        }
        updateSelectionControls()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate { _ in self.collectionView.collectionViewLayout.invalidateLayout() }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        videos.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "Video", for: indexPath) as! VideoCell
        let width = collectionView.bounds.inset(by: collectionView.adjustedContentInset).width
        let cellWidth = floor((width - 8) / 5)
        let previewDimension = min(2048, max(1024, ceil(cellWidth * traitCollection.displayScale * 2)))
        cell.configure(videos[indexPath.item], previewDimension: previewDimension)
        cell.setSelectionMode(isSelectingVideos)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell,
                                 forItemAt indexPath: IndexPath) {
        guard let cell = cell as? VideoCell, videos.indices.contains(indexPath.item) else { return }
        cell.setSelectionMode(isSelectingVideos)
        if isSelectingVideos && selectedURLs.contains(videos[indexPath.item].url) {
            collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
        } else {
            collectionView.deselectItem(at: indexPath, animated: false)
        }
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        let width = collectionView.bounds.inset(by: collectionView.adjustedContentInset).width
        let side = floor((width - 8) / 5)
        return CGSize(width: side, height: side)
    }

    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        !isPerformingAction
    }

    func collectionView(_ collectionView: UICollectionView, shouldDeselectItemAt indexPath: IndexPath) -> Bool {
        !isPerformingAction
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        ButtonHaptics.shared.play()
        if isSelectingVideos {
            selectedURLs.insert(videos[indexPath.item].url)
            updateSelectionControls()
        } else {
            collectionView.deselectItem(at: indexPath, animated: false)
            let item = videos[indexPath.item]
            if item.isVideo {
                presentVideo(item)
            } else {
                showAppOverlay(PhotoViewController(url: item.url))
            }
        }
    }

    private func presentVideo(_ video: SavedMedia) {
        guard loopingPlayer == nil,
              let camera = (UIApplication.shared.delegate as? AppDelegate)?.cameraController else { return }
        playbackCamera = camera
        let controller = AVPlayerViewController()
        let player = AVPlayer(url: video.url)
        player.allowsExternalPlayback = true
        // The TV scene draws this player itself. External playback would replace that scene.
        player.usesExternalPlaybackWhileExternalScreenIsActive = false
        player.externalPlaybackVideoGravity = .resizeAspect
        player.actionAtItemEnd = .none
        loopingPlayer = player
        playbackEndObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem, queue: .main
        ) { [weak self, weak player] _ in
            guard let self, let player, self.loopingPlayer === player else { return }
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak player] finished in
                DispatchQueue.main.async {
                    guard finished, let self, let player, self.loopingPlayer === player else { return }
                    player.play()
                }
            }
        }
        controller.player = player
        let logLayout: () -> Void = { [weak controller] in
            DispatchQueue.main.async {
                guard let controller, controller.viewIfLoaded?.window != nil else { return }
                LayoutDiagnostics.player(controller)
            }
        }
        playerLayoutObservations = [
            player.observe(\.isExternalPlaybackActive, options: [.new]) { _, _ in logLayout() },
            controller.observe(\.isReadyForDisplay, options: [.new]) { _, _ in logLayout() },
            controller.observe(\.videoBounds, options: [.new]) { _, _ in logLayout() }
        ]
        if let item = player.currentItem {
            playerLayoutObservations.append(item.observe(\.presentationSize, options: [.new]) { _, _ in logLayout() })
            playerLayoutObservations.append(item.observe(\.status, options: [.new]) { _, _ in logLayout() })
        }
        controller.videoGravity = .resizeAspectFill
        camera.beginLibraryPlayback { [weak self, controller, player] error in
            guard let self, self.loopingPlayer === player else { return }
            if let error {
                stopVideoPlayback()
                showResult(error.localizedDescription)
                return
            }
            guard viewIfLoaded?.window != nil else {
                stopVideoPlayback()
                return
            }
            if !camera.showLibraryVideo(controller, onClose: { [weak self] in self?.stopVideoPlayback() }) {
                stopVideoPlayback()
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, didDeselectItemAt indexPath: IndexPath) {
        ButtonHaptics.shared.play()
        selectedURLs.remove(videos[indexPath.item].url)
        updateSelectionControls()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        stopVideoPlayback()
    }

    private func stopVideoPlayback() {
        playerLayoutObservations.removeAll()
        loopingPlayer?.pause()
        loopingPlayer = nil
        if let playbackEndObserver {
            NotificationCenter.default.removeObserver(playbackEndObserver)
            self.playbackEndObserver = nil
        }
        playbackCamera?.endLibraryPlayback()
        playbackCamera = nil
    }

    deinit {
        if let playbackEndObserver {
            NotificationCenter.default.removeObserver(playbackEndObserver)
        }
    }

    @objc private func selectionButtonClicked() {
        ButtonHaptics.shared.play()
        toggleSelection()
    }

    @objc private func toggleSelection() {
        guard !isPerformingAction else { return }
        finishDrag()
        isSelectingVideos.toggle()
        selectedURLs.removeAll()
        for index in collectionView.indexPathsForSelectedItems ?? [] {
            collectionView.deselectItem(at: index, animated: false)
        }
        for case let cell as VideoCell in collectionView.visibleCells {
            cell.setSelectionMode(isSelectingVideos)
        }
        updateSelectionControls()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        finishDrag()
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === selectionPan else { return true }
        let velocity = selectionPan.velocity(in: collectionView)
        return isSelectingVideos && !isPerformingAction
            && abs(velocity.x) > abs(velocity.y)
            && collectionView.indexPathForItem(at: selectionPan.location(in: collectionView)) != nil
    }

    @objc private func dragSelection(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            guard let index = collectionView.indexPathForItem(at: gesture.location(in: collectionView))?.item else { return }
            ButtonHaptics.shared.play()
            dragAnchor = index
            selectionBeforeDrag = selectedURLs
            dragSelectsVideos = !selectedURLs.contains(videos[index].url)
            updateDragSelection()
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                self?.autoScrollSelection()
            }
            autoScrollTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        case .changed:
            updateDragSelection()
        case .ended:
            updateDragSelection()
            finishDrag()
        case .cancelled, .failed:
            if dragAnchor != nil {
                selectedURLs = selectionBeforeDrag
                restoreSelection()
                updateSelectionControls()
            }
            finishDrag()
        default:
            break
        }
    }

    private func updateDragSelection() {
        guard let anchor = dragAnchor, videos.indices.contains(anchor) else { return }
        let point = selectionPan.location(in: collectionView)
        let attributes = collectionView.collectionViewLayout.layoutAttributesForElements(in: collectionView.bounds)?
            .filter { $0.representedElementCategory == .cell }
        let closest = attributes?.min {
            hypot($0.center.x - point.x, $0.center.y - point.y)
                < hypot($1.center.x - point.x, $1.center.y - point.y)
        }
        guard let index = collectionView.indexPathForItem(at: point)?.item ?? closest?.indexPath.item,
              videos.indices.contains(index) else { return }
        let urls = Set(videos[min(anchor, index)...max(anchor, index)].map(\.url))
        let next = dragSelectsVideos ? selectionBeforeDrag.union(urls) : selectionBeforeDrag.subtracting(urls)
        guard next != selectedURLs else { return }
        let previous = selectedURLs
        selectedURLs = next
        for (item, video) in videos.enumerated() where previous.contains(video.url) != next.contains(video.url) {
            let path = IndexPath(item: item, section: 0)
            if next.contains(video.url) {
                collectionView.selectItem(at: path, animated: false, scrollPosition: [])
            } else {
                collectionView.deselectItem(at: path, animated: false)
            }
        }
        updateSelectionControls()
    }

    private func autoScrollSelection() {
        guard dragAnchor != nil else { return }
        let point = selectionPan.location(in: collectionView)
        let visible = collectionView.bounds.inset(by: collectionView.safeAreaInsets)
        let edge: CGFloat = min(60, visible.height / 3)
        guard edge > 0 else { return }
        var step: CGFloat = 0
        if point.y < visible.minY + edge {
            step = -min(1, max(0, (visible.minY + edge - point.y) / edge)) * 10
        } else if point.y > visible.maxY - edge {
            step = min(1, max(0, (point.y - visible.maxY + edge) / edge)) * 10
        }
        let minimum = -collectionView.adjustedContentInset.top
        let maximum = max(minimum, collectionView.contentSize.height - collectionView.bounds.height
                          + collectionView.adjustedContentInset.bottom)
        let offset = min(maximum, max(minimum, collectionView.contentOffset.y + step))
        guard offset != collectionView.contentOffset.y else { return }
        collectionView.contentOffset.y = offset
        updateDragSelection()
    }

    private func finishDrag() {
        autoScrollTimer?.invalidate()
        autoScrollTimer = nil
        dragAnchor = nil
        selectionBeforeDrag.removeAll()
    }

    private func restoreSelection() {
        for index in collectionView.indexPathsForSelectedItems ?? [] {
            collectionView.deselectItem(at: index, animated: false)
        }
        for (index, video) in videos.enumerated() where selectedURLs.contains(video.url) {
            collectionView.selectItem(at: IndexPath(item: index, section: 0), animated: false, scrollPosition: [])
        }
    }

    private func updateSelectionControls() {
        if !isPerformingAction {
            title = isSelectingVideos ? "Выбрано: \(selectedURLs.count)" : "Медиатека"
        }
        titleLabel.text = title
        closeButton.isEnabled = !isPerformingAction
        selectButton.configuration?.title = isSelectingVideos ? "Готово" : "Выбрать"
        selectButton.isEnabled = !isPerformingAction
        importButton.configuration?.title = isImporting ? "Импорт…" : "Импорт"
        importButton.isHidden = isSelectingVideos
        importButton.isEnabled = !isImporting && !isPerformingAction
        saveButton.isEnabled = !selectedURLs.isEmpty && !isPerformingAction
        deleteButton.isEnabled = !selectedURLs.isEmpty && !isPerformingAction
        footer.isHidden = !isSelectingVideos
        view.setNeedsLayout()
    }

    @objc private func importMedia() {
        guard !isImporting, !isPerformingAction else { return }
        ButtonHaptics.shared.play()
        let picker = DeviceMediaPickerController()
        picker.onImport = { [weak self] assets in self?.importAssets(assets) }
        showAppOverlay(picker)
    }

    private func showImportProgress(file: Int, total: Int, progress: Progress? = nil) {
        guard isImporting, file == importFileIndex else { return }
        let reportedFraction = progress?.fractionCompleted ?? 0
        let hasProgress = reportedFraction.isFinite && reportedFraction > 0
        let fraction = hasProgress ? min(1, reportedFraction) : 0
        let percent = Int(fraction * 100)
        importLabel.text = "Импорт \(file)/\(total)" + (hasProgress ? " · \(percent)%" : " · Ожидание…")
        importProgressBar.setProgress(Float((Double(file - 1) + fraction) / Double(total)), animated: true)
    }

    private func beginImportProgress(total: Int) {
        importFileIndex = 1
        importStatus.isHidden = false
        importSpinner.startAnimating()
        view.setNeedsLayout()
        showImportProgress(file: 1, total: total)
    }

    private func importAssets(_ results: [PHAsset]) {
        guard !results.isEmpty, !isImporting else { return }
        isImporting = true
        beginImportProgress(total: results.count)
        updateSelectionControls()
        importTask = Task { [weak self] in
            var failures = 0
            var firstError: String?
            for (index, result) in results.enumerated() {
                self?.importProgressObservation = nil
                self?.importFileIndex = index + 1
                self?.showImportProgress(file: index + 1, total: results.count)
                do {
                    try await VideoLibrary.importItem(from: result) { [weak self] progress in
                        DispatchQueue.main.async {
                            guard let self, self.isImporting, self.importFileIndex == index + 1 else { return }
                            self.importProgressObservation = progress.observe(\.fractionCompleted, options: [.initial, .new]) { [weak self] progress, _ in
                                DispatchQueue.main.async {
                                    self?.showImportProgress(file: index + 1, total: results.count, progress: progress)
                                }
                            }
                        }
                    }
                    NotificationCenter.default.post(name: VideoLibrary.didChange, object: nil)
                } catch {
                    failures += 1
                    if firstError == nil { firstError = error.localizedDescription }
                }
            }
            guard let self else { return }
            isImporting = false
            importProgressObservation = nil
            importSpinner.stopAnimating()
            importStatus.isHidden = true
            updateSelectionControls()
            if failures > 0 {
                showResult("Не удалось импортировать файлы (\(failures)).\n" + (firstError ?? ""))
            }
            importTask = nil
        }
    }

    @objc private func saveSelection() {
        guard !isPerformingAction, !selectedURLs.isEmpty else { return }
        ButtonHaptics.shared.play()
        let urls = videos.filter { selectedURLs.contains($0.url) }.map(\.url)
        isPerformingAction = true
        title = "Сохранение…"
        updateSelectionControls()
        actionTask = Task { [weak self] in
            do {
                try await VideoLibrary.exportToHiddenPhotos(urls)
                guard let self else { return }
                isPerformingAction = false
                toggleSelection()
                showResult("Сохранено в скрытый альбом Фото: \(urls.count)")
            } catch {
                guard let self else { return }
                isPerformingAction = false
                updateSelectionControls()
                showResult(error.localizedDescription)
            }
            self?.actionTask = nil
        }
    }

    @objc private func confirmDeletion() {
        guard !isPerformingAction, !selectedURLs.isEmpty else { return }
        ButtonHaptics.shared.play()
        let urls = videos.filter { selectedURLs.contains($0.url) }.map(\.url)
        let alert = AppAlertController(title: "Удалить файлы (\(urls.count))?",
            message: "Выбранные файлы будут удалены из приложения без возможности восстановления.",
            )
        alert.addAction(AppAlertAction(title: "Отмена", style: .cancel) { _ in
            ButtonHaptics.shared.play()
        })
        alert.addAction(AppAlertAction(title: "Удалить", style: .destructive) { [weak self] _ in
            ButtonHaptics.shared.play()
            self?.deleteSelection(urls)
        })
        showAppOverlay(alert)
    }

    private func deleteSelection(_ urls: [URL]) {
        isPerformingAction = true
        title = "Удаление…"
        updateSelectionControls()
        actionTask = Task { [weak self] in
            let failures = await Task.detached {
                var failures: [URL: String] = [:]
                for url in urls {
                    do { try FileManager.default.removeItem(at: url) }
                    catch { failures[url] = error.localizedDescription }
                }
                return failures
            }.value
            guard let self else { return }
            isPerformingAction = false
            if failures.isEmpty {
                toggleSelection()
            } else {
                selectedURLs = Set(failures.keys)
                updateSelectionControls()
                showResult("Не удалось удалить файлы (\(failures.count)).\n" +
                           (failures.values.first ?? ""))
            }
            NotificationCenter.default.post(name: VideoLibrary.didChange, object: nil)
            actionTask = nil
        }
    }

    private func showResult(_ text: String) {
        guard viewIfLoaded?.window != nil else { return }
        let alert = AppAlertController(title: nil, message: text)
        alert.addAction(AppAlertAction(title: "OK", style: .default) { _ in
            ButtonHaptics.shared.play()
        })
        showAppOverlay(alert)
    }

}

private final class VideoCell: UICollectionViewCell {
    private let thumbnail = UIImageView()
    private let caption = UILabel()
    private let checkmark = UIImageView()
    private var showsSelection = false

    override var isSelected: Bool {
        didSet { updateCheckmark() }
    }

    func setSelectionMode(_ enabled: Bool) {
        showsSelection = enabled
        updateCheckmark()
    }

    private func updateCheckmark() {
        checkmark.isHidden = !showsSelection
        let symbol = isSelected ? "checkmark.circle.fill" : "circle"
        let configuration = UIImage.SymbolConfiguration(paletteColors: isSelected ? [.white, .systemBlue] : [.white])
        checkmark.image = UIImage(systemName: symbol, withConfiguration: configuration)
        checkmark.backgroundColor = UIColor.black.withAlphaComponent(0.3)
        accessibilityTraits = isSelected && showsSelection ? [.button, .selected] : .button
        accessibilityValue = showsSelection ? (isSelected ? "Выбрано" : "Не выбрано") : nil
    }
    private var task: Task<Void, Never>?
    private var generator: AVAssetImageGenerator?

    override init(frame: CGRect) {
        super.init(frame: frame)
        thumbnail.contentMode = .scaleAspectFill
        thumbnail.clipsToBounds = true
        thumbnail.backgroundColor = .secondarySystemBackground
        caption.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        caption.textColor = .white
        caption.numberOfLines = 2
        caption.textAlignment = .right
        caption.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        thumbnail.translatesAutoresizingMaskIntoConstraints = false
        caption.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(thumbnail)
        contentView.addSubview(caption)
        checkmark.translatesAutoresizingMaskIntoConstraints = false
        checkmark.contentMode = .scaleAspectFit
        checkmark.layer.cornerRadius = 13
        checkmark.clipsToBounds = true
        contentView.addSubview(checkmark)
        NSLayoutConstraint.activate([
            checkmark.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            checkmark.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -6),
            checkmark.widthAnchor.constraint(equalToConstant: 26),
            checkmark.heightAnchor.constraint(equalToConstant: 26),
            thumbnail.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            thumbnail.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            thumbnail.topAnchor.constraint(equalTo: contentView.topAnchor),
            thumbnail.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            caption.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            caption.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            caption.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }

    override func prepareForReuse() {
        super.prepareForReuse()
        task?.cancel()
        generator?.cancelAllCGImageGeneration()
        thumbnail.image = nil
        caption.text = nil
        setSelectionMode(false)
    }

    func configure(_ video: SavedMedia, previewDimension: CGFloat) {
        task?.cancel()
        generator?.cancelAllCGImageGeneration()
        thumbnail.image = nil
        let date = video.date.formatted(.dateTime.day().month().year())
        caption.text = date
        accessibilityLabel = (video.isVideo ? "Видео, " : "Фото, ") + date
        guard video.isVideo else {
            generator = nil
            task = Task { [weak self] in
                let image = await Task.detached {
                    MediaImage.load(video.url, maximumDimension: previewDimension)
                }.value
                guard !Task.isCancelled else { return }
                self?.thumbnail.image = image
            }
            return
        }
        let asset = AVURLAsset(url: video.url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: previewDimension, height: previewDimension)
        self.generator = generator
        task = Task { [weak self] in
            do {
                let duration = try await asset.load(.duration).seconds
                guard !Task.isCancelled else { return }
                let seconds = duration.isFinite ? max(0, Int(duration)) : 0
                let text = seconds >= 3600
                    ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
                    : String(format: "%d:%02d", seconds / 60, seconds % 60)
                self?.caption.text = text + "\n" + date
                self?.accessibilityLabel = "Видео, " + date + ", " + text
                let frame = try await generator.image(at: .zero)
                guard !Task.isCancelled else { return }
                self?.thumbnail.image = UIImage(cgImage: frame.image)
            } catch {
                // Date and a placeholder remain available for files with no decodable thumbnail.
            }
        }
    }
}


private enum MediaImage {
    static func load(_ url: URL, maximumDimension: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumDimension,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}

private final class PhotoViewController: UIViewController, UIScrollViewDelegate {
    private let url: URL
    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private var imageTask: Task<Void, Never>?
    private var imageViewportSize: CGSize = .zero

    init(url: URL) {
        self.url = url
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
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        imageView.contentMode = .scaleAspectFit
        scrollView.addSubview(imageView)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)
        var config = UIButton.Configuration.glass()
        config.image = UIImage(systemName: "xmark")
        config.cornerStyle = .capsule
        let close = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            ButtonHaptics.shared.play()
            self?.closeAppOverlay()
        })
        close.accessibilityLabel = "Закрыть"
        close.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(close)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            close.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            close.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            close.widthAnchor.constraint(equalToConstant: 44),
            close.heightAnchor.constraint(equalToConstant: 44)
        ])
        imageTask = Task { [weak self, url] in
            let image = await Task.detached { MediaImage.load(url, maximumDimension: 4096) }.value
            guard !Task.isCancelled, let self else { return }
            if let image {
                imageView.image = image
                imageViewportSize = .zero
                view.setNeedsLayout()
                guard viewIfLoaded?.window != nil else { return }
                (UIApplication.shared.delegate as? AppDelegate)?.cameraController?.showLibraryPhotoOnTV(image)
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
        LayoutDiagnostics.view(view, label: "ImageViewer.root")
        LayoutDiagnostics.view(scrollView, label: "ImageViewer.scroll")
        LayoutDiagnostics.view(imageView, label: "ImageViewer.image")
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
        scrollView.contentOffset = CGPoint(x: -scrollView.contentInset.left, y: -scrollView.contentInset.top)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView.image == nil ? nil : imageView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerImage()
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
        imageTask?.cancel()
        (UIApplication.shared.delegate as? AppDelegate)?.cameraController?.clearLibraryMediaOnTV()
    }
}
