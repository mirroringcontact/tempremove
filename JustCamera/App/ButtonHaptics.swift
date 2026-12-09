import AVFAudio
import CoreHaptics
import Foundation

@MainActor
final class ButtonHaptics {
    static let shared = ButtonHaptics(audio: .shared)

    private let audio: AudioSessionService
    private var engine: CHHapticEngine?

    private init(audio: AudioSessionService) {
        self.audio = audio
    }

    func play() {
        audio.allowHapticsDuringRecording { error in
            DispatchQueue.main.async {
                if let error {
                    #if DEBUG
                    print("Cannot enable button haptics: \(error)")
                    #endif
                    return
                }
                ButtonHaptics.shared.playImpulse()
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
                current = try CHHapticEngine(audioSession: audio.audioSession)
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
