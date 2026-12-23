import Foundation

@main
struct Smoke {
    static func main() throws {
        try checkUIModels()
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

    private static func checkUIModels() throws {
        let vendors = DeviceBrand.load(try String(contentsOfFile: "Vendors.txt", encoding: .utf8))
        precondition(Set(vendors.values) == Set(DeviceBrand.allCases))
        precondition(DeviceBrand.lookup("00:03:93:aB:CD:12", in: vendors) == .apple)
        let sample = DeviceBrand.load("apple 000393 020393 010393\nxiaomi 000393A\nsony 000393ABC")
        precondition(DeviceBrand.lookup("00-03-93-AB-CD-12", in: sample) == .sony)
        precondition(DeviceBrand.lookup("00:03:93:A0:00:00", in: sample) == .xiaomi)
        for mac in ["02:03:93:ab:cd:12", "01:03:93:ab:cd:12", "00:03:93", "not-a-mac"] {
            precondition(DeviceBrand.lookup(mac, in: sample) == nil)
        }
        precondition(DeviceKind.guess("My MacBook") == .laptop)
        precondition(DeviceKind.guess("客厅电视") == .tv)
        precondition(usageText(0.5) == "512 MB" && usageText(1) == "1 GB")
        precondition(usageText(.nan) == "—" && usageText(0.000001) == "<0.01 MB")

        precondition(rate(0) == "0" && rate(0.003) == "<0.01" && rate(0.03) == "0.03")
        precondition(rate(nil) == "—" && rate(.infinity) == "—")

        func sms(_ id: String, _ number: String, _ tag: SmsTag) -> SmsItem {
            SmsItem(id: id, number: number, body: "示例", displayTime: "", rawDate: "",
                    tag: tag, otpCode: tag == .unread ? "123456" : nil)
        }
        let messages = [sms("5", "10010", .sent), sms("4", "10086", .read), sms("3", " 10010 ", .unread),
                        sms("2", "", .read), sms("1", "未知号码", .read)]
        let groups = SmsThread.groups(messages)
        precondition(groups.count == 4 && groups[0].items.map(\.id) == ["5", "3"])
        precondition(groups[0].latestOtpCode == nil)
        precondition(groups[0].unreadCount == 1 && groups[2].id != groups[3].id)
        precondition(SmsThread.groups(messages, unreadOnly: true) == [groups[0]])
        precondition(SmsComposerHelper.counterInfo(for: String(repeating: "测", count: 70)).parts == 1)
        precondition(SmsComposerHelper.counterInfo(for: String(repeating: "测", count: 71)).parts == 2)
        precondition(SmsComposerHelper.counterInfo(for: String(repeating: "测", count: 336)).isOverLimit)

        if case .success(let ssid) = WifiConfigValidator.validateSsid(" Guest_5G ") {
            precondition(ssid == "Guest_5G")
        } else { preconditionFailure("valid ssid failed") }
        if case .failure = WifiConfigValidator.validateSsid("") {} else { preconditionFailure("empty ssid passed") }
        if case .failure = WifiConfigValidator.validateSsid(String(repeating: "a", count: 33)) {} else { preconditionFailure("long ssid passed") }
        if case .success(let pwd) = WifiConfigValidator.validatePassword("12345678", securityMode: .wpa2Psk) {
            precondition(pwd == "12345678")
        } else { preconditionFailure("valid pwd failed") }
        if case .failure = WifiConfigValidator.validatePassword("1234567", securityMode: .wpa2Psk) {} else { preconditionFailure("short pwd passed") }
        if case .success(let emptyPwd) = WifiConfigValidator.validatePassword("", securityMode: .open) {
            precondition(emptyPwd.isEmpty)
        } else { preconditionFailure("open pwd failed") }
        if case .failure = WifiConfigValidator.validateMaxStations(9, connectedCount: 1, siblingMaxStations: 8, totalLimit: 16, enforceSumLimit: true) {} else {
            preconditionFailure("sum limit passed")
        }
        precondition(WifiConfigValidator.wifiQrPayload(ssid: "My;WiFi", password: "a:b\\c", securityMode: .wpa2Psk, hidden: false) == "WIFI:T:WPA;S:My\\;WiFi;P:a\\:b\\\\c;H:false;;")
        precondition(WifiConfigValidator.formatRemainingTime(3665) == "01:01:05")
        precondition(WifiSecurityMode.fromWire("WPA2PSKWPA3PSK") == .wpa2Wpa3)
        precondition(GuestWifiActiveTime.fromWire("4") == .hours4)
        precondition(BandLockSettings.encodeLteBandMask1To64([1, 3]) == "0x0000000000000005")
        precondition(BandLockSettings.encodeNr5gBandList([78, 1, 41]) == "1,41,78")
        precondition(NetworkBearerMode.fromWire("Only_5G") == .only5G)
        precondition(WifiCoverageLevel.fromWire("medium_mode") == .medium)
        precondition(WifiSleepDuration.fromWire("30") == .min30)
        precondition(NfcTargetAp.fromWire("3") == .guest24g)
        precondition(OtaUpdateStatus(state: "version_has_new_optional_software", hasNewVersion: true, newVersion: "B13").statusDescription.contains("B13"))
        print("SMS grouping, segmentation, offline brand matching, usage formatting and advanced router checks passed")
    }
}
