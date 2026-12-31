import AVFoundation
import MediaStorage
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
        thumbnail.image = nil
        caption.text = nil
        scrim.isHidden = true
        mediaURL = nil
        setSelectionMode(false)
    }

    func configure(_ video: SavedMedia, previewDimension: CGFloat) {
        task?.cancel()
        let url = video.url
        let isVideo = video.isVideo
        mediaURL = url
        scrim.isHidden = !isVideo
        accessibilityLabel = (isVideo ? "Видео, " : "Фото, ") + video.date.formatted(.dateTime.day().month().year())
        thumbnail.image = ThumbnailCache.inMemory(url)
        // Cancelled on reuse: cells scrolled past must not hold up the ones on screen.
        task = Task { [weak self] in
            async let image = ThumbnailCache.image(for: url, isVideo: isVideo, maximumDimension: previewDimension)
            if isVideo { await self?.showDuration(of: url) }
            guard let image = await image, self?.mediaURL == url else { return }
            self?.thumbnail.image = image
        }
    }

    private func showDuration(of url: URL) async {
        guard let seconds = try? await AVURLAsset(url: url).load(.duration).seconds, seconds.isFinite,
              mediaURL == url else { return }
        let text = VideoProgressBar.timeText(seconds, centiseconds: false)
        caption.text = text
        accessibilityLabel = (accessibilityLabel ?? "") + ", " + text
    }
}
