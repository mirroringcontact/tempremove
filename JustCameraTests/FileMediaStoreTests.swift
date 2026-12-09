import AVFoundation
import Foundation
import Testing
@testable import TestCamera

struct FileMediaStoreTests {
    let root: URL
    let store: FileMediaStore

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("MediaStoreTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = FileMediaStore(root: root)
    }

    func makeFile(_ name: String, in folder: URL? = nil) throws -> URL {
        let directory = folder ?? root
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try Data("x".utf8).write(to: url)
        return url
    }

    @Test func recordingGoesToTheProfileItStartedIn() throws {
        let url = try store.recordingURL(for: .guest)
        #expect(url.lastPathComponent.hasPrefix("rec-guest-"))
        try Data("x".utf8).write(to: url)
        try store.saveRecording(url, to: .guest)
        #expect(try store.items(in: .guest).count == 1)
        #expect(try store.items(in: .owner).isEmpty)
        #expect(store.profile(owning: try store.items(in: .guest)[0].url) == .guest)
    }

    @Test func listsOnlyMediaNewestFirst() throws {
        let owner = try store.libraryDirectory(for: .owner)
        let old = try makeFile("a.mov", in: owner)
        let new = try makeFile("b.jpg", in: owner)
        _ = try makeFile("notes.txt", in: owner)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 10)], ofItemAtPath: old.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 20)], ofItemAtPath: new.path)
        #expect(try store.items(in: .owner).map(\.url.lastPathComponent) == ["b.jpg", "a.mov"])
    }

    @Test func deleteRefusesOtherProfilesFiles() throws {
        let guestFile = try makeFile("g.jpg", in: store.libraryDirectory(for: .guest))
        let ownerFile = try makeFile("o.jpg", in: store.libraryDirectory(for: .owner))
        let failures = store.delete([guestFile, ownerFile], from: .owner)
        #expect(failures.keys.map(\.lastPathComponent) == ["g.jpg"])
        #expect(FileManager.default.fileExists(atPath: guestFile.path))
        #expect(!FileManager.default.fileExists(atPath: ownerFile.path))
    }

    @Test func changesAreTypedByProfile() async throws {
        let changes = store.changes()
        let url = try store.recordingURL(for: .owner)
        try Data("x".utf8).write(to: url)
        try store.saveRecording(url, to: .owner)
        var iterator = changes.makeAsyncIterator()
        #expect(await iterator.next() == MediaChange(profile: .owner))
    }

    @Test func legacyFilesMoveToOwnerAndFailedMigrationIsRetried() throws {
        // A file where the legacy folder should be makes the first migration fail.
        let legacy = root.appendingPathComponent("Videos")
        try Data().write(to: legacy)
        #expect(try store.items(in: .owner).isEmpty)
        try FileManager.default.removeItem(at: legacy)
        _ = try makeFile("old.mov", in: legacy)
        #expect(try store.items(in: .owner).map(\.url.lastPathComponent) == ["old.mov"])
        #expect(try store.items(in: .guest).isEmpty)
    }

    @Test func recoveryDeletesLeftoversAndKeepsPlayableRecordings() async throws {
        let staging = try store.stagingDirectory()
        _ = try makeFile(".editing-1.jpg", in: staging)
        _ = try makeFile("ABC.heic", in: staging)
        _ = try makeFile("rec-owner-broken.mp4", in: staging)
        let video = staging.appendingPathComponent(StagingRecovery.recordingFileName(for: .guest))
        try await Self.writeTinyVideo(to: video)

        let report = await store.recoverStaging()
        #expect(report == StagingRecovery.Report(recovered: 1, deleted: 3))
        #expect(try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty)
        #expect(try store.items(in: .guest).count == 1)
        #expect(try store.items(in: .owner).isEmpty)
    }

    @Test func stagingNamesMapToActions() {
        #expect(StagingRecovery.action(forFileNamed: "rec-owner-1234.mp4") == .recoverRecording(.owner))
        #expect(StagingRecovery.action(forFileNamed: "rec-guest-1234.mp4") == .recoverRecording(.guest))
        #expect(StagingRecovery.action(forFileNamed: "rec-admin-1234.mp4") == .delete)
        #expect(StagingRecovery.action(forFileNamed: "1234.mp4") == .delete)
        #expect(StagingRecovery.action(forFileNamed: ".editing-1.mp4") == .delete)
    }

    /// Ten frames of a 64×64 H.264 movie.
    static func writeTinyVideo(to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<10 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
    }
}
