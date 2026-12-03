import UIKit
import Photos

final class DeviceMediaPickerController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    var onImport: (([PHAsset]) -> Void)?
    private var assets: [PHAsset] = []
    private var selected: Set<String> = []
    private let collection: UICollectionView
    private let status = UILabel()
    private let importButton = UIButton()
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
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let header = UIStackView(arrangedSubviews: [close, status, importButton])
        header.spacing = 12
        header.alignment = .center
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)
        collection.dataSource = self
        collection.delegate = self
        collection.allowsMultipleSelection = true
        collection.backgroundColor = .black
        collection.register(DeviceMediaCell.self, forCellWithReuseIdentifier: "Asset")
        collection.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collection)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            header.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            header.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            header.heightAnchor.constraint(equalToConstant: 44),
            close.widthAnchor.constraint(equalToConstant: 44),
            collection.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
            collection.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collection.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collection.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        Task { [weak self] in
            let authorization = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            guard let self, viewIfLoaded?.window != nil else { return }
            guard authorization == .authorized || authorization == .limited else {
                status.text = "Разрешите доступ к Фото в настройках"
                status.numberOfLines = 2
                return
            }
            assets = await Task.detached {
                let options = PHFetchOptions()
                options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d",
                                                 PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
                options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
                let result = PHAsset.fetchAssets(with: options)
                return (0..<result.count).map { result.object(at: $0) }
            }.value
            status.text = assets.isEmpty ? "Нет доступных фото и видео" : "Фото и видео"
            collection.reloadData()
        }
    }

    @objc private func importSelected() {
        let items = assets.filter { selected.contains($0.localIdentifier) }
        guard !items.isEmpty else { return }
        ButtonHaptics.shared.play()
        let callback = onImport
        closeAppOverlay { callback?(items) }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { assets.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "Asset", for: indexPath) as! DeviceMediaCell
        let width = floor((collectionView.bounds.width - 8) / 5)
        cell.configure(assets[indexPath.item], manager: manager,
                       target: CGSize(width: width * traitCollection.displayScale, height: width * traitCollection.displayScale))
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        if selected.contains(assets[indexPath.item].localIdentifier) {
            collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        selected.insert(assets[indexPath.item].localIdentifier)
        updateSelection()
    }

    func collectionView(_ collectionView: UICollectionView, didDeselectItemAt indexPath: IndexPath) {
        selected.remove(assets[indexPath.item].localIdentifier)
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
        image.image = nil
    }

    func configure(_ asset: PHAsset, manager: PHImageManager, target: CGSize) {
        if let request { self.manager?.cancelImageRequest(request) }
        self.manager = manager
        assetID = asset.localIdentifier
        accessibilityLabel = (asset.mediaType == .video ? "Видео" : "Фото") +
            (asset.creationDate.map { ", " + $0.formatted(.dateTime.day().month().year()) } ?? "")
        image.image = nil
        caption.text = asset.mediaType == .video
            ? String(format: "%d:%02d", Int(asset.duration) / 60, Int(asset.duration) % 60) : nil
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.isNetworkAccessAllowed = true
        request = manager.requestImage(for: asset, targetSize: target, contentMode: .aspectFill, options: options) { [weak self] result, _ in
            DispatchQueue.main.async {
                guard let self, self.assetID == asset.localIdentifier else { return }
                self.image.image = result
            }
        }
    }
}
