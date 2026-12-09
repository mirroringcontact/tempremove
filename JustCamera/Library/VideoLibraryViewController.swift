import AVFoundation
import AVKit
import Photos
import PhotosUI
import UIKit

final class VideoLibraryViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UIGestureRecognizerDelegate, PHPickerViewControllerDelegate {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }
    var onClose: (() -> Void)?
    /// The profile this library shows. Fixed for the controller's lifetime.
    let profile: ProfileID
    let media: MediaStore
    let display: ExternalDisplayService
    var changesTask: Task<Void, Never>?
    let collectionView: UICollectionView
    let header = UIStackView()
    let footer = UIStackView()

    let closeButton = UIButton()
    let titleLabel = UILabel()
    let subtitleLabel = UILabel()
    let importButton = UIButton()
    let selectButton = UIButton()
    let saveButton = UIButton()
    let deleteButton = UIButton()
    let topShade = UIView()
    let shadeGradient = CAGradientLayer()
    var lastGridWidth: CGFloat = 0
    var videos: [SavedMedia] = []
    var libraryByteCount: Int64 = 0
    var actionStatus: String?
    var loadingTask: Task<Void, Never>?
    var isApplyingItems = false
    var pendingItems: [SavedMedia]?
    var loopingPlayer: AVPlayer?
    var playbackIndex: Int?
    var keepPlaybackIndex = false
    var isPaging = false
    var pageLoadID = 0
    var pagePan: UIPanGestureRecognizer?
    var pagePreview: UIImageView?
    var pagePreviewDelta = 0
    var pageBackdrop: UIView?
    var pagePreviewObservation: NSKeyValueObservation?
    var pagePreviewTimeout: DispatchWorkItem?
    weak var videoViewer: LibraryPlayerViewController?
    weak var photoViewer: PhotoViewController?
    weak var playbackCoordinator: AppCoordinator?
    /// Set by the coordinator that shows this library.
    weak var appCoordinator: AppCoordinator?
    var playbackEndObserver: NSObjectProtocol?
    let message = UILabel()
    var isSelectingVideos = false
    var selectedURLs: Set<URL> = []
    var isPerformingAction = false
    var actionTask: Task<Void, Never>?
    var importTask: Task<Void, Never>?
    var isImporting = false
    var importProgressObservation: NSKeyValueObservation?
    var importFileIndex = 0
    var shownImportKey = ""
    var dragAnchor: Int?
    var selectionBeforeDrag: Set<URL> = []
    var dragSelectsVideos = true
    var autoScrollTimer: Timer?
    lazy var selectionPan = UIPanGestureRecognizer(target: self, action: #selector(dragSelection(_:)))

    init(profile: ProfileID, media: MediaStore, display: ExternalDisplayService) {
        self.profile = profile
        self.media = media
        self.display = display
        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 2
        layout.minimumLineSpacing = 2
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("Use init(profile:media:display:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.automaticallyAdjustsScrollIndicatorInsets = false
        collectionView.showsVerticalScrollIndicator = true
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.indicatorStyle = .white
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
        collectionView.backgroundColor = .black
        collectionView.register(VideoCell.self, forCellWithReuseIdentifier: "Video")
        message.textAlignment = .center
        message.numberOfLines = 0
        message.textColor = .secondaryLabel
        collectionView.backgroundView = message
        let profile = profile
        let changes = media.changes()
        changesTask = Task { [weak self] in
            for await change in changes where change.profile == profile {
                self?.reloadVideos()
            }
        }
        reloadVideos()
    }

    func setupPanels() {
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
        configure(closeButton, symbol: "chevron.backward", action: #selector(closeLibrary))
        closeButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        closeButton.accessibilityLabel = "Назад"
        configure(importButton, symbol: "photo.badge.plus", action: #selector(importMedia))
        importButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        importButton.accessibilityLabel = "Импорт"
        configure(selectButton, title: "Выбрать", action: #selector(selectionButtonClicked))
        configure(saveButton, title: "Сохранить в 'скрытое'", action: #selector(saveSelection))
        configure(deleteButton, symbol: "trash", action: #selector(confirmDeletion))
        deleteButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        deleteButton.configuration?.baseForegroundColor = .systemRed
        deleteButton.accessibilityLabel = "Удалить выбранные файлы"

        titleLabel.text = "Медиатека"
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.textAlignment = .left
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        subtitleLabel.font = .systemFont(ofSize: 13, weight: .regular)
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.accessibilityTraits = .updatesFrequently
        let titles = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        titles.axis = .vertical
        titles.alignment = .leading
        titles.spacing = 0
        titles.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        shadeGradient.colors = [UIColor.black.withAlphaComponent(0.9).cgColor, UIColor.clear.cgColor]
        topShade.layer.addSublayer(shadeGradient)
        topShade.isUserInteractionEnabled = false
        view.addSubview(topShade)
        header.axis = .vertical
        header.addArrangedSubview(titles)
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        selectButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(closeButton)
        view.addSubview(selectButton)
        importButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(importButton)
        footer.spacing = 12
        footer.alignment = .center
        footer.addArrangedSubview(saveButton)
        footer.addArrangedSubview(UIView())
        footer.addArrangedSubview(deleteButton)
        footer.isHidden = true
        footer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(footer)
        NSLayoutConstraint.activate([
            closeButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            closeButton.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            header.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            header.leadingAnchor.constraint(equalTo: closeButton.trailingAnchor, constant: 10),
            header.trailingAnchor.constraint(lessThanOrEqualTo: selectButton.leadingAnchor, constant: -12),
            selectButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            selectButton.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            importButton.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            importButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
            footer.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            footer.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            footer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
            footer.heightAnchor.constraint(equalToConstant: 44)
        ])
        refreshSubtitle()
    }

    @objc func closeLibrary() {
        guard !isPerformingAction else { return }
        ButtonHaptics.shared.play()
        stopVideoPlayback()
        onClose?()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let oldTop = collectionView.contentInset.top
        let wasAtTop = abs(collectionView.contentOffset.y + oldTop) < 1
        let top = header.frame.maxY + 8
        let chrome = footer.isHidden ? importButton.frame.minY : footer.frame.minY
        let bottom = view.bounds.height - chrome + 12
        let insets = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
        if collectionView.contentInset != insets {
            let delta = insets.top - oldTop
            collectionView.contentInset = insets
            if wasAtTop {
                collectionView.contentOffset.y = -top
            } else if delta != 0 {
                collectionView.contentOffset.y += delta
            }
        }
        collectionView.scrollIndicatorInsets = UIEdgeInsets(
            top: header.frame.maxY,
            left: 0,
            bottom: view.safeAreaInsets.bottom,
            right: 0
        )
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
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateHeaderShade()
    }

    func updateHeaderShade() {
        let distance = max(0, collectionView.contentOffset.y + collectionView.contentInset.top)
        topShade.alpha = 0.35 + min(1, distance / 60) * 0.65
    }

    @objc func reloadVideos() {
        loadingTask?.cancel()
        let profile = profile
        let media = media
        loadingTask = Task { [weak self] in
            do {
                let items = try await Task.detached { try media.items(in: profile) }.value
                guard !Task.isCancelled, let self else { return }
                applyItems(items)
            } catch {
                guard !Task.isCancelled else { return }
                self?.message.text = "Не удалось открыть библиотеку.\n" + error.localizedDescription
            }
        }
    }

    func applyItems(_ items: [SavedMedia]) {
        guard !isApplyingItems else {
            // Keep the latest library state while the previous insertion is animating.
            pendingItems = items
            return
        }
        let difference = items.map(\.url).difference(from: videos.map(\.url))
        libraryByteCount = items.reduce(0) { $0 + $1.byteCount }
        message.text = items.isEmpty ? "Сохранённых фото и видео пока нет" : nil
        guard !difference.isEmpty else {
            videos = items
            updateSelectionControls()
            return
        }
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
        collectionView.layoutIfNeeded()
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
        let previewDimension = max(1, ceil(cellWidth * traitCollection.displayScale))
        let item = videos[indexPath.item]
        cell.configure(item, previewDimension: previewDimension)
        cell.setSelectionMode(isSelectingVideos)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell,
                                 forItemAt indexPath: IndexPath) {
        guard let cell = cell as? VideoCell else { return }
        guard videos.indices.contains(indexPath.item) else { return }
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
                presentVideo(item, at: indexPath.item)
            } else {
                presentPhoto(item.url, at: indexPath.item)
            }
        }
    }

    func presentPhoto(_ url: URL, at index: Int) {
        playbackIndex = index
        let controller = PhotoViewController(url: url)
        controller.media = media
        controller.display = display
        photoViewer = controller
        showAppOverlay(controller)
        attachPaging(to: controller.view)
    }

    func presentVideo(_ video: SavedMedia, at index: Int) {
        guard loopingPlayer == nil,
              let camera = appCoordinator else { return }
        playbackCoordinator = camera
        playbackIndex = index
        let controller = LibraryPlayerViewController()
        controller.media = media
        controller.display = display
        videoViewer = controller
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
        controller.videoGravity = .resizeAspect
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
                return
            }
            self.attachPaging(to: controller.view)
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

    func stopVideoPlayback() {
        loopingPlayer?.pause()
        loopingPlayer = nil
        videoViewer = nil
        if let playbackEndObserver {
            NotificationCenter.default.removeObserver(playbackEndObserver)
            self.playbackEndObserver = nil
        }
        playbackCoordinator?.endLibraryPlayback()
        playbackCoordinator = nil
        guard !keepPlaybackIndex else { return }
        playbackIndex = nil
        isPaging = false
    }

    /// Called when the app locks: the library is about to be removed, so nothing it started may keep running.
    func cancelPendingWork() {
        loadingTask?.cancel()
        actionTask?.cancel()
        importTask?.cancel()
        changesTask?.cancel()
        if presentedViewController is ImportPhotoPickerHost {
            (UIApplication.shared.delegate as? AppDelegate)?.setPortraitAllowed(false)
        }
        stopVideoPlayback()
    }

    deinit {
        changesTask?.cancel()
        if let playbackEndObserver {
            NotificationCenter.default.removeObserver(playbackEndObserver)
        }
    }

    @objc func selectionButtonClicked() {
        ButtonHaptics.shared.play()
        toggleSelection()
    }

    @objc func toggleSelection() {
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
        if gestureRecognizer === pagePan, let host = pagePan?.view {
            guard !isPaging, isReadyToPage(host) else { return false }
            let velocity = pagePan?.velocity(in: host.superview) ?? .zero
            guard abs(velocity.x) > abs(velocity.y) * 1.2 else { return false }
            if host === videoViewer?.view {
                let transportTop = host.bounds.height - host.safeAreaInsets.bottom - 72
                if (pagePan?.location(in: host).y ?? 0) >= transportTop { return false }
            }
            return true
        }
        guard gestureRecognizer === selectionPan else { return true }
        let velocity = selectionPan.velocity(in: collectionView)
        return isSelectingVideos && !isPerformingAction
            && abs(velocity.x) > abs(velocity.y)
            && collectionView.indexPathForItem(at: selectionPan.location(in: collectionView)) != nil
    }

    @objc func dragSelection(_ gesture: UIPanGestureRecognizer) {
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

    func updateDragSelection() {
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

    func autoScrollSelection() {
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

    func finishDrag() {
        autoScrollTimer?.invalidate()
        autoScrollTimer = nil
        dragAnchor = nil
        selectionBeforeDrag.removeAll()
    }

    func restoreSelection() {
        for index in collectionView.indexPathsForSelectedItems ?? [] {
            collectionView.deselectItem(at: index, animated: false)
        }
        for (index, video) in videos.enumerated() where selectedURLs.contains(video.url) {
            collectionView.selectItem(at: IndexPath(item: index, section: 0), animated: false, scrollPosition: [])
        }
    }

    func refreshSubtitle() {
        if let actionStatus {
            subtitleLabel.text = actionStatus
            return
        }
        if isImporting {
            if subtitleLabel.text?.hasPrefix("Импорт") != true {
                subtitleLabel.text = "Импорт…"
            }
            return
        }
        let count = videos.count
        subtitleLabel.text = "\(count) \(Self.filesWord(count)), \(Self.sizeText(libraryByteCount))"
    }

    nonisolated static func filesWord(_ count: Int) -> String {
        let tail = count % 100
        if tail >= 11 && tail <= 14 { return "файлов" }
        switch count % 10 {
        case 1: return "файл"
        case 2, 3, 4: return "файла"
        default: return "файлов"
        }
    }

    nonisolated static func sizeText(_ bytes: Int64) -> String {
        let gigabytes = Double(bytes) / 1_000_000_000
        if gigabytes >= 1 {
            return "\(Int(gigabytes.rounded()))гб"
        }
        return "\(Int((Double(bytes) / 1_000_000).rounded()))мб"
    }

    func updateSelectionControls() {
        if !isPerformingAction {
            titleLabel.text = isSelectingVideos ? "Выбрано: \(selectedURLs.count)" : "Медиатека"
        }
        refreshSubtitle()
        closeButton.isEnabled = !isPerformingAction
        selectButton.configuration?.title = isSelectingVideos ? "Готово" : "Выбрать"
        selectButton.isEnabled = !isPerformingAction
        importButton.isHidden = isSelectingVideos
        importButton.isEnabled = !isImporting && !isPerformingAction
        saveButton.isEnabled = !selectedURLs.isEmpty && !isPerformingAction
        deleteButton.isEnabled = !selectedURLs.isEmpty && !isPerformingAction
        footer.isHidden = !isSelectingVideos
        view.setNeedsLayout()
    }

    @objc func importMedia() {
        guard !isImporting, !isPerformingAction else { return }
        ButtonHaptics.shared.play()
        presentPhotoPicker(selectionLimit: 0)
    }

    @objc func saveSelection() {
        guard !isPerformingAction, !selectedURLs.isEmpty else { return }
        ButtonHaptics.shared.play()
        let urls = videos.filter { selectedURLs.contains($0.url) }.map(\.url)
        isPerformingAction = true
        actionStatus = "Сохранение…"
        updateSelectionControls()
        actionTask = Task { [weak self, media] in
            do {
                try await media.exportToHiddenPhotos(urls)
                guard let self else { return }
                isPerformingAction = false
                actionStatus = nil
                toggleSelection()
                showResult("Сохранено в скрытый альбом Фото: \(urls.count)")
            } catch {
                guard let self else { return }
                isPerformingAction = false
                actionStatus = nil
                updateSelectionControls()
                showResult(error.localizedDescription)
            }
            self?.actionTask = nil
        }
    }

    @objc func confirmDeletion() {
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

    func deleteSelection(_ urls: [URL]) {
        isPerformingAction = true
        actionStatus = "Удаление…"
        updateSelectionControls()
        let media = media
        let profile = profile
        actionTask = Task { [weak self] in
            let failures = await Task.detached {
                media.delete(urls, from: profile)
            }.value
            guard let self else { return }
            isPerformingAction = false
            actionStatus = nil
            if failures.isEmpty {
                toggleSelection()
            } else {
                selectedURLs = Set(failures.keys)
                updateSelectionControls()
                showResult("Не удалось удалить файлы (\(failures.count)).\n" +
                           (failures.values.first ?? ""))
            }
            actionTask = nil
        }
    }

    func showResult(_ text: String) {
        guard viewIfLoaded?.window != nil else { return }
        let alert = AppAlertController(title: nil, message: text)
        alert.addAction(AppAlertAction(title: "OK", style: .default) { _ in
            ButtonHaptics.shared.play()
        })
        showAppOverlay(alert)
    }

}
