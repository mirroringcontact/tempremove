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

enum LibraryUser {
    case owner
    case guest

    var storageName: String {
        switch self {
        case .owner: return "owner"
        case .guest: return "guest"
        }
    }
}

enum VideoLibrary {
    static let didChange = Notification.Name("VideoLibraryDidChange")
    private static let accountKey = "library.account"
    private static let lock = NSLock()
    private static var signedInAccount = UserDefaults.standard.string(forKey: accountKey) ?? LibraryUser.owner.storageName
    private static var didMigrateLegacyLibrary = false

    static func signIn(_ user: LibraryUser) {
        lock.lock()
        signedInAccount = user.storageName
        lock.unlock()
        UserDefaults.standard.set(user.storageName, forKey: accountKey)
    }

    /// New files inherit the folder's protection: unreadable while the phone is locked,
    /// and the folder stays part of the device backup so media survives a restore.
    private static func protect(_ url: URL) {
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen],
                                               ofItemAtPath: url.path)
        var folder = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = false
        try? folder.setResourceValues(values)
    }

    private static func directory(_ name: String) throws -> URL {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        protect(url)
        return url
    }

    private static func libraryDirectory() throws -> URL {
        lock.lock()
        let account = signedInAccount
        let shouldMigrate = !didMigrateLegacyLibrary
        if shouldMigrate { didMigrateLegacyLibrary = true }
        lock.unlock()
        if shouldMigrate { try migrateLegacyLibrary() }
        let folder = try directory("Accounts").appendingPathComponent(account, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        protect(folder)
        return folder
    }

    /// Files saved before accounts existed belong to the owner.
    private static func migrateLegacyLibrary() throws {
        let legacy = try directory("Videos")
        let owner = try directory("Accounts").appendingPathComponent(LibraryUser.owner.storageName, isDirectory: true)
        try FileManager.default.createDirectory(at: owner, withIntermediateDirectories: true)
        protect(owner)
        let files = try FileManager.default.contentsOfDirectory(at: legacy, includingPropertiesForKeys: [.isRegularFileKey])
        for file in files {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true else { continue }
            let destination = owner.appendingPathComponent(file.lastPathComponent)
            if FileManager.default.fileExists(atPath: destination.path) { continue }
            try FileManager.default.moveItem(at: file, to: destination)
        }
    }

    static func recordingURL() throws -> URL {
        try directory("RecordingStaging").appendingPathComponent(UUID().uuidString + ".mp4")
    }

    private static func isLibraryFile(_ url: URL) -> Bool {
        guard let library = try? libraryDirectory() else { return false }
        return url.standardizedFileURL.deletingLastPathComponent() == library.standardizedFileURL
    }

    /// Copies a file into the signed-in account folder and stamps it as newly added.
    private static func copyIntoLibrary(_ source: URL) throws {
        let ext = source.pathExtension.isEmpty ? "dat" : source.pathExtension
        let destination = try libraryDirectory().appendingPathComponent(UUID().uuidString + "." + ext)
        try FileManager.default.copyItem(at: source, to: destination)
        let added = Date()
        try FileManager.default.setAttributes([.creationDate: added, .modificationDate: added],
                                              ofItemAtPath: destination.path)
        protect(destination)
    }

    private static func moveIntoLibrary(_ source: URL) throws {
        let ext = source.pathExtension.isEmpty ? "dat" : source.pathExtension
        let destination = try libraryDirectory().appendingPathComponent(UUID().uuidString + "." + ext)
        try FileManager.default.moveItem(at: source, to: destination)
        let added = Date()
        try FileManager.default.setAttributes([.creationDate: added, .modificationDate: added],
                                              ofItemAtPath: destination.path)
        protect(destination)
    }

    static func prepareStorage() {
        _ = try? libraryDirectory()
    }

    static func save(_ source: URL) throws {
        let destination = try libraryDirectory().appendingPathComponent(source.lastPathComponent)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: source, to: destination)
        protect(destination)
        DispatchQueue.main.async { NotificationCenter.default.post(name: didChange, object: nil) }
    }

    static func videos() throws -> [SavedMedia] {
        return try FileManager.default.contentsOfDirectory(
            at: libraryDirectory(),
            includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey, .isRegularFileKey]
        )
        .compactMap { url -> SavedMedia? in
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey, .isRegularFileKey])
            guard values?.isRegularFile == true,
                  let type = UTType(filenameExtension: url.pathExtension),
                  type.conforms(to: .movie) || type.conforms(to: .image) else { return nil }
            let added = values?.contentModificationDate ?? values?.creationDate ?? .distantPast
            return SavedMedia(url: url, date: added)
        }
        .sorted { $0.date > $1.date }
    }

    static func importItem(from asset: PHAsset,
                           replacing existing: URL? = nil,
                           reportProgress: @escaping @Sendable (Progress) -> Void) async throws {
        try await importResource(asset, replacing: existing, reportProgress: reportProgress)
    }

    /// Copies the stored Photos file. `.video` / `.photo` are that file.
    /// `.fullSizeVideo` and `.fullSizePhoto` are rendered renditions Photos makes by transcoding,
    /// and `requestAVAsset` often returns the same kind of playback proxy.
    private static func importResource(_ asset: PHAsset,
                                       replacing existing: URL? = nil,
                                       reportProgress: @escaping @Sendable (Progress) -> Void) async throws {
        let resources = PHAssetResource.assetResources(for: asset)
        let preferredTypes: [PHAssetResourceType] = asset.mediaType == .video
            ? [.video, .fullSizeVideo, .fullSizePairedVideo, .pairedVideo]
            : [.photo, .fullSizePhoto]
        guard let resource = preferredTypes.compactMap({ type in resources.first(where: { $0.type == type }) }).first
            else { throw CocoaError(.fileReadUnknown) }
        let type = UTType(resource.uniformTypeIdentifier)
        let ext = type?.preferredFilenameExtension ?? URL(fileURLWithPath: resource.originalFilename).pathExtension
        let filename = UUID().uuidString + "." + ext
        let staging = try directory("RecordingStaging").appendingPathComponent(filename)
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
                    if let existing {
                        try installOverLibraryItem(staging, replacing: existing)
                    } else {
                        try moveIntoLibrary(staging)
                    }
                    progress.completedUnitCount = 1000
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    /// Copies a file the provider already has. Asking for a type that merely conforms
    /// makes Photos transcode: `public.mpeg-4` next to QuickTime, or JPEG next to HEIC.
    static func importProvider(_ provider: NSItemProvider,
                               replacing existing: URL? = nil,
                               reportProgress: @escaping @Sendable (Progress) -> Void) async throws {
        let identifiers = Self.providerTypeIdentifiers(for: provider)
        var lastError: Error?
        for type in identifiers {
            do {
                try await loadProvider(provider, type: type, replacing: existing, reportProgress: reportProgress)
                return
            } catch {
                lastError = error
            }
        }
        throw lastError ?? CocoaError(.fileReadUnknown)
    }

    private static func providerTypeIdentifiers(for provider: NSItemProvider) -> [String] {
        let degraded: Set<String> = [
            UTType.item.identifier,
            UTType.data.identifier,
            UTType.content.identifier,
            UTType.movie.identifier,
            UTType.image.identifier,
            UTType.audiovisualContent.identifier,
            "com.apple.private.photos.mail-movie-export"
        ]
        let registered = provider.registeredTypeIdentifiers.filter { !degraded.contains($0) }
        func contains(_ type: UTType) -> Bool { registered.contains(type.identifier) }
        if let image = [UTType.heic, .heif, .rawImage, .tiff, .png, .jpeg, .gif].first(where: contains) {
            return [image.identifier]
        }
        if contains(.quickTimeMovie) { return [UTType.quickTimeMovie.identifier] }
        if contains(.mpeg4Movie) { return [UTType.mpeg4Movie.identifier] }
        return registered
    }

    private static func loadProvider(_ provider: NSItemProvider, type: String,
                                     replacing existing: URL? = nil,
                                     reportProgress: @escaping @Sendable (Progress) -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let progress = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                do {
                    if let error { throw error }
                    guard let url else { throw CocoaError(.fileReadUnknown) }
                    try copyProviderFile(url, accessingSecurityScope: true, replacing: existing)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            reportProgress(progress)
        }
    }

    private static func copyProviderFile(_ url: URL, accessingSecurityScope: Bool, replacing existing: URL? = nil) throws {
        let scoped = accessingSecurityScope && url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if let existing {
            let ext = url.pathExtension.isEmpty ? "dat" : url.pathExtension
            let staging = try directory("RecordingStaging").appendingPathComponent(UUID().uuidString + "." + ext)
            try FileManager.default.copyItem(at: url, to: staging)
            try installOverLibraryItem(staging, replacing: existing)
        } else {
            try copyIntoLibrary(url)
        }
    }

    /// Puts the new file in the library and removes the previous one, keeping its date
    /// so the cell stays in the same place.
    private static func installOverLibraryItem(_ staging: URL, replacing existing: URL) throws {
        let kept = try? existing.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        let ext = staging.pathExtension.isEmpty ? "dat" : staging.pathExtension
        let destination = existing.deletingLastPathComponent()
            .appendingPathComponent(UUID().uuidString + "." + ext)
        try FileManager.default.moveItem(at: staging, to: destination)
        try? FileManager.default.removeItem(at: existing)
        let added = kept?.contentModificationDate ?? Date()
        try FileManager.default.setAttributes(
            [.creationDate: kept?.creationDate ?? added, .modificationDate: added],
            ofItemAtPath: destination.path)
        protect(destination)
        ThumbnailCache.images.removeObject(forKey: existing as NSURL)
        ImportedQuality.invalidate(existing)
    }

    static func saveEditedVideo(source: URL, start: Double, end: Double, crop: CGRect?, muted: Bool,
                                replacingOriginal: Bool = false,
                                reportProgress: @escaping @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0.2 else { throw CocoaError(.fileReadUnknown) }
        let clipStart = max(0, min(start, duration - 0.1))
        let clipEnd = max(clipStart + 0.1, min(end, duration))
        let range = CMTimeRange(start: CMTime(seconds: clipStart, preferredTimescale: 600),
                                end: CMTime(seconds: clipEnd, preferredTimescale: 600))
        let composition = AVMutableComposition()
        guard let sourceVideo = try await asset.loadTracks(withMediaType: .video).first,
              let videoTrack = composition.addMutableTrack(withMediaType: .video,
                                                           preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw CocoaError(.fileReadUnknown) }
        try videoTrack.insertTimeRange(range, of: sourceVideo, at: .zero)
        if !muted, let sourceAudio = try await asset.loadTracks(withMediaType: .audio).first,
           let audioTrack = composition.addMutableTrack(withMediaType: .audio,
                                                         preferredTrackID: kCMPersistentTrackID_Invalid) {
            try? audioTrack.insertTimeRange(range, of: sourceAudio, at: .zero)
        }

        let naturalSize = try await sourceVideo.load(.naturalSize)
        let preferred = try await sourceVideo.load(.preferredTransform)
        let displayRect = CGRect(origin: .zero, size: naturalSize).applying(preferred)
        let displaySize = CGSize(width: abs(displayRect.width), height: abs(displayRect.height))
        guard displaySize.width > 1, displaySize.height > 1 else { throw CocoaError(.fileReadUnknown) }
        func even(_ value: CGFloat) -> CGFloat { CGFloat(max(2, Int(value.rounded()) & ~1)) }

        var renderSize = CGSize(width: even(displaySize.width), height: even(displaySize.height))
        var transform = preferred.concatenating(CGAffineTransform(translationX: -displayRect.minX,
                                                                  y: -displayRect.minY))
        if let crop {
            let pixels = CGRect(x: crop.minX * displaySize.width, y: crop.minY * displaySize.height,
                                width: crop.width * displaySize.width, height: crop.height * displaySize.height)
                .intersection(CGRect(origin: .zero, size: displaySize))
            if !pixels.isNull, pixels.width > 1, pixels.height > 1 {
                renderSize = CGSize(width: even(pixels.width), height: even(pixels.height))
                transform = transform.concatenating(CGAffineTransform(translationX: -pixels.minX,
                                                                      y: -pixels.minY))
            }
        }

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: range.duration)
        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTrack)
        layerInstruction.setTransform(transform, at: .zero)
        instruction.layerInstructions = [layerInstruction]
        let videoComposition = AVMutableVideoComposition()
        videoComposition.instructions = [instruction]
        videoComposition.renderSize = renderSize
        let frameRate = try await sourceVideo.load(.nominalFrameRate)
        videoComposition.frameDuration = CMTime(value: 1, timescale: frameRate > 1 ? Int32(frameRate.rounded()) : 30)

        let destination = try directory("RecordingStaging")
            .appendingPathComponent(".editing-\(UUID().uuidString).mp4")
        let replacing = replacingOriginal && isLibraryFile(source)
        guard let session = AVAssetExportSession(asset: composition,
                                                 presetName: AVAssetExportPresetHighestQuality)
        else { throw CocoaError(.fileWriteUnknown) }
        session.outputURL = destination
        session.outputFileType = .mp4
        session.videoComposition = videoComposition
        let polling = Task {
            while !Task.isCancelled {
                reportProgress(Double(session.progress))
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                session.exportAsynchronously {
                    switch session.status {
                    case .completed:
                        continuation.resume()
                    case .cancelled:
                        continuation.resume(throwing: CancellationError())
                    default:
                        continuation.resume(throwing: session.error ?? CocoaError(.fileWriteUnknown))
                    }
                }
            }
        } catch {
            polling.cancel()
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        polling.cancel()
        reportProgress(1)
        let added = Date()
        if replacing {
            let original = try? source.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            _ = try FileManager.default.replaceItemAt(source, withItemAt: destination)
            try FileManager.default.setAttributes(
                [.creationDate: original?.creationDate ?? added,
                 .modificationDate: original?.contentModificationDate ?? added],
                ofItemAtPath: source.path)
            ThumbnailCache.images.removeObject(forKey: source as NSURL)
        } else {
            try moveIntoLibrary(destination)
        }
        DispatchQueue.main.async { NotificationCenter.default.post(name: didChange, object: nil) }
    }

    static func saveEditedPhoto(_ image: UIImage, replacing original: URL? = nil) throws {
        guard let data = image.jpegData(compressionQuality: 0.92) else { throw CocoaError(.fileWriteUnknown) }
        let staging = try directory("RecordingStaging")
            .appendingPathComponent(".editing-\(UUID().uuidString).jpg")
        try data.write(to: staging, options: .atomic)
        defer { try? FileManager.default.removeItem(at: staging) }
        if let original, isLibraryFile(original) {
            let added = Date()
            let values = try? original.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            _ = try FileManager.default.replaceItemAt(original, withItemAt: staging)
            try FileManager.default.setAttributes(
                [.creationDate: values?.creationDate ?? added,
                 .modificationDate: values?.contentModificationDate ?? added],
                ofItemAtPath: original.path)
            ThumbnailCache.images.removeObject(forKey: original as NSURL)
        } else {
            try moveIntoLibrary(staging)
        }
        DispatchQueue.main.async { NotificationCenter.default.post(name: didChange, object: nil) }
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

/// PHPickerViewController cannot be subclassed (Photos asserts in init).
/// Host it so Hidden-album Face ID can rotate to portrait.
private final class ImportPhotoPickerHost: UIViewController {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }

    let picker: PHPickerViewController

    init(configuration: PHPickerConfiguration, delegate: PHPickerViewControllerDelegate) {
        picker = PHPickerViewController(configuration: configuration)
        picker.delegate = delegate
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) { fatalError("Use init(configuration:delegate:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(picker)
        picker.view.frame = view.bounds
        picker.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(picker.view)
        picker.didMove(toParent: self)
    }
}

final class VideoLibraryViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UIGestureRecognizerDelegate, PHPickerViewControllerDelegate {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscapeRight }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }
    var onClose: (() -> Void)?
    private let collectionView: UICollectionView
    private let header = UIStackView()
    private let footer = UIStackView()

    private let closeButton = UIButton()
    private let titleLabel = UILabel()
    private var titleAvoidsImport: NSLayoutConstraint?
    private var titleAvoidsSelect: NSLayoutConstraint?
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
    private var playbackIndex: Int?
    private var keepPlaybackIndex = false
    private var isPaging = false
    private var pageLoadID = 0
    private var pagePan: UIPanGestureRecognizer?
    private var pagePreview: UIImageView?
    private var pagePreviewDelta = 0
    private var pageBackdrop: UIView?
    private var pagePreviewObservation: NSKeyValueObservation?
    private var pagePreviewTimeout: DispatchWorkItem?
    private weak var videoViewer: LibraryPlayerViewController?
    private weak var photoViewer: PhotoViewController?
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
    private var replacingURL: URL?
    private var importProgressObservation: NSKeyValueObservation?
    private var importFileIndex = 0
    private let importLabel = UILabel()
    private var shownImportKey = ""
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
        collectionView.backgroundColor = .black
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
        titleLabel.text = "Медиатека"
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.textColor = .white
        titleLabel.textAlignment = .center
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        shadeGradient.colors = [UIColor.black.withAlphaComponent(0.9).cgColor, UIColor.clear.cgColor]
        topShade.layer.addSublayer(shadeGradient)
        topShade.isUserInteractionEnabled = false
        view.addSubview(topShade)
        let spacer = UIView()
        spacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [closeButton, spacer, importButton, selectButton])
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
        view.addSubview(titleLabel)
        let titleCenter = titleLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        titleCenter.priority = .defaultHigh
        let avoidsImport = titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: importButton.leadingAnchor, constant: -8)
        let avoidsSelect = titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: selectButton.leadingAnchor, constant: -8)
        avoidsSelect.isActive = false
        titleAvoidsImport = avoidsImport
        titleAvoidsSelect = avoidsSelect
        NSLayoutConstraint.activate([
            titleCenter,
            titleLabel.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: closeButton.trailingAnchor, constant: 8),
            avoidsImport
        ])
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
        let previewDimension = max(1, ceil(cellWidth * traitCollection.displayScale))
        let item = videos[indexPath.item]
        cell.configure(item, previewDimension: previewDimension)
        cell.onReload = { [weak self] url in self?.replaceMedia(at: url) }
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

    private func presentPhoto(_ url: URL, at index: Int) {
        playbackIndex = index
        let controller = PhotoViewController(url: url)
        photoViewer = controller
        showAppOverlay(controller)
        attachPaging(to: controller.view)
    }

    private func presentVideo(_ video: SavedMedia, at index: Int) {
        guard loopingPlayer == nil,
              let camera = (UIApplication.shared.delegate as? AppDelegate)?.cameraController else { return }
        playbackCamera = camera
        playbackIndex = index
        let controller = LibraryPlayerViewController()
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

    private func stopVideoPlayback() {
        playerLayoutObservations.removeAll()
        loopingPlayer?.pause()
        loopingPlayer = nil
        videoViewer = nil
        if let playbackEndObserver {
            NotificationCenter.default.removeObserver(playbackEndObserver)
            self.playbackEndObserver = nil
        }
        playbackCamera?.endLibraryPlayback()
        playbackCamera = nil
        guard !keepPlaybackIndex else { return }
        playbackIndex = nil
        isPaging = false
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

    private func attachPaging(to view: UIView) {
        if let pagePan { pagePan.view?.removeGestureRecognizer(pagePan) }
        let pan = UIPanGestureRecognizer(target: self, action: #selector(page(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)
        pagePan = pan
    }

    private func isReadyToPage(_ host: UIView) -> Bool {
        if host === videoViewer?.view { return videoViewer?.isReadyToPage ?? false }
        if host === photoViewer?.view { return photoViewer?.isReadyToPage ?? false }
        return false
    }

    private func canStep(_ delta: Int) -> Bool {
        guard let playbackIndex else { return false }
        return videos.indices.contains(playbackIndex + delta)
    }

    @objc private func page(_ gesture: UIPanGestureRecognizer) {
        guard let host = gesture.view, let container = host.superview else { return }
        let translation = gesture.translation(in: container).x
        switch gesture.state {
        case .changed:
            var offset = translation
            if offset < 0, !canStep(1) { offset *= 0.3 }
            if offset > 0, !canStep(-1) { offset *= 0.3 }
            host.transform = CGAffineTransform(translationX: offset, y: 0)
            updatePagePreview(host: host, offset: offset)
        case .cancelled, .failed:
            snapBackPage(host: host)
        case .ended:
            let velocity = gesture.velocity(in: container).x
            let projected = translation + velocity * 0.12
            let threshold = max(80, host.bounds.width * 0.22)
            let delta: Int
            if projected <= -threshold, canStep(1) { delta = 1 }
            else if projected >= threshold, canStep(-1) { delta = -1 }
            else { delta = 0 }
            guard delta != 0 else {
                snapBackPage(host: host)
                return
            }
            commitPage(delta: delta, host: host)
        default:
            break
        }
    }

    /// The next page travels next to the current one while dragging, like in Photos.
    private func updatePagePreview(host: UIView, offset: CGFloat) {
        ensurePageBackdrop(host: host)
        guard offset != 0 else {
            removePagePreview()
            return
        }
        let delta = offset < 0 ? 1 : -1
        guard canStep(delta) else {
            pagePreviewTimeout?.cancel()
            pagePreviewTimeout = nil
            pagePreviewObservation = nil
            pagePreview?.removeFromSuperview()
            pagePreview = nil
            pagePreviewDelta = 0
            return
        }
        if pagePreview == nil || pagePreviewDelta != delta {
            createPagePreview(delta: delta, host: host)
        }
        let width = host.bounds.width
        pagePreview?.transform = CGAffineTransform(translationX: offset + (delta > 0 ? width : -width), y: 0)
    }

    private func ensurePageBackdrop(host: UIView) {
        guard pageBackdrop == nil, let container = host.superview else { return }
        let backdrop = UIView()
        backdrop.backgroundColor = .black
        backdrop.bounds = host.bounds
        backdrop.center = host.center
        container.insertSubview(backdrop, belowSubview: host)
        pageBackdrop = backdrop
    }

    private func createPagePreview(delta: Int, host: UIView) {
        pagePreviewTimeout?.cancel()
        pagePreviewTimeout = nil
        pagePreviewObservation = nil
        pagePreview?.removeFromSuperview()
        pagePreview = nil
        guard let container = host.superview, let playbackIndex,
              videos.indices.contains(playbackIndex + delta) else { return }
        let item = videos[playbackIndex + delta]
        let preview = UIImageView()
        preview.backgroundColor = .black
        preview.contentMode = .scaleAspectFit
        preview.bounds = host.bounds
        preview.center = host.center
        container.insertSubview(preview, belowSubview: host)
        pagePreview = preview
        pagePreviewDelta = delta
        if item.isVideo {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: item.url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 900, height: 900)
            Task { [weak preview] in
                guard let frame = try? await generator.image(at: .zero).image else { return }
                let image = UIImage(cgImage: frame)
                DispatchQueue.main.async { preview?.image = image }
            }
        } else {
            Task { [weak preview] in
                let image = await Task.detached { MediaImage.load(item.url, maximumDimension: 2048) }.value
                guard let image else { return }
                DispatchQueue.main.async { preview?.image = image }
            }
        }
    }

    private func snapBackPage(host: UIView) {
        let width = host.bounds.width
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut]) {
            host.transform = .identity
            if let preview = self.pagePreview {
                preview.transform = CGAffineTransform(translationX: self.pagePreviewDelta > 0 ? width : -width, y: 0)
            }
        } completion: { _ in
            self.removePagePreview()
        }
    }

    private func removePagePreview() {
        pagePreviewTimeout?.cancel()
        pagePreviewTimeout = nil
        pagePreviewObservation = nil
        pagePreview?.removeFromSuperview()
        pagePreview = nil
        pagePreviewDelta = 0
        pageBackdrop?.removeFromSuperview()
        pageBackdrop = nil
    }

    /// Keep the still of the next video on screen until its first real frame shows, so the page does not flash black.
    private func keepPagePreviewUntilReady(isVideo: Bool) {
        guard isVideo, let preview = pagePreview, let viewer = videoViewer else {
            removePagePreview()
            return
        }
        preview.superview?.bringSubviewToFront(preview)
        let timeout = DispatchWorkItem { [weak self] in self?.removePagePreview() }
        pagePreviewTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: timeout)
        pagePreviewObservation = viewer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] controller, _ in
            guard controller.isReadyForDisplay else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self?.removePagePreview() }
        }
    }

    private func commitPage(delta: Int, host: UIView) {
        isPaging = true
        pageLoadID += 1
        let load = pageLoadID
        ButtonHaptics.shared.play()
        resolveNeighbor(delta: delta) { [weak self] url, isVideo, index in
            guard let self, self.pageLoadID == load else { return }
            guard let url else {
                self.snapBackPage(host: host)
                self.isPaging = false
                return
            }
            // A fast flick can commit before the drag created the neighbour still.
            if self.pagePreview == nil || self.pagePreviewDelta != delta {
                self.createPagePreview(delta: delta, host: host)
            }
            let width = host.bounds.width
            self.pagePreview?.transform = CGAffineTransform(
                translationX: host.transform.tx + (delta > 0 ? width : -width), y: 0)
            let exitX: CGFloat = delta > 0 ? -width : width
            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut]) {
                host.transform = CGAffineTransform(translationX: exitX, y: 0)
                self.pagePreview?.transform = .identity
            } completion: { _ in
                let sameViewer = (isVideo && host === self.videoViewer?.view)
                    || (!isVideo && host === self.photoViewer?.view)
                if sameViewer {
                    self.showPagedItem(url, isVideo: isVideo, index: index, host: host)
                    host.transform = .identity
                } else {
                    self.presentPagedViewer(url, isVideo: isVideo, index: index, enterX: 0)
                }
                self.keepPagePreviewUntilReady(isVideo: isVideo)
                self.isPaging = false
            }
        }
    }

    private func resolveNeighbor(delta: Int, completion: @escaping (URL?, Bool, Int) -> Void) {
        guard let playbackIndex, canStep(delta) else {
            completion(nil, false, 0)
            return
        }
        let next = playbackIndex + delta
        let item = videos[next]
        finishResolvingVideo(item.url, isVideo: item.isVideo, index: next, completion: completion)
    }

    private func finishResolvingVideo(_ url: URL, isVideo: Bool, index: Int, completion: @escaping (URL?, Bool, Int) -> Void) {
        guard isVideo, loopingPlayer == nil else {
            completion(url, isVideo, index)
            return
        }
        guard let camera = (UIApplication.shared.delegate as? AppDelegate)?.cameraController else {
            completion(nil, true, index)
            return
        }
        playbackCamera = camera
        camera.beginLibraryPlayback { [weak self] error in
            guard let self else { return }
            if error != nil {
                if self.loopingPlayer == nil { self.playbackCamera = nil }
                completion(nil, true, index)
                return
            }
            completion(url, true, index)
        }
    }

    private func showPagedItem(_ url: URL, isVideo: Bool, index: Int, host: UIView) {
        playbackIndex = index
        if isVideo {
            let item = AVPlayerItem(url: url)
            loopingPlayer?.replaceCurrentItem(with: item)
            if let observer = playbackEndObserver {
                NotificationCenter.default.removeObserver(observer)
                playbackEndObserver = nil
            }
            if let player = loopingPlayer {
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
                playbackCamera?.showLibraryVideoOnTV(player)
            }
            videoViewer?.showPagedVideo()
        } else if let image = MediaImage.load(url, maximumDimension: 4096) {
            photoViewer?.showPagedImage(image, url: url)
        }
    }

    private func presentPagedViewer(_ url: URL, isVideo: Bool, index: Int, enterX: CGFloat) {
        playbackIndex = index
        keepPlaybackIndex = true
        if isVideo {
            photoViewer?.closeAppOverlay(animated: false)
            photoViewer = nil
            guard let camera = playbackCamera ?? (UIApplication.shared.delegate as? AppDelegate)?.cameraController else {
                keepPlaybackIndex = false
                return
            }
            playbackCamera = camera
            let controller = LibraryPlayerViewController()
            videoViewer = controller
            let player = AVPlayer(url: url)
            player.allowsExternalPlayback = true
            player.usesExternalPlaybackWhileExternalScreenIsActive = false
            player.externalPlaybackVideoGravity = .resizeAspect
            player.actionAtItemEnd = .none
            loopingPlayer = player
            if let playbackEndObserver { NotificationCenter.default.removeObserver(playbackEndObserver) }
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
            if !camera.showLibraryVideo(controller, onClose: { [weak self] in self?.stopVideoPlayback() },
                                        animated: false, coveringOverlays: true) {
                stopVideoPlayback()
                keepPlaybackIndex = false
                return
            }
            controller.view.transform = CGAffineTransform(translationX: enterX, y: 0)
            attachPaging(to: controller.view)
        } else {
            cameraCloseVideoForPaging()
            let controller = PhotoViewController(url: url)
            photoViewer = controller
            showAppOverlay(controller, animated: false)
            if let image = MediaImage.load(url, maximumDimension: 4096) {
                controller.showPagedImage(image, url: url)
            }
            controller.view.transform = CGAffineTransform(translationX: enterX, y: 0)
            attachPaging(to: controller.view)
        }
        keepPlaybackIndex = false
    }

    private func cameraCloseVideoForPaging() {
        keepPlaybackIndex = true
        playbackCamera?.closeLibraryVideo(animated: false)
        keepPlaybackIndex = false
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
            titleLabel.text = isSelectingVideos ? "Выбрано: \(selectedURLs.count)" : "Медиатека"
        }
        closeButton.isEnabled = !isPerformingAction
        selectButton.configuration?.title = isSelectingVideos ? "Готово" : "Выбрать"
        selectButton.isEnabled = !isPerformingAction
        importButton.configuration?.title = isImporting ? "Импорт…" : "Импорт"
        importButton.isHidden = isSelectingVideos
        importButton.isEnabled = !isImporting && !isPerformingAction
        titleAvoidsImport?.isActive = !importButton.isHidden
        titleAvoidsSelect?.isActive = importButton.isHidden
        saveButton.isEnabled = !selectedURLs.isEmpty && !isPerformingAction
        deleteButton.isEnabled = !selectedURLs.isEmpty && !isPerformingAction
        footer.isHidden = !isSelectingVideos
        view.setNeedsLayout()
    }

    @objc private func importMedia() {
        guard !isImporting, !isPerformingAction else { return }
        replacingURL = nil
        ButtonHaptics.shared.play()
        presentPhotoPicker(selectionLimit: 0)
    }

    private func replaceMedia(at url: URL) {
        guard !isImporting, !isPerformingAction, !isSelectingVideos else { return }
        replacingURL = url
        ButtonHaptics.shared.play()
        presentPhotoPicker(selectionLimit: 1)
    }

    private func presentPhotoPicker(selectionLimit: Int) {
        Task { [weak self] in
            let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            guard let self else { return }
            let hasLibrary = status == .authorized || status == .limited
            // Without a photo library the picker never returns asset identifiers, so Photos
            // can only hand over a representation it is willing to export.
            var configuration = hasLibrary
                ? PHPickerConfiguration(photoLibrary: .shared())
                : PHPickerConfiguration()
            configuration.filter = .any(of: [.images, .videos])
            configuration.selectionLimit = selectionLimit
            configuration.preferredAssetRepresentationMode = .current
            let host = ImportPhotoPickerHost(configuration: configuration, delegate: self)
            (UIApplication.shared.delegate as? AppDelegate)?.setPortraitAllowed(true)
            self.present(host, animated: true)
        }
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        let replacing = replacingURL
        replacingURL = nil
        (UIApplication.shared.delegate as? AppDelegate)?.setPortraitAllowed(false)
        dismiss(animated: true)
        guard let result = results.first else { return }
        if let replacing {
            replacePickerResult(result, existing: replacing)
        } else {
            importPickerResults(results)
        }
    }

    private func replacePickerResult(_ result: PHPickerResult, existing: URL) {
        guard !isImporting else { return }
        isImporting = true
        beginImportProgress(total: 1)
        updateSelectionControls()
        let assets = assetsByIdentifier([result.assetIdentifier].compactMap { $0 })
        importTask = Task { [weak self] in
            let report: @Sendable (Progress) -> Void = { [weak self] progress in
                DispatchQueue.main.async {
                    guard let self, self.isImporting else { return }
                    self.importProgressObservation = progress.observe(\.fractionCompleted, options: [.new]) { [weak self] progress, _ in
                        DispatchQueue.main.async {
                            self?.showImportProgress(file: 1, total: 1, progress: progress)
                        }
                    }
                }
            }
            var failure: String?
            do {
                if let identifier = result.assetIdentifier, let asset = assets[identifier] {
                    try await VideoLibrary.importItem(from: asset, replacing: existing, reportProgress: report)
                } else {
                    try await VideoLibrary.importProvider(result.itemProvider, replacing: existing, reportProgress: report)
                }
                NotificationCenter.default.post(name: VideoLibrary.didChange, object: nil)
            } catch {
                failure = error.localizedDescription
            }
            guard let self else { return }
            isImporting = false
            importProgressObservation = nil
            importSpinner.stopAnimating()
            importStatus.isHidden = true
            updateSelectionControls()
            if let failure {
                showResult("Не удалось заменить файл.\n" + failure)
            }
            importTask = nil
        }
    }

    private func assetsByIdentifier(_ identifiers: [String]) -> [String: PHAsset] {
        guard !identifiers.isEmpty else { return [:] }
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        var byIdentifier: [String: PHAsset] = [:]
        PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: options).enumerateObjects { asset, _, _ in
            byIdentifier[asset.localIdentifier] = asset
        }
        let missing = Set(identifiers.filter { byIdentifier[$0] == nil })
        guard !missing.isEmpty else { return byIdentifier }
        PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumAllHidden, options: nil)
            .enumerateObjects { collection, _, stop in
                PHAsset.fetchAssets(in: collection, options: options).enumerateObjects { asset, _, _ in
                    if missing.contains(asset.localIdentifier) {
                        byIdentifier[asset.localIdentifier] = asset
                    }
                }
                if missing.allSatisfy({ byIdentifier[$0] != nil }) { stop.pointee = true }
            }
        return byIdentifier
    }

    private func importPickerResults(_ results: [PHPickerResult]) {
        guard !isImporting else { return }
        isImporting = true
        beginImportProgress(total: results.count)
        updateSelectionControls()
        let assets = assetsByIdentifier(results.compactMap(\.assetIdentifier))
        importTask = Task { [weak self] in
            var failures = 0
            var firstError: String?
            for (index, result) in results.enumerated() {
                let file = index + 1
                self?.importProgressObservation = nil
                self?.importFileIndex = file
                self?.showImportProgress(file: file, total: results.count)
                let report: @Sendable (Progress) -> Void = { [weak self] progress in
                    DispatchQueue.main.async {
                        guard let self, self.isImporting, self.importFileIndex == file else { return }
                        self.importProgressObservation = progress.observe(\.fractionCompleted, options: [.new]) { [weak self] progress, _ in
                            DispatchQueue.main.async {
                                self?.showImportProgress(file: file, total: results.count, progress: progress)
                            }
                        }
                    }
                }
                do {
                    if let identifier = result.assetIdentifier, let asset = assets[identifier] {
                        try await VideoLibrary.importItem(from: asset, reportProgress: report)
                    } else {
                        try await VideoLibrary.importProvider(result.itemProvider, reportProgress: report)
                    }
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
            if failures < results.count {
                NotificationCenter.default.post(name: VideoLibrary.didChange, object: nil)
            }
            updateSelectionControls()
            if failures > 0 {
                showResult("Не удалось импортировать файлы (\(failures)).\n" + (firstError ?? ""))
            }
            importTask = nil
        }
    }

    private func showImportProgress(file: Int, total: Int, progress: Progress? = nil) {
        guard isImporting, file == importFileIndex else { return }
        let reportedFraction = progress?.fractionCompleted ?? 0
        let hasProgress = reportedFraction.isFinite && reportedFraction > 0
        let fraction = hasProgress ? min(1, reportedFraction) : 0
        let percent = Int(fraction * 100)
        let key = "\(file)-\(percent)"
        guard key != shownImportKey else { return }
        shownImportKey = key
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

/// Resolution label plus whether the file looks like a transcoded import.
/// A transcode of an iPhone video is H.264 and still carries camera metadata,
/// or it is a JPEG re-saved without the camera's TIFF make/model.
/// Recordings made in this app are H.264 at about 12 Mbps with 44.1 kHz audio and no camera tags.
private enum ImportedQuality {
    struct Badge {
        let label: String
        let degraded: Bool
    }

    private final class Cached: NSObject {
        let badge: Badge
        init(_ badge: Badge) { self.badge = badge }
    }

    private static let cache = NSCache<NSURL, Cached>()

    static func invalidate(_ url: URL) {
        cache.removeObject(forKey: url as NSURL)
    }

    static func badge(for media: SavedMedia) async -> Badge? {
        let key = media.url as NSURL
        if let cached = cache.object(forKey: key) { return cached.badge }
        guard let badge = await (media.isVideo ? videoBadge(media.url) : photoBadge(media.url)) else { return nil }
        cache.setObject(Cached(badge), forKey: key)
        return badge
    }

    /// Long side picks the bucket: 3840 → 4K, 2560 and 2048 → 2K, 1920 → FHD, 1280 → HD.
    static func label(width: CGFloat, height: CGFloat) -> String {
        let longSide = max(width, height)
        if longSide >= 3200 { return "4K" }
        if longSide >= 2000 { return "2K" }
        if longSide >= 1600 { return "FHD" }
        if longSide >= 1100 { return "HD" }
        if longSide >= 700 { return "480" }
        return "360"
    }

    private static func photoBadge(_ url: URL) async -> Badge? {
        await Task.detached(priority: .utility) { () -> Badge? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = props[kCGImagePropertyPixelWidth] as? NSNumber,
                  let height = props[kCGImagePropertyPixelHeight] as? NSNumber,
                  width.doubleValue > 1, height.doubleValue > 1 else { return nil }
            let ext = url.pathExtension.lowercased()
            var degraded = false
            if ext == "jpg" || ext == "jpeg" {
                let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
                let make = (tiff?[kCGImagePropertyTIFFMake] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let model = (tiff?[kCGImagePropertyTIFFModel] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                degraded = make.isEmpty && model.isEmpty
            }
            return Badge(label: label(width: CGFloat(width.doubleValue), height: CGFloat(height.doubleValue)),
                          degraded: degraded)
        }.value
    }

    private static func videoBadge(_ url: URL) async -> Badge? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first else { return nil }
        let size = (try? await track.load(.naturalSize)) ?? .zero
        guard size.width > 1, size.height > 1 else { return nil }
        return Badge(label: label(width: size.width, height: size.height), degraded: await videoIsDegraded(asset, track: track))
    }

    private static func videoIsDegraded(_ asset: AVURLAsset, track: AVAssetTrack) async -> Bool {
        guard let format = try? await track.load(.formatDescriptions).first else { return false }
        let codec = CMFormatDescriptionGetMediaSubType(format)
        if originalVideoCodecs.contains(codec) { return false }
        guard codec == fourCC("avc1") else { return false }

        let metadata = (try? await asset.load(.metadata)) ?? []
        if metadata.contains(where: isCameraMetadata) { return true }
        if let rate = try? await track.load(.estimatedDataRate), rate > 0, rate < 6_000_000 { return true }
        guard let audio = try? await asset.loadTracks(withMediaType: .audio).first,
              let audioFormat = try? await audio.load(.formatDescriptions).first,
              let basic = CMAudioFormatDescriptionGetStreamBasicDescription(audioFormat)?.pointee else { return false }
        return abs(basic.mSampleRate - 44_100) > 1
    }

    private static let originalVideoCodecs: Set<FourCharCode> = [
        "hvc1", "hev1", "apcn", "apch", "apcs", "ap4h"
    ].reduce(into: []) { $0.insert(fourCC($1)) }

    private static func isCameraMetadata(_ item: AVMetadataItem) -> Bool {
        let raw = (item.identifier?.rawValue ?? "") + " " + (item.commonKey?.rawValue ?? "")
        let blob = raw.lowercased()
        return blob.contains("make") || blob.contains("model") || blob.contains("software")
            || blob.contains("creationdate") || blob.contains("location")
    }

    private static func fourCC(_ text: String) -> FourCharCode {
        text.utf8.reduce(0) { ($0 << 8) + FourCharCode($1) }
    }
}

private final class VideoCell: UICollectionViewCell {
    private let thumbnail = UIImageView()
    private let caption = UILabel()
    private let qualityBadge = UILabel()
    private let reloadButton = UIButton(type: .system)
    private let checkmark = UIImageView()
    var onReload: ((URL) -> Void)?
    private var showsSelection = false
    private var qualityTask: Task<Void, Never>?
    private var qualityURL: URL?
    private var resolutionLabel: String?
    private var marksDegraded = false

    override var isSelected: Bool {
        didSet { updateCheckmark() }
    }

    func setSelectionMode(_ enabled: Bool) {
        showsSelection = enabled
        reloadButton.isHidden = enabled
        updateCheckmark()
    }

    private func updateCheckmark() {
        checkmark.isHidden = !showsSelection
        checkmark.image = UIImage(systemName: isSelected ? "checkmark.circle.fill" : "circle")
        checkmark.tintColor = .systemBlue
        accessibilityTraits = isSelected && showsSelection ? [.button, .selected] : .button
        accessibilityValue = showsSelection ? (isSelected ? "Выбрано" : "Не выбрано") : nil
    }
    private var task: Task<Void, Never>?
    private var generator: AVAssetImageGenerator?
    private var mediaURL: URL?

    override init(frame: CGRect) {
        super.init(frame: frame)
        thumbnail.contentMode = .scaleAspectFill
        thumbnail.clipsToBounds = true
        caption.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        caption.textColor = .white
        caption.textAlignment = .right
        caption.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        thumbnail.translatesAutoresizingMaskIntoConstraints = false
        caption.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(thumbnail)
        contentView.addSubview(caption)
        qualityBadge.font = .systemFont(ofSize: 11, weight: .semibold)
        qualityBadge.textColor = .white
        qualityBadge.textAlignment = .center
        qualityBadge.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        qualityBadge.layer.cornerRadius = 4
        qualityBadge.layer.masksToBounds = true
        qualityBadge.isHidden = true
        qualityBadge.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(qualityBadge)
        let reloadSymbol = UIImage(systemName: "arrow.clockwise",
                                   withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        reloadButton.setImage(reloadSymbol, for: .normal)
        reloadButton.tintColor = .white
        reloadButton.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        reloadButton.layer.cornerRadius = 14
        reloadButton.accessibilityLabel = "Заменить файл"
        reloadButton.translatesAutoresizingMaskIntoConstraints = false
        reloadButton.addAction(UIAction { [weak self] _ in
            guard let url = self?.mediaURL else { return }
            ButtonHaptics.shared.play()
            self?.onReload?(url)
        }, for: .touchUpInside)
        contentView.addSubview(reloadButton)
        checkmark.translatesAutoresizingMaskIntoConstraints = false
        checkmark.contentMode = .scaleAspectFit
        checkmark.tintColor = .systemBlue
        contentView.addSubview(checkmark)
        NSLayoutConstraint.activate([
            checkmark.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            checkmark.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -6),
            checkmark.widthAnchor.constraint(equalToConstant: 26),
            checkmark.heightAnchor.constraint(equalToConstant: 26),
            qualityBadge.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            qualityBadge.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 6),
            qualityBadge.heightAnchor.constraint(equalToConstant: 18),
            qualityBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 36),
            reloadButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 6),
            reloadButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),
            reloadButton.widthAnchor.constraint(equalToConstant: 28),
            reloadButton.heightAnchor.constraint(equalToConstant: 28),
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
        qualityTask?.cancel()
        generator?.cancelAllCGImageGeneration()
        thumbnail.image = nil
        caption.text = nil
        qualityBadge.isHidden = true
        mediaURL = nil
        qualityURL = nil
        resolutionLabel = nil
        marksDegraded = false
        onReload = nil
        setSelectionMode(false)
    }

    func configure(_ video: SavedMedia, previewDimension: CGFloat) {
        let date = video.date.formatted(.dateTime.day().month().year())
        if mediaURL != video.url {
            task?.cancel()
            generator?.cancelAllCGImageGeneration()
            mediaURL = video.url
            caption.text = nil
            qualityBadge.isHidden = true
            accessibilityLabel = (video.isVideo ? "Видео, " : "Фото, ") + date
            thumbnail.image = ThumbnailCache.images.object(forKey: video.url as NSURL)
        }
        loadQualityBadge(for: video, date: date)
        if thumbnail.image != nil {
            if video.isVideo, caption.text == nil {
                loadDuration(of: video)
            }
            return
        }
        guard video.isVideo else {
            generator = nil
            let url = video.url
            task = Task { [weak self] in
                let image = await Task.detached {
                    MediaImage.load(url, maximumDimension: previewDimension)
                }.value
                guard !Task.isCancelled, let image else { return }
                ThumbnailCache.images.setObject(image, forKey: url as NSURL)
                guard self?.mediaURL == url else { return }
                self?.thumbnail.image = image
            }
            return
        }
        let asset = AVURLAsset(url: video.url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: previewDimension, height: previewDimension)
        let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        self.generator = generator
        let url = video.url
        task = Task { [weak self] in
            async let duration = asset.load(.duration)
            async let frame = generator.image(at: .zero)
            if let seconds = try? await duration.seconds, seconds.isFinite, self?.mediaURL == url {
                let text = Self.durationText(seconds)
                self?.caption.text = text
                self?.refreshAccessibility(date: date, duration: text)
            }
            if let image = try? await frame.image {
                let poster = UIImage(cgImage: image)
                ThumbnailCache.images.setObject(poster, forKey: url as NSURL)
                guard self?.mediaURL == url else { return }
                self?.thumbnail.image = poster
            }
        }
    }

    private func loadDuration(of video: SavedMedia) {
        let asset = AVURLAsset(url: video.url)
        let url = video.url
        let date = video.date.formatted(.dateTime.day().month().year())
        task = Task { [weak self] in
            guard let seconds = try? await asset.load(.duration).seconds, seconds.isFinite else { return }
            guard self?.mediaURL == url else { return }
            let text = Self.durationText(seconds)
            self?.caption.text = text
            self?.refreshAccessibility(date: date, duration: text)
        }
    }

    private func loadQualityBadge(for media: SavedMedia, date: String) {
        guard qualityURL != media.url else { return }
        qualityURL = media.url
        resolutionLabel = nil
        marksDegraded = false
        qualityBadge.isHidden = true
        let url = media.url
        qualityTask?.cancel()
        qualityTask = Task { [weak self] in
            let badge = await ImportedQuality.badge(for: media)
            guard !Task.isCancelled, self?.mediaURL == url else { return }
            self?.resolutionLabel = badge?.label
            self?.marksDegraded = badge?.degraded == true
            self?.qualityBadge.text = badge.map { " \($0.label) " }
            self?.qualityBadge.backgroundColor = badge?.degraded == true
                ? UIColor.systemOrange.withAlphaComponent(0.92)
                : UIColor.black.withAlphaComponent(0.55)
            self?.qualityBadge.isHidden = badge == nil
            self?.refreshAccessibility(date: date)
        }
    }

    private func refreshAccessibility(date: String, duration: String? = nil) {
        let isVideo = mediaURL.flatMap { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .movie) } == true
        var text = (isVideo ? "Видео, " : "Фото, ") + date
        if let resolutionLabel { text += ", " + resolutionLabel }
        if let duration = duration ?? caption.text, !duration.isEmpty { text += ", " + duration }
        if marksDegraded { text += ", сжатое качество" }
        accessibilityLabel = text
    }

    private static func durationText(_ seconds: Double) -> String {
        let whole = max(0, Int(seconds))
        if whole >= 3600 {
            return String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
        }
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}


private enum ThumbnailCache {
    static let images = NSCache<NSURL, UIImage>()
}

enum MediaImage {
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

private final class FittedVideoView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

final class LibraryPlayerViewController: AVPlayerViewController, UIGestureRecognizerDelegate {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscapeRight }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }
    var onClose: (() -> Void)?
    var isReadyToPage: Bool { zoom <= 1.01 }
    private var zoom: CGFloat = 1
    private var pan = CGPoint.zero
    private var pinchStartZoom: CGFloat = 1
    private var panStart = CGPoint.zero
    private var quarterTurns = 0
    private var sizeObservation: NSKeyValueObservation?
    private var chromeTimer: Timer?
    private weak var videoLayer: AVPlayerLayer?
    private var layerTakenOver = false
    private var systemVideoHidden = false
    private let fittedVideo = FittedVideoView()
    private let closeButton = UIButton()
    private let rotateButton = UIButton()
    private let editButton = UIButton()

    override var player: AVPlayer? {
        get { super.player }
        set {
            super.player = newValue
            observePresentationSize()
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        videoGravity = .resizeAspect
        fittedVideo.isHidden = true
        fittedVideo.isUserInteractionEnabled = false
        fittedVideo.playerLayer.videoGravity = .resizeAspect
        configureChrome()
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:)))
        pinch.delegate = self
        let panGesture = UIPanGestureRecognizer(target: self, action: #selector(pan(_:)))
        panGesture.delegate = self
        panGesture.maximumNumberOfTouches = 2
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        view.addGestureRecognizer(pinch)
        view.addGestureRecognizer(panGesture)
        view.addGestureRecognizer(doubleTap)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        chromeTimer?.invalidate()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.syncChrome() }
        RunLoop.main.add(timer, forMode: .common)
        chromeTimer = timer
        syncChrome()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        chromeTimer?.invalidate()
        chromeTimer = nil
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        view.bringSubviewToFront(closeButton)
        view.bringSubviewToFront(rotateButton)
        view.bringSubviewToFront(editButton)
        syncChrome()
        guard quarterTurns != 0 || zoom > 1.01 || pan != .zero else {
            videoGravity = .resizeAspect
            return
        }
        applyViewport()
    }

    private func configureChrome() {
        var closeConfiguration = UIButton.Configuration.glass()
        closeConfiguration.image = UIImage(systemName: "xmark")
        closeConfiguration.cornerStyle = .capsule
        closeButton.configuration = closeConfiguration
        closeButton.accessibilityLabel = "Закрыть видео"
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.addAction(UIAction { [weak self] _ in
            ButtonHaptics.shared.play()
            self?.onClose?()
        }, for: .touchUpInside)

        var rotateConfiguration = UIButton.Configuration.glass()
        rotateConfiguration.image = UIImage(systemName: "rotate.right")
        rotateConfiguration.cornerStyle = .capsule
        rotateButton.configuration = rotateConfiguration
        rotateButton.accessibilityLabel = "Повернуть"
        rotateButton.translatesAutoresizingMaskIntoConstraints = false
        rotateButton.addAction(UIAction { [weak self] _ in self?.rotateContent() }, for: .touchUpInside)

        var editConfiguration = UIButton.Configuration.glass()
        editConfiguration.image = UIImage(systemName: "scissors")
        editConfiguration.cornerStyle = .capsule
        editButton.configuration = editConfiguration
        editButton.accessibilityLabel = "Редактировать видео"
        editButton.translatesAutoresizingMaskIntoConstraints = false
        editButton.addAction(UIAction { [weak self] _ in self?.editContent() }, for: .touchUpInside)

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

    private func editContent() {
        ButtonHaptics.shared.play()
        guard let url = (player?.currentItem?.asset as? AVURLAsset)?.url else { return }
        player?.pause()
        showAppOverlay(VideoEditorViewController(url: url))
    }

    private func syncChrome() {
        let visible = systemControlsVisible()
        guard closeButton.alpha != (visible ? 1 : 0) else { return }
        UIView.animate(withDuration: 0.2) {
            self.closeButton.alpha = visible ? 1 : 0
            self.rotateButton.alpha = visible ? 1 : 0
            self.editButton.alpha = visible ? 1 : 0
        }
        closeButton.isUserInteractionEnabled = visible
        rotateButton.isUserInteractionEnabled = visible
        editButton.isUserInteractionEnabled = visible
    }

    func showPagedVideo() {
        quarterTurns = 0
        zoom = 1
        pan = .zero
        videoGravity = .resizeAspect
        let layer = videoLayer ?? playerLayer(in: view.layer)
        videoLayer = layer
        if layerTakenOver {
            layer?.setAffineTransform(.identity)
            layer?.frame = view.bounds
        }
        layerTakenOver = false
        layer?.setAffineTransform(.identity)
        observePresentationSize()
        applyViewport()
        player?.play()
    }

    /// The player does not publish whether its transport is on screen. Walk the real buttons: their containers often stay opaque while the buttons fade.
    private func systemControlsVisible() -> Bool {
        var smallFound = 0
        var smallVisible = 0
        var barFound = false
        var barVisible = false
        func walk(_ candidate: UIView, ancestorsShown: Bool) {
            if candidate === closeButton || candidate === rotateButton || candidate === editButton || candidate === contentOverlayView { return }
            if isVideoSurface(candidate) { return }
            let shown = ancestorsShown && !candidate.isHidden && candidate.alpha > 0.2
            if isSystemChrome(candidate) {
                let small = candidate.bounds.height > 8 && candidate.bounds.height < 96 && candidate.bounds.width < 180
                if small {
                    smallFound += 1
                    if shown { smallVisible += 1 }
                } else if candidate.bounds.height > 8 {
                    barFound = true
                    if shown { barVisible = true }
                }
            }
            let childrenShown = ancestorsShown && !candidate.isHidden && candidate.alpha > 0.05
            for child in candidate.subviews {
                walk(child, ancestorsShown: childrenShown)
            }
        }
        walk(view, ancestorsShown: true)
        if smallFound > 0 { return smallVisible > 0 }
        if barFound { return barVisible }
        return true
    }

    private func isSystemChrome(_ candidate: UIView) -> Bool {
        if candidate is UIControl { return true }
        if candidate.accessibilityTraits.contains(.button), candidate.bounds.height > 8, candidate.bounds.height < 96 {
            return true
        }
        let name = String(describing: type(of: candidate))
        return name.contains("Button") || name.contains("Transport") || name.contains("Playback")
            || name.contains("Scrubber") || name.contains("Volume") || name.contains("ControlBar")
    }

    private func isVideoSurface(_ candidate: UIView) -> Bool {
        if candidate.layer is AVPlayerLayer { return true }
        if candidate.layer.sublayers?.contains(where: { $0 is AVPlayerLayer }) == true { return true }
        let name = String(describing: type(of: candidate))
        return name.contains("PlayerLayer") || name.contains("VideoLayer")
    }

    private func rotateContent() {
        ButtonHaptics.shared.play()
        quarterTurns = (quarterTurns + 1) % 4
        zoom = 1
        pan = .zero
        applyViewport()
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer is UIPanGestureRecognizer else { return true }
        guard zoom > 1.01 else { return false }
        let transportTop = view.bounds.height - view.safeAreaInsets.bottom - 72
        return gestureRecognizer.location(in: view).y < transportTop
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        let isZoom = gestureRecognizer is UIPinchGestureRecognizer || gestureRecognizer is UIPanGestureRecognizer
        let otherIsZoom = other is UIPinchGestureRecognizer || other is UIPanGestureRecognizer
        return isZoom && otherIsZoom
    }

    @objc private func pinch(_ gesture: UIPinchGestureRecognizer) {
        if gesture.state == .began { pinchStartZoom = zoom }
        guard gesture.state == .began || gesture.state == .changed else { return }
        zoom = min(6, max(1, pinchStartZoom * gesture.scale))
        if zoom <= 1 { pan = .zero }
        pan = clampedPan(pan)
        applyViewport()
    }

    @objc private func pan(_ gesture: UIPanGestureRecognizer) {
        if gesture.state == .began { panStart = pan }
        guard gesture.state == .began || gesture.state == .changed else { return }
        let translation = gesture.translation(in: view)
        pan = clampedPan(CGPoint(x: panStart.x + translation.x, y: panStart.y + translation.y))
        applyViewport()
    }

    @objc private func doubleTap(_ gesture: UITapGestureRecognizer) {
        if zoom > 1 {
            zoom = 1
            pan = .zero
        } else {
            zoom = 3
            let point = gesture.location(in: view)
            let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            pan = clampedPan(CGPoint(x: (center.x - point.x) * zoom, y: (center.y - point.y) * zoom))
        }
        applyViewport()
    }

    private func observePresentationSize() {
        sizeObservation = player?.currentItem?.observe(\.presentationSize, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.applyViewport() }
        }
    }

    private func applyViewport() {
        let layer = videoLayer ?? playerLayer(in: view.layer)
        videoLayer = layer
        let full = CGRect(x: 0, y: 0, width: 1, height: 1)
        let resting = quarterTurns == 0 && zoom <= 1.01 && pan == .zero
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if quarterTurns == 0 {
            hideFittedVideo()
            if layerTakenOver {
                videoGravity = .resizeAspect
                layer?.setAffineTransform(.identity)
                layer?.frame = view.bounds
                layerTakenOver = false
            }
            if resting {
                layer?.setAffineTransform(.identity)
            } else {
                layer?.setAffineTransform(CGAffineTransform(scaleX: zoom, y: zoom)
                    .translatedBy(x: pan.x / zoom, y: pan.y / zoom))
            }
        } else {
            showFittedVideo()
        }
        CATransaction.commit()
        let viewport = (zoom <= 1.01 && pan == .zero) ? full : visibleNormalizedRect()
        let camera = (UIApplication.shared.delegate as? AppDelegate)?.cameraController
        camera?.updateLibraryVideoRotation(quarterTurns)
        camera?.updateLibraryVideoViewport(viewport)
    }

    /// The player controller resets its own layer to the full view on every layout. A rotation
    /// applied there gets stretched. This view sits in the content overlay, which the controller does not resize.
    private func showFittedVideo() {
        let nativeSize = player?.currentItem?.presentationSize ?? .zero
        guard nativeSize.width > 1, nativeSize.height > 1, let overlay = contentOverlayView else { return }
        if fittedVideo.superview !== overlay {
            overlay.addSubview(fittedVideo)
        }
        overlay.backgroundColor = .black
        overlay.clipsToBounds = true
        fittedVideo.isHidden = false
        fittedVideo.playerLayer.player = player
        fittedVideo.playerLayer.videoGravity = .resizeAspect
        let oriented = baseFitRect()
        let scaled = CGSize(width: oriented.width * zoom, height: oriented.height * zoom)
        let preRotation = quarterTurns % 2 == 1
            ? CGSize(width: scaled.height, height: scaled.width)
            : scaled
        let center = CGPoint(x: view.bounds.midX + pan.x, y: view.bounds.midY + pan.y)
        UIView.performWithoutAnimation {
            fittedVideo.transform = .identity
            fittedVideo.bounds = CGRect(origin: .zero, size: preRotation)
            fittedVideo.center = overlay.convert(center, from: view)
            fittedVideo.transform = CGAffineTransform(rotationAngle: CGFloat(quarterTurns) * .pi / 2)
        }
        setSystemVideoHidden(true)
        view.bringSubviewToFront(closeButton)
        view.bringSubviewToFront(rotateButton)
        view.bringSubviewToFront(editButton)
    }

    private func hideFittedVideo() {
        fittedVideo.isHidden = true
        fittedVideo.playerLayer.player = nil
        fittedVideo.transform = .identity
        contentOverlayView?.backgroundColor = .clear
        setSystemVideoHidden(false)
    }

    private func setSystemVideoHidden(_ hidden: Bool) {
        guard let system = videoLayer, system !== view.layer else { return }
        if hidden {
            system.opacity = 0
            systemVideoHidden = true
        } else if systemVideoHidden {
            system.opacity = 1
            systemVideoHidden = false
        }
    }

    private func playerLayer(in layer: CALayer) -> AVPlayerLayer? {
        if let playerLayer = layer as? AVPlayerLayer { return playerLayer }
        for child in layer.sublayers ?? [] {
            if let found = playerLayer(in: child) { return found }
        }
        return nil
    }

    private func baseFitRect() -> CGRect {
        let viewSize = view.bounds.size
        let native = player?.currentItem?.presentationSize ?? .zero
        let video = quarterTurns % 2 == 1 ? CGSize(width: native.height, height: native.width) : native
        guard video.width > 0, video.height > 0, viewSize.width > 0, viewSize.height > 0 else { return view.bounds }
        let scale = min(viewSize.width / video.width, viewSize.height / video.height)
        let size = CGSize(width: video.width * scale, height: video.height * scale)
        return CGRect(x: (viewSize.width - size.width) / 2, y: (viewSize.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    private func clampedPan(_ proposed: CGPoint) -> CGPoint {
        let viewSize = view.bounds.size
        let base = baseFitRect()
        let z = max(zoom, 1)
        let center = CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)
        var result = proposed
        let width = base.width * z
        if width <= viewSize.width + 0.5 {
            result.x = 0
        } else {
            let origin = center.x - (center.x - base.minX) * z
            result.x = min(max(proposed.x, viewSize.width - width - origin), -origin)
        }
        let height = base.height * z
        if height <= viewSize.height + 0.5 {
            result.y = 0
        } else {
            let origin = center.y - (center.y - base.minY) * z
            result.y = min(max(proposed.y, viewSize.height - height - origin), -origin)
        }
        return result
    }

    private func visibleNormalizedRect() -> CGRect {
        let full = CGRect(x: 0, y: 0, width: 1, height: 1)
        let viewSize = view.bounds.size
        let video = player?.currentItem?.presentationSize ?? .zero
        guard video.width > 0, video.height > 0, viewSize.width > 0, viewSize.height > 0 else { return full }
        let base = baseFitRect()
        let z = max(zoom, 1)
        let center = CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)
        let zoomed = CGRect(
            x: center.x - (center.x - base.minX) * z + pan.x,
            y: center.y - (center.y - base.minY) * z + pan.y,
            width: base.width * z,
            height: base.height * z
        )
        let visible = CGRect(origin: .zero, size: viewSize).intersection(zoomed)
        guard !visible.isNull, zoomed.width > 0, zoomed.height > 0 else { return full }
        return CGRect(
            x: (visible.minX - zoomed.minX) / zoomed.width,
            y: (visible.minY - zoomed.minY) / zoomed.height,
            width: visible.width / zoomed.width,
            height: visible.height / zoomed.height
        )
    }
}

private final class PhotoViewController: UIViewController, UIScrollViewDelegate {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscapeRight }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }
    private var currentURL: URL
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
        scrollView.contentOffset = CGPoint(
            x: max(0, (size.width - viewport.width) / 2) - scrollView.contentInset.left,
            y: max(0, (size.height - viewport.height) / 2) - scrollView.contentInset.top
        )
        scrollView.isScrollEnabled = false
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
        guard let image = imageView.image, imageView.frame.width > 0, imageView.frame.height > 0 else { return }
        let visible = CGRect(origin: scrollView.contentOffset, size: scrollView.bounds.size)
        let intersection = visible.intersection(imageView.frame)
        guard !intersection.isNull else { return }
        let normalized = CGRect(
            x: (intersection.minX - imageView.frame.minX) / imageView.frame.width,
            y: (intersection.minY - imageView.frame.minY) / imageView.frame.height,
            width: intersection.width / imageView.frame.width,
            height: intersection.height / imageView.frame.height
        )
        (UIApplication.shared.delegate as? AppDelegate)?.cameraController?.updateLibraryPhotoViewport(normalized)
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
            showAppOverlay(PhotoEditorViewController(url: currentURL))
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
        (UIApplication.shared.delegate as? AppDelegate)?.cameraController?.showLibraryPhotoOnTV(shown)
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
        (UIApplication.shared.delegate as? AppDelegate)?.cameraController?.clearLibraryMediaOnTV()
    }
}
