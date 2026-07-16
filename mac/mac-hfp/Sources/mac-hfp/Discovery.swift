import Foundation
import Network

/// A discovered Pi HFP bridge. `id` is the stable UUID from the TXT record — the
/// real identity (survives renames / IP changes); `name` is for display; the
/// `endpoint` is a Bonjour service endpoint that re-resolves on each connect.
struct Bridge: Equatable {
    let id: String
    let name: String
    let endpoint: NWEndpoint
    static func == (lhs: Bridge, rhs: Bridge) -> Bool { lhs.id == rhs.id }
}

protocol BridgeDiscoveryDelegate: AnyObject {
    func discovery(_ discovery: BridgeDiscovery, didUpdate bridges: [Bridge])
}

/// Browses the LAN for `_pihfp._tcp` bridges and reports the current set.
final class BridgeDiscovery {
    weak var delegate: BridgeDiscoveryDelegate?
    private(set) var bridges: [Bridge] = []
    private var browser: NWBrowser?

    func start() {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Config.serviceType, domain: nil),
                                using: NWParameters())
        self.browser = browser
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            self?.update(results)
        }
        browser.start(queue: .main)
    }

    private func update(_ results: Set<NWBrowser.Result>) {
        var found: [Bridge] = []
        for result in results {
            guard case let .bonjour(txt) = result.metadata else { continue }
            let id = txt["id"] ?? ""
            guard !id.isEmpty else { continue }
            let name = txt["name"] ?? "HFP Bridge"
            found.append(Bridge(id: id, name: name, endpoint: result.endpoint))
        }
        found.sort { $0.name < $1.name }
        bridges = found
        delegate?.discovery(self, didUpdate: found)
    }
}
