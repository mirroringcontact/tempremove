import Access
import AVFoundation
import Foundation
import MediaStorage
import UniformTypeIdentifiers

/// Saves photo and video edits. Work runs off the main thread and stops when the calling
/// task is cancelled: a cancelled save leaves no file behind and never touches the original.
public final class EditService: Sendable {
    let media: MediaStore

    public init(media: MediaStore) {
        self.media = media
    }

    public struct VideoEdit: Equatable, Sendable {
        var start: Double
        var end: Double
        /// Normalized to the upright frame after `quarterTurns`; nil keeps the whole frame.
        var crop: CGRect?
        var muted: Bool
        /// Counter-clockwise quarter turns applied to the upright frame before cropping (0...3).
        var quarterTurns = 0

        public init(start: Double, end: Double, crop: CGRect? = nil, muted: Bool, quarterTurns: Int = 0) {
            self.start = start
            self.end = end
            self.crop = crop
            self.muted = muted
            self.quarterTurns = quarterTurns
        }

        /// Меняется только отрезок по времени и звук: перекодировать картинку не нужно.
        var isTrimOnly: Bool { crop == nil && (quarterTurns % 4 + 4) % 4 == 0 }
    }

    // MARK: Photo

    /// Renders `edit` of `source` at full resolution with its metadata, in the source's own
    /// format when possible. Returns the library URL that holds the result.
    @discardableResult
    public func savePhoto(source: URL, edit: PhotoEdit, profile: ProfileID, replacingOriginal: Bool) async throws -> URL {
        let type = PhotoRenderer.outputType(forOriginal: source)
        // Keep the original's spelling (".jpg" stays ".jpg", not ".jpeg") when the type is unchanged.
        let ext = UTType(filenameExtension: source.pathExtension) == type
            ? source.pathExtension
            : (type.preferredFilenameExtension ?? "jpg")
        let media = media
        let destination = try media.editingURL(pathExtension: ext)
        do {
            try await Task.detached(priority: .userInitiated) {
                try PhotoRenderer.renderFile(source: source, edit: edit, type: type, to: destination)
            }.value
            try Task.checkCancellation()
            return try place(destination, source: source, profile: profile, replacingOriginal: replacingOriginal)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    // MARK: Video

    /// Exports `edit` of `source` as an mp4. Cancelling the calling task cancels the export.
    @discardableResult
    public func saveVideo(source: URL, edit: VideoEdit, profile: ProfileID, replacingOriginal: Bool,
                          reportProgress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let (composition, videoComposition) = try await VideoEditComposition.make(source: source, edit: edit)
        let preset = edit.isTrimOnly ? AVAssetExportPresetPassthrough : AVAssetExportPresetHighestQuality
        guard let session = AVAssetExportSession(asset: composition, presetName: preset)
        else { throw CocoaError(.fileWriteUnknown) }
        session.videoComposition = videoComposition
        let destination = try media.editingURL(pathExtension: "mp4")
        let states = session.states(updateInterval: 0.1)
        let progress = Task.detached {
            for await state in states {
                if case .exporting(let progress) = state {
                    reportProgress(progress.fractionCompleted)
                }
            }
        }
        defer { progress.cancel() }
        do {
            try Task.checkCancellation()
            try await session.export(to: destination, as: .mp4)
            try Task.checkCancellation()
            reportProgress(1)
            return try place(destination, source: source, profile: profile, replacingOriginal: replacingOriginal)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    // MARK: Placing

    private func place(_ edited: URL, source: URL, profile: ProfileID, replacingOriginal: Bool) throws -> URL {
        if replacingOriginal, media.isLibraryFile(source, of: profile) {
            return try media.replaceOriginal(source, with: edited, profile: profile)
        }
        return try media.addEdited(edited, to: profile)
    }
}
