import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Access
@testable import Editing
@testable import MediaStorage
@testable import TestCamera

struct EditServiceTests {
    let root: URL
    let store: FileMediaStore
    let edits: EditService

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("EditService-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = FileMediaStore(root: root)
        store.prepare()
        edits = EditService(media: store)
    }

    func libraryFile(_ name: String, profile: ProfileID = .owner) throws -> URL {
        try store.libraryDirectory(for: profile).appendingPathComponent(name)
    }

    func stagingLeftovers() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: store.stagingDirectory().path)
            .filter { $0.hasPrefix(".editing-") }
    }

    @Test func photoIsSavedAtFullResolutionInItsOwnFormat() async throws {
        let original = try libraryFile("wide.png")
        try PhotoRenderer.write(PhotoRendererTests.markedImage(width: 5000, height: 40), type: .png,
                                metadata: [:], to: original)
        let saved = try await edits.savePhoto(source: original, edit: .identity, profile: .owner,
                                              replacingOriginal: false)
        #expect(saved.pathExtension == "png")
        #expect(saved != original)
        let source = try #require(CGImageSourceCreateWithURL(saved as CFURL, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == 5000)
        #expect(try store.items(in: .owner).count == 2)
        #expect(try stagingLeftovers().isEmpty)
    }

    @Test func replacingKeepsTheURLAndDatesAndAnnouncesIt() async throws {
        let original = try libraryFile("photo.jpg")
        try PhotoRenderer.write(PhotoRendererTests.markedImage(width: 40, height: 20), type: .jpeg,
                                metadata: [:], to: original)
        let created = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.creationDate: created, .modificationDate: created],
                                              ofItemAtPath: original.path)
        var changes = store.changes().makeAsyncIterator()
        let edit = PhotoEdit(quarterTurns: 1, crop: PhotoEdit.identity.crop)
        let saved = try await edits.savePhoto(source: original, edit: edit, profile: .owner, replacingOriginal: true)
        #expect(saved == original)
        let values = try original.resourceValues(forKeys: [.contentModificationDateKey])
        #expect(values.contentModificationDate == created)
        let change = await changes.next()
        #expect(change?.replaced == [original: original])
        #expect(try store.items(in: .owner).count == 1)
    }

    @Test func replacingWithAnotherTypeRenamesTheFile() throws {
        let original = try libraryFile("photo.png")
        try Data("png".utf8).write(to: original)
        let edited = try store.editingURL(pathExtension: "jpg")
        try Data("jpg".utf8).write(to: edited)
        let target = try store.replaceOriginal(original, with: edited, profile: .owner)
        #expect(target.lastPathComponent == "photo.jpg")
        #expect(!FileManager.default.fileExists(atPath: original.path))
        #expect(try store.items(in: .owner).map(\.url.lastPathComponent) == ["photo.jpg"])
    }

    @Test func replacingAnotherProfilesFileIsRefused() throws {
        let original = try libraryFile("photo.jpg", profile: .guest)
        try Data("x".utf8).write(to: original)
        let edited = try store.editingURL(pathExtension: "jpg")
        try Data("y".utf8).write(to: edited)
        #expect(throws: CocoaError.self) {
            try store.replaceOriginal(original, with: edited, profile: .owner)
        }
    }

    @Test func videoExportIsCutAndAddedAsANewFile() async throws {
        let original = try libraryFile("clip.mp4")
        try await FileMediaStoreTests.writeTinyVideo(to: original)
        let edit = EditService.VideoEdit(start: 0, end: 0.5, crop: CGRect(x: 0, y: 0, width: 0.5, height: 0.5),
                                         muted: true)
        let saved = try await edits.saveVideo(source: original, edit: edit, profile: .owner,
                                              replacingOriginal: false) { _ in }
        #expect(saved.pathExtension == "mp4")
        #expect(try store.items(in: .owner).count == 2)
        #expect(try stagingLeftovers().isEmpty)
    }

    @Test func cancelledVideoExportLeavesNothingBehind() async throws {
        let original = try libraryFile("clip.mp4")
        try await FileMediaStoreTests.writeTinyVideo(to: original)
        let before = try Data(contentsOf: original)
        let edits = edits
        let task = Task {
            try await edits.saveVideo(source: original, edit: .init(start: 0, end: 1, crop: nil, muted: false),
                                      profile: .owner, replacingOriginal: true) { _ in }
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try Data(contentsOf: original) == before)
        #expect(try store.items(in: .owner).count == 1)
        #expect(try stagingLeftovers().isEmpty)
    }
}
