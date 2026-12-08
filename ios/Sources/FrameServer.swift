import Foundation
import Network

/// TCP 5555'te bekler. Bilgisayar USB (usbmux) ya da Wi-Fi uzerinden baglanir.
/// Her kare: [4 bayt uzunluk, big-endian][H.264 Annex-B verisi]
final class FrameServer {
    let port: UInt16 = 5555
    var onClientChange: ((Bool) -> Void)?
    var onNeedKeyFrame: (() -> Void)?

    private let queue = DispatchQueue(label: "frame.server", qos: .userInteractive)
    private var listener: NWListener?
    private var connection: NWConnection?
    private var pendingBytes = 0
    private var waitingForKey = true
    private var sentFrames = 0
    private var sentBytes = 0
    private var dropped = 0

    func start() {
        queue.async { self.startListener() }
    }

    private func startListener() {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcp)
        params.allowLocalEndpointReuse = true

        guard let nwPort = NWEndpoint.Port(rawValue: self.port),
              let newListener = try? NWListener(using: params, on: nwPort) else {
            queue.asyncAfter(deadline: .now() + 2) { self.startListener() }
            return
        }
        newListener.newConnectionHandler = { [weak self] conn in
            self?.accept(conn)
        }
        newListener.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            if case .failed = state {
                self.listener?.cancel()
                self.listener = nil
                self.queue.asyncAfter(deadline: .now() + 2) { self.startListener() }
            }
        }
        newListener.start(queue: queue)
        listener = newListener
    }

    private func accept(_ conn: NWConnection) {
        connection?.cancel()
        connection = conn
        pendingBytes = 0
        waitingForKey = true

        conn.stateUpdateHandler = { [weak self, weak conn] state in
            guard let self = self, let conn = conn else { return }
            switch state {
            case .ready:
                self.onClientChange?(true)
            case .failed, .cancelled:
                if self.connection === conn {
                    self.connection = nil
                    self.onClientChange?(false)
                }
            default:
                break
            }
        }
        conn.start(queue: queue)
        receiveLoop(conn)
    }

    /// Bilgisayar baglantiyi kapatinca anlamak icin okumaya devam et
    private func receiveLoop(_ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self, weak conn] _, _, isComplete, error in
            guard let conn = conn else { return }
            if isComplete || error != nil {
                conn.cancel()
                return
            }
            self?.receiveLoop(conn)
        }
    }

    func send(_ payload: Data, isKey: Bool) {
        queue.async {
            guard let conn = self.connection else { return }
            guard case .ready = conn.state else { return }
            if self.waitingForKey && !isKey { return }
            // Ag yetisemiyorsa gecikme birikmesin: kareleri at, anahtar kare iste
            if self.pendingBytes > 4_000_000 && !isKey {
                self.dropped += 1
                if !self.waitingForKey {
                    self.waitingForKey = true
                    self.onNeedKeyFrame?()
                }
                return
            }
            self.waitingForKey = false

            var length = UInt32(payload.count).bigEndian
            var packet = Data(bytes: &length, count: 4)
            packet.append(payload)
            let size = packet.count
            self.pendingBytes += size
            self.sentFrames += 1
            self.sentBytes += size
            conn.send(content: packet, completion: .contentProcessed { [weak self] _ in
                self?.pendingBytes -= size
            })
        }
    }

    func takeStats() -> (frames: Int, bytes: Int, dropped: Int) {
        return queue.sync {
            let result = (frames: sentFrames, bytes: sentBytes, dropped: dropped)
            sentFrames = 0
            sentBytes = 0
            dropped = 0
            return result
        }
    }
}
