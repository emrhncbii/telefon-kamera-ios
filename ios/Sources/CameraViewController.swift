import UIKit
import AVFoundation

final class CameraViewController: UIViewController, UIGestureRecognizerDelegate {
    private let pipeline = CameraPipeline()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var timer: Timer?

    private let statusLabel = UILabel()
    private let camControl = UISegmentedControl(items: ["Arka", "Ön"])
    private let resControl = UISegmentedControl(items: ["1080p", "720p"])
    private let fpsControl = UISegmentedControl(items: ["60 FPS", "30 FPS"])
    private let bitrateControl = UISegmentedControl(items: ["8 Mbps", "15 Mbps", "25 Mbps"])
    private let controls = UIStackView()

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscapeRight }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        let preview = AVCaptureVideoPreviewLayer(session: pipeline.session)
        preview.videoGravity = .resizeAspect
        view.layer.addSublayer(preview)
        previewLayer = preview

        statusLabel.textColor = .white
        statusLabel.font = UIFont.monospacedSystemFont(ofSize: 13, weight: .medium)
        statusLabel.numberOfLines = 0
        statusLabel.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        statusLabel.layer.cornerRadius = 8
        statusLabel.clipsToBounds = true
        statusLabel.text = " Hazırlanıyor… "

        camControl.selectedSegmentIndex = 0
        resControl.selectedSegmentIndex = 0
        fpsControl.selectedSegmentIndex = 0
        bitrateControl.selectedSegmentIndex = 1
        for control in [camControl, resControl, fpsControl, bitrateControl] {
            control.backgroundColor = UIColor.black.withAlphaComponent(0.5)
            control.selectedSegmentTintColor = .systemBlue
            control.setTitleTextAttributes([.foregroundColor: UIColor.white], for: .normal)
            control.setTitleTextAttributes([.foregroundColor: UIColor.white], for: .selected)
            control.addTarget(self, action: #selector(settingsChanged), for: .valueChanged)
            controls.addArrangedSubview(control)
        }
        controls.axis = .horizontal
        controls.spacing = 10

        view.addSubview(statusLabel)
        view.addSubview(controls)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        controls.translatesAutoresizingMaskIntoConstraints = false
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            statusLabel.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
            statusLabel.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 8),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: guide.trailingAnchor, constant: -8),
            controls.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -8),
            controls.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
        ])

        // Ekrana dokununca menuyu gizle/goster
        let tap = UITapGestureRecognizer(target: self, action: #selector(toggleControls))
        tap.delegate = self
        view.addGestureRecognizer(tap)

        pipeline.onError = { [weak self] message in
            DispatchQueue.main.async { self?.statusLabel.text = " \(message) " }
        }

        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if granted {
                    self.applySettings()
                } else {
                    self.statusLabel.text = " Kamera izni yok. Ayarlar > Telefon Kamera'dan izin ver. "
                }
            }
        }

        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refreshStatus()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
        if let connection = previewLayer?.connection, connection.isVideoOrientationSupported {
            connection.videoOrientation = .landscapeRight
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let touched = touch.view, touched.isDescendant(of: controls) {
            return false
        }
        return true
    }

    @objc private func toggleControls() {
        let hidden = controls.alpha > 0.5
        UIView.animate(withDuration: 0.2) {
            self.controls.alpha = hidden ? 0.0 : 1.0
            self.statusLabel.alpha = hidden ? 0.35 : 1.0
        }
    }

    @objc private func settingsChanged() {
        applySettings()
    }

    private func applySettings() {
        let back = camControl.selectedSegmentIndex == 0
        let height: Int32 = resControl.selectedSegmentIndex == 0 ? 1080 : 720
        let fps: Double = fpsControl.selectedSegmentIndex == 0 ? 60 : 30
        let bitrates = [8, 15, 25]
        let bitrate = bitrates[max(0, bitrateControl.selectedSegmentIndex)] * 1_000_000
        pipeline.apply(back: back, height: height, fps: fps, bitrate: bitrate)
    }

    private func refreshStatus() {
        let snap = pipeline.takeSnapshot()
        let stats = pipeline.server.takeStats()
        var lines: [String] = []
        if snap.connected {
            lines.append("● Bilgisayara bağlı")
        } else {
            lines.append("○ Bilgisayar bekleniyor (USB kablo veya Wi-Fi)")
        }
        lines.append("Kamera: \(snap.cameraFrames) fps (hedef \(Int(snap.targetFps)))")
        if snap.connected {
            let mbps = Double(stats.bytes) * 8.0 / 1_000_000.0
            var sent = "Gönderilen: \(stats.frames) fps · " + String(format: "%.1f", mbps) + " Mbps"
            if stats.dropped > 0 {
                sent += " · atlanan \(stats.dropped)"
            }
            lines.append(sent)
        }
        let ip = wifiAddress() ?? "yok"
        lines.append("Wi-Fi: \(ip)")
        statusLabel.text = lines.map { " \($0) " }.joined(separator: "\n")
    }
}

/// Telefonun Wi-Fi IP adresi (Wi-Fi ile baglanmak icin ekranda gosterilir)
func wifiAddress() -> String? {
    var result: String?
    var ifaddr: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
    defer { freeifaddrs(ifaddr) }
    var pointer: UnsafeMutablePointer<ifaddrs>? = first
    while let current = pointer {
        let iface = current.pointee
        if let addr = iface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
           String(cString: iface.ifa_name) == "en0" {
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                result = String(cString: host)
            }
        }
        pointer = iface.ifa_next
    }
    return result
}
