import AVFoundation
import UIKit

// MARK: - Trim control

final class TrimControlView: UIView {
    var onRangeChanged: ((Double, Double) -> Void)?
    var onScrub: ((Double) -> Void)?
    var onSeek: ((Double) -> Void)?

    private var duration: Double = 0
    private var startValue: Double = 0
    private var endValue: Double = 0
    private var currentTime: Double = 0
    private let minimumRange: Double = 0.5

    private let strip = UIView()
    private var thumbnails: [UIImageView] = []
    private let dimLeft = UIView()
    private let dimRight = UIView()
    private let selection = UIView()
    private let playhead = UIView()
    private let leftHandle = TrimHandleView(direction: .left)
    private let rightHandle = TrimHandleView(direction: .right)
    private var dragStartValue: Double = 0
    private var dragEndValue: Double = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        strip.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        strip.layer.cornerRadius = 4
        strip.clipsToBounds = true
        addSubview(strip)
        for _ in 0..<10 {
            let imageView = UIImageView()
            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            thumbnails.append(imageView)
            strip.addSubview(imageView)
        }
        for dim in [dimLeft, dimRight] {
            dim.backgroundColor = UIColor.black.withAlphaComponent(0.65)
            addSubview(dim)
        }
        selection.layer.borderColor = UIColor.systemYellow.cgColor
        selection.layer.borderWidth = 2
        selection.layer.cornerRadius = 4
        selection.isUserInteractionEnabled = false
        addSubview(selection)
        playhead.backgroundColor = .white
        addSubview(playhead)
        addSubview(leftHandle)
        addSubview(rightHandle)

        let leftPan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        leftHandle.addGestureRecognizer(leftPan)
        leftHandle.tag = 1
        let rightPan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        rightHandle.addGestureRecognizer(rightPan)
        rightHandle.tag = 2
        let seekPan = UIPanGestureRecognizer(target: self, action: #selector(seekPan(_:)))
        strip.addGestureRecognizer(seekPan)
        let seekTap = UITapGestureRecognizer(target: self, action: #selector(seekTap(_:)))
        strip.addGestureRecognizer(seekTap)
    }

    required init?(coder: NSCoder) { fatalError("Use init()") }

    func configure(duration: Double) {
        self.duration = duration
        startValue = 0
        endValue = duration
        currentTime = 0
        setNeedsLayout()
    }

    func setThumbnails(_ images: [UIImage]) {
        for (index, imageView) in thumbnails.enumerated() {
            imageView.image = index < images.count ? images[index] : nil
        }
    }

    func setCurrentTime(_ time: Double) {
        currentTime = time
        setNeedsLayout()
    }

    private var inset: CGFloat { 20 }
    private var stripRect: CGRect {
        CGRect(x: inset, y: 4, width: max(1, bounds.width - inset * 2), height: max(1, bounds.height - 8))
    }

    private func x(for time: Double) -> CGFloat {
        let rect = stripRect
        guard duration > 0 else { return rect.minX }
        return rect.minX + rect.width * CGFloat(time / duration)
    }

    private func time(forX x: CGFloat) -> Double {
        let rect = stripRect
        guard rect.width > 0, duration > 0 else { return 0 }
        return Double(min(1, max(0, (x - rect.minX) / rect.width))) * duration
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let rect = stripRect
        strip.frame = rect
        let cellWidth = rect.width / CGFloat(max(1, thumbnails.count))
        for (index, imageView) in thumbnails.enumerated() {
            imageView.frame = CGRect(x: CGFloat(index) * cellWidth, y: 0, width: cellWidth, height: rect.height)
        }
        let startX = x(for: startValue)
        let endX = x(for: endValue)
        dimLeft.frame = CGRect(x: rect.minX, y: rect.minY, width: max(0, startX - rect.minX), height: rect.height)
        dimRight.frame = CGRect(x: endX, y: rect.minY, width: max(0, rect.maxX - endX), height: rect.height)
        selection.frame = CGRect(x: startX, y: rect.minY, width: max(0, endX - startX), height: rect.height)
        playhead.frame = CGRect(x: x(for: currentTime) - 1, y: rect.minY - 2, width: 2, height: rect.height + 4)
        leftHandle.frame = CGRect(x: startX - inset, y: 0, width: inset, height: bounds.height)
        rightHandle.frame = CGRect(x: endX, y: 0, width: inset, height: bounds.height)
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard duration > 0, let handle = gesture.view else { return }
        if gesture.state == .began {
            dragStartValue = startValue
            dragEndValue = endValue
        }
        guard gesture.state == .began || gesture.state == .changed else { return }
        let delta = Double(gesture.translation(in: self).x / max(1, stripRect.width)) * duration
        if handle.tag == 1 {
            startValue = min(max(0, dragStartValue + delta), endValue - minimumRange)
            onScrub?(startValue)
        } else {
            endValue = max(min(duration, dragEndValue + delta), startValue + minimumRange)
            onScrub?(endValue)
        }
        onRangeChanged?(startValue, endValue)
        setNeedsLayout()
    }

    @objc private func seekPan(_ gesture: UIPanGestureRecognizer) {
        guard gesture.state == .began || gesture.state == .changed else { return }
        let time = time(forX: gesture.location(in: self).x)
        currentTime = time
        onSeek?(time)
        setNeedsLayout()
    }

    @objc private func seekTap(_ gesture: UITapGestureRecognizer) {
        let time = time(forX: gesture.location(in: self).x)
        currentTime = time
        onSeek?(time)
        setNeedsLayout()
    }
}

private final class TrimHandleView: UIView {
    enum Direction { case left, right }
    init(direction: Direction) {
        super.init(frame: .zero)
        backgroundColor = .systemYellow
        layer.cornerRadius = 4
        let imageView = UIImageView(image: UIImage(systemName: direction == .left ? "chevron.left" : "chevron.right"))
        imageView.tintColor = .black
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: centerYAnchor),
            imageView.widthAnchor.constraint(equalToConstant: 10),
            imageView.heightAnchor.constraint(equalToConstant: 16)
        ])
    }

    required init?(coder: NSCoder) { fatalError("Use init(direction:)") }
}
