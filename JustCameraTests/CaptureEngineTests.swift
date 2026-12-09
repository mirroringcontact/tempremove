import AVFoundation
import Testing
@testable import TestCamera

struct CaptureEngineTests {
    @Test func zoomCyclesAndRespectsDeviceLimit() {
        #expect(ZoomLevel.defaultZoom.next == .medium)
        #expect(ZoomLevel.medium.next == .max)
        #expect(ZoomLevel.max.next == .defaultZoom)
        #expect(ZoomLevel.max.factor(deviceMaximum: 3) == 3)
        #expect(ZoomLevel.medium.factor(deviceMaximum: 10) == 2)
    }

    @Test func permissionStatusMaps() {
        #expect(CapturePermission(.authorized) == .granted)
        #expect(CapturePermission(.notDetermined) == .undetermined)
        #expect(CapturePermission(.denied) == .denied)
        #expect(CapturePermission(.restricted) == .denied)
    }

    @Test func permissionMessagesNameWhatIsMissing() {
        #expect(CaptureState.permissionMessage(camera: true, microphone: true).contains("камере и микрофону"))
        #expect(CaptureState.permissionMessage(camera: true, microphone: false).contains("к камере"))
        #expect(CaptureState.permissionMessage(camera: false, microphone: true).contains("к микрофону"))
        #expect(CaptureState.permissionMessage(camera: true, microphone: true).contains("Настройках"))
    }

    @Test func engineStartsIdleWithOutputsReady() {
        let engine = CaptureEngine(audio: .shared)
        #expect(engine.session.inputs.isEmpty)
        #expect(engine.videoOutput.alwaysDiscardsLateVideoFrames)
    }
}
