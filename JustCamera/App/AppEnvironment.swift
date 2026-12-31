import Access
import Audio
import Capture
import Editing
import Foundation
import MediaStorage

/// The app's services, built once and handed to screens instead of being looked up globally.
@MainActor
final class AppEnvironment {
    let access: AccessSession
    let media: MediaStore
    let audio: AudioSessionService
    let capture: CaptureEngine
    let recorder: RecordingPipeline
    let edits: EditService
    let display = ExternalDisplayService()
    let skinSmoother = SkinSmoother()

    init(access: AccessSession, media: MediaStore, audio: AudioSessionService = .shared) {
        self.access = access
        self.media = media
        self.audio = audio
        capture = CaptureEngine(audio: audio)
        recorder = RecordingPipeline(media: media)
        edits = EditService(media: media)
    }

    static func live() -> AppEnvironment {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return AppEnvironment(access: AccessSession(storage: KeychainAccessStorage()),
                              media: FileMediaStore(root: support))
    }
}
