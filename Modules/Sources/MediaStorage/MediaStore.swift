import Access
import Foundation
import Photos
import UIKit

/// A change to one profile's files. Screens react only to their own profile.
public struct MediaChange: Sendable, Equatable {
    public let profile: ProfileID
    /// Originals whose content was replaced by an edit, mapped to the file that now holds it
    /// (the same URL unless the file type changed). Screens showing them must reload.
    public var replaced: [URL: URL] = [:]
}

/// The private media library. Every call names the profile it works on.
public protocol MediaStore: AnyObject, Sendable {
    /// Creates folders and moves files from before profiles existed into the owner's folder.
    /// Safe to call repeatedly: a failed migration is retried on the next call.
    func prepare()
    /// Handles files left in staging by a crash or kill. Call once at launch, before recording.
    func recoverStaging() async -> StagingRecovery.Report

    /// A new file in staging for a recording owned by `profile`.
    func recordingURL(for profile: ProfileID) throws -> URL
    /// Moves a finished recording into `profile`'s folder.
    func saveRecording(_ url: URL, to profile: ProfileID) throws
    /// Files of `profile`: files placed by the user keep their order, new files come first (newest first).
    func items(in profile: ProfileID) throws -> [SavedMedia]
    /// Remembers the order of `profile`'s files as the user arranged it. Does not publish a change.
    func saveOrder(_ urls: [URL], for profile: ProfileID) throws
    /// Deletes files of `profile`. Returns the files that could not be deleted with the reason.
    func delete(_ urls: [URL], from profile: ProfileID) -> [URL: String]
    /// The profile whose folder holds `url`, or nil for files outside the library.
    func profile(owning url: URL) -> ProfileID?
    /// Every change, as it happens. The stream ends when the consuming task is cancelled.
    func changes() -> AsyncStream<MediaChange>

    /// Both imports return the URL of the new library file.
    @discardableResult
    func importAsset(_ asset: PHAsset, into profile: ProfileID,
                     reportProgress: @escaping @Sendable (Progress) -> Void) async throws -> URL
    @discardableResult
    func importProvider(_ provider: NSItemProvider, into profile: ProfileID,
                        reportProgress: @escaping @Sendable (Progress) -> Void) async throws -> URL
    /// Puts the freshly imported `imported` where `original` was (its place in the custom order,
    /// its dates) and deletes `original`.
    func swap(_ original: URL, for imported: URL, profile: ProfileID) throws
    /// Makes `image` the cover shown for the video in the grid.
    func setCover(_ image: UIImage, for video: URL, profile: ProfileID) throws
    func exportToHiddenPhotos(_ urls: [URL]) async throws

    /// Whether `url` is a file directly in `profile`'s folder.
    func isLibraryFile(_ url: URL, of profile: ProfileID) -> Bool
    /// A new scratch file for an edit in progress. Not listed in any profile.
    func editingURL(pathExtension: String) throws -> URL
    /// Moves a finished edit into `profile` as a new file. Returns its library URL.
    @discardableResult
    func addEdited(_ url: URL, to profile: ProfileID) throws -> URL
    /// Puts a finished edit in place of `original`, keeping its dates. When the edit's extension
    /// differs, the file is renamed to match. Returns the URL that now holds the content.
    @discardableResult
    func replaceOriginal(_ original: URL, with edited: URL, profile: ProfileID) throws -> URL
}
