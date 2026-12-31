import AchirdCore
@preconcurrency import AVFoundation
import CoreAudio
import os

/// One camera run. Model, capture configuration and frame callbacks are confined to the same serial queue.
final class FaceScanCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    @MainActor let previewLayer: AVCaptureVideoPreviewLayer
    private let queue = DispatchQueue(label: "local.achird.face.scan", qos: .userInitiated)
    private let cancelled = OSAllocatedUnfairLock(initialState: false)
    private let onFrame: @MainActor @Sendable (FaceFrameResult) -> Void
    private let onFailure: @MainActor @Sendable (String) -> Void
    private var matcher: FaceMatcher?
    private var lastSampleTime: Double = -.infinity

    @MainActor init(onFrame: @escaping @MainActor @Sendable (FaceFrameResult) -> Void,
         onFailure: @escaping @MainActor @Sendable (String) -> Void) {
        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        previewLayer.videoGravity = .resizeAspectFill
        self.onFrame = onFrame
        self.onFailure = onFailure
    }

    func start() {
        queue.async { [self] in
            guard !isCancelled else { return }
            let devices = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera],
                                                          mediaType: .video, position: .unspecified).devices
            guard let device = devices.first(where: {
                $0.transportType == Int32(kAudioDeviceTransportTypeBuiltIn) && $0.isConnected && !$0.isSuspended
            }) else {
                fail(String(localized: "MacBook 덮개를 열고 내장 카메라를 사용할 수 있는지 확인해 주세요."))
                return
            }
            guard !device.isInUseByAnotherApplication else {
                fail(String(localized: "다른 앱이 내장 카메라를 사용하고 있습니다. 사용이 끝나면 다시 시도해 주세요."))
                return
            }
            do { matcher = try FaceMatcher() }
            catch { fail(String(localized: "얼굴 비교 모델을 열 수 없습니다. 모델이 포함된 앱으로 다시 시도해 주세요.")); return }
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            output.setSampleBufferDelegate(self, queue: queue)
            guard !isCancelled, let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input), session.canAddOutput(output) else {
                fail(String(localized: "내장 카메라를 시작할 수 없습니다."))
                return
            }
            session.beginConfiguration()
            if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
            session.addInput(input)
            session.addOutput(output)
            if let c = output.connection(with: .video), c.isVideoMirroringSupported {
                c.automaticallyAdjustsVideoMirroring = false
                c.isVideoMirrored = false
            }
            session.commitConfiguration()
            guard !isCancelled else { return }
            session.startRunning()
            if !session.isRunning { fail(String(localized: "카메라에서 영상을 받지 못했습니다.")) }
        }
    }

    func stop() {
        cancelled.withLock { $0 = true }
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
            matcher = nil
            for output in session.outputs {
                (output as? AVCaptureVideoDataOutput)?.setSampleBufferDelegate(nil, queue: nil)
                session.removeOutput(output)
            }
            for input in session.inputs { session.removeInput(input) }
        }
    }

    private var isCancelled: Bool { cancelled.withLock { $0 } }

    private func fail(_ message: String) {
        guard !isCancelled else { return }
        Task { @MainActor [weak self] in
            guard let self, !isCancelled else { return }
            onFailure(message)
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard !isCancelled, let matcher, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        guard time.isFinite, time - lastSampleTime >= 0.28 else { return }
        lastSampleTime = time
        do {
            let result = try matcher.analyze(pixels)
            Task { @MainActor [weak self] in
                guard let self, !isCancelled else { return }
                onFrame(result)
            }
        } catch { fail(String(localized: "얼굴 영상을 처리하지 못했습니다. 다시 시도해 주세요.")) }
    }
}
