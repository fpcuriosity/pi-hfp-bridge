import Foundation

/// Runtime config. Bridges are found by discovery (no hardcoded address), and
/// call audio is handled natively in-process, so there's little left to configure.
enum Config {
    /// DNS-SD service type the Pi (hfpd) advertises via avahi.
    static let serviceType = "_pihfp._tcp"

    /// UserDefaults key: the last chosen bridge's stable id (auto-reconnect target).
    static let rememberedBridgeKey = "rememberedBridgeID"
}
