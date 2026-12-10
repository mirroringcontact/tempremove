import Foundation
import UIKit

/// Placing finished edits in the library, as new files or in place of the original.
/// Rendering and exporting live in `EditService`.
extension FileMediaStore {
    func editingURL(pathExtension: String) throws -> URL {
        try stagingDirectory().appendingPathComponent(".editing-\(UUID().uuidString).\(pathExtension)")
    }

    @discardableResult
    func addEdited(_ url: URL, to profile: ProfileID) throws -> URL {
        try addToLibrary(url, profile: profile, copy: false)
    }

    func setCover(_ image: UIImage, for video: URL, profile: ProfileID) throws {
        guard isLibraryFile(video, of: profile) else { throw CocoaError(.fileWriteNoPermission) }
        let scaled = image.preparingThumbnail(of: CGSize(width: 720, height: 720)) ?? image
        try CoverStore.save(scaled, for: video)
        ThumbnailCache.images.removeObject(forKey: video as NSURL)
        publishChange(for: profile, replaced: [video: video])
    }

    @discardableResult
    func replaceOriginal(_ original: URL, with edited: URL, profile: ProfileID) throws -> URL {
        guard isLibraryFile(original, of: profile) else { throw CocoaError(.fileWriteNoPermission) }
        let added = Date()
        let values = try? original.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        let target: URL
        if edited.pathExtension.lowercased() == original.pathExtension.lowercased() {
            target = original
            _ = try fileManager.replaceItemAt(original, withItemAt: edited)
        } else {
            target = original.deletingPathExtension().appendingPathExtension(edited.pathExtension)
            if fileManager.fileExists(atPath: target.path) {
                try fileManager.removeItem(at: target)
            }
            try fileManager.moveItem(at: edited, to: target)
            try? fileManager.removeItem(at: original)
        }
        try fileManager.setAttributes(
            [.creationDate: values?.creationDate ?? added,
             .modificationDate: values?.contentModificationDate ?? added],
            ofItemAtPath: target.path)
        protect(target)
        CoverStore.remove(for: original)
        CoverStore.remove(for: target)
        ThumbnailCache.images.removeObject(forKey: original as NSURL)
        ThumbnailCache.images.removeObject(forKey: target as NSURL)
        if target != original { renameInOrder(from: original, to: target, profile: profile) }
        publishChange(for: profile, replaced: [original: target])
        return target
    }
}
