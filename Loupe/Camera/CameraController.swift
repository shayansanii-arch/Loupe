import AVFoundation
import UIKit

/// Thin AVFoundation wrapper: one session, a photo output (overview) and a video output (sweep).
final class CameraController: NSObject, AVCapturePhotoCaptureDelegate, AVCaptureVideoDataOutputSampleBufferDelegate {
    enum Lens { case wide, ultraWide }
    enum Mode { case photo, video }

    let session = AVCaptureSession()
    let videoQueue = DispatchQueue(label: "loupe.video", qos: .userInitiated)
    private let sessionQueue = DispatchQueue(label: "loupe.session")
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private var input: AVCaptureDeviceInput?
    private var outputsAdded = false
    private var photoContinuation: CheckedContinuation<Data?, Never>?

    /// Called on `videoQueue` for every video frame (portrait, 420f).
    var onFrame: ((CVPixelBuffer) -> Void)?

    private(set) var device: AVCaptureDevice?

    static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }

    static func device(for lens: Lens) -> AVCaptureDevice? {
        switch lens {
        case .wide:
            return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        case .ultraWide:
            return AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        }
    }

    /// Reconfigures the session. Returns a short description of the active format.
    @discardableResult
    func configure(mode: Mode, lens: Lens) async -> String {
        await withCheckedContinuation { cont in
            sessionQueue.async {
                cont.resume(returning: self.configureSync(mode: mode, lens: lens))
            }
        }
    }

    private func configureSync(mode: Mode, lens: Lens) -> String {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        if let dev = Self.device(for: lens), dev != device {
            if let old = input { session.removeInput(old) }
            if let inp = try? AVCaptureDeviceInput(device: dev), session.canAddInput(inp) {
                session.addInput(inp)
                input = inp
                device = dev
            }
        }
        if !outputsAdded {
            if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
            videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
            if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
            outputsAdded = true
        }

        switch mode {
        case .photo:
            session.sessionPreset = .photo
        case .video:
            if session.canSetSessionPreset(.hd4K3840x2160) {
                session.sessionPreset = .hd4K3840x2160
            } else {
                session.sessionPreset = .hd1920x1080
            }
        }

        for conn in [videoOutput.connection(with: .video), photoOutput.connection(with: .video)] {
            if let c = conn, c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
        }

        guard let dev = device else { return "no camera" }
        if let best = dev.activeFormat.supportedMaxPhotoDimensions.max(by: { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }) {
            photoOutput.maxPhotoDimensions = best
        }
        photoOutput.maxPhotoQualityPrioritization = .quality

        do {
            try dev.lockForConfiguration()
            if dev.isFocusModeSupported(.continuousAutoFocus) { dev.focusMode = .continuousAutoFocus }
            if dev.isAutoFocusRangeRestrictionSupported {
                dev.autoFocusRangeRestriction = mode == .video ? .near : .none
            }
            if dev.isSmoothAutoFocusSupported { dev.isSmoothAutoFocusEnabled = false }
            if dev.isExposureModeSupported(.continuousAutoExposure) { dev.exposureMode = .continuousAutoExposure }
            if dev.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { dev.whiteBalanceMode = .continuousAutoWhiteBalance }
            if dev.isGeometricDistortionCorrectionSupported { dev.isGeometricDistortionCorrectionEnabled = true }
            dev.unlockForConfiguration()
        } catch {}

        let d = dev.activeFormat.formatDescription.dimensions
        let p = photoOutput.maxPhotoDimensions
        return mode == .photo ? "\(p.width)x\(p.height) photo" : "\(d.width)x\(d.height) video"
    }

    func start() {
        sessionQueue.async { if !self.session.isRunning { self.session.startRunning() } }
    }

    func stop() {
        sessionQueue.async { if self.session.isRunning { self.session.stopRunning() } }
    }

    /// Locks exposure and white balance so close-up frames match each other.
    func lockExposure(_ lock: Bool) {
        sessionQueue.async {
            guard let dev = self.device, (try? dev.lockForConfiguration()) != nil else { return }
            if lock {
                if dev.isExposureModeSupported(.locked) { dev.exposureMode = .locked }
                if dev.isWhiteBalanceModeSupported(.locked) { dev.whiteBalanceMode = .locked }
            } else {
                if dev.isExposureModeSupported(.continuousAutoExposure) { dev.exposureMode = .continuousAutoExposure }
                if dev.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { dev.whiteBalanceMode = .continuousAutoWhiteBalance }
            }
            dev.unlockForConfiguration()
        }
    }

    var hasTorch: Bool { device?.hasTorch ?? false }
    /// Last torch state asked for (readable in tests and on the simulator).
    private(set) var torchOn = false

    func setTorch(_ on: Bool) {
        torchOn = on
        sessionQueue.async {
            guard let dev = self.device, dev.hasTorch, (try? dev.lockForConfiguration()) != nil else { return }
            if on { try? dev.setTorchModeOn(level: 0.6) } else { dev.torchMode = .off }
            dev.unlockForConfiguration()
        }
    }

    /// Takes a full-resolution photo. `flash`: fire the flash for this shot (if the camera has one).
    func capturePhoto(flash: Bool = false) async -> Data? {
        #if targetEnvironment(simulator)
        return SimulatorCamera.photo()
        #else
        return await withCheckedContinuation { cont in
            sessionQueue.async {
                self.photoContinuation = cont
                let settings: AVCapturePhotoSettings
                if self.photoOutput.availablePhotoCodecTypes.contains(.hevc) {
                    settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
                } else {
                    settings = AVCapturePhotoSettings()
                }
                settings.maxPhotoDimensions = self.photoOutput.maxPhotoDimensions
                settings.photoQualityPrioritization = .quality
                if flash && self.photoOutput.supportedFlashModes.contains(.on) { settings.flashMode = .on }
                self.photoOutput.capturePhoto(with: settings, delegate: self)
            }
        }
        #endif
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        photoContinuation?.resume(returning: photo.fileDataRepresentation())
        photoContinuation = nil
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        onFrame?(pb)
    }
}
