import Foundation
import AVFoundation

/// Kamera -> H.264 kodlayici -> sunucu zinciri. Arayuzden bagimsiz calisir.
final class CameraPipeline: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    let server = FrameServer()
    var onError: ((String) -> Void)?

    private let output = AVCaptureVideoDataOutput()
    private let sessionQueue = DispatchQueue(label: "camera.session")
    private let videoQueue = DispatchQueue(label: "camera.video", qos: .userInteractive)
    private let encoder = H264Encoder()

    // Asagidakiler sadece videoQueue'da kullanilir
    private var clientConnected = false
    private var capturedFrames = 0
    private var targetFps = 0.0

    struct Snapshot {
        var connected: Bool
        var cameraFrames: Int
        var targetFps: Double
    }

    override init() {
        super.init()
        encoder.onFrame = { [weak self] data, isKey in
            self?.server.send(data, isKey: isKey)
        }
        server.onClientChange = { [weak self] connected in
            guard let self = self else { return }
            self.videoQueue.async {
                self.clientConnected = connected
                if connected { self.encoder.requestKeyFrame() }
            }
        }
        server.onNeedKeyFrame = { [weak self] in
            guard let self = self else { return }
            self.videoQueue.async { self.encoder.requestKeyFrame() }
        }
        server.start()
    }

    func takeSnapshot() -> Snapshot {
        return videoQueue.sync {
            let snap = Snapshot(connected: clientConnected, cameraFrames: capturedFrames, targetFps: targetFps)
            capturedFrames = 0
            return snap
        }
    }

    func apply(back: Bool, height: Int32, fps: Double, bitrate: Int) {
        sessionQueue.async {
            self.configure(back: back, height: height, fps: fps, bitrate: bitrate)
        }
    }

    private func configure(back: Bool, height: Int32, fps: Double, bitrate: Int) {
        session.beginConfiguration()
        session.sessionPreset = .inputPriority
        for input in session.inputs {
            session.removeInput(input)
        }

        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: back ? .back : .front),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            session.commitConfiguration()
            onError?("Kamera açılamadı")
            return
        }
        session.addInput(input)

        if !session.outputs.contains(output) {
            output.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            ]
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: videoQueue)
            if session.canAddOutput(output) {
                session.addOutput(output)
            }
        }

        // Istenen cozunurluk ve FPS'i destekleyen kamera formatini bul
        let width: Int32 = height >= 1080 ? 1920 : 1280
        let candidates = device.formats.filter { format in
            let d = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return d.width == width && d.height == height
        }
        let chosen = candidates.first { format in
            format.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= fps }
        } ?? candidates.first

        var actualFps = min(fps, 30)
        if let format = chosen {
            let maxRate = format.videoSupportedFrameRateRanges.map { $0.maxFrameRate }.max() ?? 30
            actualFps = min(fps, maxRate)
            do {
                try device.lockForConfiguration()
                device.activeFormat = format
                let duration = CMTime(value: 1, timescale: CMTimeScale(actualFps))
                device.activeVideoMinFrameDuration = duration
                device.activeVideoMaxFrameDuration = duration
                device.unlockForConfiguration()
            } catch {
                onError?("Kamera ayarlanamadı: \(error.localizedDescription)")
            }
        }

        if let connection = output.connection(with: .video), connection.isVideoOrientationSupported {
            connection.videoOrientation = .landscapeRight
        }
        session.commitConfiguration()
        if !session.isRunning {
            session.startRunning()
        }

        let rate = actualFps
        videoQueue.async {
            self.targetFps = rate
            self.encoder.configure(fps: Int(rate), bitrate: bitrate)
        }
    }

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        capturedFrames += 1
        if clientConnected {
            encoder.encode(sampleBuffer)
        }
    }
}
