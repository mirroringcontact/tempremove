import AVFoundation
import Foundation
import Testing
@testable import Capture
@testable import MediaStorage
@testable import TestCamera

@MainActor
struct RecordingPipelineTests {
    let root: URL
    let store: FileMediaStore
    let pipeline: RecordingPipeline

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PipelineTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = FileMediaStore(root: root)
        pipeline = RecordingPipeline(media: store)
    }

    func stop(_ pipeline: RecordingPipeline? = nil) async -> Result<RecordingPipeline.Outcome, Error> {
        await withCheckedContinuation { continuation in
            (pipeline ?? self.pipeline).stop { continuation.resume(returning: $0) }
        }
    }

    func record(frames: Int, with pipeline: RecordingPipeline) async throws {
        for index in 0..<frames {
            nonisolated(unsafe) let sample = Self.frame(at: index)
            await Task.detached { pipeline.appendVideo(sample) }.value
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    /// Polls for up to two seconds.
    func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) }
    }

    static func frame(at index: Int) -> CMSampleBuffer {
        var pixelBuffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixelBuffer)
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixelBuffer!, formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                        presentationTimeStamp: CMTime(value: CMTimeValue(index), timescale: 30),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixelBuffer!, formatDescription: format!,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        return sample!
    }

    @Test func recordingKnowsItsProfileAndFile() throws {
        let recording = try pipeline.start(profile: .guest)
        #expect(pipeline.isRecording)
        #expect(recording.profile == .guest)
        #expect(recording.url.lastPathComponent.hasPrefix("rec-guest-"))
    }

    @Test func stopWithoutFramesReportsFailure() async throws {
        _ = try pipeline.start(profile: .owner)
        if case .success = await stop() { Issue.record("expected failure without frames") }
        #expect(!pipeline.isRecording)
    }

    @Test func framesBecomeAMovieInTheStartingProfile() async throws {
        _ = try pipeline.start(profile: .guest)
        try await record(frames: 30, with: pipeline)
        #expect(try await stop().get() == .saved)
        let items = try store.items(in: .guest)
        #expect(items.count == 1)
        #expect(try store.items(in: .owner).isEmpty)
        #expect(await FileMediaStore.isPlayableVideo(items[0].url))
    }

    @Test func lowSpaceStopsTheRecordingAndKeepsIt() async throws {
        let pipeline = RecordingPipeline(media: store, freeSpace: { 1_000 })
        var reports = 0
        pipeline.onWriterFailure = { _ in reports += 1 }
        _ = try pipeline.start(profile: .owner)
        try await record(frames: 10, with: pipeline)
        try await waitUntil { reports > 0 }
        #expect(reports == 1)
        #expect(try await stop(pipeline).get() == .savedUntilFailure(details: "На iPhone заканчивается место."))
        #expect(try store.items(in: .owner).count == 1)
    }

    @Test func aWriterThatCannotStartIsReportedAtOnce() async throws {
        var reports = 0
        pipeline.onWriterFailure = { _ in reports += 1 }
        _ = try pipeline.start(profile: .owner)
        try FileManager.default.removeItem(at: root)
        try await record(frames: 5, with: pipeline)
        try await waitUntil { reports > 0 }
        #expect(reports == 1)
        if case .success = await stop() { Issue.record("expected failure without a writer") }
    }
}
