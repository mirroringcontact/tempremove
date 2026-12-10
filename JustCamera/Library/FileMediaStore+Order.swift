import Foundation

/// The order the user gave the files of a profile, kept in `.order.json` in the profile's folder
/// as a list of file names. Files not in the list (new ones) come first, newest first.
extension FileMediaStore {
    private func orderFile(in folder: URL) -> URL {
        folder.appendingPathComponent(".order.json")
    }

    private func loadOrder(in folder: URL) -> [String] {
        guard let data = try? Data(contentsOf: orderFile(in: folder)) else { return [] }
        return (try? JSONDecoder().decode([String].self, from: data)) ?? []
    }

    private func storeOrder(_ names: [String], in folder: URL) throws {
        let file = orderFile(in: folder)
        try JSONEncoder().encode(names).write(to: file, options: .atomic)
        protect(file)
    }

    func applyingCustomOrder(to items: [SavedMedia], in folder: URL) -> [SavedMedia] {
        orderLock.lock()
        defer { orderLock.unlock() }
        let names = loadOrder(in: folder)
        guard !names.isEmpty else { return items }
        var rank: [String: Int] = [:]
        for (index, name) in names.enumerated() { rank[name] = index }
        let fresh = items.filter { rank[$0.url.lastPathComponent] == nil }
        let placed = items.filter { rank[$0.url.lastPathComponent] != nil }
            .sorted { rank[$0.url.lastPathComponent]! < rank[$1.url.lastPathComponent]! }
        return fresh + placed
    }

    func saveOrder(_ urls: [URL], for profile: ProfileID) throws {
        let folder = try libraryDirectory(for: profile)
        orderLock.lock()
        defer { orderLock.unlock() }
        try storeOrder(urls.map(\.lastPathComponent), in: folder)
    }

    /// Keeps a file's place when an edit renamed it.
    func renameInOrder(from old: URL, to new: URL, profile: ProfileID) {
        guard let folder = try? libraryDirectory(for: profile) else { return }
        orderLock.lock()
        defer { orderLock.unlock() }
        var names = loadOrder(in: folder)
        guard let index = names.firstIndex(of: old.lastPathComponent) else { return }
        names[index] = new.lastPathComponent
        try? storeOrder(names, in: folder)
    }
}

extension FileMediaStore {
    /// Puts `imported` in the slot `original` holds (in the order list and by dates), then deletes `original`.
    func swap(_ original: URL, for imported: URL, profile: ProfileID) throws {
        guard isLibraryFile(original, of: profile), isLibraryFile(imported, of: profile) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let values = try? original.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        var attributes: [FileAttributeKey: Any] = [:]
        if let created = values?.creationDate { attributes[.creationDate] = created }
        if let modified = values?.contentModificationDate { attributes[.modificationDate] = modified }
        if !attributes.isEmpty { try? fileManager.setAttributes(attributes, ofItemAtPath: imported.path) }
        renameInOrder(from: original, to: imported, profile: profile)
        try fileManager.removeItem(at: original)
        CoverStore.remove(for: original)
        ThumbnailCache.images.removeObject(forKey: original as NSURL)
        ThumbnailCache.images.removeObject(forKey: imported as NSURL)
        publishChange(for: profile)
    }
}
