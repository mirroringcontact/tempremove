import AVFAudio
import CoreHaptics
import Foundation

@MainActor
final class ButtonHaptics {
    static let shared = ButtonHaptics()

    private let audioQueue = DispatchQueue(label: "button.haptics.audio")
    private var engine: CHHapticEngine?

    private init() {}

    func play() {
        audioQueue.async {
            do {
                try AVAudioSession.sharedInstance().setAllowHapticsAndSystemSoundsDuringRecording(true)
                DispatchQueue.main.async { self.playImpulse() }
            } catch {
                print("Cannot enable button haptics: \(error)")
            }
        }
    }

    private func playImpulse() {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        do {
            let current: CHHapticEngine
            if let engine {
                current = engine
            } else {
                current = try CHHapticEngine(audioSession: AVAudioSession.sharedInstance())
                current.playsHapticsOnly = true
                current.isAutoShutdownEnabled = true
                current.resetHandler = { [weak self] in
                    DispatchQueue.main.async { self?.engine = nil }
                }
                engine = current
            }
            current.start { [weak self] error in
                DispatchQueue.main.async {
                    guard let self, self.engine === current else { return }
                    do {
                        if let error { throw error }
                        let event = CHHapticEvent(eventType: .hapticTransient, parameters: [
                            CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
                            CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.7)
                        ], relativeTime: 0)
                        let pattern = try CHHapticPattern(events: [event], parameters: [])
                        try current.makePlayer(with: pattern).start(atTime: CHHapticTimeImmediate)
                    } catch {
                        self.engine = nil
                        print("Button haptic failed: \(error)")
                    }
                }
            }
        } catch {
            print("Cannot create button haptic engine: \(error)")
        }
    }
}
