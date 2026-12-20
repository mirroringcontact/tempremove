import AVFoundation
import CoreImage
import Foundation

/// Turns camera frames into recordings. Each recording is a value that knows its file and the
/// profile it belongs to. Writer state lives on `writerQueue`; the main thread never waits on it.
final class RecordingPipeline: @unchecked Sendable {
    struct Recording: Equatable, Sendable {
        let url: URL
        let profile: ProfileID
    }

    enum Outcome: Equatable, Sendable {
        case saved
        case discarded
        /// The writer failed mid-recording; what was written before the failure is saved.
        /// `details` names the writer error.
        case savedUntilFailure(details: String)
    }

    /// Called on main once per recording when the writer fails while recording.
    /// The owner should stop the recording; `stop` then keeps what was written.
    var onWriterFailure: (@MainActor (Error) -> Void)? {
        get { lock.withLock { failureHandler } }
        set { lock.withLock { failureHandler = newValue } }
    }

    private let media: MediaStore
    private let isPlayable: @Sendable (URL) async -> Bool
    private let writerQueue = DispatchQueue(label: "camera.writer.queue")
    private let prewarmQueue = DispatchQueue(label: "camera.prewarm.queue", qos: .userInitiated)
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
    private var didReportFailure = false
    /// Presentation times of the last appended video frame and audio buffer. A sample that does not
    /// move forward (it happens right after a camera switch) fails the writer, so it is skipped.
    private var lastVideoTime = CMTime.invalid
    private var lastAudioTime = CMTime.invalid

    init(media: MediaStore, isPlayable: @escaping @Sendable (URL) async -> Bool = FileMediaStore.isPlayableVideo) {
        self.media = media
        self.isPlayable = isPlayable
    }

    /// Cheap and safe from any thread.
    var isRecording: Bool { lock.withLock { recordingFlag } }

    /// Angle between the camera frame and the saved video, in degrees.
    /// `levelBand`: the phone is upright and `degrees` turns the frame level; the file is the TV's 16:9 band.
    func setRotation(degrees: CGFloat, levelBand: Bool = false) {
        lock.withLock {
            rotationDegrees = degrees
            self.levelBand = levelBand
        }
    }
    /// Width / height of the on-screen preview: the file is the part of the picture inside the 16:9 frame.
    func setViewAspect(_ aspect: CGFloat) { lock.withLock { viewAspect = aspect } }


    // MARK: Start and stop

    /// Starts a recording for `profile`. Frames that arrive from now on are written.
    func start(profile: ProfileID) throws -> Recording {
        let recording = Recording(url: try media.recordingURL(for: profile), profile: profile)
        lock.withLock { recordingFlag = true }
        writerQueue.async { [self] in
            active?.writer.cancelWriting()
            current = recording
            active = nil
            audioFormat = nil
            didReportFailure = false
            lastVideoTime = .invalid
            lastAudioTime = .invalid
        }
        return recording
    }

    /// Finishes the current recording and saves it to its own profile (or deletes it).
    /// `completion` runs on main; it is not called if nothing was recording.
    func stop(save: Bool, completion: @escaping @MainActor (Result<Outcome, Error>) -> Void) {
        lock.withLock { recordingFlag = false }
        let media = media
        writerQueue.async { [self] in
            guard let recording = current else { return }
            let writer = active
            current = nil
            active = nil
            audioFormat = nil
            let endTime = lastVideoTime
            lastVideoTime = .invalid
            lastAudioTime = .invalid
            func finish(_ result: Result<Outcome, Error>) {
                DispatchQueue.main.async { completion(result) }
            }
            guard let writer, writer.writer.status == .writing else {
                if let writer, writer.writer.status == .failed, save {
                    keepUntilFailure(recording, error: writer.writer.error, completion: completion)
                    return
                }
                writer?.writer.cancelWriting()
                try? FileManager.default.removeItem(at: recording.url)
                finish(save ? .failure(Self.error(1, "Не удалось записать видео. Попробуйте ещё раз.")) : .success(.discarded))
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
                    if save {
                        try media.saveRecording(recording.url, to: recording.profile)
                        finish(.success(.saved))
                    } else {
                        try FileManager.default.removeItem(at: recording.url)
                        finish(.success(.discarded))
                    }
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
        #if DEBUG
        print("Recording writer failed: \(details)")
        #endif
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

    /// Runs on writerQueue. Tells the owner once per recording that the writer failed.
    private func reportFailure(of writer: RecordingWriter) {
        guard !didReportFailure, current != nil else { return }
        didReportFailure = true
        let error = writer.writer.error ?? Self.error(3, "Запись видео прервалась.")
        #if DEBUG
        print("Recording writer failed while recording: \(Self.details(of: error))")
        #endif
        let handler = onWriterFailure
        DispatchQueue.main.async { handler?(error) }
    }

    /// Domain and code of `error` and of its underlying error, for alerts and logs.
    static func details(of error: Error?) -> String {
        guard let error = error as NSError? else { return "Причина неизвестна." }
        var text = "\(error.localizedDescription) (\(error.domain) \(error.code)"
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            text += "; \(underlying.domain) \(underlying.code)"
        }
        return text + ")"
    }

    private static func error(_ code: Int, _ text: String) -> NSError {
        NSError(domain: "Recording", code: code, userInfo: [NSLocalizedDescriptionKey: text])
    }

    // MARK: Frames

    private var frameParameters: (radians: CGFloat, viewAspect: CGFloat, levelBand: Bool) {
        lock.withLock { (-rotationDegrees * .pi / 180, viewAspect, levelBand) }
    }

    /// Call for every camera frame, on the video output queue. writerQueue is held only for short
    /// reads and the append; writer creation and the 4K render happen outside it.
    func appendVideo(_ sampleBuffer: CMSampleBuffer) {
        let (radians, aspect, band) = frameParameters
        prewarmOnce(with: sampleBuffer, viewAspect: aspect, rotationRadians: radians, levelBand: band)
        guard isRecording else { return }
        let presentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        let snapshot: (recording: Recording, writer: RecordingWriter?)? = writerQueue.sync {
            guard let current else { return nil }
            return (current, active)
        }
        guard let snapshot else { return }

        let writer: RecordingWriter
        if let existing = snapshot.writer {
            writer = existing
        } else {
            guard let made = RecordingWriter.make(url: snapshot.recording.url, videoBuffer: sampleBuffer,
                                                  viewAspect: aspect, rotationRadians: radians,
                                                  levelBand: band) else { return }
            made.writer.startWriting()
            made.writer.startSession(atSourceTime: presentationTime)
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
                if active?.writer === writer.writer { reportFailure(of: writer) }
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
                #if DEBUG
                print("Skipping video frame: time \(presentationTime.seconds) does not advance past \(lastVideoTime.seconds)")
                #endif
                return
            }
            if writer.adaptor.append(destination, withPresentationTime: presentationTime) {
                lastVideoTime = presentationTime
            } else if writer.writer.status == .failed {
                reportFailure(of: writer)
            }
        }
    }

    /// Call for every microphone buffer, on the audio output queue. Buffers whose format differs
    /// from the recording's first one are skipped: a format change mid-file fails the writer.
    func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        let format = RecordingAudioFormat(sampleBuffer)
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        writerQueue.async { [self] in
            guard current != nil, let writer = active, writer.writer.status == .writing,
                  writer.audioInput.isReadyForMoreMediaData else { return }
            guard RecordingAudioFormat.accepts(format, first: audioFormat) else {
                #if DEBUG
                print("Skipping audio buffer: format \(String(describing: format)) differs from \(String(describing: audioFormat))")
                #endif
                return
            }
            guard Self.advances(time, after: lastAudioTime) else {
                #if DEBUG
                print("Skipping audio buffer: time \(time.seconds) does not advance past \(lastAudioTime.seconds)")
                #endif
                return
            }
            audioFormat = audioFormat ?? format
            if writer.audioInput.append(sampleBuffer) {
                lastAudioTime = time
            } else if writer.writer.status == .failed {
                reportFailure(of: writer)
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
        prewarmQueue.async { [self] in
            guard let source = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("prewarm-" + UUID().uuidString + ".mp4")
            guard let made = RecordingWriter.make(url: url, videoBuffer: sampleBuffer,
                                                  viewAspect: viewAspect, rotationRadians: rotationRadians,
                                                  levelBand: levelBand) else { return }
            let started = Date()
            made.writer.startWriting()
            made.writer.startSession(atSourceTime: .zero)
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
                #if DEBUG
                print("Recording prewarm took \(String(format: "%.2f", Date().timeIntervalSince(started))) s")
                #endif
            }
        }
    }
}
