import Audio
import AVFoundation
import Logging
import UIKit

/// Owns `AVCaptureSession`: permissions, inputs, outputs, quality, zoom, camera switching,
/// interruptions and recovery. Everything that touches the session runs on `sessionQueue`.
/// Lifecycle changes are reported through `states`; one-off results through completions on main.
public final class CaptureEngine: NSObject, @unchecked Sendable {
    public let session = AVCaptureSession()
    public let videoOutput = AVCaptureVideoDataOutput()
    public let audioOutput = AVCaptureAudioDataOutput()
    let sessionQueue = DispatchQueue(label: "camera.session.queue")
    public let states: AsyncStream<CaptureState>

    /// Asked on `sessionQueue` whether a recording is running. Set once before `start`.
    public var isRecording: @Sendable () -> Bool = { false }

    private let audio: AudioSessionService
    private let positionStore = CameraPositionStore()
    private let stateContinuation: AsyncStream<CaptureState>.Continuation
    // Accessed only on sessionQueue.
    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var position: AVCaptureDevice.Position
    private var requestedQuality: CaptureQuality = .uhd4K
    private var zoom: ZoomLevel = .defaultZoom
    private var isConfigured = false
    private var isPlaybackActive = false
    private var didSuspendForPlayback = false

    public init(audio: AudioSessionService) {
        self.audio = audio
        position = positionStore.position
        (states, stateContinuation) = AsyncStream.makeStream(of: CaptureState.self, bufferingPolicy: .bufferingNewest(8))
        super.init()
        // AudioSessionService owns the audio session. Left on, the capture session reconfigures it
        // whenever inputs change (a camera switch picks another microphone setup), which changes the
        // audio format mid-recording and fails the writer.
        session.automaticallyConfiguresApplicationAudioSession = false
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(resume), name: AVCaptureSession.interruptionEndedNotification, object: session)
        center.addObserver(self, selector: #selector(resume), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(runtimeError(_:)), name: AVCaptureSession.runtimeErrorNotification, object: session)
        center.addObserver(self, selector: #selector(interrupted(_:)), name: AVCaptureSession.wasInterruptedNotification, object: session)
    }

    // MARK: Start

    /// Asks for camera and microphone access if needed, configures the session and starts it.
    public func start(videoDelegate: AVCaptureVideoDataOutputSampleBufferDelegate, videoQueue: DispatchQueue,
                      audioDelegate: AVCaptureAudioDataOutputSampleBufferDelegate, audioQueue: DispatchQueue) {
        videoOutput.setSampleBufferDelegate(videoDelegate, queue: videoQueue)
        audioOutput.setSampleBufferDelegate(audioDelegate, queue: audioQueue)
        sessionQueue.async { [self] in
            let camera = Self.ensureAccess(for: .video)
            let microphone = Self.ensureAccess(for: .audio)
            guard camera, microphone else {
                stateContinuation.yield(.permissionDenied(camera: !camera, microphone: !microphone))
                return
            }
            try? audio.activate(.recording)
            do {
                try configure()
            } catch {
                stateContinuation.yield(.failed(message: error.localizedDescription))
                return
            }
            stateContinuation.yield(.configured(currentQuality))
            startRunning()
        }
    }

    /// Blocks `sessionQueue` while the system permission prompt is up, like Apple's AVCam sample.
    private static func ensureAccess(for mediaType: AVMediaType) -> Bool {
        switch CapturePermission(AVCaptureDevice.authorizationStatus(for: mediaType)) {
        case .granted: return true
        case .denied: return false
        case .undetermined:
            let semaphore = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var granted = false
            AVCaptureDevice.requestAccess(for: mediaType) { allowed in
                granted = allowed
                semaphore.signal()
            }
            semaphore.wait()
            return granted
        }
    }

    /// Runs on sessionQueue.
    private func configure() throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        do {
            try replaceVideoInput(position: position)
        } catch where position == .front {
            // The remembered front camera is unavailable: open the back one rather than nothing.
            try replaceVideoInput(position: .back)
            position = .back
        }
        try addAudioInput()
        if !session.outputs.contains(videoOutput), session.canAddOutput(videoOutput) {
            session.addOutput(videoOutput)
        }
        if position == .front {
            // Same picture as after switching to the front camera by hand.
            orientVideoOutput(.landscapeRight)
        }
        if !session.outputs.contains(audioOutput), session.canAddOutput(audioOutput) {
            session.addOutput(audioOutput)
        }
        _ = applyPreset(requestedQuality)
        isConfigured = true
    }

    /// Runs on sessionQueue.
    private func startRunning() {
        session.startRunning()
        if session.isRunning {
            stateContinuation.yield(.running)
        } else {
            stateContinuation.yield(.failed(message:
                "Не удалось запустить камеру. Проверьте разрешения камеры и микрофона в настройках iPhone."))
        }
    }

    // MARK: Inputs

    /// Swaps the camera input. The old input stays until the new one is known to fit,
    /// and is put back if it does not. Runs on sessionQueue inside a configuration block.
    private func replaceVideoInput(position: AVCaptureDevice.Position) throws {
        guard let device = Self.camera(for: position) else {
            throw NSError(domain: "Camera", code: -1, userInfo: [NSLocalizedDescriptionKey: "Камера не найдена."])
        }
        let input = try AVCaptureDeviceInput(device: device)
        let previous = videoInput
        if let previous { session.removeInput(previous) }
        guard session.canAddInput(input) else {
            if let previous, session.canAddInput(previous) { session.addInput(previous) }
            throw NSError(domain: "Camera", code: -2, userInfo: [NSLocalizedDescriptionKey: "Не удалось подключить камеру."])
        }
        session.addInput(input)
        videoInput = input
    }

    /// Turns the video output and mirrors it for the front camera. Runs on sessionQueue.
    private func orientVideoOutput(_ orientation: AVCaptureVideoOrientation) {
        guard let connection = videoOutput.connection(with: .video), connection.isVideoMirroringSupported else { return }
        connection.videoOrientation = orientation
        connection.isVideoMirrored = position == .front
    }

    private func addAudioInput() throws {
        if let audioInput, session.inputs.contains(audioInput) { return }
        guard let microphone = AVCaptureDevice.default(for: .audio) else {
            throw NSError(domain: "Audio", code: -1, userInfo: [NSLocalizedDescriptionKey: "Микрофон не найден."])
        }
        let input = try AVCaptureDeviceInput(device: microphone)
        guard session.canAddInput(input) else {
            throw NSError(domain: "Audio", code: -2, userInfo: [NSLocalizedDescriptionKey: "Не удалось подключить микрофон."])
        }
        session.addInput(input)
        audioInput = input
    }

    static func camera(for position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera], mediaType: .video,
                                         position: .unspecified).devices.first { $0.position == position }
    }

    // MARK: Quality, camera, zoom

    private var currentQuality: CaptureQuality {
        session.sessionPreset == .hd4K3840x2160 ? .uhd4K : .hd1920
    }

    /// Runs on sessionQueue; call inside a configuration block.
    private func applyPreset(_ quality: CaptureQuality) -> CaptureQuality {
        let preset = quality.preset(supports4K: session.canSetSessionPreset(.hd4K3840x2160))
        if session.canSetSessionPreset(preset) {
            session.sessionPreset = preset
        }
        return currentQuality
    }

    /// Applies `quality` (or the closest the camera supports) and reports what was applied.
    public func setQuality(_ quality: CaptureQuality, completion: @escaping @MainActor (CaptureQuality) -> Void) {
        sessionQueue.async { [self] in
            requestedQuality = quality
            session.beginConfiguration()
            let applied = applyPreset(quality)
            session.commitConfiguration()
            DispatchQueue.main.async { completion(applied) }
        }
    }

    /// Front ↔ back. On failure the previous camera keeps running. Zoom returns to 1×.
    public func switchCamera(outputOrientation: AVCaptureVideoOrientation,
                             completion: @escaping @MainActor (CaptureQuality, Error?) -> Void) {
        sessionQueue.async { [self] in
            let newPosition: AVCaptureDevice.Position = position == .back ? .front : .back
            var failure: Error?
            session.beginConfiguration()
            do {
                try replaceVideoInput(position: newPosition)
                position = newPosition
                zoom = .defaultZoom
                positionStore.save(newPosition)
                orientVideoOutput(outputOrientation)
            } catch {
                failure = error
            }
            if !isRecording() {
                _ = applyPreset(requestedQuality)
            }
            session.commitConfiguration()
            let applied = currentQuality
            DispatchQueue.main.async { [failure] in completion(applied, failure) }
        }
    }

    /// 1× → 2× → 4× → 1×, limited by what the current camera can do.
    public func cycleZoom() {
        sessionQueue.async { [self] in
            guard let device = videoInput?.device else { return }
            let next = zoom.next
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = next.factor(deviceMaximum: device.activeFormat.videoMaxZoomFactor)
                device.unlockForConfiguration()
                zoom = next
            } catch {
                Logger.log("Zoom error: \(error)")
            }
        }
    }

    // MARK: Library playback

    /// Stops the camera (unless recording or `keepCamera`, e.g. the TV shows it) and switches audio to playback.
    public func suspendForPlayback(keepCamera: Bool = false, completion: @escaping @MainActor (Error?) -> Void) {
        sessionQueue.async { [self] in
            isPlaybackActive = true
            let keepsRunning = isRecording() || (keepCamera && session.isRunning)
            didSuspendForPlayback = !keepsRunning
            do {
                if keepsRunning {
                    try audio.activate(.playbackWhileRecording)
                } else {
                    session.stopRunning()
                    try audio.activate(.playback)
                }
                DispatchQueue.main.async { completion(nil) }
            } catch {
                endPlayback()
                DispatchQueue.main.async { completion(error) }
            }
        }
    }

    public func resumeAfterPlayback() {
        sessionQueue.async { [self] in endPlayback() }
    }

    /// Runs on sessionQueue.
    private func endPlayback() {
        guard isPlaybackActive else { return }
        isPlaybackActive = false
        guard didSuspendForPlayback else {
            audio.endPlaybackWhileRecording()
            return
        }
        didSuspendForPlayback = false
        try? audio.activate(.recording)
        if !session.isRunning && !session.isInterrupted {
            session.startRunning()
        }
    }

    // MARK: Interruptions

    @objc public func resume() {
        sessionQueue.async { [self] in
            guard !isPlaybackActive, isConfigured, !session.isRunning, !session.isInterrupted else { return }
            session.startRunning()
        }
    }

    @objc private func runtimeError(_ notification: Notification) {
        guard let error = notification.userInfo?[AVCaptureSessionErrorKey] as? AVError else { return }
        guard error.code == .mediaServicesWereReset else {
            stateContinuation.yield(.failed(message: error.localizedDescription))
            return
        }
        sessionQueue.async { [self] in rebuildAfterMediaServicesReset() }
    }

    /// The media server restarted. Try to simply run again; if the session stays down,
    /// rebuild its inputs and outputs from scratch with the same camera and quality.
    private func rebuildAfterMediaServicesReset() {
        guard isConfigured, !isPlaybackActive else { return }
        try? audio.activate(.recording)
        session.startRunning()
        if session.isRunning { return }
        session.beginConfiguration()
        session.inputs.forEach { session.removeInput($0) }
        session.outputs.forEach { session.removeOutput($0) }
        videoInput = nil
        audioInput = nil
        session.commitConfiguration()
        do {
            try configure()
            startRunning()
        } catch {
            stateContinuation.yield(.failed(message: error.localizedDescription))
        }
    }

    @objc private func interrupted(_ notification: Notification) {
        guard let value = notification.userInfo?[AVCaptureSessionInterruptionReasonKey] as? NSNumber else { return }
        let inBackground = AVCaptureSession.InterruptionReason(rawValue: value.intValue) == .videoDeviceNotAvailableInBackground
        stateContinuation.yield(.interrupted(reason: value.intValue, inBackground: inBackground))
    }
}
