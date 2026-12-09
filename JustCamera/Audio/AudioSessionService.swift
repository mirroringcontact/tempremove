import AVFAudio
import Foundation

/// The only code that configures `AVAudioSession`. All changes run on one serial queue.
/// The session is process-wide, so the service is too (`shared`).
final class AudioSessionService: @unchecked Sendable {
    enum Mode: Equatable {
        /// Camera running: record from the mic (AirPods when connected), allow haptics.
        case recording
        /// Library video playing while a recording continues in the background.
        case playbackWhileRecording
        /// Library video playing, capture stopped.
        case playback
    }

    static let shared = AudioSessionService()

    private let queue = DispatchQueue(label: "audio.session.queue")
    private let session = AVAudioSession.sharedInstance()
    private var mode: Mode = .recording
    private var observers: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        for name in [AVAudioSession.routeChangeNotification, AVAudioSession.availableInputsChangeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.routeChanged()
            })
        }
    }

    /// The session object, for APIs that need it (`CHHapticEngine(audioSession:)`). Do not configure it.
    var audioSession: AVAudioSession { session }

    /// Switches the session. Blocks the calling queue briefly: call it from a background queue.
    func activate(_ mode: Mode) throws {
        try queue.sync {
            switch mode {
            case .recording, .playbackWhileRecording:
                try session.setCategory(.playAndRecord, mode: .videoRecording,
                                        options: [.allowBluetoothHFP, .allowBluetoothA2DP, .allowAirPlay])
                if mode == .recording {
                    try session.setAllowHapticsAndSystemSoundsDuringRecording(true)
                }
            case .playback:
                try session.setCategory(.playback, mode: .moviePlayback)
            }
            try session.setActive(true)
            self.mode = mode
            if mode == .recording {
                preferBluetoothInput()
            }
        }
    }

    /// Playback that ran alongside a recording ended: the session is still configured for
    /// recording, so only start following Bluetooth route changes again.
    func endPlaybackWhileRecording() {
        queue.async { [weak self] in
            guard let self, mode == .playbackWhileRecording else { return }
            mode = .recording
        }
    }

    /// Button haptics are muted during recording unless this flag is set; enable it before each tap.
    func allowHapticsDuringRecording(completion: @escaping @Sendable (Error?) -> Void) {
        queue.async { [session] in
            do {
                try session.setAllowHapticsAndSystemSoundsDuringRecording(true)
                completion(nil)
            } catch {
                completion(error)
            }
        }
    }

    private func routeChanged() {
        queue.async { [weak self] in
            guard let self, mode == .recording else { return }
            preferBluetoothInput()
        }
    }

    /// Runs on `queue`.
    private func preferBluetoothInput() {
        guard let input = session.availableInputs?.first(where: {
            Self.isBluetoothInput(portName: $0.portName, portType: $0.portType)
        }) else { return }
        do {
            try session.setPreferredInput(input)
            #if DEBUG
            print("Using Bluetooth input: \(input)")
            #endif
        } catch {
            #if DEBUG
            print("Preferred Bluetooth input error: \(error)")
            #endif
        }
    }

    static func isBluetoothInput(portName: String, portType: AVAudioSession.Port) -> Bool {
        portName.localizedCaseInsensitiveContains("AirPods") ||
            portType == .bluetoothA2DP ||
            portType == .bluetoothHFP ||
            portType == .bluetoothLE
    }
}
