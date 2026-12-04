import UIKit
import Photos

final class DeviceMediaPickerController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscapeRight }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }
    var onImport: (([PHAsset]) -> Void)?
    private struct AlbumChoice {
        let id: String
        let title: String
        let collection: PHAssetCollection?
    }

    private var assets: PHFetchResult<PHAsset>?
    private var albums: [AlbumChoice] = []
    private var currentAlbumID = "all"
    private var selected: Set<String> = []
    private let collection: UICollectionView
    private let status = UILabel()
    private let albumButton = UIButton(type: .system)
    private let importButton = UIButton()
    private let emptyLabel = UILabel()
    private let manager = PHCachingImageManager()

    init() {
        let layout = UICollectionViewFlowLayout()
        layout.minimumLineSpacing = 2
        layout.minimumInteritemSpacing = 2
        collection = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("Use init()") }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black
        var config = UIButton.Configuration.glass()
        config.image = UIImage(systemName: "xmark")
        let close = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            ButtonHaptics.shared.play()
            self?.closeAppOverlay()
        })
        close.accessibilityLabel = "Закрыть импорт"
        close.heightAnchor.constraint(equalToConstant: 44).isActive = true
        config.image = nil
        config.title = "Импорт"
        importButton.configuration = config
        importButton.addTarget(self, action: #selector(importSelected), for: .touchUpInside)
        importButton.isEnabled = false
        importButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
        status.text = "Доступ к Фото…"
        status.textColor = .white
        status.font = .preferredFont(forTextStyle: .headline)
        status.textAlignment = .center
        status.numberOfLines = 2
        status.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(status)
        albumButton.configuration = albumConfiguration(title: "Все фото")
        albumButton.showsMenuAsPrimaryAction = true
        albumButton.isHidden = true
        albumButton.accessibilityLabel = "Альбом"
        albumButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        albumButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(albumButton)
        let spacer = UIView()
        spacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        let header = UIStackView(arrangedSubviews: [close, spacer, importButton])
        header.spacing = 12
        header.alignment = .center
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)
        collection.dataSource = self
        collection.delegate = self
        collection.allowsMultipleSelection = true
        collection.backgroundColor = .black
        emptyLabel.textColor = .secondaryLabel
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        emptyLabel.isHidden = true
        collection.backgroundView = emptyLabel
        collection.register(DeviceMediaCell.self, forCellWithReuseIdentifier: "Asset")
        collection.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collection)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            header.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            header.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            header.heightAnchor.constraint(equalToConstant: 44),
            close.widthAnchor.constraint(equalToConstant: 44),
            albumButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            albumButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            albumButton.leadingAnchor.constraint(greaterThanOrEqualTo: close.trailingAnchor, constant: 8),
            albumButton.trailingAnchor.constraint(lessThanOrEqualTo: importButton.leadingAnchor, constant: -8),
            status.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            status.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            status.leadingAnchor.constraint(greaterThanOrEqualTo: close.trailingAnchor, constant: 8),
            status.trailingAnchor.constraint(lessThanOrEqualTo: importButton.leadingAnchor, constant: -8),
            collection.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
            collection.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collection.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collection.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        view.bringSubviewToFront(status)
        view.bringSubviewToFront(albumButton)
        Task { [weak self] in
            let authorization = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            guard let self, isViewLoaded else { return }
            guard authorization == .authorized || authorization == .limited else {
                status.text = "Разрешите доступ к Фото в настройках"
                status.numberOfLines = 2
                return
            }
            loadAlbums()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        view.bringSubviewToFront(status)
        view.bringSubviewToFront(albumButton)
    }

    private func albumConfiguration(title: String) -> UIButton.Configuration {
        var config = UIButton.Configuration.plain()
        config.title = title
        config.image = UIImage(systemName: "chevron.down",
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        config.imagePlacement = .trailing
        config.imagePadding = 6
        config.baseForegroundColor = .white
        config.titleLineBreakMode = .byTruncatingTail
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = .preferredFont(forTextStyle: .headline)
            return outgoing
        }
        config.contentInsets = .zero
        return config
    }

    private func loadAlbums() {
        let subtypes: [PHAssetCollectionSubtype] = [
            .smartAlbumAllHidden, .smartAlbumFavorites, .smartAlbumVideos, .smartAlbumSelfPortraits,
            .smartAlbumScreenshots, .smartAlbumLivePhotos, .smartAlbumBursts, .smartAlbumPanoramas,
            .smartAlbumSlomoVideos, .smartAlbumTimelapses, .smartAlbumRecentlyAdded, .smartAlbumCinematic,
            .smartAlbumLongExposures, .smartAlbumAnimated, .smartAlbumDepthEffect, .smartAlbumRAW
        ]
        var smart: [AlbumChoice] = []
        for subtype in subtypes {
            PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: subtype, options: nil)
                .enumerateObjects { collection, _, _ in
                    let hiddenAlbum = subtype == .smartAlbumAllHidden
                    guard hiddenAlbum || collection.estimatedAssetCount != 0 else { return }
                    smart.append(AlbumChoice(id: collection.localIdentifier,
                                             title: collection.localizedTitle ?? "Альбом",
                                             collection: collection))
                }
        }
        var user: [AlbumChoice] = []
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
            .enumerateObjects { collection, _, _ in
                user.append(AlbumChoice(id: collection.localIdentifier,
                                        title: collection.localizedTitle ?? "Альбом",
                                        collection: collection))
            }
        user.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        albums = [AlbumChoice(id: "all", title: "Все фото", collection: nil)] + smart + user
        showAlbum(albums[0])
    }

    private func showAlbum(_ album: AlbumChoice) {
        currentAlbumID = album.id
        selected.removeAll()
        albumButton.configuration = albumConfiguration(title: album.title)
        albumButton.accessibilityValue = album.title
        albumButton.menu = albumMenu()
        albumButton.isHidden = false
        status.isHidden = true
        view.bringSubviewToFront(albumButton)
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d",
                                         PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        if album.collection?.assetCollectionSubtype == .smartAlbumAllHidden {
            options.includeHiddenAssets = true
        }
        if let collection = album.collection {
            assets = PHAsset.fetchAssets(in: collection, options: options)
        } else {
            assets = PHAsset.fetchAssets(with: options)
        }
        emptyLabel.text = "В этом альбоме нет фото и видео"
        emptyLabel.isHidden = (assets?.count ?? 0) > 0
        collection.reloadData()
        collection.setContentOffset(.zero, animated: false)
        updateSelection()
    }

    private func albumMenu() -> UIMenu {
        let actions = albums.map { album in
            UIAction(title: album.title, state: album.id == currentAlbumID ? .on : .off) { [weak self] _ in
                ButtonHaptics.shared.play()
                self?.showAlbum(album)
            }
        }
        return UIMenu(children: actions)
    }

    @objc private func importSelected() {
        var items: [PHAsset] = []
        assets?.enumerateObjects { asset, _, _ in
            if self.selected.contains(asset.localIdentifier) { items.append(asset) }
        }
        guard !items.isEmpty else { return }
        ButtonHaptics.shared.play()
        let callback = onImport
        closeAppOverlay { callback?(items) }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        assets?.count ?? 0
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "Asset", for: indexPath) as! DeviceMediaCell
        let width = floor((collectionView.bounds.width - 8) / 5)
        guard let asset = assets?.object(at: indexPath.item) else { return cell }
        cell.configure(asset, manager: manager,
                       target: CGSize(width: width * traitCollection.displayScale, height: width * traitCollection.displayScale))
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard let asset = assets?.object(at: indexPath.item) else { return }
        if selected.contains(asset.localIdentifier) {
            collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let asset = assets?.object(at: indexPath.item) else { return }
        selected.insert(asset.localIdentifier)
        updateSelection()
    }

    func collectionView(_ collectionView: UICollectionView, didDeselectItemAt indexPath: IndexPath) {
        guard let asset = assets?.object(at: indexPath.item) else { return }
        selected.remove(asset.localIdentifier)
        updateSelection()
    }

    private func updateSelection() {
        ButtonHaptics.shared.play()
        importButton.configuration?.title = selected.isEmpty ? "Импорт" : "Импорт (\(selected.count))"
        importButton.isEnabled = !selected.isEmpty
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        let side = floor((collectionView.bounds.width - 8) / 5)
        return CGSize(width: side, height: side)
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate { _ in self.collection.collectionViewLayout.invalidateLayout() }
    }
}

private final class DeviceMediaCell: UICollectionViewCell {
    private let image = UIImageView()
    private let checkmark = UIImageView()
    private let caption = UILabel()
    private var request: PHImageRequestID?
    private weak var manager: PHImageManager?
    private var assetID: String?
    private var hasSharpImage = false

    override var isSelected: Bool {
        didSet {
            checkmark.image = UIImage(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            accessibilityTraits = isSelected ? [.button, .selected] : .button
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        image.contentMode = .scaleAspectFill
        image.clipsToBounds = true
        checkmark.image = UIImage(systemName: "circle")
        checkmark.tintColor = .systemBlue
        caption.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        caption.textColor = .white
        caption.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        caption.textAlignment = .right
        isAccessibilityElement = true
        accessibilityTraits = .button
        for child in [image, checkmark, caption] {
            child.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(child)
        }
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            image.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            image.topAnchor.constraint(equalTo: contentView.topAnchor),
            image.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            checkmark.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            checkmark.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -6),
            checkmark.widthAnchor.constraint(equalToConstant: 26),
            checkmark.heightAnchor.constraint(equalToConstant: 26),
            caption.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            caption.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            caption.trailingAnchor.constraint(equalTo: contentView.trailingAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }

    override func prepareForReuse() {
        super.prepareForReuse()
        if let request { manager?.cancelImageRequest(request) }
        request = nil
        assetID = nil
        hasSharpImage = false
        image.image = nil
    }

    func configure(_ asset: PHAsset, manager: PHImageManager, target: CGSize) {
        if let request { self.manager?.cancelImageRequest(request) }
        self.manager = manager
        assetID = asset.localIdentifier
        accessibilityLabel = (asset.mediaType == .video ? "Видео" : "Фото") +
            (asset.creationDate.map { ", " + $0.formatted(.dateTime.day().month().year()) } ?? "")
        image.image = nil
        hasSharpImage = false
        caption.text = asset.mediaType == .video
            ? String(format: "%d:%02d", Int(asset.duration) / 60, Int(asset.duration) % 60) : nil
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .exact
        options.version = .current
        options.isNetworkAccessAllowed = true
        request = manager.requestImage(for: asset, targetSize: target, contentMode: .aspectFill, options: options) { [weak self] result, info in
            let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) == true
            DispatchQueue.main.async {
                guard let self, self.assetID == asset.localIdentifier, let result else { return }
                if degraded, self.hasSharpImage { return }
                if !degraded { self.hasSharpImage = true }
                self.image.image = result
            }
        }
    }
}
