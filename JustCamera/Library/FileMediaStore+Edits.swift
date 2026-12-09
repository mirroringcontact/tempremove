import AVFoundation
import UIKit

/// Saving edited photos and videos, as new files or in place of the original.
extension FileMediaStore {

    func saveEditedVideo(source: URL, profile: ProfileID, start: Double, end: Double, crop: CGRect?, muted: Bool,
                                replacingOriginal: Bool,
                                reportProgress: @escaping @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0.2 else { throw CocoaError(.fileReadUnknown) }
        let clipStart = max(0, min(start, duration - 0.1))
        let clipEnd = max(clipStart + 0.1, min(end, duration))
        let range = CMTimeRange(start: CMTime(seconds: clipStart, preferredTimescale: 600),
                                end: CMTime(seconds: clipEnd, preferredTimescale: 600))
        let composition = AVMutableComposition()
        guard let sourceVideo = try await asset.loadTracks(withMediaType: .video).first,
              let videoTrack = composition.addMutableTrack(withMediaType: .video,
                                                           preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw CocoaError(.fileReadUnknown) }
        try videoTrack.insertTimeRange(range, of: sourceVideo, at: .zero)
        if !muted, let sourceAudio = try await asset.loadTracks(withMediaType: .audio).first,
           let audioTrack = composition.addMutableTrack(withMediaType: .audio,
                                                         preferredTrackID: kCMPersistentTrackID_Invalid) {
            try? audioTrack.insertTimeRange(range, of: sourceAudio, at: .zero)
        }

        let naturalSize = try await sourceVideo.load(.naturalSize)
        let preferred = try await sourceVideo.load(.preferredTransform)
        let displayRect = CGRect(origin: .zero, size: naturalSize).applying(preferred)
        let displaySize = CGSize(width: abs(displayRect.width), height: abs(displayRect.height))
        guard displaySize.width > 1, displaySize.height > 1 else { throw CocoaError(.fileReadUnknown) }
        func even(_ value: CGFloat) -> CGFloat { CGFloat(max(2, Int(value.rounded()) & ~1)) }

        var renderSize = CGSize(width: even(displaySize.width), height: even(displaySize.height))
        var transform = preferred.concatenating(CGAffineTransform(translationX: -displayRect.minX,
                                                                  y: -displayRect.minY))
        if let crop {
            let pixels = CGRect(x: crop.minX * displaySize.width, y: crop.minY * displaySize.height,
                                width: crop.width * displaySize.width, height: crop.height * displaySize.height)
                .intersection(CGRect(origin: .zero, size: displaySize))
            if !pixels.isNull, pixels.width > 1, pixels.height > 1 {
                renderSize = CGSize(width: even(pixels.width), height: even(pixels.height))
                transform = transform.concatenating(CGAffineTransform(translationX: -pixels.minX,
                                                                      y: -pixels.minY))
            }
        }

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: range.duration)
        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTrack)
        layerInstruction.setTransform(transform, at: .zero)
        instruction.layerInstructions = [layerInstruction]
        let videoComposition = AVMutableVideoComposition()
        videoComposition.instructions = [instruction]
        videoComposition.renderSize = renderSize
        let frameRate = try await sourceVideo.load(.nominalFrameRate)
        videoComposition.frameDuration = CMTime(value: 1, timescale: frameRate > 1 ? Int32(frameRate.rounded()) : 30)

        let destination = try stagingDirectory()
            .appendingPathComponent(".editing-\(UUID().uuidString).mp4")
        let replacing = replacingOriginal && isLibraryFile(source, of: profile)
        guard let session = AVAssetExportSession(asset: composition,
                                                 presetName: AVAssetExportPresetHighestQuality)
        else { throw CocoaError(.fileWriteUnknown) }
        session.outputURL = destination
        session.outputFileType = .mp4
        session.videoComposition = videoComposition
        let polling = Task {
            while !Task.isCancelled {
                reportProgress(Double(session.progress))
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                session.exportAsynchronously {
                    switch session.status {
                    case .completed:
                        continuation.resume()
                    case .cancelled:
                        continuation.resume(throwing: CancellationError())
                    default:
                        continuation.resume(throwing: session.error ?? CocoaError(.fileWriteUnknown))
                    }
                }
            }
        } catch {
            polling.cancel()
            try? fileManager.removeItem(at: destination)
            throw error
        }
        polling.cancel()
        reportProgress(1)
        let added = Date()
        if replacing {
            let original = try? source.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            _ = try fileManager.replaceItemAt(source, withItemAt: destination)
            try fileManager.setAttributes(
                [.creationDate: original?.creationDate ?? added,
                 .modificationDate: original?.contentModificationDate ?? added],
                ofItemAtPath: source.path)
            ThumbnailCache.images.removeObject(forKey: source as NSURL)
            publishChange(for: profile)
        } else {
            try addToLibrary(destination, profile: profile, copy: false)
        }
    }

    func saveEditedPhoto(_ image: UIImage, profile: ProfileID, replacing original: URL?) throws {
        guard let data = image.jpegData(compressionQuality: 0.92) else { throw CocoaError(.fileWriteUnknown) }
        let staging = try stagingDirectory()
            .appendingPathComponent(".editing-\(UUID().uuidString).jpg")
        try data.write(to: staging, options: .atomic)
        defer { try? fileManager.removeItem(at: staging) }
        if let original, isLibraryFile(original, of: profile) {
            let added = Date()
            let values = try? original.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            _ = try fileManager.replaceItemAt(original, withItemAt: staging)
            try fileManager.setAttributes(
                [.creationDate: values?.creationDate ?? added,
                 .modificationDate: values?.contentModificationDate ?? added],
                ofItemAtPath: original.path)
            ThumbnailCache.images.removeObject(forKey: original as NSURL)
            publishChange(for: profile)
        } else {
            try addToLibrary(staging, profile: profile, copy: false)
        }
    }
}
