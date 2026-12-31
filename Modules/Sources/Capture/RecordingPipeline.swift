import Access
import AVFoundation
import CoreImage
import Foundation
import Logging
import MediaStorage

/// Turns camera frames into recordings. Each recording is a value that knows its file and the
/// profile it belongs to. Writer state lives on `writerQueue`; the main thread never waits on it.
public final class RecordingPipeline: @unchecked Sendable {
    public struct Recording: Equatable, Sendable {
        let url: URL
        let profile: ProfileID
    }

    public enum Outcome: Equatable, Sendable {
        case saved
        /// The recording could not go on (the writer failed, space ran out); what was written before
        /// that is saved. `details` names the reason.
        case savedUntilFailure(details: String)
    }

    /// Called on main once per recording when it cannot go on: the writer did not start or failed,
    /// or the phone is running out of space. The owner should stop the recording; `stop` then keeps what was written.
    public var onWriterFailure: (@MainActor (Error) -> Void)? {
        get { lock.withLock { failureHandler } }
        set { lock.withLock { failureHandler = newValue } }
    }

    private let media: MediaStore
    private let isPlayable: @Sendable (URL) async -> Bool
    private let freeSpace: @Sendable () -> Int64?
    private let writerQueue = DispatchQueue(label: "camera.writer.queue")
    private let prewarmQueue = DispatchQueue(label: "camera.prewarm.queue", qos: .userInitiated)
    /// Asking iOS for the free space can take long, so it never runs on the queues that carry frames.
    private let spaceQueue = DispatchQueue(label: "camera.space.queue", qos: .utility)
    private let context = CIContext(options: [.cacheIntermediates: false])

    /// Guards the values the main thread and the frame queue read without touching writerQueue.
    private let lock = NSLock()
    private var recordingFlag = false
    private var rotationDegrees: CGFloat = 0
    private var viewAspect: CGFloat = 16.0 / 9.0
    private var levelBand = false
    private var didStartPrewarm = false
    private var failureHandler: (@MainActor (Error) -> Void)?

    // Accessed only on writerQueue.
    private var current: Recording?
    private var active: RecordingWriter?
    private var audioFormat: RecordingAudioFormat?
    /// Why the current recording cannot go on; set once, when the owner is told.
    private var failure: Error?
    private var lastSpaceCheck = CMTime.invalid
    /// Presentation times of the last appended video frame and audio buffer. A sample that does not
    /// move forward (it happens right after a camera switch) fails the writer, so it is skipped.
    private var lastVideoTime = CMTime.invalid
    private var lastAudioTime = CMTime.invalid

    public init(media: MediaStore, isPlayable: @escaping @Sendable (URL) async -> Bool = FileMediaStore.isPlayableVideo,
                freeSpace: @escaping @Sendable () -> Int64? = RecordingPipeline.freeSpaceOnDevice) {
        self.media = media
        self.isPlayable = isPlayable
        self.freeSpace = freeSpace
    }

    /// Cheap and safe from any thread.
    public var isRecording: Bool { lock.withLock { recordingFlag } }

    /// Angle between the camera frame and the saved video, in degrees.
    /// `levelBand`: the phone is upright and `degrees` turns the frame level; the file is the TV's 16:9 band.
    public func setRotation(degrees: CGFloat, levelBand: Bool = false) {
        lock.withLock {
            rotationDegrees = degrees
            self.levelBand = levelBand
        }
    }
    /// Width / height of the on-screen preview: the file is the part of the picture inside the 16:9 frame.
    public func setViewAspect(_ aspect: CGFloat) { lock.withLock { viewAspect = aspect } }


    // MARK: Start and stop

    /// Starts a recording for `profile`. Frames that arrive from now on are written.
    public func start(profile: ProfileID) throws -> Recording {
        let recording = Recording(url: try media.recordingURL(for: profile), profile: profile)
        lock.withLock { recordingFlag = true }
        writerQueue.async { [self] in
            active?.writer.cancelWriting()
            current = recording
            active = nil
            audioFormat = nil
            failure = nil
            lastSpaceCheck = .invalid
            lastVideoTime = .invalid
            lastAudioTime = .invalid
        }
        return recording
    }

    /// Finishes the current recording and saves it to its own profile.
    /// `completion` runs on main; it is not called if nothing was recording.
    public func stop(completion: @escaping @MainActor (Result<Outcome, Error>) -> Void) {
        lock.withLock { recordingFlag = false }
        let media = media
        writerQueue.async { [self] in
            guard let recording = current else { return }
            let writer = active
            let failure = self.failure
            current = nil
            active = nil
            audioFormat = nil
            let endTime = lastVideoTime
            lastVideoTime = .invalid
            lastAudioTime = .invalid
            @Sendable func finish(_ result: Result<Outcome, Error>) {
                DispatchQueue.main.async { completion(result) }
            }
            guard let writer, writer.writer.status == .writing else {
                if let writer, writer.writer.status == .failed {
                    keepUntilFailure(recording, error: writer.writer.error, completion: completion)
                    return
                }
                writer?.writer.cancelWriting()
                try? FileManager.default.removeItem(at: recording.url)
                let reason = failure.map { "\n" + Self.details(of: $0) } ?? ""
                finish(.failure(Self.error(1, "Не удалось записать видео. Попробуйте ещё раз." + reason)))
                return
            }
            writer.videoInput.markAsFinished()
            writer.audioInput.markAsFinished()
            // Конец сессии по последнему видеокадру: аудио, пришедшее позже, не должно тянуть
            // файл за последний кадр (иначе в конце секунда чёрного экрана).
            if endTime.isValid { writer.writer.endSession(atSourceTime: endTime) }
            writer.writer.finishWriting {
                do {
                    guard writer.writer.status == .completed else {
                        throw writer.writer.error ?? Self.error(2, "Не удалось завершить запись видео.")
                    }
                    try media.saveRecording(recording.url, to: recording.profile)
                    finish(.success(failure.map { .savedUntilFailure(details: Self.details(of: $0)) } ?? .saved))
                } catch {
                    finish(.failure(error))
                }
            }
        }
    }

    /// The writer failed: keep the file in the recording's profile if it still plays, delete it otherwise.
    /// The mp4 is written in one piece, so a failed file usually does not play and is deleted.
    private func keepUntilFailure(_ recording: Recording, error: Error?,
                                  completion: @escaping @MainActor (Result<Outcome, Error>) -> Void) {
        let details = Self.details(of: error)
        Logger.log("Recording writer failed: \(details)")
        let media = media
        let isPlayable = isPlayable
        Task.detached {
            let result: Result<Outcome, Error>
            do {
                guard await isPlayable(recording.url) else {
                    try? FileManager.default.removeItem(at: recording.url)
                    throw Self.error(1, "Не удалось записать видео. Попробуйте ещё раз.\n\(details)")
                }
                try media.saveRecording(recording.url, to: recording.profile)
                result = .success(.savedUntilFailure(details: details))
            } catch {
                result = .failure(error)
            }
            await completion(result)
        }
    }

    /// Whether a sample at `time` may follow one at `last` (invalid: nothing appended yet).
    static func advances(_ time: CMTime, after last: CMTime) -> Bool {
        guard time.isValid else { return false }
        return !last.isValid || CMTimeCompare(time, last) > 0
    }

    /// Runs on writerQueue. Tells the owner once per recording that it cannot go on.
    private func reportFailure(_ error: Error?) {
        guard failure == nil, current != nil else { return }
        let error = error ?? Self.error(3, "Запись видео прервалась.")
        failure = error
        Logger.log("Recording cannot go on: \(Self.details(of: error))")
        let handler = onWriterFailure
        DispatchQueue.main.async { handler?(error) }
    }

    // MARK: Free space

    /// Below this the recording stops: the mp4 is readable only once finished, so a full disk would lose all of it.
    /// At 36 Mbit/s it is about two minutes of video.
    static let minimumFreeSpace: Int64 = 500_000_000
    private static let spaceCheckInterval: Double = 5

    /// Bytes iOS can give to the recording, counting what it clears by itself. The second key covers the
    /// simulator, where the first is 0. A new URL each time: a URL caches its values.
    public static func freeSpaceOnDevice() -> Int64? {
        let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        guard let values else { return nil }
        return max(values.volumeAvailableCapacityForImportantUsage ?? 0, Int64(values.volumeAvailableCapacity ?? 0))
    }

    /// Runs on writerQueue after a frame at `time` was written: checks on the first one, then every few seconds.
    private func checkSpaceIfDue(at time: CMTime) {
        guard let recording = current,
              !lastSpaceCheck.isValid || (time - lastSpaceCheck).seconds >= Self.spaceCheckInterval else { return }
        lastSpaceCheck = time
        spaceQueue.async { [self] in
            guard let free = freeSpace(), free < Self.minimumFreeSpace else { return }
            writerQueue.async { [self] in
                if current == recording { reportFailure(Self.error(4, "На iPhone заканчивается место.")) }
            }
        }
    }

    /// Domain and code of `error` and of its underlying error, for alerts and logs. Our own errors are just their text.
    static func details(of error: Error?) -> String {
        guard let error = error as NSError? else { return "Причина неизвестна." }
        guard error.domain != errorDomain else { return error.localizedDescription }
        var text = "\(error.localizedDescription) (\(error.domain) \(error.code)"
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            text += "; \(underlying.domain) \(underlying.code)"
        }
        return text + ")"
    }

    private static let errorDomain = "Recording"

    private static func error(_ code: Int, _ text: String) -> NSError {
        NSError(domain: errorDomain, code: code, userInfo: [NSLocalizedDescriptionKey: text])
    }

    // MARK: Frames

    private var frameParameters: (radians: CGFloat, viewAspect: CGFloat, levelBand: Bool) {
        lock.withLock { (-rotationDegrees * .pi / 180, viewAspect, levelBand) }
    }

    /// Call for every camera frame, on the video output queue. writerQueue is held only for short
    /// reads and the append; writer creation and the 4K render happen outside it.
    public func appendVideo(_ sampleBuffer: CMSampleBuffer) {
        let (radians, aspect, band) = frameParameters
        prewarmOnce(with: sampleBuffer, viewAspect: aspect, rotationRadians: radians, levelBand: band)
        guard isRecording else { return }
        let presentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        let snapshot: (recording: Recording, writer: RecordingWriter?)? = writerQueue.sync {
            guard let current, failure == nil else { return nil }
            return (current, active)
        }
        guard let snapshot else { return }

        let writer: RecordingWriter
        if let existing = snapshot.writer {
            writer = existing
        } else {
            let made: RecordingWriter
            do {
                made = try RecordingWriter.make(url: snapshot.recording.url, videoBuffer: sampleBuffer,
                                                viewAspect: aspect, rotationRadians: radians, levelBand: band,
                                                startTime: presentationTime)
            } catch {
                writerQueue.async { [self] in
                    if current == snapshot.recording { reportFailure(error) }
                }
                return
            }
            let installed: Bool = writerQueue.sync {
                // The recording may have been stopped or restarted while the writer was built.
                guard current == snapshot.recording, active == nil else { return false }
                active = made
                return true
            }
            guard installed else {
                made.writer.cancelWriting()
                try? FileManager.default.removeItem(at: snapshot.recording.url)
                return
            }
            writer = made
        }

        if writer.writer.status == .failed {
            writerQueue.async { [self] in
                if active?.writer === writer.writer { reportFailure(writer.writer.error) }
            }
            return
        }
        guard writer.writer.status == .writing,
              writer.videoInput.isReadyForMoreMediaData,
              let source = CMSampleBufferGetImageBuffer(sampleBuffer),
              let pool = writer.adaptor.pixelBufferPool else { return }
        var destination: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &destination) == kCVReturnSuccess,
              let destination else { return }
        // The kept part follows how the phone is held now; the file's size stays the one it started with.
        let region = RecordingFrameSize(sourceWidth: Int32(CVPixelBufferGetWidth(source)),
                                        sourceHeight: Int32(CVPixelBufferGetHeight(source)),
                                        rotationRadians: radians, viewAspect: aspect, levelBand: band)
        RecordingWriter.render(source, into: destination, rotationRadians: radians,
                               region: CGSize(width: region.width, height: region.height), context: context)

        // Append under writerQueue: stop() calls markAsFinished there, and appending after it raises.
        writerQueue.sync {
            guard current == snapshot.recording, active?.writer === writer.writer,
                  writer.writer.status == .writing, writer.videoInput.isReadyForMoreMediaData else { return }
            guard Self.advances(presentationTime, after: lastVideoTime) else {
                Logger.log("Skipping video frame: time \(presentationTime.seconds) does not advance past \(lastVideoTime.seconds)")
                return
            }
            if writer.adaptor.append(destination, withPresentationTime: presentationTime) {
                lastVideoTime = presentationTime
                checkSpaceIfDue(at: presentationTime)
            } else if writer.writer.status == .failed {
                reportFailure(writer.writer.error)
            }
        }
    }

    /// Call for every microphone buffer, on the audio output queue. Buffers whose format differs
    /// from the recording's first one are skipped: a format change mid-file fails the writer.
    public func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        let format = RecordingAudioFormat(sampleBuffer)
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        nonisolated(unsafe) let sampleBuffer = sampleBuffer
        writerQueue.async { [self] in
            guard current != nil, let writer = active, writer.writer.status == .writing,
                  writer.audioInput.isReadyForMoreMediaData else { return }
            guard RecordingAudioFormat.accepts(format, first: audioFormat) else {
                Logger.log("Skipping audio buffer: format \(String(describing: format)) differs from \(String(describing: audioFormat))")
                return
            }
            guard Self.advances(time, after: lastAudioTime) else {
                Logger.log("Skipping audio buffer: time \(time.seconds) does not advance past \(lastAudioTime.seconds)")
                return
            }
            audioFormat = audioFormat ?? format
            if writer.audioInput.append(sampleBuffer) {
                lastAudioTime = time
            } else if writer.writer.status == .failed {
                reportFailure(writer.writer.error)
            }
        }
    }

    /*
     Первая запись в процессе лагала: первые секунды видео были одним застывшим кадром.
     Причина в разовой инициализации при первом использовании: Core Image компилирует
     Metal-шейдеры для поворота/масштаба кадра, VideoToolbox поднимает H.264-кодер 4K.
     Пока это идёт, рендер кадра и isReadyForMoreMediaData тормозят, AVCaptureVideoDataOutput
     выбрасывает опоздавшие кадры (alwaysDiscardsLateVideoFrames), и в файле остаётся дыра.
     Поэтому тот же путь (тот же CIContext, те же настройки writer) один раз прогоняется в фоне
     во временный файл на первом кадре камеры: без затемнения и без блокировки кнопки записи.
     */
    private func prewarmOnce(with sampleBuffer: CMSampleBuffer, viewAspect: CGFloat, rotationRadians: CGFloat,
                             levelBand: Bool) {
        let shouldStart: Bool = lock.withLock {
            guard !didStartPrewarm else { return false }
            didStartPrewarm = true
            return true
        }
        guard shouldStart else { return }
        nonisolated(unsafe) let sampleBuffer = sampleBuffer
        prewarmQueue.async { [self] in
            guard let source = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("prewarm-" + UUID().uuidString + ".mp4")
            let started = Date()
            guard let made = try? RecordingWriter.make(url: url, videoBuffer: sampleBuffer,
                                                       viewAspect: viewAspect, rotationRadians: rotationRadians,
                                                       levelBand: levelBand, startTime: .zero) else { return }
            made.audioInput.markAsFinished()
            for index in 0..<10 {
                guard made.writer.status == .writing, let pool = made.adaptor.pixelBufferPool else { break }
                var destination: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &destination) == kCVReturnSuccess,
                      let destination else { break }
                RecordingWriter.render(source, into: destination, rotationRadians: rotationRadians, context: context)
                let deadline = Date().addingTimeInterval(3)
                while !made.videoInput.isReadyForMoreMediaData && Date() < deadline {
                    usleep(10_000)
                }
                guard made.videoInput.isReadyForMoreMediaData else { break }
                _ = made.adaptor.append(destination, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 30))
            }
            made.videoInput.markAsFinished()
            made.writer.finishWriting {
                try? FileManager.default.removeItem(at: url)
                Logger.log("Recording prewarm took \(String(format: "%.2f", Date().timeIntervalSince(started))) s")
            }
        }
    }
}
