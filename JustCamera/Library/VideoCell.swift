import AVFoundation
import UIKit

final class VideoCell: UICollectionViewCell {
    private final class Scrim: UIView {
        override class var layerClass: AnyClass { CAGradientLayer.self }

        override init(frame: CGRect) {
            super.init(frame: frame)
            let gradient = layer as! CAGradientLayer
            gradient.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.72).cgColor]
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { fatalError("Use init(frame:)") }
    }

    private let thumbnail = UIImageView()
    private let scrim = Scrim()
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
        checkmark.image = UIImage(systemName: isSelected ? "checkmark.circle.fill" : "circle")
        checkmark.tintColor = .white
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
        thumbnail.translatesAutoresizingMaskIntoConstraints = false
        scrim.translatesAutoresizingMaskIntoConstraints = false
        scrim.isHidden = true
        caption.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(thumbnail)
        contentView.addSubview(scrim)
        contentView.addSubview(caption)
        checkmark.translatesAutoresizingMaskIntoConstraints = false
        checkmark.contentMode = .scaleAspectFit
        checkmark.tintColor = .systemBlue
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
            scrim.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            scrim.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            scrim.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            scrim.heightAnchor.constraint(equalTo: contentView.heightAnchor, multiplier: 0.42),
            caption.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 6),
            caption.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -6),
            caption.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4)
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
        scrim.isHidden = true
        mediaURL = nil
        setSelectionMode(false)
    }

    func configure(_ video: SavedMedia, previewDimension: CGFloat) {
        scrim.isHidden = !video.isVideo
        let date = video.date.formatted(.dateTime.day().month().year())
        if mediaURL != video.url {
            task?.cancel()
            generator?.cancelAllCGImageGeneration()
            mediaURL = video.url
            caption.text = nil
            accessibilityLabel = (video.isVideo ? "Видео, " : "Фото, ") + date
            thumbnail.image = ThumbnailCache.images.object(forKey: video.url as NSURL)
        }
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
            if let seconds = try? await duration.seconds, seconds.isFinite, self?.mediaURL == url {
                let text = Self.durationText(seconds)
                self?.caption.text = text
                self?.accessibilityLabel = "Видео, " + date + ", " + text
            }
            if let cover = await Task.detached(operation: { CoverStore.image(for: url) }).value {
                ThumbnailCache.images.setObject(cover, forKey: url as NSURL)
                guard self?.mediaURL == url else { return }
                self?.thumbnail.image = cover
                return
            }
            async let frame = generator.image(at: .zero)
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
            self?.accessibilityLabel = "Видео, " + date + ", " + text
        }
    }

    private static func durationText(_ seconds: Double) -> String {
        let whole = max(0, Int(seconds))
        if whole >= 3600 {
            return String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
        }
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}
