import Foundation

/// The app's services, built once and handed to screens instead of being looked up globally.
@MainActor
final class AppEnvironment {
    let access: AccessSession

    init(access: AccessSession) {
        self.access = access
    }

    static func live() -> AppEnvironment {
        AppEnvironment(access: AccessSession(storage: KeychainAccessStorage()))
    }
}
