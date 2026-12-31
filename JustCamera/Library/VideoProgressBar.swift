import AVFoundation
import UIKit

/// A slider that scrubs relative to the finger: a touch anywhere on the bar does not move the
/// value, only the finger's shift from where it landed does. Reports the scrub through closures: control events of a
/// slider whose tracking is overridden do not reliably include the touch-up.
final class ScrubSlider: UISlider {
    var onBegin: (() -> Void)?
    var onChange: (() -> Void)?
    /// Called once per touch, however it ends.
    var onEnd: (() -> Void)?
    private var isTouching = false
    private var startX: CGFloat = 0
    private var startValue: Float = 0

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        isTouching = true
        startX = touch.location(in: self).x
        startValue = value
        onBegin?()
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        moveValue(to: touch)
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        super.endTracking(touch, with: event)
        finish()
    }

    override func cancelTracking(with event: UIEvent?) {
        super.cancelTracking(with: event)
        finish()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        finish()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        finish()
    }

    private func finish() {
        guard isTouching else { return }
        isTouching = false
        onEnd?()
    }

    /// The bar is thin; the whole height of the panel around it takes touches.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -8, dy: -22).contains(point)
    }

    private func moveValue(to touch: UITouch) {
        let track = trackRect(forBounds: bounds)
        guard track.width > 0 else { return }
        let shift = Float((touch.location(in: self).x - startX) / track.width)
        let target = startValue + shift * (maximumValue - minimumValue)
        setValue(min(max(target, minimumValue), maximumValue), animated: false)
        onChange?()
    }
}

/// Play, progress and sound for the video on screen in the media viewer.
final class VideoProgressBar: UIView {
    static let height: CGFloat = 56

    var onPlayPause: (() -> Void)?
    var onMute: (() -> Void)?
    var onTVLayout: (() -> Void)?
    private let glass = UIVisualEffectView(effect: UIGlassEffect())
    private let playButton = UIButton()
    private let muteButton = UIButton()
    /// Switches the TV between the video on the whole screen and a window over the camera. Shown only with a TV.
    private let tvButton = UIButton()
    private let slider = ScrubSlider()
    /// While scrubbing, the time under the finger and the total length take the buttons' places.
    private let currentTimeLabel = VideoProgressBar.timeLabel()
    private let totalTimeLabel = VideoProgressBar.timeLabel()
    private var player: AVPlayer?
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var isScrubbing = false
    private var wasPlaying = false

    static let thumb: UIImage = UIGraphicsImageRenderer(size: CGSize(width: 14, height: 14)).image { _ in
        UIColor.white.setFill()
        UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: 14, height: 14)).fill()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        glass.layer.cornerRadius = Self.height / 2
        glass.clipsToBounds = true
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)

        for button in [playButton, tvButton, muteButton] {
            var configuration = UIButton.Configuration.plain()
            configuration.baseForegroundColor = .white
            configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
            button.configuration = configuration
            button.translatesAutoresizingMaskIntoConstraints = false
        }
        playButton.addAction(UIAction { [weak self] _ in self?.onPlayPause?() }, for: .touchUpInside)
        muteButton.addAction(UIAction { [weak self] _ in self?.onMute?() }, for: .touchUpInside)
        tvButton.addAction(UIAction { [weak self] _ in self?.onTVLayout?() }, for: .touchUpInside)
        tvButton.isHidden = true

        slider.minimumTrackTintColor = .white
        slider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.3)
        slider.setThumbImage(Self.thumb, for: .normal)
        slider.accessibilityLabel = "Позиция видео"
        slider.onBegin = { [weak self] in self?.scrubBegan() }
        slider.onChange = { [weak self] in self?.scrubChanged() }
        slider.onEnd = { [weak self] in self?.scrubEnded() }

        let stack = UIStackView(arrangedSubviews: [playButton, slider, tvButton, muteButton])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: glass.contentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor, constant: -12),
            playButton.widthAnchor.constraint(equalToConstant: 44),
            muteButton.widthAnchor.constraint(equalToConstant: 44),
            tvButton.widthAnchor.constraint(equalToConstant: 44)
        ])
        // Over the buttons, not in the stack: the slider keeps its width under the finger.
        // Times grow toward the slider. The total time is right-aligned and inset to the
        // mute icon: the 20pt symbol sits 12pt inside the 44pt button.
        glass.contentView.addSubview(currentTimeLabel)
        glass.contentView.addSubview(totalTimeLabel)
        totalTimeLabel.textAlignment = .right
        NSLayoutConstraint.activate([
            currentTimeLabel.leadingAnchor.constraint(equalTo: playButton.leadingAnchor),
            currentTimeLabel.centerYAnchor.constraint(equalTo: playButton.centerYAnchor),
            totalTimeLabel.trailingAnchor.constraint(equalTo: muteButton.trailingAnchor, constant: -12),
            totalTimeLabel.centerYAnchor.constraint(equalTo: muteButton.centerYAnchor)
        ])
        setMuted(true)
        showPlaying(false)
    }

    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }

    isolated deinit {
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
    }

    /// Follows `player`, or shows an empty bar for nil.
    func bind(to player: AVPlayer?) {
        guard player !== self.player else { return }
        if let timeObserver { self.player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        statusObservation = nil
        isScrubbing = false
        showTimes(false)
        self.player = player
        slider.value = 0
        guard let player else {
            showPlaying(false)
            return
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.showTime(time) }
        }
        statusObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            let playing = player.timeControlStatus != .paused
            DispatchQueue.main.async { self?.showPlaying(playing) }
        }
    }

    func setMuted(_ muted: Bool) {
        muteButton.configuration?.image = UIImage(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
        muteButton.accessibilityLabel = muted ? "Включить звук" : "Выключить звук"
    }

    /// `layout`: how the TV shows the video now; each tap goes to the next one.
    func setTVLayout(available: Bool, layout: TVVideoLayout) {
        tvButton.isHidden = !available
        let (icon, label): (String, String) = switch layout {
        case .mini: ("pip.exit", "Видео на ТВ в мини-окошке")
        case .full: ("pip.enter", "Видео на ТВ на весь экран")
        case .half: ("rectangle.inset.filled", "Видео на ТВ на пол-экрана")
        }
        tvButton.configuration?.image = UIImage(systemName: icon)
        tvButton.accessibilityLabel = label
    }

    private func showPlaying(_ playing: Bool) {
        playButton.configuration?.image = UIImage(systemName: playing ? "pause.fill" : "play.fill")
        playButton.accessibilityLabel = playing ? "Пауза" : "Воспроизвести"
    }

    private func showTime(_ time: CMTime) {
        guard !isScrubbing, let duration = player?.currentItem?.duration, duration.isNumeric,
              duration.seconds > 0 else { return }
        slider.value = Float(time.seconds / duration.seconds)
    }

    private func scrubBegan() {
        guard !isScrubbing, let player else { return }
        isScrubbing = true
        wasPlaying = player.rate != 0
        player.pause()
        showTimes(true)
    }

    private func scrubChanged() {
        if !isScrubbing { scrubBegan() }
        seek(precise: false)
        updateTimeLabels()
    }

    private func scrubEnded() {
        guard isScrubbing else { return }
        seek(precise: true)
        isScrubbing = false
        showTimes(false)
        if wasPlaying { player?.play() }
    }

    private func showTimes(_ visible: Bool) {
        updateTimeLabels()
        UIView.animate(withDuration: 0.15) {
            self.playButton.alpha = visible ? 0 : 1
            self.muteButton.alpha = visible ? 0 : 1
            self.tvButton.alpha = visible ? 0 : 1
            self.currentTimeLabel.alpha = visible ? 1 : 0
            self.totalTimeLabel.alpha = visible ? 1 : 0
        }
    }

    private func updateTimeLabels() {
        guard let duration = player?.currentItem?.duration, duration.isNumeric, duration.seconds > 0 else {
            currentTimeLabel.text = Self.timeText(0, centiseconds: true)
            totalTimeLabel.text = Self.timeText(0, centiseconds: false)
            return
        }
        currentTimeLabel.text = Self.timeText(
            duration.seconds * Double(slider.value),
            centiseconds: true
        )
        totalTimeLabel.text = Self.timeText(duration.seconds, centiseconds: false)
    }

    /// Rounded down. Centiseconds: `m:ss.cc` or `h:mm:ss.cc`. Whole seconds: `m:ss` or `h:mm:ss`.
    nonisolated static func timeText(_ seconds: Double, centiseconds: Bool) -> String {
        let scale = centiseconds ? 100 : 1
        let units = max(0, Int((seconds * Double(scale)).rounded(.down)))
        let total = units / scale
        let hours = total / 3600
        let minutes = total / 60 % 60
        let rest = total % 60
        if hours > 0 {
            return centiseconds
                ? String(format: "%d:%02d:%02d.%02d", hours, minutes, rest, units % 100)
                : String(format: "%d:%02d:%02d", hours, minutes, rest)
        }
        return centiseconds
            ? String(format: "%d:%02d.%02d", minutes, rest, units % 100)
            : String(format: "%d:%02d", minutes, rest)
    }

    private static func timeLabel() -> UILabel {
        let label = UILabel()
        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        label.textColor = .white
        label.textAlignment = .center
        label.alpha = 0
        label.isUserInteractionEnabled = false
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    private func seek(precise: Bool) {
        guard let player, let duration = player.currentItem?.duration, duration.isNumeric else { return }
        let target = CMTime(seconds: duration.seconds * Double(slider.value), preferredTimescale: 600)
        let tolerance = precise ? CMTime.zero : CMTime(seconds: 0.1, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance)
    }
}
