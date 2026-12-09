import Foundation

/// The screen the user is on. Alerts and pickers sit on top of a route and do not change it.
enum AppRoute: Equatable, Sendable {
    case locked
    case camera
    case library
    case viewer
    case editor

    enum Event: Equatable, Sendable {
        case unlocked
        case lock
        case openLibrary
        case closeLibrary
        case openViewer
        case closeViewer
        case openEditor
        case closeEditor
    }

    /// The route after `event`, or nil when the event is not allowed from `route`.
    /// Locking is allowed from every route and always lands on `.locked`.
    static func next(from route: AppRoute, on event: Event) -> AppRoute? {
        switch (route, event) {
        case (_, .lock):
            return .locked
        case (.locked, .unlocked):
            return .camera
        case (.camera, .openLibrary):
            return .library
        case (.library, .closeLibrary):
            return .camera
        case (.library, .openViewer):
            return .viewer
        case (.viewer, .closeViewer):
            return .library
        case (.viewer, .openEditor):
            return .editor
        case (.editor, .closeEditor):
            return .viewer
        default:
            return nil
        }
    }

    /// Screens that show library content. They are torn down when the app locks.
    var showsLibraryContent: Bool {
        switch self {
        case .library, .viewer, .editor: return true
        case .locked, .camera: return false
        }
    }
}

/// Screens that run background work (imports, exports, loading) and must stop it when the app locks.
@MainActor
protocol PendingWorkCancelling: AnyObject {
    func cancelPendingWork()
}
