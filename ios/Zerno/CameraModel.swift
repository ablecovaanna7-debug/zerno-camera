import AVFoundation
import CoreImage
import ImageIO
import Photos
import UIKit

/// Camera, flash, focus and the finished photo.
///
/// Session work runs on `sessionQueue`, preview frames on `videoQueue`;
/// everything the screen shows is published on the main queue.
final class CameraModel: NSObject, ObservableObject {
    enum Flash: String, CaseIterable {
        case on, auto, off
    }

    // what the screen shows
    @Published var preview: UIImage?
    @Published var lastPhoto: UIImage?
    @Published var shots = 0
    @Published var busy = false
    @Published var authorized = true
    @Published var message: String?
    @Published var hasUltraWide = false

    // settings
    @Published var flash: Flash = .on
    @Published var mode: FilmMode = .color { didSet { updateLive() } }
    @Published var warmth: Double = 0 { didSet { updateLive() } }
    @Published var ev: Double = -1 { didSet { applyExposureBias() } }
    @Published private(set) var isFront = false
    @Published private(set) var ultraWide = false

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "zerno.session")
    private let videoQueue = DispatchQueue(label: "zerno.video")
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private var input: AVCaptureDeviceInput?
    private var configured = false
    private let ciContext = CIContext(options: [.cacheIntermediates: false])

    // settings the background queues read
    private let lock = NSLock()
    private var liveMode: FilmMode = .color
    private var liveWarmth: Double = 0
    private var shotMode: FilmMode = .color
    private var shotWarmth: Double = 0

    // MARK: - start and stop

    func start() {
        AVCaptureDevice.requestAccess(for: .video) { ok in
            DispatchQueue.main.async { self.authorized = ok }
            guard ok else { return }
            self.sessionQueue.async {
                if !self.configured { self.configure() }
                if !self.session.isRunning { self.session.startRunning() }
            }
        }
    }

    func stop() {
        sessionQueue.async {
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    private func configure() {
        session.beginConfiguration()
        session.sessionPreset = .photo

        if let device = Self.device(front: false, ultra: false),
           let inp = try? AVCaptureDeviceInput(device: device),
           session.canAddInput(inp) {
            session.addInput(inp)
            input = inp
        }
        if session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
            photoOutput.maxPhotoQualityPrioritization = .quality
        }
        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
        if session.canAddOutput(videoOutput) {
            session.addOutput(videoOutput)
        }
        updateConnections(front: false)
        session.commitConfiguration()
        configured = true

        NotificationCenter.default.addObserver(self, selector: #selector(subjectChanged),
                                               name: AVCaptureDevice.subjectAreaDidChangeNotification, object: nil)
        let ultra = AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back) != nil
        DispatchQueue.main.async { self.hasUltraWide = ultra }
        setBias(Float(-1))
    }

    private static func device(front: Bool, ultra: Bool) -> AVCaptureDevice? {
        if front {
            return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
        }
        if ultra, let d = AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back) {
            return d
        }
        return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
    }

    /// Portrait frames; the front camera is mirrored in the preview and in the photo, like a mirror.
    private func updateConnections(front: Bool) {
        for connection in [videoOutput.connection(with: .video), photoOutput.connection(with: .video)] {
            guard let c = connection else { continue }
            if c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
            if c.isVideoMirroringSupported {
                c.automaticallyAdjustsVideoMirroring = false
                c.isVideoMirrored = front
            }
        }
    }

    // MARK: - lenses

    func flip() {
        isFront.toggle()
        if isFront { ultraWide = false }
        switchCamera()
    }

    func toggleLens() {
        guard !isFront else { return }
        ultraWide.toggle()
        switchCamera()
    }

    private func switchCamera() {
        let front = isFront, ultra = ultraWide, bias = Float(ev)
        sessionQueue.async {
            self.session.beginConfiguration()
            let old = self.input
            if let old { self.session.removeInput(old) }
            if let device = Self.device(front: front, ultra: ultra),
               let inp = try? AVCaptureDeviceInput(device: device),
               self.session.canAddInput(inp) {
                self.session.addInput(inp)
                self.input = inp
            } else if let old, self.session.canAddInput(old) {
                self.session.addInput(old)
            }
            self.updateConnections(front: front)
            self.session.commitConfiguration()
            self.setBias(bias)
        }
    }

    // MARK: - exposure and focus

    private func applyExposureBias() {
        let bias = Float(ev)
        sessionQueue.async { self.setBias(bias) }
    }

    /// Runs on the session queue.
    private func setBias(_ bias: Float) {
        guard let d = input?.device else { return }
        do {
            try d.lockForConfiguration()
            d.setExposureTargetBias(max(d.minExposureTargetBias, min(d.maxExposureTargetBias, bias)), completionHandler: nil)
            d.unlockForConfiguration()
        } catch {}
    }

    /// Focus and exposure on the tapped point. `point` is 0…1 across the viewfinder, from its top left.
    func focus(at point: CGPoint) {
        // the sensor lies on its side: its (0,0) is the top left of the landscape picture
        let p = isFront ? CGPoint(x: point.y, y: point.x) : CGPoint(x: point.y, y: 1 - point.x)
        sessionQueue.async {
            guard let d = self.input?.device else { return }
            do {
                try d.lockForConfiguration()
                if d.isFocusPointOfInterestSupported && d.isFocusModeSupported(.autoFocus) {
                    d.focusPointOfInterest = p
                    d.focusMode = .autoFocus
                }
                if d.isExposurePointOfInterestSupported && d.isExposureModeSupported(.autoExpose) {
                    d.exposurePointOfInterest = p
                    d.exposureMode = .autoExpose
                }
                d.isSubjectAreaChangeMonitoringEnabled = true
                d.unlockForConfiguration()
            } catch {}
        }
    }

    /// When the scene changes after a tap, go back to following the whole frame.
    @objc private func subjectChanged() {
        sessionQueue.async {
            guard let d = self.input?.device else { return }
            do {
                try d.lockForConfiguration()
                let centre = CGPoint(x: 0.5, y: 0.5)
                if d.isFocusPointOfInterestSupported { d.focusPointOfInterest = centre }
                if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
                if d.isExposurePointOfInterestSupported { d.exposurePointOfInterest = centre }
                if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
                d.isSubjectAreaChangeMonitoringEnabled = false
                d.unlockForConfiguration()
            } catch {}
        }
    }

    // MARK: - taking a photo

    func cycleFlash() {
        switch flash {
        case .on: flash = .auto
        case .auto: flash = .off
        case .off: flash = .on
        }
    }

    func capture() {
        guard !busy else { return }
        busy = true
        let flashMode: AVCaptureDevice.FlashMode = flash == .on ? .on : (flash == .auto ? .auto : .off)
        lock.lock(); shotMode = mode; shotWarmth = warmth; lock.unlock()
        sessionQueue.async {
            let settings = AVCapturePhotoSettings()
            if self.photoOutput.supportedFlashModes.contains(flashMode) {
                settings.flashMode = flashMode
            }
            settings.photoQualityPrioritization = .balanced
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    private func updateLive() {
        lock.lock(); liveMode = mode; liveWarmth = warmth; lock.unlock()
    }

    private func save(_ jpeg: Data) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async { self.message = "Разрешите «Зерну» добавлять снимки: Настройки → Зерно → Фото" }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: jpeg, options: nil)
            }) { ok, _ in
                if !ok { DispatchQueue.main.async { self.message = "Не получилось сохранить в «Фото»" } }
            }
        }
    }
}

// MARK: - the finished photo

extension CameraModel: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        defer { DispatchQueue.main.async { self.busy = false } }
        guard error == nil,
              let data = photo.fileDataRepresentation(),
              let source = CIImage(data: data, options: [.applyOrientationProperty: true]) else {
            DispatchQueue.main.async { self.message = "Не получилось снять, попробуйте ещё раз" }
            return
        }
        lock.lock(); let m = shotMode, w = shotWarmth; lock.unlock()

        // the photo is upright already; move it to the origin so every filter works on the same frame
        let upright = source.transformed(by: CGAffineTransform(translationX: -source.extent.minX, y: -source.extent.minY))
        let finished = Look.apply(upright, mode: m, warmth: w, seed: CGFloat.random(in: 0...1))

        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
              let jpeg = ciContext.jpegRepresentation(
                of: finished, colorSpace: sRGB,
                options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.92]) else {
            DispatchQueue.main.async { self.message = "Не получилось обработать снимок" }
            return
        }
        save(jpeg)
        let image = UIImage(data: jpeg)
        DispatchQueue.main.async {
            self.lastPhoto = image
            self.shots += 1
        }
    }
}

// MARK: - the live viewfinder, with the same look

extension CameraModel: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        var frame = CIImage(cvPixelBuffer: buffer)
        let scale = 900 / max(frame.extent.width, frame.extent.height)
        if scale < 1 {
            frame = frame.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        lock.lock(); let m = liveMode, w = liveWarmth; lock.unlock()
        let finished = Look.apply(frame, mode: m, warmth: w, seed: CGFloat.random(in: 0...1))
        guard let cg = ciContext.createCGImage(finished, from: finished.extent) else { return }
        let image = UIImage(cgImage: cg)
        DispatchQueue.main.async { self.preview = image }
    }
}
