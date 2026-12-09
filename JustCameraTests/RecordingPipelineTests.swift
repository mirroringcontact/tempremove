import AVFoundation
import Foundation
import Testing
@testable import TestCamera

@MainActor
struct RecordingPipelineTests {
    let store: FileMediaStore
    let pipeline: RecordingPipeline

    init() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PipelineTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = FileMediaStore(root: root)
        pipeline = RecordingPipeline(media: store)
    }

    func stop(save: Bool) async -> Result<RecordingPipeline.Outcome, Error> {
        await withCheckedContinuation { continuation in
            pipeline.stop(save: save) { continuation.resume(returning: $0) }
        }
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

    @Test func stopWithoutFramesReportsFailureOrDiscard() async throws {
        _ = try pipeline.start(profile: .owner)
        if case .success = await stop(save: true) { Issue.record("expected failure without frames") }
        #expect(!pipeline.isRecording)
        _ = try pipeline.start(profile: .owner)
        #expect(try await stop(save: false).get() == .discarded)
    }

    @Test func framesBecomeAMovieInTheStartingProfile() async throws {
        _ = try pipeline.start(profile: .guest)
        for index in 0..<30 {
            let sample = Self.frame(at: index)
            await Task.detached { [pipeline] in pipeline.appendVideo(sample) }.value
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(try await stop(save: true).get() == .saved)
        let items = try store.items(in: .guest)
        #expect(items.count == 1)
        #expect(try store.items(in: .owner).isEmpty)
        #expect(await FileMediaStore.isPlayableVideo(items[0].url))
    }
}
