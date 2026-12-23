import Foundation

@main
struct Smoke {
    static func main() throws {
        let host = "192.168.0.1"
        precondition(GatewayIPValidator.isValidRFC1918(host))
        for invalid in ["8.8.8.8", "192.168.0.01", "127.0.0.1", "192.168.0.1:80", "192.168.0.1/path"] {
            precondition(!GatewayIPValidator.isValidRFC1918(invalid))
        }
        let store = InMemoryCredentialStore()
        try store.savePassword("example", for: host)
        precondition(store.readPassword(for: host) == "example")
        precondition(!store.hasPassword(for: "192.168.8.1"))
        store.deletePassword(for: host)
        precondition(store.readPassword(for: host) == nil)

        let data = Data(#"{"model_name":"MU3356","sim_slot":"11","network_type":"LTE","ppp_status":"ppp_connected"}"#.utf8)
        let parsed = try TelemetryParser.parseOverview(data: data)
        precondition(parsed.snapshot.activeSim == .sim1)
        precondition(parsed.snapshot.deviceFamily == .f50Pro)
        let suite = "MiFiBarTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let ledger = TrafficLedgerStore(defaults: defaults)
        ledger.setActiveDeviceScope("test")
        let start = Date(timeIntervalSince1970: 1700000000)
        for i in 0...1 {
            ledger.ingestReading(sim: .sim1, iccid: "12345678901234567890",
                modemMainState: "modem_init_complete", isSwitchingSim: false,
                rxBytes: UInt64(1000 + i * 100), txBytes: 20, monthlyTimeSeconds: UInt64(100 + i),
                now: start.addingTimeInterval(Double(i)))
        }
        ledger.saveQuota(for: .sim1, quotaGB: 200, resetDay: 5, now: start.addingTimeInterval(2))
        ledger.flushIfNeeded()
        let restored = TrafficLedgerStore(defaults: defaults)
        restored.setActiveDeviceScope("test")
        let summary = restored.summary(for: .sim1, now: start.addingTimeInterval(3))
        precondition(summary.quotaGB == 200 && summary.resetDay == 5)
        precondition(summary.deviceCounterBytes == 1120)
        print("Gateway, credentials, F50 Pro parser and ledger checks passed")
    }
}
