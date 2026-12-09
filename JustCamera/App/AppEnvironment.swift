import Foundation

/// The app's services, built once and handed to screens instead of being looked up globally.
@MainActor
final class AppEnvironment {
    let access: AccessSession
    let media: MediaStore

    init(access: AccessSession, media: MediaStore) {
        self.access = access
        self.media = media
    }

    static func live() -> AppEnvironment {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return AppEnvironment(access: AccessSession(storage: KeychainAccessStorage()),
                              media: FileMediaStore(root: support))
    }
}
