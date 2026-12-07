import AVFoundation
import CoreImage
import Vision
import AppKit

enum CameraSample {
    case preview(AVCaptureVideoPreviewLayer)
    case frame(FacePrint?, String, restarted: Bool = false, angles: FaceAngles? = nil)
    case failed(String)
}

/// The UI consumes at most one pending observation. A skipped observation breaks
/// the evidence sequence, even when the newer face looks identical.
final class CameraDelivery {
    private let lock = NSLock()
    private var pending: CameraSample?
    private let schedule: (@escaping () -> Void) -> Void
    private let receive: (CameraSample) -> Void

    init(schedule: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) },
         receive: @escaping (CameraSample) -> Void) {
        self.schedule = schedule
        self.receive = receive
    }

    func submit(_ sample: CameraSample) {
        lock.lock()
        let needsDelivery = pending == nil
        switch (pending, sample) {
        case (.failed?, _): break
        case (.some, let .frame(descriptor, guide, _, angles)):
            pending = .frame(descriptor, guide, restarted: true, angles: angles)
        default: pending = sample
        }
        lock.unlock()
        if needsDelivery { schedule { self.deliver() } }
    }

    private func deliver() {
        lock.lock()
        let sample = pending
        pending = nil
        lock.unlock()
        if let sample { receive(sample) }
    }
}

/// One capture session per scan. Setup, inference and teardown all run on the same serial queue.
final class FaceCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let queue = DispatchQueue(label: "local.javis.face-camera", qos: .userInitiated)
    private let session = AVCaptureSession()
    private let analyzer = FaceAnalyzer()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var observers = [NSObjectProtocol]()
    private let measurePose: Bool
    private var pacer: FramePacer
    private var onSample: ((CameraSample) -> Void)?

    init(purpose: ScanPurpose) {
        measurePose = purpose == .enrollment
        pacer = FramePacer(purpose: purpose)
        super.init()
    }

    func start(preview: AVCaptureVideoPreviewLayer, _ receive: @escaping (CameraSample) -> Void) {
        queue.async {
            self.onSample = receive
            do {
                let local = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera],
                    mediaType: .video, position: .unspecified).devices.first
                guard let device = local ?? AVCaptureDevice.default(for: .video) else {
                    return receive(.failed(uiText("Không tìm thấy camera. Hãy kết nối camera rồi thử lại.", "No camera found. Connect a camera and try again.")))
                }
                let input = try AVCaptureDeviceInput(device: device)
                let output = AVCaptureVideoDataOutput()
                output.alwaysDiscardsLateVideoFrames = true
                output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                self.session.beginConfiguration()
                if self.session.canSetSessionPreset(.vga640x480) { self.session.sessionPreset = .vga640x480 }
                guard self.session.canAddInput(input) else {
                    self.session.commitConfiguration()
                    return receive(.failed(uiText("Camera chưa sẵn sàng.", "Camera is not ready.")))
                }
                self.session.addInput(input)
                guard self.session.canAddOutput(output) else {
                    self.session.commitConfiguration()
                    return receive(.failed(uiText("Không thể đọc hình từ camera.", "Could not read frames from the camera.")))
                }
                self.session.addOutput(output)
                output.setSampleBufferDelegate(self, queue: self.queue)
                if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
                    connection.automaticallyAdjustsVideoMirroring = false
                    connection.isVideoMirrored = false
                }
                preview.session = self.session
                if let connection = preview.connection, connection.isVideoMirroringSupported {
                    connection.automaticallyAdjustsVideoMirroring = false
                    connection.isVideoMirrored = true
                }
                self.previewLayer = preview
                self.session.commitConfiguration()
                for name in [AVCaptureSession.runtimeErrorNotification, AVCaptureSession.wasInterruptedNotification] {
                    self.observers.append(NotificationCenter.default.addObserver(forName: name, object: self.session,
                        queue: nil) { _ in receive(.failed(uiText("Camera bị gián đoạn. Hãy thử quét lại.", "The camera was interrupted. Try scanning again."))) })
                }
                self.session.startRunning()
                if !self.session.isRunning { receive(.failed(uiText("Không thể bật camera.", "Could not start the camera."))) }
            } catch { receive(.failed(uiText("Không thể mở camera. ", "Could not open the camera. ") + error.localizedDescription)) }
        }
    }

    func stop() {
        queue.async {
            self.onSample = nil
            self.observers.forEach(NotificationCenter.default.removeObserver)
            self.observers.removeAll()
            if self.session.isRunning { self.session.stopRunning() }
            self.previewLayer?.session = nil
            self.previewLayer = nil
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let time = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
        guard let raw = CMSampleBufferGetImageBuffer(buffer), pacer.accept(time) else { return }
        let image = CIImage(cvPixelBuffer: raw)
        do {
            let (descriptor, guide, angles) = try analyzer.evaluate(image, measurePose: measurePose)
            onSample?(.frame(descriptor, guide, angles: angles))
        } catch { onSample?(.failed(uiText("Không thể phân tích hình từ camera.", "Could not analyze the camera image."))) }
    }
}

@MainActor
protocol FrameCapture: AnyObject {
    func start(seconds: UInt64?, receive: @escaping (CameraSample) -> Void)
    func stop()
}

/// Owns permission, timeout and callback lifetime for one visible scan.
@MainActor
final class FaceCapture: FrameCapture {
    private let purpose: ScanPurpose
    private var id: UUID?
    private var camera: FaceCamera?
    private var timeout: Task<Void, Never>?

    init(purpose: ScanPurpose = .manual) {
        self.purpose = purpose
    }

    func start(seconds: UInt64?, receive: @escaping (CameraSample) -> Void) {
        stop()
        let current = UUID()
        id = current
        AVCaptureDevice.requestAccess(for: .video) { [weak self] allowed in
            DispatchQueue.main.async {
                guard let self, self.id == current else { return }
                guard allowed else {
                    receive(.failed(uiText("Brave Guard chưa có quyền dùng camera.", "Brave Guard needs camera access.")))
                    return
                }
                if let seconds {
                    self.timeout = Task { [weak self] in
                        try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
                        guard !Task.isCancelled, self?.id == current else { return }
                        receive(.failed(uiText("Hết thời gian quét khuôn mặt.", "Face scan timed out.")))
                    }
                }
                let camera = FaceCamera(purpose: self.purpose)
                self.camera = camera
                let preview = AVCaptureVideoPreviewLayer()
                preview.videoGravity = .resizeAspectFill
                let delivery = CameraDelivery { [weak self] sample in
                    guard self?.id == current else { return }
                    receive(sample)
                }
                camera.start(preview: preview, delivery.submit)
                receive(.preview(preview))
            }
        }
    }

    func stop() {
        id = nil
        timeout?.cancel()
        timeout = nil
        camera?.stop()
        camera = nil
    }
}
