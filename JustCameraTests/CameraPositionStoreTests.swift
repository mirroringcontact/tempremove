import AVFoundation
import Testing
@testable import Capture
@testable import TestCamera

struct CameraPositionStoreTests {
    @Test func remembersLastCameraAndDefaultsToBack() throws {
        let suite = "CameraPositionStoreTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(CameraPositionStore(defaults: defaults).position == .back)
        CameraPositionStore(defaults: defaults).save(.front)
        #expect(CameraPositionStore(defaults: defaults).position == .front)
        CameraPositionStore(defaults: defaults).save(.back)
        #expect(CameraPositionStore(defaults: defaults).position == .back)
    }
}
