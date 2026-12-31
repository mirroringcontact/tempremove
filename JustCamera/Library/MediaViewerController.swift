import Access
import Editing
import MediaStorage
import UIKit

/// One viewer for photos and videos. The top bar stays still while only the media pages;
/// videos also get a progress bar at the bottom.
final class MediaViewerController: UIViewController, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }

    private enum Playback { case idle, starting, ready }

    private let initialItem: SavedMedia
    let profile: ProfileID
    let media: MediaStore
    private let display: ExternalDisplayService
    private let edits: EditService
    private weak var coordinator: AppCoordinator?
    /// The library's current list, read on every page turn so new and deleted files show up.
    private let items: () -> [SavedMedia]
    var removed: Set<URL> = []

    let pager = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal,
                                             options: [.interPageSpacing: 24])
    let topBar = MediaViewerTopBar()
    let progressBar = VideoProgressBar()
    let bottomBar = MediaViewerBottomBar()
    var chromeVisible = true
    /// nil until the first layout; true in portrait, where share, edit and delete sit in `bottomBar`.
    private var barsCompact: Bool?
    private var progressBottomMargin: NSLayoutConstraint?
    private var progressAboveBottomBar: NSLayoutConstraint?
    /// Frame of the grid cell for a file, in window coordinates. The swipe-down close shrinks the media into it.
    var sourceFrame: ((URL) -> CGRect?)?
    var isDismissDragging = false
    private var isMuted = true
    private var didActivate = false
    private var playback = Playback.idle
    private var playbackWaiters: [() -> Void] = []
    var actionTask: Task<Void, Never>?

    init(item: SavedMedia, profile: ProfileID, media: MediaStore, display: ExternalDisplayService,
         edits: EditService, coordinator: AppCoordinator?, items: @escaping () -> [SavedMedia]) {
        initialItem = item
        self.profile = profile
        self.media = media
        self.display = display
        self.edits = edits
        self.coordinator = coordinator
        self.items = items
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("Use init(item:profile:media:display:edits:coordinator:items:)") }

    var currentPage: MediaPageController? {
        pager.viewControllers?.first as? MediaPageController
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black
        pager.dataSource = self
        pager.delegate = self
        addChild(pager)
        pager.view.frame = view.bounds
        pager.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(pager.view)
        pager.didMove(toParent: self)
        pager.setViewControllers([makePage(for: initialItem)], direction: .forward, animated: false)
        topBar.show(date: initialItem.date)
        progressBar.isHidden = !initialItem.isVideo
        configureBars()
        installDismissGesture()
    }

    /// Reading `isTVAvailable` here makes UIKit run this again when a TV is attached or detached.
    override func updateProperties() {
        super.updateProperties()
        progressBar.setTVLayout(available: display.isTVAvailable, layout: display.videoLayout)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateBarLayout()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didActivate, let page = currentPage else { return }
        didActivate = true
        activate(page)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        stopPages()
        display.showCamera()
        endPlayback()
    }

    private func configureBars() {
        topBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topBar)
        view.addSubview(progressBar)
        view.addSubview(bottomBar)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(greaterThanOrEqualTo: guide.topAnchor, constant: 8),
            topBar.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            topBar.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            progressBar.bottomAnchor.constraint(lessThanOrEqualTo: guide.bottomAnchor, constant: -4),
            progressBar.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 40),
            progressBar.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -40),
            bottomBar.bottomAnchor.constraint(lessThanOrEqualTo: guide.bottomAnchor, constant: -4),
            bottomBar.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            bottomBar.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16)
        ])
        // Landscape keeps its 20 pt margins; in portrait the safe area pushes the bars clear of the island and home bar.
        let topMargin = topBar.topAnchor.constraint(equalTo: view.topAnchor, constant: 20)
        let bottomMargin = progressBar.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -20)
        let bottomBarMargin = bottomBar.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -20)
        topMargin.priority = .defaultHigh
        bottomMargin.priority = .defaultHigh
        bottomBarMargin.priority = .defaultHigh
        NSLayoutConstraint.activate([topMargin, bottomMargin, bottomBarMargin])
        progressBottomMargin = bottomMargin
        progressAboveBottomBar = progressBar.bottomAnchor.constraint(equalTo: bottomBar.topAnchor, constant: -12)
        updateBarLayout()
        topBar.backButton.addAction(UIAction { [weak self] _ in self?.close() }, for: .touchUpInside)
        topBar.shareButton.addAction(UIAction { [weak self] _ in self?.share() }, for: .touchUpInside)
        topBar.moreButton.menu = moreMenu()
        topBar.editButton.addAction(UIAction { [weak self] _ in self?.edit() }, for: .touchUpInside)
        topBar.infoButton.addAction(UIAction { [weak self] _ in self?.showInfo() }, for: .touchUpInside)
        topBar.rotateButton.addAction(UIAction { [weak self] _ in
            ButtonHaptics.shared.play()
            self?.currentPage?.rotate()
        }, for: .touchUpInside)
        topBar.deleteButton.addAction(UIAction { [weak self] _ in self?.confirmDeletion(from: self?.topBar.deleteButton) }, for: .touchUpInside)
        bottomBar.shareButton.addAction(UIAction { [weak self] _ in self?.share() }, for: .touchUpInside)
        bottomBar.editButton.addAction(UIAction { [weak self] _ in self?.edit() }, for: .touchUpInside)
        bottomBar.infoButton.addAction(UIAction { [weak self] _ in self?.showInfo() }, for: .touchUpInside)
        bottomBar.rotateButton.addAction(UIAction { [weak self] _ in
            ButtonHaptics.shared.play()
            self?.currentPage?.rotate()
        }, for: .touchUpInside)
        bottomBar.deleteButton.addAction(UIAction { [weak self] _ in self?.confirmDeletion(from: self?.bottomBar.deleteButton) }, for: .touchUpInside)
        progressBar.onPlayPause = { [weak self] in self?.togglePlay() }
        progressBar.onMute = { [weak self] in self?.toggleMute() }
        progressBar.onTVLayout = { [weak self] in self?.toggleTVLayout() }
    }

    /// Portrait: back, date and "…" on top, share / rotate, info, edit / delete at the bottom, the video bar above them.
    /// Landscape: everything in the top row. Runs on every layout pass, changes only on a switch.
    private func updateBarLayout() {
        let compact = view.bounds.width < 600
        guard compact != barsCompact else { return }
        barsCompact = compact
        topBar.setCompact(compact)
        bottomBar.isHidden = !compact
        if compact {
            progressBottomMargin?.isActive = false
            progressAboveBottomBar?.isActive = true
        } else {
            progressAboveBottomBar?.isActive = false
            progressBottomMargin?.isActive = true
        }
    }

    // MARK: Pages

    func makePage(for item: SavedMedia) -> MediaPageController {
        let page = MediaPageController(item: item)
        page.onTap = { [weak self] in self?.setChrome(visible: !(self?.chromeVisible ?? true)) }
        return page
    }

    func neighbor(of url: URL, delta: Int) -> SavedMedia? {
        let list = items().filter { !removed.contains($0.url) }
        guard let index = list.firstIndex(where: { $0.url == url }) else { return nil }
        let target = index + delta
        return list.indices.contains(target) ? list[target] : nil
    }

    func pageViewController(_ pageViewController: UIPageViewController,
                            viewControllerBefore viewController: UIViewController) -> UIViewController? {
        guard let page = viewController as? MediaPageController,
              let item = neighbor(of: page.url, delta: -1) else { return nil }
        return makePage(for: item)
    }

    func pageViewController(_ pageViewController: UIPageViewController,
                            viewControllerAfter viewController: UIViewController) -> UIViewController? {
        guard let page = viewController as? MediaPageController,
              let item = neighbor(of: page.url, delta: 1) else { return nil }
        return makePage(for: item)
    }

    func pageViewController(_ pageViewController: UIPageViewController, didFinishAnimating finished: Bool,
                            previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
        guard completed, let page = currentPage else { return }
        ButtonHaptics.shared.play()
        activate(page)
    }

    /// Makes `page` the one on screen: bars, TV and playback follow it.
    func activate(_ page: MediaPageController) {
        refreshMoreMenu()
        for case let other as MediaPageController in pager.children where other !== page {
            other.deactivate()
        }
        topBar.show(date: page.date)
        progressBar.isHidden = !page.isVideo
        progressBar.bind(to: page.player)
        setNeedsUpdateProperties()
        page.display = display
        guard page.isVideo else { return }
        withPlayback { [weak self, weak page] in
            guard let self, let page, page === currentPage else { return }
            let player = page.preparePlayer(muted: isMuted)
            progressBar.bind(to: player)
            player.play()
        }
    }

    private func stopPages() {
        for case let page as MediaPageController in pager.children {
            page.deactivate()
        }
    }

    /// An edit replaced these originals. Pages showing one of them reload from the new file.
    func handleReplacedFiles(_ replaced: [URL: URL]) {
        for case let page as MediaPageController in pager.children {
            if let updated = replaced[page.url] { page.reload(from: updated) }
        }
    }

    // MARK: Playback

    /// Runs `action` once the camera has given up the audio session for library playback.
    private func withPlayback(_ action: @escaping () -> Void) {
        switch playback {
        case .ready:
            action()
        case .starting:
            playbackWaiters.append(action)
        case .idle:
            guard let coordinator else { return }
            playback = .starting
            playbackWaiters.append(action)
            coordinator.beginLibraryPlayback { [weak self] error in
                guard let self, playback == .starting else { return }
                let waiters = playbackWaiters
                playbackWaiters = []
                if let error {
                    playback = .idle
                    showResult(error.localizedDescription)
                    return
                }
                playback = .ready
                waiters.forEach { $0() }
            }
        }
    }

    private func endPlayback() {
        guard playback != .idle else { return }
        playback = .idle
        playbackWaiters = []
        coordinator?.endLibraryPlayback()
    }

    private func togglePlay() {
        guard let player = currentPage?.player else { return }
        ButtonHaptics.shared.play()
        if player.rate == 0 { player.play() } else { player.pause() }
    }

    private func toggleMute() {
        ButtonHaptics.shared.play()
        isMuted.toggle()
        currentPage?.player?.isMuted = isMuted
        progressBar.setMuted(isMuted)
    }

    private func toggleTVLayout() {
        ButtonHaptics.shared.play()
        display.cycleVideoLayout()
        setNeedsUpdateProperties()
    }

    private func setChrome(visible: Bool) {
        chromeVisible = visible
        UIView.animate(withDuration: 0.2) {
            self.topBar.alpha = visible ? 1 : 0
            self.progressBar.alpha = visible ? 1 : 0
            self.bottomBar.alpha = visible ? 1 : 0
        }
        topBar.isUserInteractionEnabled = visible
        progressBar.isUserInteractionEnabled = visible
        bottomBar.isUserInteractionEnabled = visible
    }

    // MARK: Actions

    private func close() {
        ButtonHaptics.shared.play()
        closeAppOverlay()
    }

    private func moreMenu() -> UIMenu {
        UIMenu(children: [
            UIAction(title: "Сохранить в скрытое", image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
                self?.saveToHiddenAlbum()
            },
            UIAction(title: "Заменить файл другим", image: UIImage(systemName: "arrow.triangle.2.circlepath")) { [weak self] _ in
                self?.replaceFromPhotos()
            },
            UIAction(title: "Выбрать аватарку", image: UIImage(systemName: "photo.badge.checkmark"),
                     attributes: currentPage?.isVideo == false ? .hidden : []) { [weak self] _ in
                self?.chooseCover()
            }
        ])
    }

    /// The menu is built once, so the cover item is hidden for photos when the menu opens.
    func refreshMoreMenu() {
        topBar.moreButton.menu = moreMenu()
    }

    private func chooseCover() {
        guard actionTask == nil, presentedViewController == nil, let page = currentPage, page.isVideo else { return }
        ButtonHaptics.shared.play()
        page.player?.pause()
        let url = page.url
        let media = media
        let profile = profile
        let picker = VideoCoverPickerController(url: url) { [weak self] image in
            do {
                try media.setCover(image, for: url, profile: profile)
            } catch {
                self?.showResult(error.localizedDescription)
            }
        }
        present(picker, animated: true)
    }

    private func share() {
        guard presentedViewController == nil, let page = currentPage else { return }
        ButtonHaptics.shared.play()
        let sheet = UIActivityViewController(activityItems: [page.url], applicationActivities: nil)
        let source = barsCompact == true ? bottomBar.shareButton : topBar.shareButton
        sheet.popoverPresentationController?.sourceView = source
        sheet.popoverPresentationController?.sourceRect = source.bounds
        present(sheet, animated: true)
    }

    private func saveToHiddenAlbum() {
        guard actionTask == nil, let page = currentPage else { return }
        ButtonHaptics.shared.play()
        let url = page.url
        showAppOverlay(HiddenAlbumConfirmation.make(fileCount: 1, isVideo: page.isVideo, source: topBar.moreButton) { [weak self] in
            self?.save(toHiddenAlbum: url)
        })
    }

    private func save(toHiddenAlbum url: URL) {
        guard actionTask == nil else { return }
        actionTask = Task { [weak self, media] in
            let text: String
            do {
                try await media.exportToHiddenPhotos([url])
                text = "Сохранено в скрытый альбом Фото"
            } catch {
                text = error.localizedDescription
            }
            guard let self, !Task.isCancelled else { return }
            actionTask = nil
            showResult(text)
        }
    }

    private func showInfo() {
        guard let page = currentPage else { return }
        ButtonHaptics.shared.play()
        let url = page.url
        let isVideo = page.isVideo
        Task { [weak self] in
            let info = await MediaFileInfo.load(url, isVideo: isVideo)
            guard let self, currentPage?.url == url else { return }
            let alert = AppAlertController(title: "Информация", message: info.lines.joined(separator: "\n"))
            alert.addAction(AppAlertAction(title: "OK", style: .default) { _ in
                ButtonHaptics.shared.play()
            })
            showAppOverlay(alert)
        }
    }

    private func edit() {
        guard let page = currentPage else { return }
        ButtonHaptics.shared.play()
        page.player?.pause()
        let editor: UIViewController = page.isVideo
            ? VideoEditorViewController(url: page.url, media: media, edits: edits)
            : PhotoEditorViewController(url: page.url, media: media, edits: edits)
        showAppOverlay(editor)
    }

    private func confirmDeletion(from source: UIView?) {
        guard actionTask == nil, let page = currentPage else { return }
        ButtonHaptics.shared.play()
        let url = page.url
        // Neighbours are taken now: once the file is gone the library's list no longer has it.
        let after = neighbor(of: url, delta: 1)
        let before = neighbor(of: url, delta: -1)
        let alert = AppAlertController(title: nil,
                                       message: (page.isVideo ? "Это видео" : "Это фото")
                                           + " будет удалено из приложения без возможности восстановления.")
        alert.sourceView = source
        alert.addAction(AppAlertAction(title: "Отмена", style: .cancel) { _ in
            ButtonHaptics.shared.play()
        })
        alert.addAction(AppAlertAction(title: page.isVideo ? "Удалить видео" : "Удалить фото", style: .destructive) { [weak self] _ in
            ButtonHaptics.shared.play()
            self?.delete(url, after: after, before: before)
        })
        showAppOverlay(alert)
    }

    private func delete(_ url: URL, after: SavedMedia?, before: SavedMedia?) {
        let media = media
        let profile = profile
        actionTask = Task { [weak self] in
            let failures = await Task.detached { media.delete([url], from: profile) }.value
            guard let self, !Task.isCancelled else { return }
            actionTask = nil
            if let reason = failures[url] {
                showResult("Не удалось удалить файл.\n" + reason)
                return
            }
            removed.insert(url)
            guard currentPage?.url == url else { return }
            guard let next = after ?? before else {
                closeAppOverlay()
                return
            }
            currentPage?.deactivate()
            let page = makePage(for: next)
            pager.setViewControllers([page], direction: after != nil ? .forward : .reverse, animated: true)
            activate(page)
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

extension MediaViewerController: PendingWorkCancelling {
    func cancelPendingWork() {
        actionTask?.cancel()
        actionTask = nil
        stopPages()
    }
}
