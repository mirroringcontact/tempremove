import Testing
@testable import TestCamera

struct AppRouteTests {
    @Test func happyPathGoesDeeperAndBack() {
        var route = AppRoute.locked
        let path: [(AppRoute.Event, AppRoute)] = [
            (.unlocked, .camera),
            (.openLibrary, .library),
            (.openViewer, .viewer),
            (.openEditor, .editor),
            (.closeEditor, .viewer),
            (.closeViewer, .library),
            (.closeLibrary, .camera)
        ]
        for (event, expected) in path {
            let next = AppRoute.next(from: route, on: event)
            #expect(next == expected, "\(event) from \(route)")
            route = next ?? route
        }
    }

    @Test(arguments: [AppRoute.locked, .camera, .library, .viewer, .editor])
    func lockIsAllowedFromEveryRoute(_ route: AppRoute) {
        #expect(AppRoute.next(from: route, on: .lock) == .locked)
    }

    @Test func lockedOnlyLeavesThroughUnlock() {
        let events: [AppRoute.Event] = [.openLibrary, .closeLibrary, .openViewer, .closeViewer, .openEditor, .closeEditor]
        for event in events {
            #expect(AppRoute.next(from: .locked, on: event) == nil, "\(event)")
        }
    }

    @Test func screensCannotBeSkipped() {
        #expect(AppRoute.next(from: .camera, on: .openViewer) == nil)
        #expect(AppRoute.next(from: .camera, on: .openEditor) == nil)
        #expect(AppRoute.next(from: .library, on: .openEditor) == nil)
        #expect(AppRoute.next(from: .editor, on: .closeLibrary) == nil)
        #expect(AppRoute.next(from: .camera, on: .unlocked) == nil)
    }

    @Test func libraryContentRoutes() {
        #expect(!AppRoute.locked.showsLibraryContent)
        #expect(!AppRoute.camera.showsLibraryContent)
        #expect(AppRoute.library.showsLibraryContent)
        #expect(AppRoute.viewer.showsLibraryContent)
        #expect(AppRoute.editor.showsLibraryContent)
    }
}
