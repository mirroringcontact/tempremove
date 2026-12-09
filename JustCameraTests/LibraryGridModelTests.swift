import Foundation
import Testing
@testable import TestCamera

struct LibraryGridModelTests {
    static func item(_ name: String, bytes: Int64 = 1_000_000) -> SavedMedia {
        SavedMedia(url: URL(fileURLWithPath: "/library/\(name)"), date: Date(), byteCount: bytes)
    }

    static func model(_ names: [String]) -> LibraryGridModel {
        LibraryGridModel().applying(names.map { item($0) }).0
    }

    @Test func neighborsFollowTheFileNotThePosition() {
        var model = Self.model(["b.jpg", "c.mp4", "d.jpg"])
        let current = Self.item("c.mp4").url
        #expect(model.neighbor(of: current, delta: -1)?.url.lastPathComponent == "b.jpg")
        // A new file arrives at the top while the viewer is open.
        model = model.applying(["a.jpg", "b.jpg", "c.mp4", "d.jpg"].map { Self.item($0) }).0
        #expect(model.neighbor(of: current, delta: -1)?.url.lastPathComponent == "b.jpg")
        #expect(model.neighbor(of: current, delta: 1)?.url.lastPathComponent == "d.jpg")
        #expect(model.neighbor(of: Self.item("a.jpg").url, delta: -1) == nil)
        #expect(model.neighbor(of: Self.item("gone.jpg").url, delta: 1) == nil)
    }

    @Test func applyingReportsInsertionsDeletionsAndReloads() {
        let model = Self.model(["a.jpg", "b.jpg", "c.jpg"])
        let (next, update) = model.applying(["x.jpg", "a.jpg", "c.jpg"].map { Self.item($0) },
                                            refreshed: [Self.item("c.jpg").url, Self.item("x.jpg").url])
        #expect(update.deletions == [1])
        #expect(update.insertions == [0])
        #expect(update.reloads == [2])
        #expect(next.items.map(\.url.lastPathComponent) == ["x.jpg", "a.jpg", "c.jpg"])
    }

    @Test func unchangedListOnlyReloadsRefreshedFiles() {
        let model = Self.model(["a.jpg", "b.jpg"])
        let (_, update) = model.applying(["a.jpg", "b.jpg"].map { Self.item($0) }, refreshed: [Self.item("b.jpg").url])
        #expect(!update.changesList)
        #expect(update.reloads == [1])
    }

    @Test func selectionDropsFilesThatDisappear() {
        var model = Self.model(["a.jpg", "b.jpg", "c.jpg"])
        model.setSelecting(true)
        model.select(Self.item("a.jpg").url)
        model.select(Self.item("c.jpg").url)
        #expect(model.title == "Выбрано: 2")
        model = model.applying(["a.jpg", "b.jpg"].map { Self.item($0) }).0
        #expect(model.selectedURLs == [Self.item("a.jpg").url])
        model.setSelecting(false)
        #expect(model.selection.isEmpty)
        #expect(model.title == "Медиатека")
    }

    @Test func selectIsIgnoredOutsideSelectionMode() {
        var model = Self.model(["a.jpg"])
        model.select(Self.item("a.jpg").url)
        #expect(model.selection.isEmpty)
    }

    @Test func dragSelectsOrDeselectsTheRange() {
        var model = Self.model(["a", "b", "c", "d"])
        model.setSelecting(true)
        let base: Set<URL> = [Self.item("a").url]
        let added = model.dragSelection(base: base, anchor: 3, current: 1, adding: true)
        #expect(added == Set(["a", "b", "c", "d"].map { Self.item($0).url }))
        let removed = model.dragSelection(base: added, anchor: 0, current: 1, adding: false)
        #expect(removed == Set(["c", "d"].map { Self.item($0).url }))
        #expect(model.dragSelection(base: base, anchor: 9, current: 1, adding: true) == base)
    }

    @Test func summaryCountsFilesAndBytes() {
        let model = LibraryGridModel().applying([Self.item("a", bytes: 1_000_000), Self.item("b", bytes: 2_000_000)]).0
        #expect(model.summary == "2 файла, 3мб")
    }
}
