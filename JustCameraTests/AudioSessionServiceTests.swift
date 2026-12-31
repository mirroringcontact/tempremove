import AVFAudio
import Testing
@testable import Audio
@testable import TestCamera

struct AudioSessionServiceTests {
    @Test func bluetoothAndAirPodsInputsArePreferred() {
        #expect(AudioSessionService.isBluetoothInput(portName: "My AirPods Pro", portType: .builtInMic))
        #expect(AudioSessionService.isBluetoothInput(portName: "Headset", portType: .bluetoothHFP))
        #expect(AudioSessionService.isBluetoothInput(portName: "Speaker", portType: .bluetoothLE))
        #expect(!AudioSessionService.isBluetoothInput(portName: "iPhone Microphone", portType: .builtInMic))
        #expect(!AudioSessionService.isBluetoothInput(portName: "USB Audio", portType: .usbAudio))
    }

    @Test func playbackModeActivatesInSimulator() throws {
        let audio = AudioSessionService.shared
        try audio.activate(.playback)
        #expect(audio.audioSession.category == .playback)
    }
}
