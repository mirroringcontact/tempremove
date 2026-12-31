import Foundation
import UniformTypeIdentifiers

public struct SavedMedia: Sendable {
    public let url: URL
    public let date: Date
    public let byteCount: Int64

    public var isVideo: Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) == true
    }
}
