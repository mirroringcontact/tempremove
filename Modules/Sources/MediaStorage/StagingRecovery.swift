import Access
import Foundation

/// What to do with a file found in `RecordingStaging` at launch, when nothing can be in progress.
public enum StagingRecovery {
    enum Action: Equatable {
        /// A recording that a crash interrupted. Kept if it still plays, in the profile it started in.
        case recoverRecording(ProfileID)
        /// Edit renders, half-downloaded imports and recordings of unknown owner.
        case delete
    }

    public struct Report: Equatable, Sendable {
        var recovered = 0
        var deleted = 0
    }

    static let recordingPrefix = "rec-"

    static func recordingFileName(for profile: ProfileID, id: UUID = UUID()) -> String {
        "\(recordingPrefix)\(profile.rawValue)-\(id.uuidString).mp4"
    }

    static func action(forFileNamed name: String) -> Action {
        guard name.hasPrefix(recordingPrefix), name.hasSuffix(".mp4") else { return .delete }
        let rest = name.dropFirst(recordingPrefix.count)
        guard let dash = rest.firstIndex(of: "-"),
              let profile = ProfileID(rawValue: String(rest[..<dash])) else { return .delete }
        return .recoverRecording(profile)
    }
}
