import CoreGraphics
import Foundation
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Editing
@testable import MediaStorage
@testable import TestCamera

struct ThumbnailCacheTests {
    let store: FileMediaStore

    init() {
        store = FileMediaStore(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("ThumbnailTests-\(UUID().uuidString)"))
    }

    func addPhoto(width: Int, height: Int) throws -> URL {
        let url = try store.libraryDirectory(for: .owner).appendingPathComponent(UUID().uuidString + ".jpg")
        try PhotoRenderer.write(PhotoRendererTests.markedImage(width: width, height: height), type: .jpeg,
                                metadata: [:], to: url)
        return url
    }

    @Test func aThumbnailIsMadeOnceAndGoesWithItsFile() async throws {
        let photo = try addPhoto(width: 2000, height: 1000)
        let saved = ThumbnailCache.fileURL(for: photo)
        #expect(!FileManager.default.fileExists(atPath: saved.path))
        let made = try #require(await ThumbnailCache.image(for: photo, isVideo: false, maximumDimension: 512))
        #expect(made.size == CGSize(width: 1024, height: 512))
        #expect(ThumbnailCache.inMemory(photo) != nil)
        #expect(FileManager.default.fileExists(atPath: saved.path))

        #expect(store.delete([photo], from: .owner).isEmpty)
        #expect(ThumbnailCache.inMemory(photo) == nil)
        #expect(!FileManager.default.fileExists(atPath: saved.path))
    }

    /// The media is gone, so the picture can only come from the saved file.
    @Test func theSavedFileIsUsedInsteadOfTheMedia() async throws {
        let photo = try addPhoto(width: 2000, height: 1000)
        await ThumbnailCache.make(for: photo, isVideo: false)
        try FileManager.default.removeItem(at: photo)
        let image = await ThumbnailCache.image(for: photo, isVideo: false, maximumDimension: 512)
        #expect(image?.size == CGSize(width: 512, height: 256))
        ThumbnailCache.remove(for: photo)
    }

    @Test func anImportSavesTheThumbnail() async throws {
        let source = try addPhoto(width: 400, height: 200)
        let provider = NSItemProvider()
        provider.registerFileRepresentation(forTypeIdentifier: UTType.jpeg.identifier, visibility: .all) { completion in
            completion(source, false, nil)
            return nil
        }
        let changes = store.changes()
        let imported = try await store.importProvider(provider, into: .guest) { _ in }
        #expect(FileManager.default.fileExists(atPath: ThumbnailCache.fileURL(for: imported).path))
        var iterator = changes.makeAsyncIterator()
        #expect(await iterator.next() == MediaChange(profile: .guest))
        ThumbnailCache.remove(for: imported)
    }

    @Test func aCancelledRequestMakesNothing() async throws {
        let photo = try addPhoto(width: 400, height: 200)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await ThumbnailCache.image(for: photo, isVideo: false, maximumDimension: 512)
        }
        #expect(await task.value == nil)
        #expect(!FileManager.default.fileExists(atPath: ThumbnailCache.fileURL(for: photo).path))
    }

    @Test(arguments: [(0, 0, 0), (1, 19, 0), (2, 39, 19), (3, 0, 39)])
    func rotatedTurnsClockwise(turns: Int, redX: Int, redY: Int) throws {
        let image = UIImage(cgImage: PhotoRendererTests.markedImage(width: 40, height: 20))
        let rotated = MediaImage.rotated(image, quarterTurns: turns)
        #expect(rotated.size == (turns % 2 == 0 ? CGSize(width: 40, height: 20) : CGSize(width: 20, height: 40)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let drawn = UIGraphicsImageRenderer(size: rotated.size, format: format).image { _ in rotated.draw(at: .zero) }
        #expect(PhotoRendererTests.isRed(try #require(drawn.cgImage), x: redX, y: redY))
    }
}
