// OpenVision - GlassesManager.swift
// Singleton manager for Meta Ray-Ban glasses via DAT SDK

import Foundation
import SwiftUI
import CoreMedia
import CoreImage
import OSLog
import MWDATCore
import MWDATCamera

/// Manages Meta Ray-Ban glasses registration, connection, and camera streaming
@MainActor
final class GlassesManager: ObservableObject {
    // MARK: - Singleton

    static let shared = GlassesManager()

    // MARK: - Published Properties

    /// Whether the app is registered with Meta AI
    @Published var isRegistered: Bool = false

    /// Currently connected device identifier
    @Published var connectedDevice: DeviceIdentifier?

    /// Number of connected devices
    @Published var connectedDeviceCount: Int = 0

    /// Whether camera streaming is active
    @Published var isStreaming: Bool = false

    /// Last captured video frame
    @Published var lastFrame: UIImage?

    /// When `lastFrame` was received. Lets the live loop tell a fresh frame from a stale one when
    /// the Bluetooth stream throttles under head motion (so it doesn't describe an old view).
    private(set) var lastFrameTime: Date = .distantPast

    /// Last captured photo data
    @Published var lastPhotoData: Data?

    /// Error message for UI display
    @Published var errorMessage: String?

    @Published private(set) var cameraStatus = "Camera off"
    @Published private(set) var receivedFrameCount = 0
    @Published private(set) var decodedFrameCount = 0
    @Published private(set) var isCapturingSnapshot = false
    enum CameraProfile: Equatable { case standard, gameWatch }
    private(set) var activeProfile: CameraProfile = .standard

    // MARK: - Private Properties

    private let wearables = Wearables.shared
    // 0.9.0 camera lifecycle: DeviceSession owns the device link, Camera owns the camera
    // hardware, camera.stream carries frames. Stopping the camera cascades to the stream.
    private var deviceSession: DeviceSession?
    private var camera: Camera?
    private var startupTask: Task<Void, Never>?
    private var startupID = UUID()
    private var streamGeneration = UUID()
    private var sessionErrorTask: Task<Void, Never>?
    private var sessionStateToken: (any AnyListenerToken)?
    private var snapshotID: UUID?
    private var snapshotOwnsCamera = false
    private var photoFailure: String?
    private var photoRequestInFlight = false
    private let frameImageContext = CIContext(options: [.useSoftwareRenderer: true])
    private let backgroundDecoder = BackgroundFrameDecoder()

    // Listener tokens (retained to keep subscriptions active)
    private var registrationTask: Task<Void, Never>?
    private var devicesTask: Task<Void, Never>?
    private var stateListenerToken: (any AnyListenerToken)?
    private var videoFrameListenerToken: (any AnyListenerToken)?
    private var photoDataListenerToken: (any AnyListenerToken)?
    private var errorListenerToken: (any AnyListenerToken)?

    // MARK: - Callbacks

    /// Called when a video frame is received
    var onVideoFrame: ((UIImage) -> Void)?

    /// Called with the raw sample buffer for every video frame — used by SessionRecorder to mux
    /// the glasses POV into a movie file without going through UIImage. Independent of `onVideoFrame`.
    var onVideoSampleBuffer: ((CMSampleBuffer) -> Void)?

    /// Called when a photo is captured
    var onPhotoCaptured: ((Data) -> Void)?

    // MARK: - Initialization

    private init() {
        print("[GlassesManager] Initializing")
        setupRegistrationListener()
        setupDevicesListener()
    }

    // MARK: - Registration

    /// Register app with Meta AI
    func register() async throws {
        print("[GlassesManager] Starting registration")

        // Check if already registered
        for await state in wearables.registrationStateStream() {
            if case .registered = state {
                print("[GlassesManager] Already registered")
                isRegistered = true
                return
            }
            break
        }

        // Start registration flow
        try await wearables.startRegistration()
        print("[GlassesManager] Registration initiated, waiting for Meta AI callback")
    }

    /// Unregister app from Meta AI
    func unregister() async {
        print("[GlassesManager] Starting unregistration")

        // Stop streaming first if active
        await stopStreaming()

        do {
            try await wearables.startUnregistration()
            isRegistered = false
            connectedDevice = nil
            connectedDeviceCount = 0
            errorMessage = nil
            print("[GlassesManager] Unregistration successful")
        } catch {
            errorMessage = "Unregister failed: \(error.localizedDescription)"
            print("[GlassesManager] Unregistration error: \(error)")
        }
    }

    // MARK: - Streaming

    /// Serialize starts and wait for the SDK's actual streaming state. A start request
    /// is not evidence that the camera is connected, nor that a decoded frame exists.
    func startStreaming(profile: CameraProfile? = nil) async {
        if let pending = startupTask {
            let waitingID = startupID
            await pending.value
            guard waitingID == startupID, !Task.isCancelled else { return }
            startupTask = nil
            if let profile, activeProfile != profile { await startStreaming(profile: profile) }
            return
        }
        if isStreaming, camera != nil {
            if profile == nil || profile == activeProfile { return }
            stopStreamingNow()
        }
        let id = UUID()
        startupID = id
        let targetProfile = profile ?? .standard
        let task = Task { await beginStreaming(profile: targetProfile) }
        startupTask = task
        await task.value
        if startupID == id { startupTask = nil }
    }

    private func beginStreaming(profile: CameraProfile) async {
        releaseCameraResources()
        activeProfile = profile
        let generation = streamGeneration
        errorMessage = nil
        guard isRegistered else { failCamera("Register OpenVision with Meta AI first."); return }
        guard let deviceId = connectedDevice else { failCamera("No glasses connected."); return }
        if let device = wearables.deviceForIdentifier(deviceId) {
            if device.compatibility() == .deviceUpdateRequired {
                failCamera("Update the glasses in Meta AI before using the camera."); return
            }
            if device.compatibility() == .sdkUpdateRequired {
                failCamera("These glasses require a newer camera SDK."); return
            }
        }
        cameraStatus = "Checking camera permission"
        do {
            var permission = try await wearables.checkPermissionStatus(.camera)
            if permission != .granted { permission = try await wearables.requestPermission(.camera) }
            try Task.checkCancellation()
            guard generation == streamGeneration else { return }
            guard permission == .granted else { failCamera("Camera permission denied in Meta AI."); return }

            let session = try wearables.createSession(deviceSelector: SpecificDeviceSelector(device: deviceId))
            deviceSession = session
            sessionErrorTask = Task { [weak self] in
                for await error in session.errorStream() {
                    guard !Task.isCancelled, let self, self.streamGeneration == generation else { return }
                    self.failCamera("Glasses session: \(error.description)")
                    return
                }
            }
            sessionStateToken = session.statePublisher.listen { [weak self] state in
                Task { @MainActor in
                    guard let self, self.streamGeneration == generation else { return }
                    if state == .paused { self.cameraStatus = "Glasses session paused" }
                    if state == .stopped {
                        self.failCamera(self.errorMessage ?? "The glasses session stopped before capture completed.")
                    }
                }
            }
            cameraStatus = "Starting glasses session"
            try session.start()
            let sessionDeadline = Date().addingTimeInterval(15)
            while session.state != .started {
                try Task.checkCancellation()
                guard generation == streamGeneration else { return }
                guard Date() < sessionDeadline else { failCamera("The glasses session did not become ready within 15 seconds."); return }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            // Stay on the existing SDK and free Bluetooth transport. A lower frame rate
            // is sufficient for settled boards/cards and reduces continuous frame work.
            let config = StreamConfiguration(videoCodec: profile == .gameWatch ? .hvc1 : .raw,
                resolution: .medium, frameRate: profile == .gameWatch ? 2 : 15)
            guard let cam = try session.addCamera(config: config) else { failCamera("Could not attach the glasses camera."); return }
            camera = cam
            setupStreamListeners(stream: cam.stream, generation: generation)
            cameraStatus = "Connecting camera"
            cam.stream.start()
            // The SDK may still be waiting for its transport. Do not tear it down after
            // the old 2.5-second frame poll; let startup finish or report its real error.
            let streamDeadline = Date().addingTimeInterval(35)
            while cam.stream.state != .streaming {
                try Task.checkCancellation()
                guard generation == streamGeneration else { return }
                guard Date() < streamDeadline else { failCamera("Camera connection timed out: \(cameraStatus)."); return }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            guard generation == streamGeneration else { return }
            isStreaming = true
            cameraStatus = decodedFrameCount > 0 ? "Receiving camera frames" : "Camera connected; waiting for image"
        } catch is CancellationError {
            if generation == streamGeneration { releaseCameraResources() }
        } catch {
            if generation == streamGeneration { failCamera(error.localizedDescription) }
        }
    }

    func stopStreaming() async { stopStreamingNow() }

    private func stopStreamingNow() {
        startupID = UUID()
        startupTask?.cancel()
        startupTask = nil
        releaseCameraResources()
    }

    private func releaseCameraResources() {
        // Invalidate queued callbacks before teardown so an old stream cannot publish
        // a stale frame or a stopped event into its replacement.
        streamGeneration = UUID()
        backgroundDecoder.reset()
        sessionErrorTask?.cancel()
        sessionErrorTask = nil
        sessionStateToken = nil
        cleanupStreamListeners()
        camera?.stop()
        deviceSession?.stop()
        camera = nil
        deviceSession = nil
        isStreaming = false
        lastFrame = nil
        lastFrameTime = .distantPast
        lastPhotoData = nil
        photoRequestInFlight = false
        receivedFrameCount = 0
        decodedFrameCount = 0
        cameraStatus = "Camera off"
    }

    private func failCamera(_ message: String) {
        NSLog("[OVCamera] connection failed")
        releaseCameraResources()
        errorMessage = message
        cameraStatus = message
    }

    enum SnapshotError: LocalizedError {
        case unavailable(String)
        var errorDescription: String? { switch self { case .unavailable(let message): return message } }
    }

    /// A fresh image only. Never clear a usable incoming frame, reuse an older request,
    /// or send a visual question without an image. Camera ownership survives every error.
    func captureFreshPhoto() async throws -> Data {
        guard snapshotID == nil else { throw SnapshotError.unavailable("A photo capture is already running.") }
        let id = UUID(), requestedAt = Date()
        let ownsCamera = camera == nil && startupTask == nil
        snapshotID = id
        snapshotOwnsCamera = ownsCamera
        isCapturingSnapshot = true
        errorMessage = nil
        defer {
            if snapshotID == id {
                snapshotID = nil
                snapshotOwnsCamera = false
                isCapturingSnapshot = false
                if ownsCamera { stopStreamingNow() }
            }
        }
        return try await withTaskCancellationHandler {
            await startStreaming()
            try Task.checkCancellation()
            guard snapshotID == id else { throw CancellationError() }
            guard isStreaming, let stream = camera?.stream else {
                throw SnapshotError.unavailable(errorMessage ?? "The glasses camera is not ready.")
            }
            let generation = streamGeneration
            let frameDeadline = Date().addingTimeInterval(5)
            while Date() < frameDeadline {
                try Task.checkCancellation()
                guard snapshotID == id else { throw CancellationError() }
                guard generation == streamGeneration else { throw SnapshotError.unavailable(errorMessage ?? "Camera connection ended.") }
                if isStreaming, lastFrameTime >= requestedAt, let image = lastFrame,
                   let jpeg = image.jpegData(compressionQuality: 0.85) { return jpeg }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            // The still-photo publisher is an independent, supported SDK 0.9 path.
            // Use it only after the SDK confirms the stream is ready.
            guard !photoRequestInFlight else { throw SnapshotError.unavailable("An earlier still-photo request is still running. Try again after it finishes.") }
            lastPhotoData = nil
            photoFailure = nil
            cameraStatus = "Requesting a still photo"
            photoRequestInFlight = true
            guard stream.capturePhoto(format: .jpeg) else {
                photoRequestInFlight = false
                throw SnapshotError.unavailable("The glasses rejected the photo request.")
            }
            let photoDeadline = Date().addingTimeInterval(12)
            while Date() < photoDeadline {
                try Task.checkCancellation()
                guard snapshotID == id else { throw CancellationError() }
                guard generation == streamGeneration else { throw SnapshotError.unavailable(errorMessage ?? "Camera connection ended.") }
                if let data = lastPhotoData, UIImage(data: data) != nil { lastPhotoData = nil; return data }
                if let photoFailure { throw SnapshotError.unavailable(photoFailure) }
                if isStreaming, lastFrameTime >= requestedAt, let image = lastFrame,
                   let jpeg = image.jpegData(compressionQuality: 0.85) { return jpeg }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            throw SnapshotError.unavailable("Camera connected but no image arrived (frames: \(receivedFrameCount), decoded: \(decodedFrameCount)).")
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.snapshotID == id else { return }
                self.cancelPhotoCapture()
            }
        }
    }

    func cancelPhotoCapture() {
        guard snapshotID != nil else { return }
        snapshotID = nil
        isCapturingSnapshot = false
        if snapshotOwnsCamera { stopStreamingNow() }
        snapshotOwnsCamera = false
    }

    /// Capture a photo from the glasses camera
    func capturePhoto() async {
        guard !isCapturingSnapshot, !photoRequestInFlight else {
            errorMessage = "A photo capture is already running."
            return
        }
        guard isStreaming, let stream = camera?.stream else {
            errorMessage = "Streaming must be active to capture photos"
            return
        }

        print("[GlassesManager] Capturing photo")

        // Non-throwing since 0.9.0; failures surface as StreamError.photoCaptureFailed
        // on the error publisher, which setupStreamListeners already routes to errorMessage.
        photoFailure = nil
        photoRequestInFlight = true
        if !stream.capturePhoto(format: .jpeg) {
            photoRequestInFlight = false
            errorMessage = "Failed to start photo capture"
            print("[GlassesManager] capturePhoto returned false")
        }
    }

    // MARK: - Private Methods

    private func setupRegistrationListener() {
        registrationTask = Task {
            for await state in wearables.registrationStateStream() {
                await MainActor.run {
                    if case .registered = state {
                        self.isRegistered = true
                        print("[GlassesManager] Registration state: registered")
                    } else {
                        self.isRegistered = false
                        print("[GlassesManager] Registration state: \(state)")
                    }
                }
            }
        }
    }

    private func setupDevicesListener() {
        devicesTask = Task {
            for await devices in wearables.devicesStream() {
                await MainActor.run {
                    self.connectedDeviceCount = devices.count
                    self.connectedDevice = devices.first
                    print("[GlassesManager] Devices updated: \(devices.count) connected")
                }
            }
        }
    }

    private func receiveDecodedImage(_ image: UIImage, at receivedAt: Date, generation: UUID) {
        guard generation == streamGeneration, receivedAt > lastFrameTime else { return }
        decodedFrameCount += 1
        lastFrame = image
        lastFrameTime = receivedAt
        if isStreaming { cameraStatus = "Receiving camera frames" }
        onVideoFrame?(image)
    }

    private func setupStreamListeners(stream: MWDATCamera.Stream, generation: UUID) {
        stateListenerToken = stream.statePublisher.listen { [weak self, weak stream] _ in
            Task { @MainActor in
                guard let self, let stream, self.streamGeneration == generation else { return }
                // Read current state after the actor hop; an older queued event must
                // not overwrite a newer streaming transition.
                let state = stream.state
                self.isStreaming = state == .streaming
                switch state {
                case .waitingForDevice: self.cameraStatus = "Waiting for glasses camera"
                case .starting: self.cameraStatus = "Starting camera stream"
                case .streaming: self.cameraStatus = self.decodedFrameCount > 0 ? "Receiving camera frames" : "Camera connected; waiting for image"
                case .paused: self.cameraStatus = "Camera stream paused"
                case .stopping: self.cameraStatus = "Stopping camera"
                case .stopped: self.cameraStatus = "Camera stopped"
                }
            }
        }
        videoFrameListenerToken = stream.videoFramePublisher.listen { [weak self] frame in
            let receivedAt = Date()
            Task { @MainActor in
                guard let self, self.streamGeneration == generation else { return }
                self.receivedFrameCount += 1
                self.onVideoSampleBuffer?(frame.sampleBuffer)
                if self.activeProfile == .gameWatch {
                    self.backgroundDecoder.decode(frame.sampleBuffer) { [weak self] image in
                        guard let image else { return }
                        Task { @MainActor in self?.receiveDecodedImage(image, at: receivedAt, generation: generation) }
                    }
                    return
                }
                guard receivedAt > self.lastFrameTime else { return }
                var image = frame.makeUIImage()
                if image == nil, let pixels = CMSampleBufferGetImageBuffer(frame.sampleBuffer) {
                    let ciImage = CIImage(cvPixelBuffer: pixels)
                    if let cgImage = self.frameImageContext.createCGImage(ciImage, from: ciImage.extent) {
                        image = UIImage(cgImage: cgImage)
                    }
                }
                if let image {
                    self.receiveDecodedImage(image, at: receivedAt, generation: generation)
                }
            }
        }
        photoDataListenerToken = stream.photoDataPublisher.listen { [weak self] photoData in
            Task { @MainActor in
                guard let self, self.streamGeneration == generation else { return }
                self.photoRequestInFlight = false
                self.lastPhotoData = photoData.data
                self.onPhotoCaptured?(photoData.data)
                NSLog("[OVCamera] still photo received: %d bytes", photoData.data.count)
            }
        }
        errorListenerToken = stream.errorPublisher.listen { [weak self] error in
            Task { @MainActor in
                guard let self, self.streamGeneration == generation else { return }
                if error == .photoCaptureFailed {
                    self.photoRequestInFlight = false
                    self.photoFailure = "The glasses could not complete the still-photo request."
                    self.errorMessage = self.photoFailure
                    return
                }
                self.failCamera(error.localizedDescription)
            }
        }
    }

    /// TEMP DIAGNOSTIC (issue #55 follow-up): the DAT SDK logs its teardown reasons via OSLog,
    /// which `devicectl --console` can't see. The app CAN read its own process's entries, so on
    /// session failure dump every non-Apple subsystem line from the last `seconds` to stdout.
    private func dumpSDKLogs(since seconds: TimeInterval) {
        do {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let position = store.position(date: Date().addingTimeInterval(-seconds))
            let entries = try store.getEntries(at: position)
            print("[GlassesManager] ===== SDK log dump (last \(Int(seconds))s) =====")
            for entry in entries {
                guard let log = entry as? OSLogEntryLog else { continue }
                let sub = log.subsystem
                guard !sub.isEmpty, !sub.hasPrefix("com.apple") else { continue }
                print("[SDKLOG] \(sub)/\(log.category) [\(log.level.rawValue)] \(log.composedMessage)")
            }
            print("[GlassesManager] ===== end SDK log dump =====")
        } catch {
            print("[GlassesManager] OSLogStore dump failed: \(error)")
        }
    }

    private func cleanupStreamListeners() {
        stateListenerToken = nil
        videoFrameListenerToken = nil
        photoDataListenerToken = nil
        errorListenerToken = nil
    }
}
