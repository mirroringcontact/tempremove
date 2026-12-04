import Foundation
import UniformTypeIdentifiers

struct SavedMedia: Sendable {
    let url: URL
    let date: Date
    let byteCount: Int64

    var isVideo: Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) == true
    }
}

enum LibraryUser {
    case owner
    case guest

    var storageName: String {
        switch self {
        case .owner: return "owner"
        case .guest: return "guest"
        }
    }
}
