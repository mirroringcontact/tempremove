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
    let edits: EditService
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
    let shareButton = UIButton()
    let deleteButton = UIButton()
    let topShade = UIView()
    let shadeGradient = CAGradientLayer()
    var lastGridWidth: CGFloat = 0
    /// Files, selection mode and selection. The grid and the pager read it; only `applyItems` replaces the list.
    var model = LibraryGridModel()
    var videos: [SavedMedia] { model.items }
    /// Files whose content an edit replaced; their cells reload with the next list.
    var pendingRefresh: Set<URL> = []
    var actionStatus: String?
    var loadingTask: Task<Void, Never>?
    var isApplyingItems = false
    var pendingItems: [SavedMedia]?
    var loopingPlayer: AVPlayer?
    /// The file the viewer or player shows. Paging steps from it by identity, not position.
    var playbackURL: URL?
    var keepPlaybackURL = false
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
    lazy var selectionLongPress = UILongPressGestureRecognizer(target: self, action: #selector(longPressCell(_:)))

    init(profile: ProfileID, media: MediaStore, display: ExternalDisplayService, edits: EditService) {
        self.profile = profile
        self.media = media
        self.display = display
        self.edits = edits
        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 2
        layout.minimumLineSpacing = 2
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("Use init(profile:media:display:edits:)") }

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
        selectionLongPress.minimumPressDuration = 0.45
        collectionView.addGestureRecognizer(selectionLongPress)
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
                guard let self else { return }
                if !change.replaced.isEmpty { handleReplacedFiles(change.replaced) }
                reloadVideos()
            }
        }
        reloadVideos()
    }

    @objc func closeLibrary() {
        guard !isPerformingAction else { return }
        ButtonHaptics.shared.play()
        stopVideoPlayback()
        onClose?()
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
        let refreshed = pendingRefresh
        pendingRefresh.removeAll()
        let (next, update) = model.applying(items, refreshed: refreshed)
        message.text = items.isEmpty ? "Сохранённых фото и видео пока нет" : nil
        guard update.changesList else {
            model = next
            if !update.reloads.isEmpty {
                collectionView.reloadItems(at: update.reloads.map { IndexPath(item: $0, section: 0) })
                restoreSelection()
            }
            updateSelectionControls()
            return
        }
        finishDrag()
        selectionPan.isEnabled = false
        selectionPan.isEnabled = true
        collectionView.layoutIfNeeded()
        isApplyingItems = true
        collectionView.performBatchUpdates {
            self.model = next
            self.collectionView.deleteItems(at: update.deletions.map { IndexPath(item: $0, section: 0) })
            self.collectionView.insertItems(at: update.insertions.map { IndexPath(item: $0, section: 0) })
        } completion: { [weak self] _ in
            guard let self else { return }
            isApplyingItems = false
            if !update.reloads.isEmpty {
                collectionView.reloadItems(at: update.reloads.map { IndexPath(item: $0, section: 0) })
            }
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
        cell.setSelectionMode(model.isSelecting)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell,
                                 forItemAt indexPath: IndexPath) {
        guard let cell = cell as? VideoCell else { return }
        guard videos.indices.contains(indexPath.item) else { return }
        cell.setSelectionMode(model.isSelecting)
        if model.isSelecting && model.selection.contains(videos[indexPath.item].url) {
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
        if model.isSelecting {
            model.select(videos[indexPath.item].url)
            updateSelectionControls()
        } else {
            collectionView.deselectItem(at: indexPath, animated: false)
            let item = videos[indexPath.item]
            if item.isVideo {
                presentVideo(item)
            } else {
                presentPhoto(item.url)
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, didDeselectItemAt indexPath: IndexPath) {
        ButtonHaptics.shared.play()
        model.deselect(videos[indexPath.item].url)
        updateSelectionControls()
    }

    deinit {
        changesTask?.cancel()
        if let playbackEndObserver {
            NotificationCenter.default.removeObserver(playbackEndObserver)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        finishDrag()
    }

}
