import AppKit
import AVFoundation
import Combine

/// The app's observable state + coordinator. Bridges the network/discovery/relay
/// controllers (whose callbacks all arrive on the main queue) to SwiftUI, and
/// drives the floating incoming-call panel.
final class AppModel: ObservableObject, HfpClientDelegate, BridgeDiscoveryDelegate {
    @Published var connected = false
    @Published var bridges: [Bridge] = []
    @Published var currentBridgeID: String?
    @Published var currentBridgeName: String?

    // Current call, for the window/UI.
    @Published var callState = "idle"     // idle | ringing | outgoing | active
    @Published var callNumber: String?
    @Published var callName: String?

    @Published var contacts: [Contact] = []
    @Published var muted = false { didSet { audio?.muted = muted } }

    private let client = HfpClient()
    private let discovery = BridgeDiscovery()
    private let panel = CallPanel()
    private var audio: MacAudioEngine?
    private var relayHost: String?

    var inCall: Bool { callState == "active" || callState == "outgoing" || callState == "ringing" }

    func start() {
        // Prompt for mic access up front so it's granted before the first call
        // (the voice-processing engine needs it to initialize).
        AVCaptureDevice.requestAccess(for: .audio) { _ in }
        client.delegate = self
        discovery.delegate = self
        panel.onAnswer = { [weak self] in self?.answer() }
        panel.onDecline = { [weak self] in self?.hangup(); self?.panel.hide() }
        panel.onHangup = { [weak self] in self?.hangup() }
        discovery.start()
    }

    // MARK: - actions (from the UI)

    func select(_ bridge: Bridge) {
        UserDefaults.standard.set(bridge.id, forKey: Config.rememberedBridgeKey)
        currentBridgeID = bridge.id
        currentBridgeName = bridge.name
        client.connect(to: bridge.endpoint)
    }

    func forgetBridge() {
        UserDefaults.standard.removeObject(forKey: Config.rememberedBridgeKey)
        currentBridgeID = nil
        currentBridgeName = nil
        client.disconnect()
    }

    func dial(_ number: String) {
        let n = number.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        client.send(cmd: "dial", number: n)
    }

    func answer() { client.send(cmd: "answer") }
    func hangup() { client.send(cmd: "hangup") }

    func shutdown() {
        audio?.stop()
        client.disconnect()
    }

    // MARK: - HfpClientDelegate

    func hfp(_ client: HfpClient, connected: Bool, host: String?) {
        self.connected = connected
        if connected, let host {
            relayHost = host
        } else {
            // Lost the bridge — tear down any call UI/audio so it can't get stuck.
            callState = "idle"
            callNumber = nil
            callName = nil
            muted = false
            audio?.stop()
            audio = nil
            panel.hide()
        }
    }

    func hfp(_ client: HfpClient, didReceiveContacts contacts: [Contact]) {
        self.contacts = contacts
    }

    func hfp(_ client: HfpClient, didReceive event: HfpEvent) {
        if let n = event.number, !n.isEmpty { callNumber = n }
        if let n = event.name, !n.isEmpty { callName = n }

        switch event.event {
        case "ringing":
            callState = "ringing"
            panel.showIncoming(number: callNumber, name: callName)
        case "outgoing":
            callState = "outgoing"
            panel.showActive(number: callNumber, name: callName, calling: true)
        case "active":
            callState = "active"
            panel.showActive(number: callNumber, name: callName, calling: false)
            if audio == nil, let host = relayHost {
                let a = MacAudioEngine(piHost: host)
                a.muted = muted
                a.start()
                audio = a
            }
        case "idle":
            callState = "idle"
            callNumber = nil
            callName = nil
            muted = false
            audio?.stop()
            audio = nil
            panel.hide()
        default:
            break
        }
    }

    // MARK: - BridgeDiscoveryDelegate

    func discovery(_ discovery: BridgeDiscovery, didUpdate bridges: [Bridge]) {
        self.bridges = bridges
        maybeAutoConnect()
    }

    private func maybeAutoConnect() {
        guard !connected else { return }
        let remembered = UserDefaults.standard.string(forKey: Config.rememberedBridgeKey)
        var target: Bridge?
        if let remembered { target = bridges.first { $0.id == remembered } }
        if target == nil, remembered == nil, bridges.count == 1 { target = bridges.first }
        if let target, target.id != currentBridgeID || !connected { select(target) }
    }
}
