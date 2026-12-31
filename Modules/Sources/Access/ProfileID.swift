import Foundation

/// A library profile. Every operation that reads or writes library files takes one
/// explicitly, captured when the operation starts, never read from a global later.
public enum ProfileID: String, CaseIterable, Sendable {
    case owner
    case guest

    /// Folder name under `Application Support/Accounts`. Must never change: existing files live there.
    public var storageName: String { rawValue }
}
