import UIKit
import AVFoundation
import AVKit
import Photos
import PhotosUI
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

    static func importItem(from provider: NSItemProvider,
                           reportProgress: @escaping @Sendable (Progress) -> Void) async throws {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        guard let type = types.first(where: { $0.conforms(to: .movie) })
            ?? types.first(where: { $0.conforms(to: .image) }) else {
            throw CocoaError(.fileReadUnknown)
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let progress = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { source, error in
                do {
                    guard let source else { throw error ?? CocoaError(.fileReadUnknown) }
                    let sourceType = UTType(filenameExtension: source.pathExtension)
                    let ext = sourceType?.conforms(to: type) == true
                        ? source.pathExtension : (type.preferredFilenameExtension ?? source.pathExtension)
                    let filename = UUID().uuidString + "." + ext
                    let staging = try directory("RecordingStaging").appendingPathComponent(filename)
                    let destination = try directory("Videos").appendingPathComponent(filename)
                    defer { try? FileManager.default.removeItem(at: staging) }
                    // The provider owns source and removes it after this callback returns.
                    try FileManager.default.copyItem(at: source, to: staging)
                    try FileManager.default.moveItem(at: staging, to: destination)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            reportProgress(progress)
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

final class VideoLibraryViewController: UICollectionViewController, UICollectionViewDelegateFlowLayout, UIGestureRecognizerDelegate, PHPickerViewControllerDelegate {
    private var videos: [SavedMedia] = []
    private var loadingTask: Task<Void, Never>?
    private var isApplyingItems = false
    private var pendingItems: [SavedMedia]?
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
        super.init(collectionViewLayout: layout)
    }

    required init?(coder: NSCoder) { fatalError("Use init()") }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        navigationController?.overrideUserInterfaceStyle = .dark
        navigationItem.largeTitleDisplayMode = .always
        navigationController?.navigationBar.prefersLargeTitles = true
        let appearance = UINavigationBarAppearance()
        appearance.configureWithDefaultBackground()
        appearance.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterialDark)
        appearance.backgroundColor = UIColor.black.withAlphaComponent(0.25)
        navigationItem.standardAppearance = appearance
        navigationItem.compactAppearance = appearance
        let edgeAppearance = UINavigationBarAppearance()
        edgeAppearance.configureWithTransparentBackground()
        navigationItem.scrollEdgeAppearance = edgeAppearance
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

    override func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        videos.count
    }

    override func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "Video", for: indexPath) as! VideoCell
        let width = collectionView.bounds.inset(by: collectionView.adjustedContentInset).width
        let cellWidth = floor((width - 8) / 5)
        let previewDimension = min(2048, max(1024, ceil(cellWidth * traitCollection.displayScale * 2)))
        cell.configure(videos[indexPath.item], previewDimension: previewDimension)
        cell.setSelectionMode(isSelectingVideos)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        let width = collectionView.bounds.inset(by: collectionView.adjustedContentInset).width
        let side = floor((width - 8) / 5)
        return CGSize(width: side, height: side)
    }

    override func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        !isPerformingAction
    }

    override func collectionView(_ collectionView: UICollectionView, shouldDeselectItemAt indexPath: IndexPath) -> Bool {
        !isPerformingAction
    }

    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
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
                present(PhotoViewController(url: item.url), animated: true)
            }
        }
    }

    private func presentVideo(_ video: SavedMedia) {
        let controller = AVPlayerViewController()
        controller.player = AVPlayer(url: video.url)
        controller.videoGravity = .resizeAspect
        controller.modalPresentationStyle = .fullScreen
        present(controller, animated: true) { [weak controller] in
            controller?.player?.play()
        }
    }

    override func collectionView(_ collectionView: UICollectionView, didDeselectItemAt indexPath: IndexPath) {
        ButtonHaptics.shared.play()
        selectedURLs.remove(videos[indexPath.item].url)
        updateSelectionControls()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setToolbarHidden(!isSelectingVideos, animated: animated)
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
        navigationController?.setToolbarHidden(!isSelectingVideos, animated: true)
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
        let close = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            ButtonHaptics.shared.play()
            self?.dismiss(animated: true)
        })
        close.isEnabled = !isPerformingAction
        navigationItem.leftBarButtonItem = close
        let select = UIBarButtonItem(title: isSelectingVideos ? "Готово" : "Выбрать",
                                     style: .plain, target: self, action: #selector(selectionButtonClicked))
        select.isEnabled = !isPerformingAction
        let importButton = UIBarButtonItem(title: isImporting ? "Импорт…" : "Импорт", style: .plain,
                                           target: self, action: #selector(importMedia))
        importButton.isEnabled = !isImporting && !isPerformingAction
        navigationItem.rightBarButtonItems = isSelectingVideos ? [select] : [select, importButton]

        let save = UIBarButtonItem(title: "Сохранить", image: UIImage(systemName: "square.and.arrow.down"),
                                   target: self, action: #selector(saveSelection))
        save.isEnabled = !selectedURLs.isEmpty && !isPerformingAction
        let delete = UIBarButtonItem(image: UIImage(systemName: "trash"), style: .plain,
                                     target: self, action: #selector(confirmDeletion))
        delete.accessibilityLabel = "Удалить выбранные файлы"
        delete.tintColor = .systemRed
        delete.isEnabled = !selectedURLs.isEmpty && !isPerformingAction
        toolbarItems = [save, UIBarButtonItem(systemItem: .flexibleSpace), delete]
    }

    @objc private func importMedia() {
        guard !isImporting, !isPerformingAction else { return }
        ButtonHaptics.shared.play()
        var configuration = PHPickerConfiguration()
        configuration.filter = .any(of: [.images, .videos])
        configuration.selectionLimit = 0
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        present(picker, animated: true)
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
        importLabel.font = .preferredFont(forTextStyle: .caption1)
        importLabel.textAlignment = .center
        importLabel.adjustsFontSizeToFitWidth = true
        importLabel.accessibilityTraits = .updatesFrequently
        let row = UIStackView(arrangedSubviews: [importSpinner, importLabel])
        row.spacing = 6
        let status = UIStackView(arrangedSubviews: [row, importProgressBar])
        status.axis = .vertical
        status.spacing = 4
        status.frame = CGRect(x: 0, y: 0, width: 200, height: 36)
        status.widthAnchor.constraint(equalToConstant: 200).isActive = true
        navigationItem.titleView = status
        navigationItem.largeTitleDisplayMode = .never
        importSpinner.startAnimating()
        showImportProgress(file: 1, total: total)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true) { [weak self] in
            guard let self, !results.isEmpty else { return }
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
                        try await VideoLibrary.importItem(from: result.itemProvider) { [weak self] progress in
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
                navigationItem.titleView = nil
                navigationItem.largeTitleDisplayMode = .always
                updateSelectionControls()
                if failures > 0 {
                    showResult("Не удалось импортировать файлы (\(failures)).\n" + (firstError ?? ""))
                }
                importTask = nil
            }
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
        let alert = UIAlertController(title: "Удалить файлы (\(urls.count))?",
            message: "Выбранные файлы будут удалены из приложения без возможности восстановления.",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel) { _ in
            ButtonHaptics.shared.play()
        })
        alert.addAction(UIAlertAction(title: "Удалить", style: .destructive) { [weak self] _ in
            ButtonHaptics.shared.play()
            self?.deleteSelection(urls)
        })
        present(alert, animated: true)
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
        let alert = UIAlertController(title: nil, message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in
            ButtonHaptics.shared.play()
        })
        present(alert, animated: true)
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

private final class PhotoViewController: UIViewController {
    private let url: URL
    private let imageView = UIImageView()
    private var imageTask: Task<Void, Never>?

    init(url: URL) {
        self.url = url
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) { fatalError("Use init(url:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(imageView)
        var config = UIButton.Configuration.glass()
        config.image = UIImage(systemName: "xmark")
        config.cornerStyle = .capsule
        let close = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            ButtonHaptics.shared.play()
            self?.dismiss(animated: true)
        })
        close.accessibilityLabel = "Закрыть"
        close.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(close)
        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: view.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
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
            } else {
                let alert = UIAlertController(title: "Не удалось открыть фото", message: nil, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "Закрыть", style: .default) { [weak self] _ in
                    ButtonHaptics.shared.play()
                    self?.dismiss(animated: true)
                })
                present(alert, animated: true)
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        imageTask?.cancel()
    }
}
