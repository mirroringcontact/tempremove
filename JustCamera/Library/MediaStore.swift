import Foundation
import Photos
import UIKit

/// A change to one profile's files. Screens react only to their own profile.
struct MediaChange: Sendable, Equatable {
    let profile: ProfileID
}

/// The private media library. Every call names the profile it works on.
protocol MediaStore: AnyObject, Sendable {
    /// Creates folders and moves files from before profiles existed into the owner's folder.
    /// Safe to call repeatedly: a failed migration is retried on the next call.
    func prepare()
    /// Handles files left in staging by a crash or kill. Call once at launch, before recording.
    func recoverStaging() async -> StagingRecovery.Report

    /// A new file in staging for a recording owned by `profile`.
    func recordingURL(for profile: ProfileID) throws -> URL
    /// Moves a finished recording into `profile`'s folder.
    func saveRecording(_ url: URL, to profile: ProfileID) throws
    func items(in profile: ProfileID) throws -> [SavedMedia]
    /// Deletes files of `profile`. Returns the files that could not be deleted with the reason.
    func delete(_ urls: [URL], from profile: ProfileID) -> [URL: String]
    /// The profile whose folder holds `url`, or nil for files outside the library.
    func profile(owning url: URL) -> ProfileID?
    /// Every change, as it happens. The stream ends when the consuming task is cancelled.
    func changes() -> AsyncStream<MediaChange>

    func importAsset(_ asset: PHAsset, into profile: ProfileID,
                     reportProgress: @escaping @Sendable (Progress) -> Void) async throws
    func importProvider(_ provider: NSItemProvider, into profile: ProfileID,
                        reportProgress: @escaping @Sendable (Progress) -> Void) async throws
    func exportToHiddenPhotos(_ urls: [URL]) async throws

    func saveEditedVideo(source: URL, profile: ProfileID, start: Double, end: Double, crop: CGRect?,
                         muted: Bool, replacingOriginal: Bool,
                         reportProgress: @escaping @Sendable (Double) -> Void) async throws
    func saveEditedPhoto(_ image: UIImage, profile: ProfileID, replacing original: URL?) throws
}
