import Foundation
import Network

/// One decoded event line from hfpd.
struct HfpEvent {
    let event: String        // ringing | outgoing | active | idle | hello | ...
    let number: String?
    let name: String?
}

/// A phone address-book entry (from PBAP, via hfpd).
struct Contact: Identifiable, Hashable {
    let id = UUID()
    let name: String
    let number: String
}

protocol HfpClientDelegate: AnyObject {
    func hfp(_ client: HfpClient, didReceive event: HfpEvent)
    func hfp(_ client: HfpClient, didReceiveContacts contacts: [Contact])
    /// `host` is the resolved Pi address (for the audio relay) when connected.
    func hfp(_ client: HfpClient, connected: Bool, host: String?)
}

/// TCP client for hfpd's newline-delimited JSON protocol. Connects to a
/// discovered Bonjour endpoint, with keepalive + auto-reconnect.
final class HfpClient {
    weak var delegate: HfpClientDelegate?
    private(set) var connected = false

    private var endpoint: NWEndpoint?
    private var conn: NWConnection?
    private var buffer = Data()
    private var stopped = false

    /// Point the client at a bridge and (re)connect.
    func connect(to endpoint: NWEndpoint) {
        self.endpoint = endpoint
        stopped = false
        conn?.cancel()
        openConnection()
    }

    func disconnect() {
        stopped = true
        conn?.cancel()
        conn = nil
        setConnected(false, host: nil)
    }

    func send(cmd: String, number: String? = nil) {
        var obj: [String: Any] = ["cmd": cmd]
        if let number { obj["number"] = number }
        guard var data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        data.append(0x0A)
        conn?.send(content: data, completion: .contentProcessed { _ in })
    }

    // MARK: - internals

    private func openConnection() {
        guard let endpoint else { return }
        // Keepalive so a silently-dropped peer (Pi reboot) is detected in ~25s.
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        let c = NWConnection(to: endpoint, using: NWParameters(tls: nil, tcp: tcp))
        conn = c
        c.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.setConnected(true, host: self.resolvedHost())
                self.receive()
            case .failed, .cancelled:
                self.setConnected(false, host: nil)
                self.reconnect()
            case .waiting:
                self.setConnected(false, host: nil)
            default:
                break
            }
        }
        c.start(queue: .main)
    }

    private func setConnected(_ value: Bool, host: String?) {
        connected = value
        delegate?.hfp(self, connected: value, host: host)
    }

    private func reconnect() {
        conn?.cancel()
        conn = nil
        guard !stopped else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, !self.stopped else { return }
            self.openConnection()
        }
    }

    /// The resolved remote IP/host of the live connection — handed to the relay.
    private func resolvedHost() -> String? {
        guard let ep = conn?.currentPath?.remoteEndpoint else { return nil }
        if case let .hostPort(host, _) = ep {
            switch host {
            case .ipv4(let a): return "\(a)".components(separatedBy: "%").first
            case .ipv6(let a): return "\(a)".components(separatedBy: "%").first
            case .name(let n, _): return n
            @unknown default: return nil
            }
        }
        return nil
    }

    private func receive() {
        conn?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isDone, error in
            guard let self else { return }
            if let data, !data.isEmpty { self.ingest(data) }
            if isDone || error != nil {
                self.setConnected(false, host: nil)
                self.reconnect()
                return
            }
            self.receive()
        }
    }

    private func ingest(_ data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            handle(Data(line))
        }
    }

    private func handle(_ line: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let event = obj["event"] as? String else { return }
        if event == "contacts" {
            let arr = obj["contacts"] as? [[String: Any]] ?? []
            let contacts = arr.compactMap { entry -> Contact? in
                guard let number = entry["number"] as? String, !number.isEmpty else { return nil }
                return Contact(name: (entry["name"] as? String) ?? "", number: number)
            }
            delegate?.hfp(self, didReceiveContacts: contacts)
            return
        }
        delegate?.hfp(self, didReceive: HfpEvent(event: event,
                                                 number: obj["number"] as? String,
                                                 name: obj["name"] as? String))
    }
}
