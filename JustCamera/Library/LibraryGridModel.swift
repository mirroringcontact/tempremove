import Foundation

/// What the library grid shows: the files in order, selection mode and the selected files.
/// Files are identified by URL, never by position, so a change in the list while the user
/// selects or pages through files cannot shift what they act on.
struct LibraryGridModel {
    private(set) var items: [SavedMedia] = []
    private(set) var selection: Set<URL> = []
    private(set) var isSelecting = false

    /// Positions to animate when the grid moves from one list to another.
    struct Update: Equatable {
        var deletions: [Int] = []
        var insertions: [Int] = []
        /// Files still present whose content changed (an edit replaced them).
        var reloads: [Int] = []

        var isEmpty: Bool { deletions.isEmpty && insertions.isEmpty && reloads.isEmpty }
        var changesList: Bool { !deletions.isEmpty || !insertions.isEmpty }
    }

    var byteCount: Int64 { items.reduce(0) { $0 + $1.byteCount } }

    var title: String { isSelecting ? "Выбрано: \(selection.count)" : "Медиатека" }

    var summary: String { "\(items.count) \(Self.filesWord(items.count)), \(Self.sizeText(byteCount))" }

    /// Selected files in grid order.
    var selectedURLs: [URL] { items.map(\.url).filter(selection.contains) }

    func index(of url: URL) -> Int? {
        items.firstIndex { $0.url == url }
    }

    /// The file `delta` places away from `url`, or nil at either end or when `url` is gone.
    func neighbor(of url: URL, delta: Int) -> SavedMedia? {
        guard let index = index(of: url), items.indices.contains(index + delta) else { return nil }
        return items[index + delta]
    }

    /// The model showing `newItems`, and how the grid gets there. Selected files that are gone
    /// are deselected; `refreshed` names files whose content changed in place.
    func applying(_ newItems: [SavedMedia], refreshed: Set<URL> = []) -> (LibraryGridModel, Update) {
        var update = Update()
        for change in newItems.map(\.url).difference(from: items.map(\.url)) {
            switch change {
            case .remove(let offset, _, _): update.deletions.append(offset)
            case .insert(let offset, _, _): update.insertions.append(offset)
            }
        }
        let inserted = Set(update.insertions)
        update.reloads = newItems.indices.filter { !inserted.contains($0) && refreshed.contains(newItems[$0].url) }
        var next = self
        next.items = newItems
        next.selection.formIntersection(newItems.map(\.url))
        return (next, update)
    }

    /// Moves the file at `source` to position `destination` (the grid's interactive reorder).
    mutating func moveItem(from source: Int, to destination: Int) {
        guard items.indices.contains(source), items.indices.contains(destination), source != destination else { return }
        items.insert(items.remove(at: source), at: destination)
    }

    mutating func setSelecting(_ selecting: Bool) {
        isSelecting = selecting
        selection.removeAll()
    }

    mutating func select(_ url: URL) {
        guard isSelecting else { return }
        selection.insert(url)
    }

    mutating func deselect(_ url: URL) {
        selection.remove(url)
    }

    /// Replaces the selection, keeping only files that are in the grid.
    mutating func setSelection(_ urls: Set<URL>) {
        selection = urls.intersection(items.map(\.url))
    }

    /// The selection a drag from `anchor` to `current` produces, starting from `base`.
    /// `adding` is false when the drag began on a selected file and so deselects.
    func dragSelection(base: Set<URL>, anchor: Int, current: Int, adding: Bool) -> Set<URL> {
        guard items.indices.contains(anchor), items.indices.contains(current) else { return base }
        let urls = Set(items[min(anchor, current)...max(anchor, current)].map(\.url))
        return adding ? base.union(urls) : base.subtracting(urls)
    }

    static func filesWord(_ count: Int) -> String {
        let tail = count % 100
        if tail >= 11 && tail <= 14 { return "файлов" }
        switch count % 10 {
        case 1: return "файл"
        case 2, 3, 4: return "файла"
        default: return "файлов"
        }
    }

    static func sizeText(_ bytes: Int64) -> String {
        let gigabytes = Double(bytes) / 1_000_000_000
        if gigabytes >= 1 {
            return "\(Int(gigabytes.rounded()))гб"
        }
        return "\(Int((Double(bytes) / 1_000_000).rounded()))мб"
    }
}
