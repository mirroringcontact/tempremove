import AVFoundation
import CoreGraphics

/// Builds the composition for a trimmed, rotated, cropped, optionally muted copy of a video.
enum VideoEditComposition {
    static func make(source: URL, edit: EditService.VideoEdit) async throws
        -> (AVMutableComposition, AVMutableVideoComposition?) {
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0.2 else { throw CocoaError(.fileReadUnknown) }
        let clipStart = max(0, min(edit.start, duration - 0.1))
        let clipEnd = max(clipStart + 0.1, min(edit.end, duration))
        let range = CMTimeRange(start: CMTime(seconds: clipStart, preferredTimescale: 600),
                                end: CMTime(seconds: clipEnd, preferredTimescale: 600))
        let composition = AVMutableComposition()
        guard let sourceVideo = try await asset.loadTracks(withMediaType: .video).first,
              let videoTrack = composition.addMutableTrack(withMediaType: .video,
                                                           preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw CocoaError(.fileReadUnknown) }
        try videoTrack.insertTimeRange(range, of: sourceVideo, at: .zero)
        if !edit.muted, let sourceAudio = try await asset.loadTracks(withMediaType: .audio).first,
           let audioTrack = composition.addMutableTrack(withMediaType: .audio,
                                                         preferredTrackID: kCMPersistentTrackID_Invalid) {
            try? audioTrack.insertTimeRange(range, of: sourceAudio, at: .zero)
        }

        let naturalSize = try await sourceVideo.load(.naturalSize)
        let preferred = try await sourceVideo.load(.preferredTransform)
        // Только обрезка по времени (и, возможно, без звука): кадры не трогаем, экспорт идёт
        // без перекодирования; поворот сохраняем в самом треке.
        if edit.isTrimOnly {
            videoTrack.preferredTransform = preferred
            return (composition, nil)
        }
        let displayRect = CGRect(origin: .zero, size: naturalSize).applying(preferred)
        var displaySize = CGSize(width: abs(displayRect.width), height: abs(displayRect.height))
        guard displaySize.width > 1, displaySize.height > 1 else { throw CocoaError(.fileReadUnknown) }
        func even(_ value: CGFloat) -> CGFloat { CGFloat(max(2, Int(value.rounded()) & ~1)) }

        var transform = preferred.concatenating(CGAffineTransform(translationX: -displayRect.minX,
                                                                  y: -displayRect.minY))
        // One counter-clockwise quarter turn of a w×h frame (y down): (x, y) → (y, w − x).
        for _ in 0..<((edit.quarterTurns % 4 + 4) % 4) {
            transform = transform.concatenating(CGAffineTransform(a: 0, b: -1, c: 1, d: 0,
                                                                  tx: 0, ty: displaySize.width))
            displaySize = CGSize(width: displaySize.height, height: displaySize.width)
        }
        var renderSize = CGSize(width: even(displaySize.width), height: even(displaySize.height))
        if let crop = edit.crop {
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
        return (composition, videoComposition)
    }
}
