import AppKit
import CryptoKit
import Foundation
import Security
import Testing
@testable import MiFiBarCore

@Suite("MiFiBarCore Protocol & Ledger Suite")
struct MiFiBarCoreTests {

    @MainActor
    private func waitUntil(
        timeoutNanoseconds: UInt64 = 3_000_000_000,
        pollNanoseconds: UInt64 = 2_000_000,
        _ predicate: @MainActor () -> Bool
    ) async throws {
        let deadline = DispatchTime.now().uptimeNanoseconds + timeoutNanoseconds
        while !predicate() {
            if DispatchTime.now().uptimeNanoseconds >= deadline {
                break
            }
            try await Task.sleep(nanoseconds: pollNanoseconds)
        }
    }

    // MARK: - 1. FlexibleScalar & Telemetry Parsing (Live B28 Payload + 4G/LTE-NSA/5G)

    @Test("Live F50ProV1.0.0B28 mixed number/string telemetry & SINR == 0 dB grading")
    func liveB28OverviewTelemetryParsing() throws {
        let liveJSON = """
        {
          "cpu_temperature": "38",
          "is_support_psim": "1",
          "model_name": "MU3356",
          "is_support_esim_ct": "1",
          "is_support_esim_cu": "1",
          "hardware_version": "F50ProHW1.0",
          "sim_iccid": "89860300000000000001",
          "cr_version": "MU3356V1.0.0B28",
          "wa_inner_version": "F50ProV1.0.0B28",
          "station_list": [
            {"mac_addr": "02:00:5e:10:00:01", "hostname": "Mac-1", "ip_addr": "192.168.8.16"},
            {"mac_addr": "02:00:5e:10:00:02", "hostname": "iPhone-1", "ip_addr": "192.168.8.63"}
          ],
          "flux_monthly_rx_bytes": 614552502,
          "flux_monthly_tx_bytes": 328232865,
          "flux_monthly_time": 71096,
          "flux_realtime_tx_thrpt": 400000,
          "flux_realtime_rx_thrpt": 2300000,
          "sms_unread_num": 2,
          "sim_slot": "12",
          "Nr_bands": "1",
          "Nr_band_widths": "40000",
          "Nr_pci": "100",
          "Nr_snr": "0",
          "nr_rsrp": "-92",
          "nr_rsrq": "-13",
          "ul_ambr": "100000",
          "dl_ambr": "1000000",
          "dl_qam_5g": "QPSK",
          "ul_qam_5g": "QAM64",
          "network_provider_fullname": "中国电信",
          "qci_5g": "9",
          "network_signalbar": 5,
          "ppp_status": "ipv4_ipv6_connected",
          "network_type": "5G",
          "mc_modem_main_state": "modem_init_complete",
          "dual_sim_smart_switch": "1",
          "user_ip_addr": ""
        }
        """.data(using: .utf8)!

        let parsed = try TelemetryParser.parseOverview(data: liveJSON)
        let snap = parsed.snapshot

        #expect(snap.modelName == "MU3356")
        #expect(snap.deviceTitle == "MiFiBar")
        #expect(snap.networkBadge == "5G SA")
        #expect(snap.primaryBand == "N1")
        #expect(snap.topPillText == "5G SA · N1")
        #expect(snap.isConnected == true)
        #expect(snap.pppStatusText == "IPv4 / IPv6 已连接")
        #expect(snap.activeSim == .sim2)
        #expect(snap.signalBars4 == 4)
        #expect(snap.bandSummary == "N1 · 40MHz")
        #expect(snap.rsrp == -92)
        #expect(snap.rsrpGrade == .good)
        // SINR == 0 dB MUST be valid and graded `.fair` (`一般`), NOT filtered out!
        #expect(snap.sinr == 0)
        #expect(snap.sinrGrade == .fair)
        #expect(snap.rsrq == -13)
        #expect(snap.rsrqGrade == .good)
        #expect(snap.modulationSummary == "调制 DL QPSK · UL QAM64")
        #expect(snap.compactModulationText == "QPSK / 64")
        #expect(snap.pciText == "PCI 100")
        #expect(snap.qciLabel == "QCI 9")
        #expect(snap.qciSummary == "QCI 9 · ↓1G ↑100M")
        #expect(snap.cpuTempC == 38)
        #expect(snap.thermalLevel == .normal)
        #expect(snap.unreadSmsCount == 2)
        #expect(abs((snap.downloadMbps ?? -1) - 18.4) < 0.01)
        #expect(abs((snap.uploadMbps ?? -1) - 3.2) < 0.01)
        #expect(snap.isDualSimSmartSwitchOn == true)
        #expect(snap.supportedCards == [.sim1, .sim2, .esimCT, .esimCU])
        #expect(snap.deviceRawUsedBytes == 614552502 + 328232865)

        // Verify random carrier batch with China Mobile + China Unicom built-in eSIMs (`sim_slot == "0"`)
        let cmBatchJSON = """
        {
          "model_name": "MU3356",
          "is_support_psim": "1",
          "is_support_esim_cm": "1",
          "is_support_esim_ct": "0",
          "is_support_esim_cu": "1",
          "sim_slot": "0",
          "network_type": "5G",
          "ppp_status": "ipv4_ipv6_connected",
          "network_provider_fullname": "中国移动"
        }
        """.data(using: .utf8)!
        let cmSnap = try TelemetryParser.parseOverview(data: cmBatchJSON).snapshot
        #expect(cmSnap.activeSim == .esimCM)
        #expect(cmSnap.activeSim?.shortTitle == "移动 eSIM")
        #expect(cmSnap.activeSim?.isBuiltInESIM == true)
        #expect(cmSnap.supportedCards == [.sim1, .sim2, .esimCM, .esimCU])

        // Verify non-slot (built-in eSIM only) MU3356 unit (`is_support_psim == "0"`) hides physical SIM1/SIM2 slots
        let esimOnlyJSON = """
        {
          "model_name": "MU3356",
          "wa_inner_version": "F50ProV1.0.0B22",
          "cr_version": "MU3356V1.0.0B22",
          "is_support_psim": "0",
          "is_support_esim_cm": "0",
          "is_support_esim_ct": "1",
          "is_support_esim_cu": "1",
          "sim_slot": "1",
          "network_type": "5G",
          "ppp_status": "ipv4_ipv6_connected",
          "network_provider_fullname": "中国电信"
        }
        """.data(using: .utf8)!
        let esimOnlySnap = try TelemetryParser.parseOverview(data: esimOnlyJSON).snapshot
        #expect(esimOnlySnap.activeSim == .esimCT)
        #expect(esimOnlySnap.supportedCards == [.esimCT, .esimCU])
    }

    @Test("LTE-NSA idle anchor & ENDC 5G NSA asymmetric key mapping")
    func lteNsaAndEndcMapping() throws {
        let lteNsaJSON = """
        {
          "model_name": "MU3356",
          "network_type": "LTE-NSA",
          "ppp_status": "ipv4_connected",
          "network_signalbar": "3",
          "Lte_bands": "3",
          "Lte_bands_widths": "20000",
          "lte_rsrp": "-84",
          "Lte_snr": "21",
          "lte_rsrq": "-9",
          "Lte_pci": "302",
          "qci_4g": "8",
          "dl_qam_4g": "256",
          "ul_qam_4g": "QAM16",
          "Nr_snr": "",
          "nr_rsrp": "0",
          "nr_rsrq": "0"
        }
        """.data(using: .utf8)!

        let snap = try TelemetryParser.parseOverview(data: lteNsaJSON).snapshot
        #expect(snap.networkBadge == "4G LTE")
        #expect(snap.bandSummary == "B3 · 20MHz")
        #expect(snap.rsrp == -84)
        #expect(snap.rsrpGrade == .excellent)
        #expect(snap.sinr == 21)
        #expect(snap.sinrGrade == .excellent)
        #expect(snap.rsrq == -9)
        #expect(snap.rsrqGrade == .excellent)
        #expect(snap.pciText == "PCI 302")
        #expect(snap.qciLabel == "QCI 8")
        #expect(snap.modulationSummary == "调制 DL QAM256 · UL QAM16")
        #expect(snap.compactModulationText == "256 / 16")
        #expect(TelemetryParser.parseRsrp("0") == nil)
        #expect(TelemetryParser.parseRsrq("0") == nil)

        let endcJSON = """
        {
          "model_name": "MU3356",
          "network_type": "ENDC",
          "ppp_status": "ipv4_ipv6_connected",
          "Lte_bands": "3",
          "Nr_bands": "78",
          "Nr_band_widths": "100000",
          "nr_rsrp": "-90",
          "Nr_snr": "15",
          "nr_rsrq": "-11",
          "Nr_pci": "512"
        }
        """.data(using: .utf8)!
        let endcSnap = try TelemetryParser.parseOverview(data: endcJSON).snapshot
        #expect(endcSnap.networkBadge == "5G NSA")
        #expect(endcSnap.primaryBand == "N78")
        #expect(endcSnap.topPillText == "5G NSA · N78")
        #expect(endcSnap.bandSummary == "B3+N78 · 100MHz")
    }

    @Test("5G SA RRC-Idle Nr_fcn band inference, Nr_signal_strength fallback, CA SCell gating & v1.0 cache decode")
    func rrcIdleBandInferenceAndCaGating() throws {
        // Real F50ProV1.0.0B28 RRC-Idle payload: Nr_bands/nr_rsrp/Nr_pci/Nr_snr empty while Nr_fcn & Nr_signal_strength remain populated
        let rrcIdleJSON = """
        {
          "model_name": "MU3356",
          "network_type": "5G",
          "ppp_status": "ipv4_ipv6_connected",
          "sim_slot": "12",
          "Nr_bands": "",
          "Nr_band_widths": "",
          "Nr_s_cell_bands": "78",
          "Nr_ca_status": "",
          "Nr_fcn": "428910",
          "Nr_pci": "",
          "Nr_cell_id": "1234567890",
          "Nr_signal_strength": "-92",
          "Nr_snr": "",
          "nr_rsrp": "",
          "nr_rsrq": ""
        }
        """.data(using: .utf8)!

        let idleParsed = try TelemetryParser.parseOverview(data: rrcIdleJSON)
        let idleSnap = idleParsed.snapshot
        #expect(idleSnap.primaryBand == "N1")
        #expect(idleSnap.topPillText == "5G SA · N1")
        // Stale `Nr_s_cell_bands: "78"` MUST NOT be appended when `Nr_ca_status` is inactive!
        #expect(idleSnap.bandSummary == "N1")
        #expect(idleSnap.rsrp == -92)
        #expect(idleSnap.rsrpGrade == .good)
        #expect(idleSnap.sinr == nil)
        #expect(idleSnap.rsrq == nil)
        #expect(idleParsed.radioCellIdentity == "12|5G SA|1234567890|428910")

        // Active NR CA (`Nr_ca_status == "on"`) appends SCell band to `bandSummary` while keeping `primaryBand` compact for top pill
        let caActiveJSON = """
        {
          "model_name": "MU3356",
          "network_type": "5G",
          "ppp_status": "ipv4_ipv6_connected",
          "Nr_bands": "NR5G BAND 1",
          "Nr_band_widths": "40000",
          "Nr_ca_status": "on",
          "Nr_s_cell_bands": "NR5G BAND 78, 255, 65535, -1",
          "nr_rsrp": "-88"
        }
        """.data(using: .utf8)!
        let caSnap = try TelemetryParser.parseOverview(data: caActiveJSON).snapshot
        #expect(caSnap.primaryBand == "N1")
        #expect(caSnap.topPillText == "5G SA · N1")
        #expect(caSnap.bandSummary == "N1+N78 · 40MHz")

        // ENDC with temporary empty NR SCG falls back to 4G LTE anchor band & live LTE signal metrics
        let endcAnchorOnlyJSON = """
        {
          "model_name": "MU3356",
          "network_type": "ENDC",
          "ppp_status": "ipv4_connected",
          "Lte_bands": "3",
          "Lte_bands_widths": "20000",
          "lte_rsrp": "-86",
          "lte_rsrq": "-10",
          "Lte_snr": "16",
          "Lte_pci": "204",
          "qci_4g": "9",
          "dl_qam_4g": "256",
          "ul_qam_4g": "64",
          "nr_rsrp": "0",
          "Nr_snr": "0",
          "qci_5g": "0"
        }
        """.data(using: .utf8)!
        let endcAnchorSnap = try TelemetryParser.parseOverview(data: endcAnchorOnlyJSON).snapshot
        #expect(endcAnchorSnap.topPillText == "5G NSA · B3")
        #expect(endcAnchorSnap.bandSummary == "B3 · 20MHz")
        #expect(endcAnchorSnap.rsrp == -86)
        #expect(endcAnchorSnap.rsrq == -10)
        #expect(endcAnchorSnap.sinr == 16)
        #expect(endcAnchorSnap.pciText == "PCI 204")
        #expect(endcAnchorSnap.qciLabel == "QCI 9")
        #expect(endcAnchorSnap.compactModulationText == "256 / 64")

        // Verify key China 5G NR-ARFCN & 4G EARFCN lookups + `0` sentinel rejection
        #expect(TelemetryParser.inferNrBandFromArfcn(158_000) == "N28")
        #expect(TelemetryParser.inferNrBandFromArfcn(504_990) == "N41")
        #expect(TelemetryParser.inferNrBandFromArfcn(627_264) == "N78")
        #expect(TelemetryParser.inferNrBandFromArfcn(700_000) == "N79")
        #expect(TelemetryParser.inferNrBandFromArfcn(0) == nil)
        #expect(TelemetryParser.inferLteBandFromEarfcn(0) == nil)
        #expect(TelemetryParser.inferLteBandFromEarfcn(1650) == "B3")

        // FlexibleScalar boundary safety for large floating-point numbers
        let hugeScalar = try JSONDecoder().decode(FlexibleScalar.self, from: Data("1e30".utf8))
        #expect(hugeScalar.uint64Value == nil)
        let boundaryScalar = FlexibleScalar("18446744073709551616.0")
        #expect(boundaryScalar.uint64Value == nil)

        // Legacy v1.0 `OverviewSnapshot` JSON without `primaryBand` still decodes cleanly
        let legacyCacheJSON = """
        {
          "deviceTitle":"F50 Pro","networkBadge":"5G SA","isConnected":true,"pppStatusText":"IPv4 已连接",
          "carrierName":"中国电信","activeSim":"12","signalBars4":4,"qciSummary":"—","thermalLevel":"normal",
          "bandSummary":"N1 · 40MHz","modulationSummary":"调制 —","pciText":"PCI 100","deviceRawUsedBytes":0,
          "unreadSmsCount":0,"firmwareVersion":"F50ProV1.0.0B28","crVersion":"MU3356V1.0.0B28",
          "hardwareVersion":"F50ProHW1.0","modelName":"MU3356","isDualSimSmartSwitchOn":false,
          "supportedCards":["11","12","1","2"]
        }
        """.data(using: .utf8)!
        let legacyDecoded = try JSONDecoder().decode(OverviewSnapshot.self, from: legacyCacheJSON)
        #expect(legacyDecoded.topPillText == "5G SA")
    }

    // MARK: - 2. Native Router Hostname, MAC Normalization & RFC1918 Gateway Validators

    @Test("Hostname validator & MAC normalizer reject malformed/zero placeholders and normalize valid octets")
    func deviceNameValidation() throws {
        #expect((try? DeviceNameValidator.validate("Alex's MacBook Pro (16-inch)").get()) == "Alex's MacBook Pro (16-inch)")
        #expect((try? DeviceNameValidator.validate("我的主力工作站 MacBook-Pro 2026").get()) == "我的主力工作站 MacBook-Pro 2026")
        #expect((try? DeviceNameValidator.validate("R&D, iPhone=1%").get()) == "R&D, iPhone=1%")
        let thirtyTwoChinese = String(repeating: "中", count: 32)
        #expect((try? DeviceNameValidator.validate("  \(thirtyTwoChinese)  ").get()) == thirtyTwoChinese)

        let thirtyThree = String(repeating: "中", count: 33)
        if case .success = DeviceNameValidator.validate(thirtyThree) { Issue.record("Expected >32 failure") }
        if case .success = DeviceNameValidator.validate("   ") { Issue.record("Expected empty failure") }
        for bad in ["bad;name", "bad+name", "bad\"name", "bad\\name", "bad\nname"] {
            if case .success = DeviceNameValidator.validate(bad) {
                Issue.record("Expected forbidden failure for \(bad)")
            }
        }

        #expect(MacAddressHelper.normalize("--") == nil)
        #expect(MacAddressHelper.normalize("00:00:00:00:00:00") == nil)
        #expect(MacAddressHelper.normalize("0:0:0:0:0:0") == nil)
        #expect(MacAddressHelper.normalize("aa:bb;cc") == nil)
        let normalizedMac = MacAddressHelper.normalize("02-00-5E-10-00-1")
        #expect(normalizedMac?.wireLower == "02:00:5e:10:00:01")
        #expect(normalizedMac?.displayUpper == "02:00:5E:10:00:01")
    }

    @Test("Strict RFC1918 dotted-decimal IPv4 validation")
    func gatewayIPValidation() {
        #expect(GatewayIPValidator.isValidRFC1918("192.168.8.1"))
        #expect(GatewayIPValidator.isValidRFC1918("10.0.0.1"))
        #expect(GatewayIPValidator.isValidRFC1918("172.16.0.1"))
        #expect(GatewayIPValidator.isValidRFC1918("172.31.255.1"))

        #expect(!GatewayIPValidator.isValidRFC1918("8.8.8.8"))
        #expect(!GatewayIPValidator.isValidRFC1918("172.32.0.1"))
        #expect(!GatewayIPValidator.isValidRFC1918("192.168.08.1"))
        #expect(!GatewayIPValidator.isValidRFC1918("192.168.8.1:80"))
        #expect(!GatewayIPValidator.isValidRFC1918("http://192.168.8.1"))
        #expect(!GatewayIPValidator.isValidRFC1918("169.254.1.1"))
    }

    // MARK: - 3. SMS UTF-16 Surrogate Pair Encoding, Draft Filtering, Dates & OTP Extraction

    @Test("SMS UTF-16BE surrogate pair hex, 5-part cap, date variants, draft filtering & OTP extraction")
    func smsProtocolAndOtp() {
        // "Hi😀" -> 'H'(0048) 'i'(0069) + U+1F600 surrogate pair (D83D DE00)
        #expect(SmsComposerHelper.encodeUnicodeHex("Hi😀") == "00480069D83DDE00")
        #expect(TelemetryParser.decodeSmsContent("00480069D83DDE00") == "Hi😀")

        let c0 = SmsComposerHelper.counterInfo(for: "")
        #expect(c0 == SmsCounterInfo(codeUnits: 0, currentCap: 70, parts: 1, maxParts: 5, isOverLimit: false))

        let c71 = SmsComposerHelper.counterInfo(for: String(repeating: "测", count: 71))
        #expect(c71.parts == 2)
        #expect(c71.currentCap == 134)

        let c336 = SmsComposerHelper.counterInfo(for: String(repeating: "a", count: 336))
        #expect(c336.isOverLimit == true)

        #expect(ZteDateFormatter.parseSmsDate("26,11,27,23,15,57,+0800") != nil)
        #expect(ZteDateFormatter.parseSmsDate("26;11;27;23;15;57;+8") != nil)

        #expect(OtpExtractor.extractCode(from: "【中国电信】尊敬的客户（尾号1234），您2026年登录验证码为 849206，详询10001。", tag: .unread) == "849206")
        #expect(OtpExtractor.extractCode(from: "391042 是你的 Apple 账户验证码。", tag: .read) == "391042")
        #expect(OtpExtractor.extractCode(from: "G-651209 is your Google verification code.", tag: .unread) == "651209")
        #expect(OtpExtractor.extractCode(from: "验证码 849206", tag: .sent) == nil)
        #expect(OtpExtractor.extractCode(from: "截至目前您本月已使用国内通用流量 4.82GB。", tag: .read) == nil)

        // Verify `tag=4` drafts and `received_all_concat_sms=0` incomplete fragments are filtered out
        let b64Valid = Data("验证码 123456".utf8).base64EncodedString()
        let smsListJSON = """
        {"messages":[
          {"id":"10","number":"10001","content":"\(b64Valid)","date":"26,11,27,23,15,57,+0800","tag":"1","received_all_concat_sms":"1"},
          {"id":"11","number":"10001","content":"\(b64Valid)","date":"26,11,27,23,16,00,+0800","tag":"4"},
          {"id":"12","number":"10001","content":"\(b64Valid)","date":"26,11,27,23,16,05,+0800","tag":"1","received_all_concat_sms":"0"}
        ]}
        """.data(using: .utf8)!
        let items = TelemetryParser.parseSmsList(data: smsListJSON)
        #expect(items.count == 1)
        #expect(items.first?.id == "10")
        #expect(items.first?.otpCode == "123456")
    }

    // MARK: - 4. Local Traffic Ledger Anti-Reset, SIM Switch & Glitch Filtering

    @Test("Traffic ledger SIM isolation, 2-poll reboot detection, 0-glitch filter & mid-month resetDay edit")
    func trafficLedgerRules() {
        let suiteName = "com.mifibar.tests.ledger.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let day1 = cal.date(from: DateComponents(year: 2026, month: 11, day: 10, hour: 12))!

        let store = TrafficLedgerStore(defaults: defs, storageKey: "ledger", calendar: cal)
        let giB: UInt64 = 1_073_741_824

        // 1. First-ever card (SIM2) initializes `used = current` (2 GiB)
        store.ingestReading(
            sim: .sim2, iccid: "89860300000000000001", modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 1 * giB, txBytes: 1 * giB, monthlyTimeSeconds: 1000, now: day1
        )
        #expect(abs(store.summary(for: .sim2, now: day1).usedGB - 2.0) < 0.001)

        // 2. Normal growth +1 GiB -> 3 GiB
        store.ingestReading(
            sim: .sim2, iccid: "89860300000000000001", modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 2 * giB, txBytes: 1 * giB, monthlyTimeSeconds: 1200, now: day1
        )
        #expect(abs(store.summary(for: .sim2, now: day1).usedGB - 3.0) < 0.001)

        // 3. Transient `0` modem glitch while `flux_monthly_time` did NOT drop -> ignored!
        store.ingestReading(
            sim: .sim2, iccid: "89860300000000000001", modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 0, txBytes: 0, monthlyTimeSeconds: 1205, now: day1
        )
        store.ingestReading(
            sim: .sim2, iccid: "89860300000000000001", modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 2 * giB, txBytes: 1 * giB, monthlyTimeSeconds: 1210, now: day1
        )
        #expect(abs(store.summary(for: .sim2, now: day1).usedGB - 3.0) < 0.001)

        // 4. Power-loss reboot: router counter drops to 0.5 GiB across 2 consecutive polls -> 3.5 GiB!
        store.ingestReading(
            sim: .sim2, iccid: "89860300000000000001", modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: giB / 2, txBytes: 0, monthlyTimeSeconds: 60, now: day1
        )
        #expect(abs(store.summary(for: .sim2, now: day1).usedGB - 3.0) < 0.001)
        store.ingestReading(
            sim: .sim2, iccid: "89860300000000000001", modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: giB / 2, txBytes: 0, monthlyTimeSeconds: 63, now: day1
        )
        #expect(abs(store.summary(for: .sim2, now: day1).usedGB - 3.5) < 0.001)

        // 5. Switch to built-in Telecom eSIM (`1`) where global router counter is still 0.5 GiB -> eSIM starts at 0.0 GiB!
        store.ingestReading(
            sim: .esimCT, iccid: "8986119999999999999", modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: giB / 2, txBytes: 0, monthlyTimeSeconds: 100, now: day1
        )
        #expect(abs(store.summary(for: .esimCT, now: day1).usedGB - 0.0) < 0.001)
        #expect(abs(store.summary(for: .sim2, now: day1).usedGB - 3.5) < 0.001)

        // 6. Mid-month edit of `resetDay` on SIM2 from 1 to 15 preserves 3.5 GiB used
        store.saveQuota(for: .sim2, quotaGB: 60, resetDay: 15, now: day1)
        let sim2Sum = store.summary(for: .sim2, now: day1)
        #expect(abs(sim2Sum.usedGB - 3.5) < 0.001)
        #expect(sim2Sum.quotaGB == 60)
        #expect(sim2Sum.resetDay == 15)

        // 7. Physically moving the SAME SIM card (same ICCID) from SIM2 ("12") to SIM1 ("11") unbinds SIM2 so slots never duplicate!
        store.ingestReading(
            sim: .sim1, iccid: "89860300000000000001", modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: giB / 2, txBytes: 0, monthlyTimeSeconds: 120, now: day1
        )
        #expect(abs(store.summary(for: .sim1, now: day1).usedGB - 3.5) < 0.001)
        #expect(store.summary(for: .sim1, now: day1).quotaGB == 60)
        #expect(abs(store.summary(for: .sim2, now: day1).usedGB - 0.0) < 0.001)

        // 8. Offline quota edit on unbound SIM2 ("slot:12") followed by moving that known ICCID back to SIM2 updates quota WITHOUT wiping 3.5 GiB used!
        store.saveQuota(for: .sim2, quotaGB: 100, resetDay: 15, now: day1)
        store.ingestReading(
            sim: .sim2, iccid: "89860300000000000001", modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: giB / 2, txBytes: 0, monthlyTimeSeconds: 150, now: day1
        )
        #expect(abs(store.summary(for: .sim2, now: day1).usedGB - 3.5) < 0.001)
        #expect(store.summary(for: .sim2, now: day1).quotaGB == 100)

        // 9. Offline usage calibration on unbound SIM1 ("slot:11") followed by moving that known ICCID back to SIM1 updates usage WITHOUT wiping 100 GB quota!
        store.calibrateUsage(for: .sim1, usedGB: 12.25, now: day1)
        store.ingestReading(
            sim: .sim1, iccid: "89860300000000000001", modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: giB / 2, txBytes: 0, monthlyTimeSeconds: 180, now: day1
        )
        #expect(abs(store.summary(for: .sim1, now: day1).usedGB - 12.25) < 0.001)
        #expect(store.summary(for: .sim1, now: day1).quotaGB == 100)
        #expect(store.summary(for: .sim1, now: day1).resetDay == 15)

        // 10. Multi-card total sums active-cycle records across supported cards (including China Mobile eSIM `slot:0`)
        store.calibrateUsage(for: .esimCT, usedGB: 2.75, now: day1)
        #expect(abs(store.totalCurrentCycleUsedGB(supportedCards: [.sim1, .sim2, .esimCT, .esimCU], now: day1) - 15.0) < 0.001)
        store.calibrateUsage(for: .esimCM, usedGB: 4.5, now: day1)
        #expect(abs(store.totalCurrentCycleUsedGB(supportedCards: [.sim1, .sim2, .esimCM, .esimCU], now: day1) - 16.75) < 0.001)
    }

    @Test("Traffic ledger extreme/NaN/Infinity bounds, JSON persistence & online resetUsage clearing lastRawTime")
    func trafficLedgerExtremeBoundsAndOnlineReset() {
        let suiteName = "com.mifibar.tests.ledgerBounds.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let day1 = cal.date(from: DateComponents(year: 2026, month: 11, day: 10, hour: 12))!
        let giB: UInt64 = 1_073_741_824

        let store = TrafficLedgerStore(defaults: defs, storageKey: "ledger", calendar: cal)

        // 1. Offline pre-configured quota before first-ever connection still preserves router's current byte count
        store.saveQuota(for: .sim2, quotaGB: 80, resetDay: 1, now: day1)
        store.ingestReading(
            sim: .sim2, iccid: "89860300000000000001", modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 2 * giB, txBytes: 0, monthlyTimeSeconds: 5000, now: day1
        )
        #expect(abs(store.summary(for: .sim2, now: day1).usedGB - 2.0) < 0.001)
        #expect(store.summary(for: .sim2, now: day1).quotaGB == 80)

        // 2. Online `resetUsage` after router reboot clears `lastRawTime` so subsequent polls don't trigger false `timeDropped`
        store.ingestReading(
            sim: .sim2, iccid: "89860300000000000001", modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: giB / 2, txBytes: 0, monthlyTimeSeconds: 40, now: day1
        )
        store.resetUsage(for: .sim2, currentOnlineRawBytes: giB / 2, isCurrentlyActiveCard: true, now: day1)
        #expect(store.summary(for: .sim2, now: day1).usedBytes == 0)

        store.ingestReading(
            sim: .sim2, iccid: "89860300000000000001", modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: giB / 2, txBytes: 0, monthlyTimeSeconds: 45, now: day1
        )
        store.ingestReading(
            sim: .sim2, iccid: "89860300000000000001", modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: giB / 2, txBytes: 0, monthlyTimeSeconds: 50, now: day1
        )
        #expect(store.summary(for: .sim2, now: day1).usedBytes == 0)

        // 3. Extreme `calibrateUsage` (`18_912_345_678` GB) clamps to 1 PiB (`1_048_576` GB) without crashing & persists JSON
        store.calibrateUsage(for: .sim2, usedGB: 18_912_345_678, now: day1)
        #expect(store.summary(for: .sim2, now: day1).usedGB == 1_048_576.0)
        #expect(defs.data(forKey: "ledger") != nil)
        let reloadedAfterHuge = TrafficLedgerStore(defaults: defs, storageKey: "ledger", calendar: cal)
        #expect(reloadedAfterHuge.summary(for: .sim2, now: day1).usedGB == 1_048_576.0)

        // 4. `.infinity` and `.nan` never crash and preserve valid `JSONEncoder` persistence (clamped to `0`)
        store.calibrateUsage(for: .sim2, usedGB: .infinity, now: day1)
        store.saveQuota(for: .sim2, quotaGB: .infinity, resetDay: 1, now: day1)
        let reloadedAfterInf = TrafficLedgerStore(defaults: defs, storageKey: "ledger", calendar: cal)
        #expect(reloadedAfterInf.summary(for: .sim2, now: day1).usedGB == 0)
        #expect(reloadedAfterInf.summary(for: .sim2, now: day1).quotaGB == 0)

        store.calibrateUsage(for: .sim2, usedGB: .nan, now: day1)
        store.saveQuota(for: .sim2, quotaGB: .nan, resetDay: 1, now: day1)
        let reloadedAfterNaN = TrafficLedgerStore(defaults: defs, storageKey: "ledger", calendar: cal)
        #expect(reloadedAfterNaN.summary(for: .sim2, now: day1).usedGB == 0)
        #expect(reloadedAfterNaN.summary(for: .sim2, now: day1).quotaGB == 0)
    }

    @Test("Traffic ledger partial NVRAM rollback re-anchors without doubling while confirmed zero-start reboot accumulates")
    func trafficLedgerPartialRollbackVsZeroStartReset() throws {
        let suiteName = "com.mifibar.tests.partialRollback.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let t0 = cal.date(from: DateComponents(year: 2026, month: 11, day: 10, hour: 12, minute: 0, second: 0))!
        let giB: UInt64 = 1_073_741_824
        let store = TrafficLedgerStore(defaults: defs, storageKey: "ledger", calendar: cal)
        let iccid = "89860300000000000099"

        // 1. Seed 100 GiB used (`monthlyTimeSeconds = 20_000`)
        store.ingestReading(
            sim: .sim2, iccid: iccid, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 80 * giB, txBytes: 20 * giB, monthlyTimeSeconds: 20_000, now: t0
        )
        #expect(abs(store.summary(for: .sim2, now: t0).usedGB - 100.0) < 0.001)

        // 2. Partial rollback to older NVRAM checkpoint (`95 GiB, 19_700s`) followed by `96 GiB, 19_703s` (+1 GiB observed):
        //    Must become `101 GiB` (NOT `196 GiB`!).
        let t1 = t0.addingTimeInterval(60)
        let t2 = t0.addingTimeInterval(63)
        store.ingestReading(
            sim: .sim2, iccid: iccid, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 76 * giB, txBytes: 19 * giB, monthlyTimeSeconds: 19_700, now: t1
        )
        #expect(abs(store.summary(for: .sim2, now: t1).usedGB - 100.0) < 0.001)

        store.ingestReading(
            sim: .sim2, iccid: iccid, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 77 * giB, txBytes: 19 * giB, monthlyTimeSeconds: 19_703, now: t2
        )
        #expect(abs(store.summary(for: .sim2, now: t2).usedGB - 101.0) < 0.001)

        // 3. Subsequent normal growth (`96 -> 97 GiB`) adds +1 GiB -> `102 GiB`
        let t3 = t0.addingTimeInterval(66)
        store.ingestReading(
            sim: .sim2, iccid: iccid, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 78 * giB, txBytes: 19 * giB, monthlyTimeSeconds: 19_706, now: t3
        )
        #expect(abs(store.summary(for: .sim2, now: t3).usedGB - 102.0) < 0.001)

        // 4. Stepped double-drop (`97 GiB -> 94 GiB -> 90 GiB -> 91 GiB` without `monthlyTimeSeconds`) re-seeds at `90 GiB` and credits only `+1 GiB` -> `103 GiB`
        let t4 = t0.addingTimeInterval(70)
        let t5 = t0.addingTimeInterval(73)
        let t6 = t0.addingTimeInterval(76)
        store.ingestReading(
            sim: .sim2, iccid: iccid, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 94 * giB, txBytes: 0, monthlyTimeSeconds: nil, now: t4
        )
        store.ingestReading(
            sim: .sim2, iccid: iccid, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 90 * giB, txBytes: 0, monthlyTimeSeconds: nil, now: t5
        )
        #expect(abs(store.summary(for: .sim2, now: t5).usedGB - 102.0) < 0.001)

        store.ingestReading(
            sim: .sim2, iccid: iccid, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 91 * giB, txBytes: 0, monthlyTimeSeconds: nil, now: t6
        )
        #expect(abs(store.summary(for: .sim2, now: t6).usedGB - 103.0) < 0.001)

        // 5. Genuine zero-start reboot after normal uptime (`91 GiB, 19_800s` -> unplug -> `0.5 GiB, 45s` -> `0.6 GiB, 48s` over 90s wall time)
        //    credits full `0.6 GiB` -> `103.6 GiB`
        let t7 = t0.addingTimeInterval(80)
        store.ingestReading(
            sim: .sim2, iccid: iccid, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 91 * giB, txBytes: 0, monthlyTimeSeconds: 19_800, now: t7
        )
        let t8 = t7.addingTimeInterval(90)
        let t9 = t7.addingTimeInterval(93)
        store.ingestReading(
            sim: .sim2, iccid: iccid, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: giB / 2, txBytes: 0, monthlyTimeSeconds: 45, now: t8
        )
        store.ingestReading(
            sim: .sim2, iccid: iccid, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: UInt64(0.6 * Double(giB)), txBytes: 0, monthlyTimeSeconds: 48, now: t9
        )
        #expect(abs(store.summary(for: .sim2, now: t9).usedGB - 103.6) < 0.001)
    }

    // MARK: - 5. RouterClient Read-First, Lowercase MAC, AclMode="2", eSIM SMS Block, & Password Latch

    private final class MockTransport: RouterHTTPTransport, @unchecked Sendable {
        let lock = NSLock()
        var recordedRequests: [(method: String, url: String, body: String)] = []
        var handler: ((URLRequest) throws -> (Int, String))?

        func send(_ request: URLRequest, isWrite: Bool) async throws -> (Data, HTTPURLResponse) {
            let method = request.httpMethod ?? "GET"
            let urlStr = request.url?.absoluteString ?? ""
            let bodyStr = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let fn = lock.withLock { () -> ((URLRequest) throws -> (Int, String))? in
                recordedRequests.append((method, urlStr, bodyStr))
                return handler
            }

            let (code, json) = try fn?(request) ?? (200, "{}")
            let http = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (Data(json.utf8), http)
        }

        func resetCookies() {}
    }

    @Test("Unblock last device keeps AclMode=2, serializes lowercase MACs, blocks self-lockout & eSIM SMS")
    func aclLowercaseMacAndGuards() async throws {
        let transport = MockTransport()
        let creds = InMemoryCredentialStore(initial: ["192.168.8.1": "admin123"])
        var currentBlackMac = "02:00:5e:10:00:99;"
        var currentBlackName = "Stranger;"

        transport.handler = { req in
            let q = req.url?.query ?? ""
            if req.httpMethod == "GET" {
                if q.contains("queryDeviceAccessControlList") {
                    return (200, """
                    {"AclMode":"2","WhiteMacList":"","WhiteNameList":"","BlackMacList":"\(currentBlackMac)","BlackNameList":"\(currentBlackName)"}
                    """)
                }
                if q.contains("model_name") {
                    return (200, """
                    {"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","loginfo":"no","login_lock_time":"0","psw_fail_num_str":"5"}
                    """)
                }
                if q.contains("cmd=LD") { return (200, #"{"LD":"NONCE_LD_1"}"#) }
                if q.contains("cmd=RD") { return (200, #"{"RD":"NONCE_RD_1"}"#) }
                if q.contains("switch_sim_result") { return (200, #"{"switch_sim_result":"0"}"#) }
                if q.contains("mc_modem_main_state") { return (200, #"{"mc_modem_main_state":"modem_sim_undetected"}"#) }
            } else if req.httpMethod == "POST" {
                let body = req.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                if body.contains("goformId=LOGIN") { return (200, #"{"result":"0"}"#) }
                if body.contains("goformId=setDeviceAccessControlList") {
                    currentBlackMac = ""
                    currentBlackName = ""
                    return (200, #"{"result":"success"}"#)
                }
                if body.contains("goformId=EDIT_HOSTNAME") || body.contains("goformId=SET_SIM_SLOT") {
                    return (200, #"{"result":"success"}"#)
                }
            }
            return (200, "{}")
        }

        let client = RouterClient(transport: transport, credentials: creds, pollSleepNs: 5_000_000)

        // 1. Rename with uppercase input MAC -> wire body MUST contain lowercase MAC
        try await client.renameDevice(ip: "192.168.8.1", wireMac: "02:00:5E:10:00:01", newName: "Alex's MacBook")
        let renamePost = transport.recordedRequests.last { $0.body.contains("EDIT_HOSTNAME") }
        #expect(renamePost?.body.contains("mac=02%3A00%3A5e%3A10%3A00%3A01") == true)

        // 2. Unblock ONLY blocked device -> MUST keep `AclMode=2` with empty lists (NOT `AclMode=0`)!
        try await client.unblockDevice(ip: "192.168.8.1", wireMac: "02:00:5E:10:00:99")
        let unblockPost = transport.recordedRequests.last { $0.body.contains("setDeviceAccessControlList") }
        #expect(unblockPost?.body.contains("AclMode=2") == true)
        #expect(unblockPost?.body.contains("BlackMacList=&") == true || unblockPost?.body.hasSuffix("BlackMacList=") == true)

        // 2b. If `station_list` briefly retains a newly blocked non-self MAC while `AclMode == "2"`, `fetchDevicesAndAcl` filters it out of `online` immediately (while preserving `isSelf`)
        currentBlackMac = "a0:ee:1a:e7:99:93;"
        currentBlackName = "iphone-11;"
        let staleStations: [RawStationEntry] = [
            RawStationEntry(mac_addr: FlexibleScalar("02:00:5e:10:00:01"), hostname: FlexibleScalar("MacBook"), ip_addr: FlexibleScalar("192.168.8.16")),
            RawStationEntry(mac_addr: FlexibleScalar("A0:EE:1A:E7:99:93"), hostname: FlexibleScalar("iphone-11"), ip_addr: FlexibleScalar("192.168.8.187"))
        ]
        let devAndAcl = try await client.fetchDevicesAndAcl(
            ip: "192.168.8.1",
            rawStations: staleStations,
            userIpAddr: "192.168.8.16",
            localIdentity: LocalNetworkIdentity(ipv4Addresses: ["192.168.8.16"], macAddressesLower: ["02:00:5e:10:00:01"])
        )
        #expect(devAndAcl.online.map(\.wireMac) == ["02:00:5e:10:00:01"])
        #expect(devAndAcl.blocked.map(\.wireMac) == ["a0:ee:1a:e7:99:93"])
        #expect(devAndAcl.blocked.first?.name == "iphone-11")
        currentBlackMac = ""
        currentBlackName = ""

        // 3. Self-device block rejected inside core service
        let selfDev = ConnectedDevice(
            id: "02:00:5e:10:00:01", displayMac: "02:00:5E:10:00:01", wireMac: "02:00:5e:10:00:01",
            name: "Mac", ip: "192.168.8.16", isSelf: false
        )
        await #expect(throws: RouterClientError.selfBlockForbidden) {
            try await client.blockDevice(
                ip: "192.168.8.1", device: selfDev, userIpAddr: "",
                localIdentity: LocalNetworkIdentity(ipv4Addresses: ["192.168.8.16"], macAddressesLower: ["02:00:5e:10:00:01"])
            )
        }

        // 4. Built-in eSIM (CT / CM / CU) blocks SEND_SMS before hitting network
        await #expect(throws: RouterClientError.esimSmsDisabled) {
            try await client.sendSms(ip: "192.168.8.1", recipient: "10001", body: "CXLL", activeSim: .esimCT, smsUsed: 10, smsTotal: 150)
        }
        await #expect(throws: RouterClientError.esimSmsDisabled) {
            try await client.sendSms(ip: "192.168.8.1", recipient: "10086", body: "CXLL", activeSim: .esimCM, smsUsed: 10, smsTotal: 150)
        }

        // 5. Empty physical SIM slot after `switch_sim_result == "0"` throws `.simSlotEmpty`
        await #expect(throws: RouterClientError.simSlotEmpty) {
            try await client.switchSim(ip: "192.168.8.1", target: .sim1, maxSeconds: 2)
        }
    }

    @Test("Wrong password latches single attempt preventing 5-strike 300s lockout")
    func badPasswordLatch() async {
        let transport = MockTransport()
        let creds = InMemoryCredentialStore(initial: ["192.168.8.1": "wrong_pass"])
        var loginPostCount = 0

        transport.handler = { req in
            let q = req.url?.query ?? ""
            if req.httpMethod == "GET" {
                if q.contains("model_name") {
                    return (200, #"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","loginfo":"no","login_lock_time":"0","psw_fail_num_str":"5"}"#)
                }
                if q.contains("psw_fail_num_str,login_lock_time") {
                    return (200, #"{"psw_fail_num_str":"4","login_lock_time":"0"}"#)
                }
                if q.contains("cmd=LD") { return (200, #"{"LD":"SALT123"}"#) }
            } else if req.httpMethod == "POST" {
                loginPostCount += 1
                return (200, #"{"result":"3"}"#)
            }
            return (200, "{}")
        }

        let client = RouterClient(transport: transport, credentials: creds)
        await #expect(throws: RouterClientError.badPassword(remainingAttempts: 4)) {
            try await client.markSmsRead(ip: "192.168.8.1", id: "10")
        }
        for _ in 0..<3 {
            await #expect(throws: RouterClientError.badPasswordRepeated) {
                try await client.markSmsRead(ip: "192.168.8.1", id: "10")
            }
        }
        #expect(loginPostCount == 1)
    }

    @Test("verifyGatewayAndOptionalAuth blocks repeated identical wrong password locally and allows new password")
    func explicitPasswordRepeatedBlockAndRemainingAttempts() async throws {
        let transport = MockTransport()
        let creds = InMemoryCredentialStore()
        var loginPostCount = 0
        let ld = "NONCE_LD_99"
        let expectedRightDigest = ZteCrypto.loginPasswordDigest(password: "right_pass", ld: ld)

        transport.handler = { req in
            let q = req.url?.query ?? ""
            if req.httpMethod == "GET" {
                if q.contains("model_name") {
                    return (200, #"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","loginfo":"no","login_lock_time":"0","psw_fail_num_str":"5"}"#)
                }
                if q.contains("psw_fail_num_str,login_lock_time") {
                    return (200, #"{"psw_fail_num_str":"4","login_lock_time":"0"}"#)
                }
                if q.contains("cmd=LD") {
                    return (200, #"{"LD":"\#(ld)"}"#)
                }
            } else if req.httpMethod == "POST" {
                let body = req.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                if body.contains("goformId=LOGIN") {
                    loginPostCount += 1
                    if body.contains("password=\(expectedRightDigest)") {
                        return (200, #"{"result":"0"}"#)
                    }
                    return (200, #"{"result":"3"}"#)
                }
            }
            return (200, "{}")
        }

        let client = RouterClient(transport: transport, credentials: creds)

        // 1st wrong password sends LOGIN once and reports 4 remaining attempts
        await #expect(throws: RouterClientError.badPassword(remainingAttempts: 4)) {
            _ = try await client.verifyGatewayAndOptionalAuth(ip: "192.168.8.1", explicitPassword: "wrong_1")
        }
        #expect(loginPostCount == 1)
        #expect(RouterClientError.badPassword(remainingAttempts: 4).errorDescription == "后台管理密码错误（剩余 4 次尝试机会）")
        #expect(RouterClientError.badPassword(remainingAttempts: nil).errorDescription == "后台管理密码错误，请核对后重试")

        // 2nd & 3rd calls with SAME wrong password throw `.badPasswordRepeated` with 0 additional LOGIN POSTs
        await #expect(throws: RouterClientError.badPasswordRepeated) {
            _ = try await client.verifyGatewayAndOptionalAuth(ip: "192.168.8.1", explicitPassword: "wrong_1")
        }
        await #expect(throws: RouterClientError.badPasswordRepeated) {
            _ = try await client.verifyGatewayAndOptionalAuth(ip: "192.168.8.1", explicitPassword: "wrong_1")
        }
        #expect(loginPostCount == 1)

        // Changing password to a new value DOES send LOGIN and succeeds
        _ = try await client.verifyGatewayAndOptionalAuth(ip: "192.168.8.1", explicitPassword: "right_pass")
        #expect(loginPostCount == 2)
    }

    @Test("MiFiViewModel preserves password spaces, keeps Settings test errors out of toastText, and clears feedback")
    @MainActor
    func viewModelPasswordSpacesAndFeedbackIsolation() async throws {
        let suiteName = "com.mifibar.tests.vm.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }

        let transport = MockTransport()
        let creds = InMemoryCredentialStore()
        let ld = "LD_SPACE_TEST"
        let spacedPassword = "  spaced pass  "
        let expectedSpacedDigest = ZteCrypto.loginPasswordDigest(password: spacedPassword, ld: ld)

        transport.handler = { req in
            let q = req.url?.query ?? ""
            if req.httpMethod == "GET" {
                if q.contains("model_name") {
                    return (200, #"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","loginfo":"no","login_lock_time":"0","psw_fail_num_str":"5"}"#)
                }
                if q.contains("psw_fail_num_str,login_lock_time") {
                    return (200, #"{"psw_fail_num_str":"4","login_lock_time":"0"}"#)
                }
                if q.contains("cmd=LD") {
                    return (200, #"{"LD":"\#(ld)"}"#)
                }
            } else if req.httpMethod == "POST" {
                let body = req.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                if body.contains("goformId=LOGIN") {
                    if body.contains("password=\(expectedSpacedDigest)") {
                        return (200, #"{"result":"0"}"#)
                    }
                    return (200, #"{"result":"3"}"#)
                }
            }
            return (200, "{}")
        }

        let client = RouterClient(transport: transport, credentials: creds)
        let ledger = TrafficLedgerStore(defaults: defs, storageKey: "ledger")
        let monitor = GatewayRouteMonitor(routerIPsOverride: { [] }, reachableOverride: { _ in true })
        let vm = MiFiViewModel(defaults: defs, credentials: creds, routerClient: client, ledgerStore: ledger, routeMonitor: monitor)

        // 1. Failing `saveAndTestConnection` sets `connectionFeedbackText` (error) WITHOUT polluting `toastText`
        let failOk = await vm.saveAndTestConnection(gatewayIP: "192.168.8.1", password: "wrong_pwd")
        #expect(failOk == false)
        #expect(vm.connectionFeedbackIsError == true)
        #expect(vm.connectionFeedbackText == "后台管理密码错误（剩余 4 次尝试机会）")
        #expect(vm.toastText == nil)

        // 1b. Missing password on write triggers 3.0s bottom toast with `toastShowsOpenSettings == true`, and opening Settings auto-clears it
        let missingDelOk = await vm.deleteSms(SmsItem(id: "1", number: "10001", body: "hi", displayTime: "12:00", rawDate: "", tag: .read, otpCode: nil))
        #expect(missingDelOk == false)
        #expect(vm.toastText == "请先填写后台管理密码")
        #expect(vm.toastShowsOpenSettings == true)
        #expect(vm.lastToastDurationSeconds == 3.0)
        vm.isSettingsOpen = true
        #expect(vm.toastText == nil)
        #expect(vm.toastShowsOpenSettings == false)
        vm.isSettingsOpen = false
        vm.showToast("已删除短信")
        #expect(vm.lastToastDurationSeconds == 2.6)
        vm.toastText = nil

        // 2. Repeated wrong password in `saveAndTestConnection` shows repeated-block message, still no `toastText`
        let repeatOk = await vm.saveAndTestConnection(gatewayIP: "192.168.8.1", password: "wrong_pwd")
        #expect(repeatOk == false)
        #expect(vm.connectionFeedbackIsError == true)
        #expect(vm.connectionFeedbackText?.contains("已自动拦截") == true)
        #expect(vm.toastText == nil)

        // 3. Password with leading/trailing spaces (plus trailing newline) preserves spaces intact
        let passOk = await vm.saveAndTestConnection(gatewayIP: "192.168.8.1", password: spacedPassword + "\n")
        #expect(passOk == true)
        #expect(creds.readPassword(for: "192.168.8.1") == spacedPassword)
        #expect(vm.connectionFeedbackIsError == false)
        #expect(vm.connectionFeedbackText == "密码验证通过并已保存")

        // 4. `clearSavedPassword()` clears saved credential and `connectionFeedbackText` (and supports explicit `targetIP`)
        try creds.savePassword("other_pwd", for: "192.168.0.1")
        vm.clearSavedPassword(for: " 192.168.0.1 ")
        #expect(creds.readPassword(for: "192.168.0.1") == nil)
        #expect(creds.readPassword(for: "192.168.8.1") == spacedPassword)

        vm.clearSavedPassword()
        #expect(creds.readPassword(for: "192.168.8.1") == nil)
        #expect(vm.connectionFeedbackText == nil)
    }

    @Test("MiFiViewModel smooths same-cell 5G RRC-Idle drops, resets on cell change, and keeps steady footer empty")
    @MainActor
    func viewModelSameCellIdleCarryForwardAndFooter() async throws {
        let suiteName = "com.mifibar.tests.rrc.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }

        let transport = MockTransport()
        let creds = InMemoryCredentialStore()
        var currentOverviewJSON = """
        {
          "model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28",
          "sim_slot":"12","network_type":"5G","ppp_status":"ipv4_ipv6_connected",
          "Nr_bands":"1","Nr_band_widths":"40000","Nr_ca_status":"on","Nr_s_cell_bands":"78",
          "Nr_fcn":"428910","Nr_cell_id":"1234567890",
          "Nr_pci":"100","nr_rsrp":"-92","Nr_snr":"8","nr_rsrq":"-12"
        }
        """

        transport.handler = { req in
            let q = req.url?.query ?? ""
            if q.contains("network_information") {
                return (200, currentOverviewJSON)
            }
            return (200, "{}")
        }

        let client = RouterClient(transport: transport, credentials: creds)
        let ledger = TrafficLedgerStore(defaults: defs, storageKey: "ledger")
        let monitor = GatewayRouteMonitor(routerIPsOverride: { [] }, reachableOverride: { _ in true })
        let vm = MiFiViewModel(defaults: defs, credentials: creds, routerClient: client, ledgerStore: ledger, routeMonitor: monitor)

        #expect(vm.footerStatusText == "未连接到设备")
        vm.isConnecting = true
        #expect(vm.footerStatusText == "正在同步…")

        // Poll 1: RRC Connected with active CA (`N1+N78 · 40MHz`) captures bandwidth, PCI, SINR, RSRQ
        await vm.refreshNow()
        #expect(vm.isOnline == true)
        #expect(vm.footerStatusText == "")
        #expect(vm.snapshot?.topPillText == "5G SA · N1")
        #expect(vm.snapshot?.bandSummary == "N1+N78 · 40MHz")
        #expect(vm.snapshot?.pciText == "PCI 100")
        #expect(vm.snapshot?.sinr == 8)
        #expect(vm.snapshot?.rsrq == -12)

        // Poll 2: Same cell drops into 5G RRC Idle (`Nr_ca_status == ""` strips deactivated `+N78`, while keeping `40MHz`, `PCI 100`, `SINR`, `RSRQ`)
        currentOverviewJSON = """
        {
          "model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28",
          "sim_slot":"12","network_type":"5G","ppp_status":"ipv4_ipv6_connected",
          "Nr_bands":"","Nr_band_widths":"","Nr_ca_status":"","Nr_s_cell_bands":"78",
          "Nr_fcn":"428910","Nr_cell_id":"1234567890",
          "Nr_pci":"","Nr_signal_strength":"-95","Nr_snr":"","nr_rsrp":"","nr_rsrq":""
        }
        """
        await vm.refreshNow()
        #expect(vm.snapshot?.topPillText == "5G SA · N1")
        #expect(vm.snapshot?.bandSummary == "N1 · 40MHz")
        #expect(vm.snapshot?.pciText == "PCI 100")
        #expect(vm.snapshot?.rsrp == -95)
        #expect(vm.snapshot?.sinr == 8)
        #expect(vm.snapshot?.rsrq == -12)

        // Poll 3: Reselection to a NEW N78 cell in RRC Idle -> MUST NOT leak old N1 cell's 40MHz, PCI 100, or SINR!
        currentOverviewJSON = """
        {
          "model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28",
          "sim_slot":"12","network_type":"5G","ppp_status":"ipv4_ipv6_connected",
          "Nr_bands":"","Nr_band_widths":"","Nr_fcn":"627264","Nr_cell_id":"9988776655",
          "Nr_pci":"","Nr_signal_strength":"-89","Nr_snr":"","nr_rsrp":"","nr_rsrq":""
        }
        """
        await vm.refreshNow()
        #expect(vm.snapshot?.topPillText == "5G SA · N78")
        #expect(vm.snapshot?.bandSummary == "N78")
        #expect(vm.snapshot?.pciText == "PCI —")
        #expect(vm.snapshot?.rsrp == -89)
        #expect(vm.snapshot?.sinr == nil)
        #expect(vm.snapshot?.rsrq == nil)
    }

    @Test("MiFiViewModel.switchSim immediately anchors new SIM in TrafficLedgerStore even when !isPopoverOpen")
    @MainActor
    func viewModelSwitchSimAnchorsLedgerWhenPopoverClosed() async throws {
        let suiteName = "com.mifibar.tests.switchAnchor.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }

        let transport = MockTransport()
        let creds = InMemoryCredentialStore(initial: ["192.168.0.1": "admin123"])
        let giB: UInt64 = 1_073_741_824
        var activeSlot = "12"
        var activeIccid = "89860300000000000001"
        var currentRxBytes: UInt64 = 2 * giB
        var modemPollTicks = 0

        transport.handler = { req in
            let q = req.url?.query ?? ""
            if req.httpMethod == "GET" {
                if q.contains("network_information") {
                    return (200, """
                    {
                      "model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28",
                      "is_support_psim":"1","is_support_esim_ct":"1","is_support_esim_cu":"1",
                      "sim_slot":"\(activeSlot)","sim_iccid":"\(activeIccid)",
                      "mc_modem_main_state":"modem_init_complete",
                      "network_type":"5G","ppp_status":"ipv4_ipv6_connected",
                      "flux_monthly_rx_bytes":\(currentRxBytes),"flux_monthly_tx_bytes":0,"flux_monthly_time":1000
                    }
                    """)
                }
                if q.contains("model_name") {
                    return (200, #"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","loginfo":"no","login_lock_time":"0","psw_fail_num_str":"5"}"#)
                }
                if q.contains("cmd=LD") { return (200, #"{"LD":"LD_SW"}"#) }
                if q.contains("cmd=RD") { return (200, #"{"RD":"RD_SW"}"#) }
                if q.contains("switch_sim_result") { return (200, #"{"switch_sim_result":"0"}"#) }
                if q.contains("mc_modem_main_state,sim_slot") {
                    modemPollTicks += 1
                    if modemPollTicks == 1 {
                        // Transient stale slot/empty state on first tick right after mux must be tolerated
                        return (200, #"{"mc_modem_main_state":"modem_sim_undetected","sim_slot":"12"}"#)
                    }
                    return (200, #"{"mc_modem_main_state":"modem_init_complete","sim_slot":"\#(activeSlot)"}"#)
                }
            } else if req.httpMethod == "POST" {
                let body = req.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                if body.contains("goformId=LOGIN") { return (200, #"{"result":"0"}"#) }
                if body.contains("goformId=SET_SIM_SLOT") {
                    if body.contains("sim_slot=2") {
                        activeSlot = "2"
                        activeIccid = "89860100000000000003"
                    } else {
                        activeSlot = "1"
                        activeIccid = "89861100000000000002"
                    }
                    return (200, #"{"result":"success"}"#)
                }
            }
            return (200, "{}")
        }

        let client = RouterClient(transport: transport, credentials: creds, pollSleepNs: 5_000_000)
        let ledger = TrafficLedgerStore(defaults: defs, storageKey: "ledger")
        let monitor = GatewayRouteMonitor(routerIPsOverride: { ["192.168.0.1"] }, reachableOverride: { _ in true })
        let vm = MiFiViewModel(defaults: defs, credentials: creds, routerClient: client, ledgerStore: ledger, routeMonitor: monitor)

        // Initial poll while popover remains closed (`!vm.isPopoverOpen`)
        await vm.refreshNow()
        #expect(vm.isPopoverOpen == false)
        #expect(vm.snapshot?.activeSim == .sim2)
        #expect(vm.preferredQuotaSim == .sim2)
        #expect(abs(vm.trafficSummary(for: .sim2).usedGB - 2.0) < 0.001)

        // Switch to Telecom eSIM while `!isPopoverOpen` -> must clear `switchingTargetSim` BEFORE `refreshNow()` and anchor ledger!
        let switched = await vm.switchSim(to: .esimCT)
        #expect(switched == true)
        #expect(vm.isPopoverOpen == false)
        #expect(vm.switchingTargetSim == nil)
        #expect(vm.snapshot?.activeSim == .esimCT)
        #expect(vm.preferredQuotaSim == .esimCT)
        #expect(ledger.lastActiveSim == .esimCT)
        #expect(abs(vm.trafficSummary(for: .esimCT).usedGB - 0.0) < 0.001)

        // Subsequent +1 GiB traffic on `.esimCT` adds +1 GiB (proving `lastRawBytes` was anchored at 2 GiB during `switchSim`)
        currentRxBytes = 3 * giB
        await vm.refreshNow()
        #expect(abs(vm.trafficSummary(for: .esimCT).usedGB - 1.0) < 0.001)
        #expect(abs(vm.trafficSummary(for: .sim2).usedGB - 2.0) < 0.001)

        // Closing popover mid-`switchSim` (or during `refreshAfterWrite`) must NOT abort post-write overview & new-SIM ledger anchor!
        vm.popoverDidOpen()
        let openSwitchTask = Task { await vm.switchSim(to: .esimCU) }
        try await waitUntil { vm.switchingTargetSim == .esimCU }
        vm.popoverDidClose()
        let switchedWhileClosing = await openSwitchTask.value
        #expect(switchedWhileClosing == true)
        #expect(vm.snapshot?.activeSim == .esimCU)
        #expect(ledger.lastActiveSim == .esimCU)
        #expect(abs(vm.trafficSummary(for: .esimCU).usedGB - 0.0) < 0.001)
    }

    private final class RouterListBox: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String]
        init(_ items: [String]) { self.items = items }
        func get() -> [String] { lock.withLock { items } }
        func set(_ newItems: [String]) { lock.withLock { items = newItems } }
    }

    @Test("Factory default 192.168.0.1 gateway, zero-packet MU3356 auto-discovery, non-MU3356 rejection & manual pin")
    @MainActor
    func gatewayDefaultAndAutoDiscovery() async throws {
        let suiteName = "com.mifibar.tests.gw.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }

        let transport = MockTransport()
        let creds = InMemoryCredentialStore()
        let routerBox = RouterListBox(["192.168.31.1"])

        transport.handler = { req in
            let host = req.url?.host ?? ""
            let q = req.url?.query ?? ""
            if host == "192.168.31.1" {
                // Home router (not MU3356)
                return (200, #"{"model_name":"AX3000"}"#)
            }
            if host == "192.168.8.1" {
                if req.httpMethod == "GET" {
                    if q.contains("cmd=LD") { return (200, #"{"LD":"LD1"}"#) }
                    return (200, #"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","loginfo":"no","login_lock_time":"0","psw_fail_num_str":"5","sim_slot":"12","network_type":"5G","ppp_status":"ipv4_ipv6_connected"}"#)
                } else {
                    return (200, #"{"result":"0"}"#)
                }
            }
            throw URLError(.cannotConnectToHost)
        }

        let monitor = GatewayRouteMonitor(
            routerIPsOverride: { routerBox.get() },
            reachableOverride: { ip in routerBox.get().contains(ip) }
        )
        let client = RouterClient(transport: transport, credentials: creds)
        let ledger = TrafficLedgerStore(defaults: defs, storageKey: "ledger")
        let vm = MiFiViewModel(defaults: defs, credentials: creds, routerClient: client, ledgerStore: ledger, routeMonitor: monitor)
        vm.startMonitoring()

        // 1. Fresh install defaults to factory `192.168.0.1` and stays `isOnTargetNetwork == false` on home Wi-Fi (`192.168.31.1`)
        #expect(vm.gatewayIP == "192.168.0.1")
        #expect(vm.isOnTargetNetwork == false)

        // 2. Non-MU3356 active router (`192.168.31.1`) is rejected; `gatewayIP` remains `192.168.0.1`
        await vm.refreshNow()
        #expect(vm.isOnline == false)
        #expect(vm.gatewayIP == "192.168.0.1")

        // 3. Connecting to an F50 Pro on custom subnet `192.168.8.1` auto-discovers and persists `192.168.8.1`
        routerBox.set(["192.168.8.1"])
        await vm.refreshNow()
        #expect(vm.isOnline == true)
        #expect(vm.gatewayIP == "192.168.8.1")
        #expect(defs.string(forKey: "com.mifibar.pref.gatewayIP") == "192.168.8.1")

        // 4. Saving only password on the current IP does NOT disable future subnet auto-discovery
        let pwdOk = await vm.saveAndTestConnection(gatewayIP: "192.168.8.1", password: "admin")
        #expect(pwdOk == true)
        #expect(defs.bool(forKey: "com.mifibar.pref.gatewayManuallyPinned") == false)

        // 5. Explicit IP change in Settings clears stale old-gateway snapshot on failure and pins `gatewayManuallyPinned`
        let pinFail = await vm.saveAndTestConnection(gatewayIP: "192.168.0.1", password: nil)
        #expect(pinFail == false)
        #expect(vm.gatewayIP == "192.168.0.1")
        #expect(vm.isOnline == false)
        #expect(vm.snapshot == nil)
        #expect(defs.bool(forKey: "com.mifibar.pref.gatewayManuallyPinned") == true)
        await vm.refreshNow()
        #expect(vm.gatewayIP == "192.168.0.1")
    }

    @Test("Launch at Login and Auto-Hide toggles work independently across all 4 combinations")
    @MainActor
    func independentLaunchAtLoginAndAutoHideToggles() {
        let suiteName = "com.mifibar.tests.automode.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }

        let transport = MockTransport()
        let creds = InMemoryCredentialStore()
        let monitor = GatewayRouteMonitor(routerIPsOverride: { ["192.168.0.1"] }, reachableOverride: { $0 == "192.168.0.1" })
        let loginItems = InMemoryLoginItemController(initialStatus: .enabled)
        let client = RouterClient(transport: transport, credentials: creds)
        let ledger = TrafficLedgerStore(defaults: defs, storageKey: "ledger")

        // 1. `(ON, OFF)`: Launch at Login enabled alone does NOT turn on Auto-Hide
        let vmLoginOnly = MiFiViewModel(
            defaults: defs,
            credentials: creds,
            routerClient: client,
            ledgerStore: ledger,
            routeMonitor: monitor,
            loginItems: loginItems
        )
        #expect(vmLoginOnly.launchAtLogin == true)
        #expect(vmLoginOnly.autoHideWhenDisconnected == false)

        // 2. `(OFF, ON)`: Auto-Hide works standalone even when Launch at Login is OFF
        defs.set(true, forKey: "com.mifibar.pref.autoHide")
        loginItems.setStatus(.notRegistered)
        let vm = MiFiViewModel(
            defaults: defs,
            credentials: creds,
            routerClient: client,
            ledgerStore: ledger,
            routeMonitor: monitor,
            loginItems: loginItems
        )
        #expect(vm.launchAtLogin == false)
        #expect(vm.autoHideWhenDisconnected == true)

        // Turning Auto-Hide OFF and back ON does NOT force Launch at Login ON
        vm.setAutoHide(false)
        #expect(vm.autoHideWhenDisconnected == false)
        #expect(vm.launchAtLogin == false)

        vm.setAutoHide(true)
        #expect(vm.autoHideWhenDisconnected == true)
        #expect(vm.launchAtLogin == false)

        // 3. Read-only DMG / AppTranslocation & `.requiresApproval` only affect `launchAtLogin`, never breaking `autoHide`
        loginItems.simulatedTranslocated = true
        let rev0 = vm.launchAtLoginSyncRevision
        #expect(vm.setLaunchAtLogin(true) == false)
        #expect(vm.launchAtLogin == false)
        #expect(vm.autoHideWhenDisconnected == true)
        #expect(vm.launchAtLoginSyncRevision == rev0 + 1)
        loginItems.simulatedTranslocated = false

        loginItems.postRegisterStatus = .requiresApproval
        #expect(vm.setLaunchAtLogin(true) == false)
        #expect(vm.launchAtLogin == false)
        #expect(vm.needsLoginItemApproval == true)
        #expect(vm.autoHideWhenDisconnected == true)
        #expect(vm.launchAtLoginSyncRevision == rev0 + 2)

        // 4. `(ON, ON)` -> turning OFF `launchAtLogin` (or external System Settings removal) keeps `autoHide` intact
        loginItems.setStatus(.notRegistered)
        loginItems.postRegisterStatus = .enabled
        #expect(vm.setLaunchAtLogin(true) == true)
        #expect(vm.launchAtLogin == true)
        #expect(vm.autoHideWhenDisconnected == true)
        #expect(vm.needsLoginItemApproval == false)

        #expect(vm.setLaunchAtLogin(false) == true)
        #expect(vm.launchAtLogin == false)
        #expect(vm.autoHideWhenDisconnected == true)

        #expect(vm.setLaunchAtLogin(true) == true)
        loginItems.setStatus(.notRegistered)
        vm.syncLaunchAtLoginFromSystem()
        #expect(vm.launchAtLogin == false)
        #expect(vm.autoHideWhenDisconnected == true)
        #expect(defs.bool(forKey: "com.mifibar.pref.autoHide") == true)

        // 5. `dismissLoginItemApprovalBanner()` clears warning and unregisters `.requiresApproval` entry
        loginItems.postRegisterStatus = .requiresApproval
        #expect(vm.setLaunchAtLogin(true) == false)
        #expect(vm.needsLoginItemApproval == true)
        #expect(loginItems.status() == .requiresApproval)
        vm.dismissLoginItemApprovalBanner()
        #expect(vm.needsLoginItemApproval == false)
        #expect(loginItems.status() == .notRegistered)

        // 6. `kSMErrorAlreadyRegistered` (code 12) after ad-hoc update self-heals via `unregister()` + `register()`
        loginItems.setStatus(.notRegistered)
        loginItems.postRegisterStatus = .notRegistered
        loginItems.registerError = NSError(domain: "SMAppServiceErrorDomain", code: 12)
        loginItems.clearErrorOnUnregister = true
        #expect(vm.setLaunchAtLogin(true) == true)
        #expect(vm.launchAtLogin == true)
        #expect(loginItems.status() == .enabled)
    }

    @Test("shouldShowStatusItem grace period, single-shot warm bootstrap & spurious network-event filtering")
    @MainActor
    func statusItemVisibilityGraceAndSpuriousRouteFiltering() async throws {
        let suiteName = "com.mifibar.tests.visibility.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }

        let transport = MockTransport()
        let creds = InMemoryCredentialStore()
        let routerBox = RouterListBox(["192.168.0.1"])
        var failOverview = false

        transport.handler = { req in
            if failOverview {
                throw URLError(.cannotConnectToHost)
            }
            let q = req.url?.query ?? ""
            if q.contains("network_information") {
                return (200, #"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","sim_slot":"12","network_type":"5G","ppp_status":"ipv4_ipv6_connected","Nr_bands":"78","Nr_band_widths":"100000","Nr_fcn":"627264","Nr_cell_id":"100","Nr_pci":"88","nr_rsrp":"-85","Nr_snr":"18"}"#)
            }
            return (200, "{}")
        }

        let monitor = GatewayRouteMonitor(
            routerIPsOverride: { routerBox.get() },
            reachableOverride: { ip in routerBox.get().contains(ip) }
        )
        let client = RouterClient(transport: transport, credentials: creds)
        let ledger = TrafficLedgerStore(defaults: defs, storageKey: "ledger")
        let vm = MiFiViewModel(defaults: defs, credentials: creds, routerClient: client, ledgerStore: ledger, routeMonitor: monitor)
        vm.startMonitoring()

        // Connect once to populate snapshot and RRC-Idle cell cache
        await vm.refreshNow()
        #expect(vm.isOnline == true)
        #expect(vm.hasPollFailedInCurrentEpoch == false)

        // Spurious SCDynamicStore callback (e.g. awdl0/utun) with identical router list & reachability is ignored
        monitor.onNetworkChange?()
        try await Task.sleep(nanoseconds: 20_000_000)
        #expect(vm.isOnline == true)
        #expect(vm.isOnTargetNetwork == true)

        // Disconnecting (`routerBox = []`) while popover is open (between 2.5s poll ticks) + closing popover drops `isOnline` to false
        vm.popoverDidOpen()
        try await Task.sleep(nanoseconds: 15_000_000)
        #expect(vm.isOnline == true)
        routerBox.set([])
        monitor.onNetworkChange?()
        try await waitUntil { vm.isOnTargetNetwork == false }
        #expect(vm.isOnline == true)
        vm.popoverDidClose()
        #expect(vm.isOnline == false)

        routerBox.set(["192.168.0.1"])
        monitor.onNetworkChange?()
        try await waitUntil { vm.isOnTargetNetwork == true }
        await vm.refreshNow()
        #expect(vm.isOnline == true)

        // Enable Auto-Hide: visible while on target network; enters 10s grace period on disconnect; turning Auto-Hide OFF cancels grace
        vm.setAutoHide(true)
        #expect(vm.shouldShowStatusItem == true)

        routerBox.set(["192.168.31.1"])
        monitor.onNetworkChange?()
        try await waitUntil { vm.isOnTargetNetwork == false }
        #expect(vm.isOnTargetNetwork == false)
        #expect(vm.shouldShowStatusItem == true) // protected by 10s disconnect grace window

        vm.setAutoHide(false)
        vm.setAutoHide(true)
        #expect(vm.shouldShowStatusItem == false) // grace cancelled, disconnected -> hidden!

        // Reconnecting to `192.168.0.1` shows icon; if `192.168.0.1` fails poll (e.g. non-MU3356 home router),
        // `isInitialBootstrapPending` clears after 1st failed poll and never re-arms on subsequent retries!
        routerBox.set(["192.168.0.1"])
        monitor.onNetworkChange?()
        try await waitUntil { vm.isOnTargetNetwork == true }
        #expect(vm.isOnTargetNetwork == true)
        #expect(vm.shouldShowStatusItem == true)
        #expect(vm.hasPollFailedInCurrentEpoch == false)

        failOverview = true
        vm.popoverDidOpen()
        #expect(vm.isInitialBootstrapPending == true)
        try await waitUntil { vm.isInitialBootstrapPending == false && vm.hasPollFailedInCurrentEpoch == true }
        #expect(vm.isInitialBootstrapPending == false)
        #expect(vm.hasPollFailedInCurrentEpoch == true)

        await vm.refreshNow()
        #expect(vm.isInitialBootstrapPending == false)
        vm.popoverDidClose()
    }

    @Test("Non-B28 MU3356 firmware (e.g. B22 eSIM-only unit) works out of the box for reads and AD-signed writes without manual unlock")
    @MainActor
    func nonBaselineFirmwareWorksOutOfTheBox() async throws {
        let suiteName = "com.mifibar.tests.b22.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }

        let transport = MockTransport()
        let creds = InMemoryCredentialStore(initial: ["192.168.0.1": "admin123"])
        let wa = "F50ProV1.0.0B22"
        let cr = "MU3356V1.0.0B22"
        let rd = "RD_B22_NONCE"
        let expectedAD = ZteCrypto.writeADSignature(waInnerVersion: wa, crVersion: cr, rd: rd)

        transport.handler = { req in
            let q = req.url?.query ?? ""
            if req.httpMethod == "GET" {
                if q.contains("network_information") {
                    return (200, """
                    {
                      "model_name":"MU3356","wa_inner_version":"\(wa)","cr_version":"\(cr)",
                      "is_support_psim":"0","is_support_esim_ct":"1","is_support_esim_cu":"1",
                      "sim_slot":"1","network_type":"5G","ppp_status":"ipv4_ipv6_connected"
                    }
                    """)
                }
                if q.contains("model_name") {
                    return (200, #"{"model_name":"MU3356","wa_inner_version":"\#(wa)","cr_version":"\#(cr)","loginfo":"ok","login_lock_time":"0","psw_fail_num_str":"5"}"#)
                }
                if q.contains("cmd=RD") {
                    return (200, #"{"RD":"\#(rd)"}"#)
                }
            } else if req.httpMethod == "POST" {
                let body = req.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                if body.contains("goformId=EDIT_HOSTNAME") && body.contains("AD=\(expectedAD)") {
                    return (200, #"{"result":"success"}"#)
                }
                return (200, #"{"result":"failure"}"#)
            }
            return (200, "{}")
        }

        let client = RouterClient(transport: transport, credentials: creds)
        let ledger = TrafficLedgerStore(defaults: defs, storageKey: "ledger")
        let monitor = GatewayRouteMonitor(routerIPsOverride: { ["192.168.0.1"] }, reachableOverride: { _ in true })
        let vm = MiFiViewModel(defaults: defs, credentials: creds, routerClient: client, ledgerStore: ledger, routeMonitor: monitor)

        // Fresh install before any local ledger record exists hides `lastOfflineTrafficHint` instead of showing bogus SIM2 0.00 GB
        #expect(vm.lastOfflineTrafficHint == "")

        // Unactivated modem poll (`modem_init_complete` not reached yet) still resolves eSIM-only slots without leaking `.sim2`
        await vm.refreshNow()
        #expect(vm.isOnline == true)
        #expect(vm.isWriteLocked == false)
        #expect(vm.supportedCards == [.esimCT, .esimCU])
        #expect(vm.preferredQuotaSim == .esimCT)
        #expect(vm.trafficSummary(for: nil).cardLabel == "电信 eSIM")
        #expect(vm.lastOfflineTrafficHint == "")

        // Once user calibrates or records usage on a supported eSIM, offline hint reflects that exact card
        vm.calibrateLocalUsage(for: .esimCU, usedGB: 3.25)
        #expect(vm.trafficSummary(for: .esimCU).cycleUsedLabel == "本月已用")
        #expect(vm.toastText == "已将 联通 eSIM 本月已用校准为 3.25 GB")
        #expect(vm.lastOfflineTrafficHint == "上次本地记录：本月已用 3.25 GB（联通 eSIM）")

        // When `resetDay != 1`, cycle wording automatically switches to `本账期已用` to avoid confusion with natural-month totals
        vm.saveLocalQuota(for: .esimCU, quotaGB: 100, resetDay: 15)
        vm.calibrateLocalUsage(for: .esimCU, usedGB: 5.50)
        #expect(vm.trafficSummary(for: .esimCU).cycleUsedLabel == "本账期已用")
        #expect(vm.toastText == "已将 联通 eSIM 本账期已用校准为 5.50 GB")
        #expect(vm.lastOfflineTrafficHint == "上次本地记录：本账期已用 5.50 GB（联通 eSIM）")

        let dev = ConnectedDevice(
            id: "02:00:5e:10:00:08",
            displayMac: "02:00:5E:10:00:08",
            wireMac: "02:00:5e:10:00:08",
            name: "iPad",
            ip: "192.168.0.22",
            isSelf: false
        )
        let renamed = await vm.renameDevice(dev, to: "My iPad")
        #expect(renamed == true)
        #expect(vm.toastText == "已重命名为「My iPad」")
    }

    @Test("Closing popover mid-poll cancels URLSession cleanly without poisoning isOnline or hasPollFailedInCurrentEpoch")
    @MainActor
    func closingPopoverMidPollPreservesOnlineStatusItemState() async throws {
        let suiteName = "com.mifibar.tests.cancelpoll.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }

        final class SlowOnSecondOverviewTransport: RouterHTTPTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var overviewCalls = 0
            private var secondOverviewCancelled = false

            func readOverviewCalls() -> Int {
                lock.withLock { overviewCalls }
            }

            func didCancelSecondOverview() -> Bool {
                lock.withLock { secondOverviewCancelled }
            }

            func send(_ request: URLRequest, isWrite: Bool) async throws -> (Data, HTTPURLResponse) {
                let q = request.url?.query ?? ""
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                if q.contains("model_name") && q.contains("multi_data=1") {
                    let callNum: Int = {
                        lock.lock(); defer { lock.unlock() }
                        overviewCalls += 1
                        return overviewCalls
                    }()
                    if callNum >= 2 {
                        do {
                            try await Task.sleep(nanoseconds: 5_000_000_000)
                        } catch {
                            lock.withLock { secondOverviewCancelled = true }
                            throw URLError(.cancelled)
                        }
                    }
                    let json = #"{"model_name":"MU3356","network_type":"5G","ppp_status":"ipv4_connected","network_signalbar":"4","Nr_bands":"1","mc_modem_main_state":"modem_init_complete"}"#
                    return (Data(json.utf8), resp)
                }
                return (Data("{}".utf8), resp)
            }

            func resetCookies() {}
        }

        let transport = SlowOnSecondOverviewTransport()
        let creds = InMemoryCredentialStore()
        let client = RouterClient(transport: transport, credentials: creds)
        let ledger = TrafficLedgerStore(defaults: defs, storageKey: "ledger")
        let monitor = GatewayRouteMonitor(routerIPsOverride: { ["192.168.8.1"] }, reachableOverride: { $0 == "192.168.8.1" })
        defs.set("192.168.8.1", forKey: "com.mifibar.pref.gatewayIP")
        let vm = MiFiViewModel(defaults: defs, credentials: creds, routerClient: client, ledgerStore: ledger, routeMonitor: monitor)
        vm.startMonitoring()

        // First poll establishes online state (`4` signal bars)
        await vm.refreshNow()
        #expect(vm.isOnline == true)
        #expect(vm.hasPollFailedInCurrentEpoch == false)

        // Opening popover starts background poll #2 (which hangs in flight); closing popover cancels it via URLError(.cancelled)
        vm.popoverDidOpen()
        try await waitUntil { transport.readOverviewCalls() >= 2 }
        vm.popoverDidClose()
        try await waitUntil { transport.didCancelSecondOverview() }
        await Task.yield()

        // Menu bar icon must remain online (never poisoned to offline gray by panel-close cancellation!)
        #expect(vm.isOnline == true)
        #expect(vm.hasPollFailedInCurrentEpoch == false)
        #expect(vm.isOnTargetNetwork == true)
    }

    @Test("Batch SMS cleanup selects oldest 20 non-unread messages, skips unread, and posts single semicolon-joined DELETE_SMS")
    @MainActor
    func batchSmsCleanupOldest20AndAllRead() async throws {
        let suiteName = "com.mifibar.tests.batchsms.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }
        defs.set("192.168.8.1", forKey: "com.mifibar.pref.gatewayIP")

        let creds = InMemoryCredentialStore(initial: ["192.168.8.1": "admin"])
        let wa = "F50ProV1.0.0B28"
        let cr = "MU3356V1.0.0B28"
        let rd = "a1b2c3d4"
        let expectedAD = ZteCrypto.writeADSignature(waInnerVersion: wa, crVersion: cr, rd: rd)

        final class DeletedMsgIdCapture: @unchecked Sendable {
            private let lock = NSLock()
            private var lastMsgId: String = ""
            private var lastMarkedReadMsgId: String = ""
            private var deletedSet: Set<String> = []
            private var markedReadSet: Set<String> = []

            func record(_ rawMsgId: String) {
                lock.lock(); defer { lock.unlock() }
                lastMsgId = rawMsgId
                let ids = rawMsgId.split(separator: ";").map(String.init)
                deletedSet.formUnion(ids)
            }
            func recordMarkedRead(_ rawMsgId: String) {
                lock.lock(); defer { lock.unlock() }
                lastMarkedReadMsgId = rawMsgId
                let ids = rawMsgId.split(separator: ";").map(String.init)
                markedReadSet.formUnion(ids)
            }
            func getLastMsgId() -> String {
                lock.lock(); defer { lock.unlock() }
                return lastMsgId
            }
            func getLastMarkedReadMsgId() -> String {
                lock.lock(); defer { lock.unlock() }
                return lastMarkedReadMsgId
            }
            func isDeleted(_ id: String) -> Bool {
                lock.lock(); defer { lock.unlock() }
                return deletedSet.contains(id)
            }
            func isMarkedRead(_ id: String) -> Bool {
                lock.lock(); defer { lock.unlock() }
                return markedReadSet.contains(id)
            }
            func deletedCount() -> Int {
                lock.lock(); defer { lock.unlock() }
                return deletedSet.count
            }
        }
        let capture = DeletedMsgIdCapture()

        let transport = MockTransport()
        transport.handler = { req in
            let q = req.url?.query ?? ""
            if req.httpMethod == "GET" {
                if q.contains("loginfo") {
                    return (200, #"{"model_name":"MU3356","wa_inner_version":"\#(wa)","cr_version":"\#(cr)","loginfo":"ok","login_lock_time":"0","psw_fail_num_str":"5"}"#)
                }
                if q.contains("model_name") && q.contains("multi_data=1") {
                    return (200, #"{"model_name":"MU3356","wa_inner_version":"\#(wa)","cr_version":"\#(cr)","network_type":"5G","ppp_status":"ipv4_connected","sms_unread_num":2,"mc_modem_main_state":"modem_init_complete"}"#)
                }
                if q.contains("cmd=sms_data_total") {
                    // 25 read/sent messages (IDs 1..25) + 2 unread messages (IDs 26, 27, plus an old unread ID 3!)
                    var entries: [String] = []
                    for id in 1...27 {
                        if capture.isDeleted("\(id)") { continue }
                        let isInitiallyUnread = (id == 3 || id == 27)
                        let tag = (isInitiallyUnread && !capture.isMarkedRead("\(id)")) ? 1 : (id % 5 == 0 ? 2 : 0)
                        let hexBody = SmsComposerHelper.encodeUnicodeHex("Msg-\(id)")
                        entries.append(#"{"id":"\#(id)","number":"10001","content":"\#(hexBody)","date":"26,12,01,12,00,00,+32","tag":"\#(tag)"}"#)
                    }
                    return (200, #"{"messages":[\#(entries.joined(separator: ","))]}"#)
                }
                if q.contains("cmd=sms_capacity_info") {
                    let rem = 27 - capture.deletedCount()
                    return (200, #"{"sms_nv_total":150,"sms_nv_rev_total":\#(rem),"sms_nv_send_total":0,"sms_nv_draftbox_total":0}"#)
                }
                if q.contains("cmd=RD") {
                    return (200, #"{"RD":"\#(rd)"}"#)
                }
                if q.contains("cmd=sms_cmd_status_info") {
                    return (200, #"{"sms_cmd_status_result":"3"}"#)
                }
            } else if req.httpMethod == "POST" {
                let body = req.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                if body.contains("goformId=DELETE_SMS") && body.contains("AD=\(expectedAD)") {
                    if let comp = URLComponents(string: "http://localhost?\(body)"),
                       let msgId = comp.queryItems?.first(where: { $0.name == "msg_id" })?.value {
                        capture.record(msgId)
                        return (200, #"{"result":"success"}"#)
                    }
                }
                if body.contains("goformId=SET_MSG_READ") && body.contains("AD=\(expectedAD)") && body.contains("tag=0") {
                    if let comp = URLComponents(string: "http://localhost?\(body)"),
                       let msgId = comp.queryItems?.first(where: { $0.name == "msg_id" })?.value {
                        capture.recordMarkedRead(msgId)
                        return (200, #"{"result":"success"}"#)
                    }
                }
                return (200, #"{"result":"failure"}"#)
            }
            return (200, "{}")
        }

        let client = RouterClient(transport: transport, credentials: creds, pollSleepNs: 1_000_000)
        let ledger = TrafficLedgerStore(defaults: defs, storageKey: "ledger")
        let monitor = GatewayRouteMonitor(routerIPsOverride: { ["192.168.8.1"] }, reachableOverride: { _ in true })
        let vm = MiFiViewModel(defaults: defs, credentials: creds, routerClient: client, ledgerStore: ledger, routeMonitor: monitor)

        await vm.refreshNow()
        #expect(vm.smsItems.count == 27)
        #expect(vm.smsUsedCount == 27)
        #expect(vm.smsTotalCapacity == 150)
        #expect(vm.nonUnreadSmsItems.count == 25)

        // Oldest 20 non-unread must skip unread ID 3 and pick the 20 oldest read/sent IDs (1,2,4..21)!
        let oldest20 = vm.oldestNonUnreadSmsItems(limit: 20)
        #expect(oldest20.count == 20)
        #expect(!oldest20.contains(where: { $0.id == "3" || $0.id == "27" }))
        #expect(oldest20.contains(where: { $0.id == "1" }))
        #expect(oldest20.contains(where: { $0.id == "21" }))
        #expect(!oldest20.contains(where: { $0.id == "22" }))

        let ok = await vm.deleteSmsBatch(oldest20)
        #expect(ok == true)
        #expect(capture.getLastMsgId().hasSuffix(";"))
        #expect(vm.smsItems.count == 7)
        #expect(vm.smsUsedCount == 7)
        // Both unread messages (ID 3 and ID 27) + newest 5 read messages (22..26) remain intact
        let remainingUnreadIds = vm.smsItems.filter { $0.tag == SmsTag.unread }.map { $0.id }.sorted()
        #expect(remainingUnreadIds == ["27", "3"])

        // Direct guard inside `deleteSmsBatch`: passing unread items directly must also skip unread messages
        let unreadOnly = vm.smsItems.filter { $0.tag == SmsTag.unread }
        #expect(unreadOnly.count == 2)
        let skippedUnreadOk = await vm.deleteSmsBatch(unreadOnly)
        #expect(skippedUnreadOk == true)
        #expect(vm.smsItems.count == 7)

        // Batch mark-all-read marks both remaining unread messages as read in a single SET_MSG_READ request
        let markedOk = await vm.markAllSmsRead()
        #expect(markedOk == true)
        #expect(capture.getLastMarkedReadMsgId() == "27;3;")
        #expect(vm.unreadSmsItems.isEmpty)
        #expect(vm.snapshot?.unreadSmsCount == 0)

        // Uninitialized empty-string / zero SMS capacity payloads fall back safely without 0/1 false full alerts
        #expect(TelemetryParser.parseSmsCapacity(data: Data(#"{}"#.utf8)) == nil)
        #expect(TelemetryParser.parseSmsCapacity(data: Data(#"{"sms_nv_total":"","sms_nv_rev_total":""}"#.utf8)) == nil)
        let zeroTotalCap = TelemetryParser.parseSmsCapacity(data: Data(#"{"sms_nv_total":"0","sms_nv_rev_total":"0","sms_nv_send_total":"0"}"#.utf8))
        #expect(zeroTotalCap?.used == 0)
        #expect(zeroTotalCap?.total == 150)

        // Local quota rounds to 0.1 GB so stored value always matches 1-decimal display
        vm.saveLocalQuota(for: .sim1, quotaGB: 12.25, resetDay: 1)
        #expect(abs(vm.trafficSummary(for: .sim1).quotaGB - 12.3) < 0.0001)
    }

    // MARK: - 14. In-App Self-Updater (SemVer, Multi-Source Failover, SHA-256 Gate & Write-Lock Guard)

    @Test("SemanticVersion normalizes v-prefix and trailing zeros while rejecting prereleases")
    func semanticVersionComparisonAndPrereleaseRejection() {
        #expect(SemanticVersion("v1.0.1") == SemanticVersion("1.0.1"))
        #expect(SemanticVersion("1.1") == SemanticVersion("1.1.0"))
        #expect(SemanticVersion("1.0.2")! > SemanticVersion("1.0.1")!)
        #expect(SemanticVersion("1.1.0")! > SemanticVersion("1.0.9")!)
        #expect(SemanticVersion("2.0.0")! > SemanticVersion("1.99.99")!)
        #expect(SemanticVersion("v1.1.0-beta.1") == nil)
        #expect(SemanticVersion("1.0.0+build2") == nil)
        #expect(SemanticVersion("") == nil)
        #expect(SemanticVersion("1..0") == nil)
    }

    @Test("AppUpdater handles multi-source fallback, SHA-256 mismatch rejection, read-only fallback, and write-lock guard")
    @MainActor
    func appUpdaterFallbackChecksumAndWriteLock() async throws {
        final class MockUpdaterTransport: UpdaterHTTPTransport, @unchecked Sendable {
            private let lock = NSLock()
            var getHandler: ((URL) throws -> (Int, Data))?
            var downloadHandler: ((URL, URL) throws -> Int)?

            func getData(from url: URL, accept: String?) async throws -> (Data, HTTPURLResponse) {
                let handler = lock.withLock { getHandler }
                guard let handler else { throw AppUpdateError.networkFailed("unconfigured") }
                let (code, data) = try handler(url)
                let resp = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (data, resp)
            }

            func downloadFile(
                from url: URL,
                to destinationURL: URL,
                onProgress: @escaping @Sendable (Double) -> Void
            ) async throws -> HTTPURLResponse {
                let handler = lock.withLock { downloadHandler }
                guard let handler else { throw AppUpdateError.networkFailed("unconfigured") }
                onProgress(0.5)
                let code = try handler(url, destinationURL)
                onProgress(1.0)
                return HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: nil)!
            }
        }

        final class MockUpdateEnvironment: UpdateEnvironmentProviding, @unchecked Sendable {
            let currentVersion: String
            let currentBundleID: String = "com.mifibar.app"
            let currentBundleURL: URL = URL(fileURLWithPath: "/Applications/MiFiBar.app")
            var writable: Bool = true
            private(set) var launchedStagingDirs: [URL] = []
            private(set) var terminateCalledCount: Int = 0

            init(currentVersion: String = "1.0.1") {
                self.currentVersion = currentVersion
            }

            var canUpdateInPlace: Bool { writable }

            @MainActor
            func terminateCurrentApp() {
                terminateCalledCount += 1
            }

            func launchDetachedSwapAndRelaunch(stagedAppURL: URL, targetAppURL: URL, stagingDirectory: URL) throws {
                launchedStagingDirs.append(stagingDirectory)
                // Clean up staging directory immediately in test since no shell process runs
                try? FileManager.default.removeItem(at: stagingDirectory)
            }
        }

        struct MockPackageVerifier: BundlePackageVerifying {
            func unpackAndVerify(
                zipURL: URL,
                stagingDirectory: URL,
                expectedBundleID: String,
                expectedVersion: String
            ) throws -> URL {
                let appDir = stagingDirectory.appendingPathComponent("unpacked/MiFiBar.app", isDirectory: true)
                try FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
                return appDir
            }
        }

        let validZipBytes = Data("MIFIBAR-FAKE-UNIVERSAL-ZIP-BINARY-V102".utf8)
        let validShaHex = SHA256.hash(data: validZipBytes).map { String(format: "%02x", $0) }.joined()
        let wrongShaHex = String(repeating: "a", count: 64)

        let updTransport = MockUpdaterTransport()
        let env = MockUpdateEnvironment(currentVersion: "1.0.1")
        let primaryGitHub = GitHubReleaseSource(owner: "xxooioo", repo: "MiFiBar")
        let backupMirror = StaticManifestUpdateSource(
            name: "BackupMirror",
            manifestURL: URL(string: "https://mirror.example.com/mifibar/latest.json")!
        )

        // 1. Same version returns `.upToDate("1.0.1")`
        updTransport.getHandler = { url in
            if url.host == "api.github.com" {
                let json = """
                {
                  "tag_name": "v1.0.1",
                  "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.0.1",
                  "body": "Notes",
                  "assets": [{
                    "name": "MiFiBar-v1.0.1-macOS-universal.zip",
                    "size": \(validZipBytes.count),
                    "digest": "sha256:\(validShaHex)",
                    "browser_download_url": "https://github.com/xxooioo/MiFiBar/releases/download/v1.0.1/MiFiBar.zip"
                  }]
                }
                """
                return (200, Data(json.utf8))
            }
            throw AppUpdateError.networkFailed("unreachable")
        }

        let suiteName = "com.mifibar.tests.updater.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }

        let updater = AppUpdater(
            sources: [primaryGitHub, backupMirror],
            transport: updTransport,
            verifier: MockPackageVerifier(),
            environment: env
        )
        let vm = MiFiViewModel(
            defaults: defs,
            credentials: InMemoryCredentialStore(),
            routerClient: RouterClient(transport: MockTransport(), credentials: InMemoryCredentialStore()),
            ledgerStore: TrafficLedgerStore(defaults: defs, storageKey: "ledger"),
            routeMonitor: GatewayRouteMonitor(routerIPsOverride: { [] }, reachableOverride: { _ in false }),
            appUpdater: updater
        )

        await vm.checkForUpdates()
        #expect(vm.updateState == .upToDate(checkedVersion: "1.0.1"))

        // 2. Primary GitHub check fails -> automatically falls back to `BackupMirror` and finds v1.0.2
        updTransport.getHandler = { url in
            if url.host == "api.github.com" {
                throw AppUpdateError.networkFailed("GitHub timeout")
            }
            let manifest = """
            {
              "tag_name": "v1.0.2",
              "release_notes": "1. 新增应用内一键更新\\nFull Changelog: https://example.com",
              "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.0.2",
              "zip_url": "https://mirror.example.com/mifibar/MiFiBar-v1.0.2.zip",
              "sha256": "\(wrongShaHex)",
              "size": \(validZipBytes.count)
            }
            """
            return (200, Data(manifest.utf8))
        }

        await vm.checkForUpdates()
        guard case .available(let badHashRelease) = vm.updateState else {
            Issue.record("Expected .available(v1.0.2), got \(vm.updateState)")
            return
        }
        #expect(badHashRelease.version == "1.0.2")
        #expect(!badHashRelease.releaseNotes.contains("Full Changelog"))

        // 3. `isWriteLocked` blocks installation without losing `.available` state
        vm.isWriteBusy = true
        await vm.installAvailableUpdate()
        #expect(vm.updateState == .available(badHashRelease))
        #expect(vm.toastText?.contains("正在执行") == true)
        vm.isWriteBusy = false

        // 4. Read-only bundle location (`canUpdateInPlace == false`) degrades cleanly with `fallbackRelease` intact
        env.writable = false
        await vm.installAvailableUpdate()
        if case .failed(_, let fallback) = vm.updateState {
            #expect(fallback?.version == "1.0.2")
        } else {
            Issue.record("Expected .failed on non-writable bundle")
        }
        env.writable = true

        // 5. SHA-256 mismatch strictly aborts before swap/terminate
        updTransport.downloadHandler = { _, dest in
            try validZipBytes.write(to: dest)
            return 200
        }
        await vm.installAvailableUpdate()
        if case .failed(let errMsg, let fallback) = vm.updateState {
            #expect(errMsg.contains("SHA-256"))
            #expect(fallback?.version == "1.0.2")
        } else {
            Issue.record("Expected SHA-256 mismatch failure")
        }
        #expect(env.launchedStagingDirs.isEmpty)
        #expect(env.terminateCalledCount == 0)

        // 6. Primary GitHub check succeeds, primary `.zip` download fails -> lazily falls back to `BackupMirror` `.zip`, passes SHA-256 & installs!
        updTransport.getHandler = { url in
            if url.host == "api.github.com" {
                let json = """
                {
                  "tag_name": "v1.0.2",
                  "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.0.2",
                  "body": "Update notes",
                  "assets": [
                    {
                      "name": "MiFiBar-v1.0.2-macOS-universal.dmg",
                      "size": 2400000,
                      "browser_download_url": "https://objects.githubusercontent.com/MiFiBar-v1.0.2.dmg"
                    },
                    {
                      "name": "MiFiBar-v1.0.2-macOS-universal.zip",
                      "size": \(validZipBytes.count),
                      "digest": "sha256:\(validShaHex)",
                      "browser_download_url": "https://objects.githubusercontent.com/MiFiBar-v1.0.2.zip"
                    },
                    {
                      "name": "MiFiBar-v1.0.2-macOS-universal.zip.sha256",
                      "size": 102,
                      "browser_download_url": "https://objects.githubusercontent.com/MiFiBar-v1.0.2.zip.sha256"
                    }
                  ]
                }
                """
                return (200, Data(json.utf8))
            }
            let manifest = """
            {
              "tag_name": "v1.0.2",
              "release_notes": "Update notes",
              "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.0.2",
              "zip_url": "https://mirror.example.com/mifibar/MiFiBar-v1.0.2.zip",
              "sha256": "\(validShaHex)",
              "size": \(validZipBytes.count)
            }
            """
            return (200, Data(manifest.utf8))
        }
        updTransport.downloadHandler = { url, dest in
            if url.host == "objects.githubusercontent.com" {
                throw AppUpdateError.networkFailed("CDN blocked")
            }
            try validZipBytes.write(to: dest)
            return 200
        }

        await vm.checkForUpdates()
        await vm.installAvailableUpdate()
        #expect(env.launchedStagingDirs.count == 1)
        #expect(env.terminateCalledCount == 1)
    }

    @Test("Auto-check updates defaults to OFF, checks once per app launch + every 24 hours, ignores offline errors, and lights gear badge")
    @MainActor
    func autoCheckUpdatesLaunchAnd24HourThrottleSilentFailureAndBadgePromotion() async throws {
        final class CountingFeedTransport: UpdaterHTTPTransport, @unchecked Sendable {
            private let lock = NSLock()
            private(set) var requestCount: Int = 0
            var mode: Mode = .offline

            enum Mode {
                case offline
                case upToDate
                case available(tag: String)
            }

            func getData(from url: URL, accept: String?) async throws -> (Data, HTTPURLResponse) {
                let currentMode: Mode = lock.withLock {
                    requestCount += 1
                    return mode
                }
                switch currentMode {
                case .offline:
                    throw AppUpdateError.networkFailed("offline")
                case .upToDate:
                    let json = """
                    {
                      "tag_name": "v1.0.3",
                      "release_notes": "",
                      "html_url": "https://cnb.cool/xxooioo/MiFiBar/-/releases/tag/v1.0.3",
                      "zip_url": "https://cnb.cool/xxooioo/MiFiBar/-/git/raw/releases/MiFiBar-macOS-universal.zip",
                      "sha256": "\(String(repeating: "b", count: 64))",
                      "size": 100
                    }
                    """
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                    return (Data(json.utf8), resp)
                case .available(let tag):
                    let json = """
                    {
                      "tag_name": "\(tag)",
                      "release_notes": "New release",
                      "html_url": "https://cnb.cool/xxooioo/MiFiBar/-/releases/tag/\(tag)",
                      "zip_url": "https://cnb.cool/xxooioo/MiFiBar/-/git/raw/releases/MiFiBar-macOS-universal.zip",
                      "sha256": "\(String(repeating: "b", count: 64))",
                      "size": 100
                    }
                    """
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                    return (Data(json.utf8), resp)
                }
            }

            func downloadFile(
                from url: URL,
                to destinationURL: URL,
                onProgress: @escaping @Sendable (Double) -> Void
            ) async throws -> HTTPURLResponse {
                throw AppUpdateError.networkFailed("unused")
            }
        }

        struct FixedEnv: UpdateEnvironmentProviding {
            let currentVersion: String = "1.0.3"
            let currentBundleID: String = "com.mifibar.app"
            let currentBundleURL: URL = URL(fileURLWithPath: "/Volumes/MiFiBar/MiFiBar.app")
            let canUpdateInPlace: Bool = false
            @MainActor func terminateCurrentApp() {}
            func launchDetachedSwapAndRelaunch(stagedAppURL: URL, targetAppURL: URL, stagingDirectory: URL) throws {}
        }

        final class ClockBox: @unchecked Sendable {
            private let lock = NSLock()
            private var now: Date
            init(_ start: Date) { self.now = start }
            func get() -> Date { lock.withLock { now } }
            func advance(_ sec: TimeInterval) { lock.withLock { now = now.addingTimeInterval(sec) } }
        }

        let suiteName = "com.mifibar.tests.autoupdate.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }

        let clock = ClockBox(Date(timeIntervalSince1970: 1_800_000_000))
        let feedTransport = CountingFeedTransport()
        let source = StaticManifestUpdateSource(
            name: "CNB",
            manifestURL: URL(string: "https://cnb.cool/xxooioo/MiFiBar/-/git/raw/releases/latest.json")!
        )
        let updater = AppUpdater(sources: [source], transport: feedTransport, environment: FixedEnv())

        let vm = MiFiViewModel(
            defaults: defs,
            credentials: InMemoryCredentialStore(),
            routerClient: RouterClient(transport: MockTransport(), credentials: InMemoryCredentialStore()),
            ledgerStore: TrafficLedgerStore(defaults: defs, storageKey: "ledger"),
            routeMonitor: GatewayRouteMonitor(routerIPsOverride: { [] }, reachableOverride: { _ in false }),
            appUpdater: updater,
            nowProvider: { clock.get() }
        )

        // 1. Default OFF: opening popover triggers 0 update checks
        #expect(vm.autoCheckUpdates == false)
        #expect(vm.hasAvailableUpdateBadge == false)
        vm.popoverDidOpen()
        try await Task.sleep(nanoseconds: 25_000_000)
        vm.popoverDidClose()
        #expect(feedTransport.requestCount == 0)

        // 2. Flipping ON while offline fails silently (stays `.idle`, never shows error state or toast)
        feedTransport.mode = .offline
        vm.setAutoCheckUpdates(true)
        #expect(vm.autoCheckUpdates == true)
        #expect(defs.bool(forKey: "com.mifibar.pref.autoCheckUpdates") == true)
        try await waitUntil { feedTransport.requestCount == 1 && !vm.isAutoUpdateCheckInFlight }
        #expect(feedTransport.requestCount == 1)
        #expect(vm.updateState == .idle)
        #expect(vm.toastText == nil)

        // 3. Coming online (> 60s after silent failure) and opening popover records 24h timestamp while staying `.idle` when up-to-date
        clock.advance(65)
        feedTransport.mode = .upToDate
        vm.popoverDidOpen()
        try await waitUntil { feedTransport.requestCount == 2 && !vm.isAutoUpdateCheckInFlight }
        vm.popoverDidClose()
        #expect(feedTransport.requestCount == 2)
        #expect(vm.updateState == .idle)
        #expect(vm.hasAvailableUpdateBadge == false)

        // 4. Within 24h window in the SAME app process (12h and 23h 59m later): opening popover makes 0 network requests
        clock.advance(12 * 3600)
        feedTransport.mode = .available(tag: "v1.0.4")
        vm.popoverDidOpen()
        try await Task.sleep(nanoseconds: 25_000_000)
        vm.popoverDidClose()
        #expect(feedTransport.requestCount == 2)
        #expect(vm.hasAvailableUpdateBadge == false)

        clock.advance(12 * 3600 - 60)
        vm.popoverDidOpen()
        try await Task.sleep(nanoseconds: 25_000_000)
        vm.popoverDidClose()
        #expect(feedTransport.requestCount == 2)
        #expect(vm.hasAvailableUpdateBadge == false)

        // 5. Once >= 24h has elapsed in the same process: silent check discovers v1.0.4 and lights gear badge
        clock.advance(120)
        vm.popoverDidOpen()
        try await waitUntil { feedTransport.requestCount == 3 && !vm.isAutoUpdateCheckInFlight && vm.hasAvailableUpdateBadge }
        vm.popoverDidClose()
        #expect(feedTransport.requestCount == 3)
        #expect(vm.hasAvailableUpdateBadge == true)

        // 5b. Launching a NEW app process (`vmRelaunch.startMonitoring()`) only 30 minutes later (< 24h!) still checks once on launch,
        //     and subsequent `popoverDidOpen()` in that new process stays throttled for 24h.
        clock.advance(30 * 60)
        feedTransport.mode = .upToDate
        let vmRelaunch = MiFiViewModel(
            defaults: defs,
            credentials: InMemoryCredentialStore(),
            routerClient: RouterClient(transport: MockTransport(), credentials: InMemoryCredentialStore()),
            ledgerStore: TrafficLedgerStore(defaults: defs, storageKey: "ledger"),
            routeMonitor: GatewayRouteMonitor(routerIPsOverride: { [] }, reachableOverride: { _ in false }),
            appUpdater: AppUpdater(sources: [source], transport: feedTransport, environment: FixedEnv()),
            nowProvider: { clock.get() }
        )
        #expect(vmRelaunch.autoCheckUpdates == true)
        vmRelaunch.startMonitoring()
        try await waitUntil { feedTransport.requestCount == 4 && !vmRelaunch.isAutoUpdateCheckInFlight }
        #expect(feedTransport.requestCount == 4)
        clock.advance(3600)
        vmRelaunch.popoverDidOpen()
        try await Task.sleep(nanoseconds: 25_000_000)
        vmRelaunch.popoverDidClose()
        #expect(feedTransport.requestCount == 4)
        vmRelaunch.setAutoCheckUpdates(false)

        // 6. Failed install on a discovered update keeps `hasAvailableUpdateBadge == true`
        await vm.installAvailableUpdate()
        #expect(vm.hasAvailableUpdateBadge == true)

        vm.setAutoCheckUpdates(false)
        #expect(vm.autoCheckUpdates == false)

        // 7. GitHubReleaseSource prefers `macOS` `.zip` asset in multi-platform releases
        struct MultiPlatformGitHubTransport: UpdaterHTTPTransport {
            func getData(from url: URL, accept: String?) async throws -> (Data, HTTPURLResponse) {
                let json = """
                {
                  "tag_name": "v1.1.0",
                  "body": "Dual platform release",
                  "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.1.0",
                  "draft": false,
                  "prerelease": false,
                  "assets": [
                    {"name": "MiFiBar-Windows-x64.zip", "size": 3000000, "digest": "sha256:\(String(repeating: "1", count: 64))", "browser_download_url": "https://example.com/win.zip"},
                    {"name": "MiFiBar-macOS-universal.zip", "size": 2000000, "digest": "sha256:\(String(repeating: "2", count: 64))", "browser_download_url": "https://example.com/mac.zip"}
                  ]
                }
                """
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data(json.utf8), resp)
            }
            func downloadFile(from url: URL, to destinationURL: URL, onProgress: @escaping @Sendable (Double) -> Void) async throws -> HTTPURLResponse {
                throw AppUpdateError.networkFailed("unused")
            }
        }
        let multiRel = try await GitHubReleaseSource().fetchLatestRelease(using: MultiPlatformGitHubTransport())
        #expect(multiRel.zipDownloadURLs == [URL(string: "https://example.com/mac.zip")!])
        #expect(multiRel.inlineSHA256Hex == String(repeating: "2", count: 64))
    }

    // MARK: - 9. Regression Tests for Ledger Edge Cases, Strict ACL, Single-Flight Poll & Write-Lock

    @Test("Ledger cross-month quota edit on inactive card, missing-bytes reset reanchor, and pre-configured eSIM first connect")
    @MainActor
    func ledgerEdgeCasesRegression() async throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let giB: UInt64 = 1_073_741_824

        // Case 1: Inactive card used 8 GiB last month; editing quota in new month must stay 0 GiB (never resurrect 8 GiB)
        do {
            let suite = "com.mifibar.tests.crossMonthQuota.\(UUID().uuidString)"
            let defs = UserDefaults(suiteName: suite)!
            defer { defs.removePersistentDomain(forName: suite) }

            let nov15 = cal.date(from: DateComponents(year: 2026, month: 11, day: 15, hour: 10))!
            let dec2 = cal.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 10))!
            let store = TrafficLedgerStore(defaults: defs, storageKey: "ledger", calendar: cal)

            store.ingestReading(
                sim: .sim1, iccid: "89860100000000000111", modemMainState: "modem_init_complete",
                isSwitchingSim: false, rxBytes: 8 * giB, txBytes: 0, monthlyTimeSeconds: 1000, now: nov15
            )
            #expect(abs(store.summary(for: .sim1, now: dec2).usedGB - 0.0) < 0.001)

            store.saveQuota(for: .sim1, quotaGB: 100, resetDay: 1, now: dec2)
            #expect(abs(store.summary(for: .sim1, now: dec2).usedGB - 0.0) < 0.001)
            #expect(store.summary(for: .sim1, now: dec2).quotaGB == 100)
        }

        // Case 2: Pre-configuring quota on built-in eSIM before first-ever connection imports router's initial 8 GiB (matching physical SIM)
        do {
            let suite = "com.mifibar.tests.preconfigEsim.\(UUID().uuidString)"
            let defs = UserDefaults(suiteName: suite)!
            defer { defs.removePersistentDomain(forName: suite) }

            let dec2 = cal.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 10))!
            let store = TrafficLedgerStore(defaults: defs, storageKey: "ledger", calendar: cal)

            store.saveQuota(for: .esimCT, quotaGB: 200, resetDay: 1, now: dec2)
            store.ingestReading(
                sim: .esimCT, iccid: "", modemMainState: "modem_init_complete",
                isSwitchingSim: false, rxBytes: 8 * giB, txBytes: 0, monthlyTimeSeconds: 500, now: dec2
            )
            #expect(abs(store.summary(for: .esimCT, now: dec2).usedGB - 8.0) < 0.001)
            #expect(store.summary(for: .esimCT, now: dec2).quotaGB == 200)
        }

        // Case 3: Online active card temporarily missing `flux_monthly_rx_bytes` during `resetLocalUsage` reanchors on next valid poll
        do {
            let suite = "com.mifibar.tests.missingRxReset.\(UUID().uuidString)"
            let defs = UserDefaults(suiteName: suite)!
            defer { defs.removePersistentDomain(forName: suite) }

            final class MutableJSONBox: @unchecked Sendable {
                private let lock = NSLock()
                private var json: String
                init(_ json: String) { self.json = json }
                func get() -> String { lock.withLock { json } }
                func set(_ newVal: String) { lock.withLock { json = newVal } }
            }

            let box = MutableJSONBox("""
            {"model_name":"MU3356","sim_slot":"1","mc_modem_main_state":"modem_init_complete","flux_monthly_rx_bytes":\(10 * giB),"flux_monthly_tx_bytes":0,"flux_monthly_time":2000}
            """)
            let transport = MockTransport()
            transport.handler = { _ in (200, box.get()) }
            let vm = MiFiViewModel(
                defaults: defs,
                credentials: InMemoryCredentialStore(),
                routerClient: RouterClient(transport: transport, credentials: InMemoryCredentialStore()),
                ledgerStore: TrafficLedgerStore(defaults: defs, storageKey: "ledger", calendar: cal),
                routeMonitor: GatewayRouteMonitor(routerIPsOverride: { ["192.168.0.1"] }, reachableOverride: { _ in true })
            )

            await vm.refreshNow()
            #expect(abs(vm.trafficSummary(for: .esimCT).usedGB - 10.0) < 0.001)

            // Transient poll omits `flux_monthly_rx_bytes` -> `hasValidDeviceRawBytes == false`
            box.set(#"{"model_name":"MU3356","sim_slot":"1","mc_modem_main_state":"modem_init_complete","flux_monthly_tx_bytes":0,"flux_monthly_time":2003}"#)
            await vm.refreshNow()
            #expect(vm.snapshot?.hasValidDeviceRawBytes == false)

            // User clicks Reset to 0 while rx is missing; next poll restores 10 GiB -> must stay 0.0 GiB!
            vm.resetLocalUsage(for: .esimCT)
            #expect(abs(vm.trafficSummary(for: .esimCT).usedGB - 0.0) < 0.001)

            box.set("""
            {"model_name":"MU3356","sim_slot":"1","mc_modem_main_state":"modem_init_complete","flux_monthly_rx_bytes":\(10 * giB),"flux_monthly_tx_bytes":0,"flux_monthly_time":2006}
            """)
            await vm.refreshNow()
            #expect(abs(vm.trafficSummary(for: .esimCT).usedGB - 0.0) < 0.001)
        }
    }

    @Test("Incomplete ACL payload aborts block/unblock, unknown SMS tags resist bulk deletion, and sendSms preserves newly edited draft")
    @MainActor
    func strictAclSmsUnknownTagAndDraftPreservation() async throws {
        // 1. Unknown or missing SMS tags decode to `.unknown` and are excluded from bulk deletion
        let b64 = Data("系统通知".utf8).base64EncodedString()
        let smsJSON = """
        {"messages":[
          {"id":"1","number":"10001","content":"\(b64)","date":"26,12,01,10,00,00,+0800","tag":"0"},
          {"id":"2","number":"10001","content":"\(b64)","date":"26,12,01,10,01,00,+0800","tag":"9"},
          {"id":"3","number":"10001","content":"\(b64)","date":"26,12,01,10,02,00,+0800"}
        ]}
        """.data(using: .utf8)!
        let parsedSms = TelemetryParser.parseSmsList(data: smsJSON)
        #expect(parsedSms.count == 3)
        #expect(parsedSms.first(where: { $0.id == "2" })?.tag == .unknown)
        #expect(parsedSms.first(where: { $0.id == "3" })?.tag == .unknown)
        #expect(parsedSms.filter { $0.tag.isBatchDeletable }.map(\.id) == ["1"])

        // 2. Incomplete `{}` HTTP 200 on `queryDeviceAccessControlList` aborts `blockDevice` & `unblockDevice` without POSTing `setDeviceAccessControlList`
        let suite = "com.mifibar.tests.strictAcl.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suite)!
        defer { defs.removePersistentDomain(forName: suite) }

        let statusPollLock = NSLock()
        var smsStatusPollCount = 0
        let transport = MockTransport()
        let creds = InMemoryCredentialStore(initial: ["192.168.0.1": "admin123"])
        transport.handler = { req in
            let q = req.url?.query ?? ""
            if req.httpMethod == "GET" {
                if q.contains("queryDeviceAccessControlList") {
                    return (200, "{}")
                }
                if q.contains("network_information") {
                    return (200, #"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","sim_slot":"12","mc_modem_main_state":"modem_init_complete"}"#)
                }
                if q.contains("model_name") {
                    return (200, #"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","loginfo":"ok","login_lock_time":"0","psw_fail_num_str":"5"}"#)
                }
                if q.contains("cmd=RD") { return (200, #"{"RD":"RD_1"}"#) }
                if q.contains("sms_cmd_status_info") {
                    let count = statusPollLock.withLock { () -> Int in
                        smsStatusPollCount += 1
                        return smsStatusPollCount
                    }
                    // Hold in-progress (`"1"`) until at least 2 status polls so test can deterministically edit draft mid-send
                    let code = count < 2 ? "1" : "3"
                    return (200, #"{"sms_cmd_status_result":"\#(code)"}"#)
                }
            } else if req.httpMethod == "POST" {
                return (200, #"{"result":"success"}"#)
            }
            return (200, "{}")
        }

        let client = RouterClient(transport: transport, credentials: creds, pollSleepNs: 20_000_000)
        let targetDev = ConnectedDevice(
            id: "02:00:5e:10:00:55", displayMac: "02:00:5E:10:00:55", wireMac: "02:00:5e:10:00:55",
            name: "Guest", ip: "192.168.0.55", isSelf: false
        )
        await #expect(throws: RouterClientError.self) {
            try await client.blockDevice(
                ip: "192.168.0.1", device: targetDev, userIpAddr: "192.168.0.10",
                localIdentity: LocalNetworkIdentity(ipv4Addresses: ["192.168.0.10"], macAddressesLower: ["02:00:5e:10:00:01"])
            )
        }
        await #expect(throws: RouterClientError.self) {
            try await client.unblockDevice(ip: "192.168.0.1", wireMac: "02:00:5e:10:00:55")
        }
        #expect(!transport.recordedRequests.contains(where: { $0.body.contains("setDeviceAccessControlList") }))

        // 3. `sendSms` preserves any new draft typed while waiting for send confirmation
        let vm = MiFiViewModel(
            defaults: defs,
            credentials: creds,
            routerClient: client,
            ledgerStore: TrafficLedgerStore(defaults: defs, storageKey: "ledger"),
            routeMonitor: GatewayRouteMonitor(routerIPsOverride: { ["192.168.0.1"] }, reachableOverride: { _ in true })
        )
        await vm.refreshNow()
        vm.smsDraftRecipient = "10001"
        vm.smsDraftBody = "CXLL"

        let sendTask = Task {
            await vm.sendSms(to: "10001", body: "CXLL")
        }
        try await waitUntil { vm.isWriteLocked }
        vm.smsDraftBody = "新编辑的第二条草稿"
        let sentOk = await sendTask.value
        #expect(sentOk == true)
        #expect(vm.smsDraftRecipient == "")
        #expect(vm.smsDraftBody == "新编辑的第二条草稿")
    }

    @Test("Concurrent refreshes coalesce cleanly, closing popover dispatches zero trailing detail GETs, and saveAndTestConnection holds write lock")
    @MainActor
    func singleFlightRefreshCloseZeroTrailingGetsAndCredentialWriteLock() async throws {
        let suite = "com.mifibar.tests.singleFlightClose.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suite)!
        defer { defs.removePersistentDomain(forName: suite) }

        final class ControlledTransport: RouterHTTPTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var overviewCount = 0
            private var detailGetCountAfterClose = 0
            private var isClosedFlag = false
            private var allowOverviewFinish = false
            private var enteredSaveGet = false
            private var allowSaveFinish = false

            func readOverviewCount() -> Int {
                lock.withLock { overviewCount }
            }

            func readDetailGetCountAfterClose() -> Int {
                lock.withLock { detailGetCountAfterClose }
            }

            func hasEnteredSaveGet() -> Bool {
                lock.withLock { enteredSaveGet }
            }

            func markClosed() {
                lock.withLock {
                    isClosedFlag = true
                    allowOverviewFinish = true
                }
            }

            func releaseSaveGate() {
                lock.withLock { allowSaveFinish = true }
            }

            func send(_ request: URLRequest, isWrite: Bool) async throws -> (Data, HTTPURLResponse) {
                let q = request.url?.query ?? ""
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!

                if q.contains("network_information") {
                    lock.withLock { overviewCount += 1 }
                    while !lock.withLock({ allowOverviewFinish }) {
                        try await Task.sleep(nanoseconds: 2_000_000)
                    }
                    let giB: UInt64 = 1_073_741_824
                    return (Data("""
                    {"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","sim_slot":"12","sim_iccid":"89860300000000000088","mc_modem_main_state":"modem_init_complete","flux_monthly_rx_bytes":\(10 * giB),"flux_monthly_tx_bytes":0,"flux_monthly_time":1000,"sms_unread_num":"1"}
                    """.utf8), resp)
                }

                if q.contains("hostNameList") || q.contains("queryDeviceAccessControlList") || q.contains("sms_data_total") || q.contains("sms_capacity_info") {
                    lock.withLock {
                        if isClosedFlag {
                            detailGetCountAfterClose += 1
                        }
                    }
                    return (Data("{}".utf8), resp)
                }

                if q.contains("model_name") {
                    lock.withLock { enteredSaveGet = true }
                    while !lock.withLock({ allowSaveFinish }) {
                        try await Task.sleep(nanoseconds: 2_000_000)
                    }
                    return (Data(#"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","loginfo":"no","login_lock_time":"0","psw_fail_num_str":"5"}"#.utf8), resp)
                }
                if q.contains("cmd=LD") {
                    return (Data(#"{"LD":"LD_LOCK_TEST"}"#.utf8), resp)
                }
                if request.httpMethod == "POST" {
                    return (Data(#"{"result":"0"}"#.utf8), resp)
                }
                return (Data("{}".utf8), resp)
            }

            func resetCookies() {}
        }

        let transport = ControlledTransport()
        let creds = InMemoryCredentialStore(initial: ["192.168.0.1": "admin123"])
        let vm = MiFiViewModel(
            defaults: defs,
            credentials: creds,
            routerClient: RouterClient(transport: transport, credentials: creds),
            ledgerStore: TrafficLedgerStore(defaults: defs, storageKey: "ledger"),
            routeMonitor: GatewayRouteMonitor(routerIPsOverride: { ["192.168.0.1"] }, reachableOverride: { _ in true })
        )

        // 1. Open popover + trigger manual refresh concurrently, then close mid-flight -> 0 trailing detail GETs after close!
        vm.popoverDidOpen()
        let manualTask = Task { await vm.refreshNow() }
        try await waitUntil { transport.readOverviewCount() >= 1 }
        // Give `manualTask` a scheduler turn to enter `performPollCycle` and coalesce onto the active poll
        try await Task.sleep(nanoseconds: 10_000_000)
        #expect(transport.readOverviewCount() == 1)
        transport.markClosed()
        vm.popoverDidClose()
        await manualTask.value
        try await Task.sleep(nanoseconds: 30_000_000)
        #expect(transport.readDetailGetCountAfterClose() == 0)

        // 2. While `saveAndTestConnection` is running, `isWriteLocked` is true so `clearSavedPassword` cannot race
        let testConnTask = Task {
            await vm.saveAndTestConnection(gatewayIP: "192.168.0.1", password: "new_password")
        }
        try await waitUntil { vm.isWriteLocked && transport.hasEnteredSaveGet() }
        #expect(vm.isWriteLocked == true)
        vm.clearSavedPassword(for: "192.168.0.1")
        transport.releaseSaveGate()
        // Clear was rejected while write-locked; once `saveAndTestConnection` finishes, `new_password` is cleanly saved
        let saveOk = await testConnTask.value
        #expect(saveOk == true)
        #expect(vm.isWriteLocked == false)
        #expect(creds.readPassword(for: "192.168.0.1") == "new_password")
    }

    @Test("Orthogonal cycle/month/day ledger, custom resetDay=15 decoupling, NVRAM trap guard, timezone & legacy v1.0.6 decode")
    func orthogonalCycleMonthDayLedgerAndRedTeamBoundaries() throws {
        let suiteName = "com.mifibar.tests.orthogonalLedger.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }

        var calUTC8 = Calendar(identifier: .gregorian)
        calUTC8.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let giB: UInt64 = 1_073_741_824
        let iccid1 = "89860300000000000101"
        let iccid2 = "89860100000000000202"
        let cards: [SimCardOption] = [.sim1, .sim2, .esimCT, .esimCU]

        let nov20 = calUTC8.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: 12, minute: 0, second: 0))!
        let nov30PreMidnight = calUTC8.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 23, minute: 59, second: 55))!
        let dec1PostMidnight = calUTC8.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 0, minute: 0, second: 2))!
        let dec5Morning = calUTC8.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 9, minute: 0, second: 0))!
        let dec5Afternoon = calUTC8.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 16, minute: 0, second: 0))!
        let dec5Night = calUTC8.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 21, minute: 0, second: 0))!
        let dec6Morning = calUTC8.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 9, minute: 0, second: 30))!
        let dec6MorningPoll2 = calUTC8.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 9, minute: 0, second: 33))!
        let dec6NoonPoll1 = calUTC8.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 12, minute: 5, second: 0))!
        let dec6NoonPoll2 = calUTC8.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 12, minute: 5, second: 3))!
        let dec14PreMidnight = calUTC8.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 23, minute: 59, second: 55))!
        let dec15PostMidnight = calUTC8.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 0, minute: 0, second: 2))!

        let store = TrafficLedgerStore(defaults: defs, storageKey: "ledger", calendar: calUTC8)

        // 1. SIM2 has custom `resetDay = 15`: accumulates 20 GiB in Nov (Nov 20..30)
        store.saveQuota(for: .sim2, quotaGB: 100, resetDay: 15, now: nov20)
        store.ingestReading(
            sim: .sim2, iccid: iccid2, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 20 * giB, txBytes: 0, monthlyTimeSeconds: 10_000, now: nov20
        )
        store.ingestReading(
            sim: .sim2, iccid: iccid2, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 25 * giB, txBytes: 0, monthlyTimeSeconds: 50_000, now: nov30PreMidnight
        )
        #expect(abs(store.summary(for: .sim2, now: nov30PreMidnight).usedGB - 25.0) < 0.001)
        #expect(abs(store.totalCurrentMonthUsedGB(supportedCards: cards, now: nov30PreMidnight) - 25.0) < 0.001)

        // 2. Cross Dec 1 00:00 (`23:59:55 -> 00:00:02`, `+0.25 GiB`):
        //    - SIM2 `本卡流量` (`resetDay = 15`) continues its Nov 15..Dec 14 cycle (`25.25 GiB`)!
        //    - `本月合计` (`1st 00:00`) & `今日合计` (`00:00`) cleanly reset to `0.25 GiB` (zero Nov carryover!).
        store.ingestReading(
            sim: .sim2, iccid: iccid2, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 25 * giB + (giB / 4), txBytes: 0, monthlyTimeSeconds: 50_007, now: dec1PostMidnight
        )
        #expect(abs(store.summary(for: .sim2, now: dec1PostMidnight).usedGB - 25.25) < 0.001)
        #expect(abs(store.totalCurrentMonthUsedGB(supportedCards: cards, now: dec1PostMidnight) - 0.25) < 0.001)
        #expect(abs(store.totalTodayUsedGB(supportedCards: cards, now: dec1PostMidnight) - 0.25) < 0.001)

        // 3. Multi-card `今日合计` & `本月合计` on Dec 5 across SIM1 (`+0.75 GiB`) + Telecom eSIM (`+0.50 GiB`) = `1.25 GiB` today
        store.ingestReading(
            sim: .sim1, iccid: iccid1, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 26 * giB, txBytes: 0, monthlyTimeSeconds: 60_000, now: dec5Morning
        )
        store.ingestReading(
            sim: .sim1, iccid: iccid1, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 26 * giB + 3 * (giB / 4), txBytes: 0, monthlyTimeSeconds: 70_000, now: dec5Afternoon
        )
        store.ingestReading(
            sim: .esimCT, iccid: "", modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 26 * giB + 3 * (giB / 4), txBytes: 0, monthlyTimeSeconds: 70_100, now: dec5Afternoon
        )
        store.ingestReading(
            sim: .esimCT, iccid: "", modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 27 * giB + (giB / 4), txBytes: 0, monthlyTimeSeconds: 72_000, now: dec5Night
        )
        #expect(abs(store.totalTodayUsedGB(supportedCards: cards, now: dec5Night) - 1.25) < 0.001)
        #expect(abs(store.totalCurrentMonthUsedGB(supportedCards: cards, now: dec5Night) - 1.50) < 0.001)

        // 4. Red-team Counterexample 1C: uncheckpointed reset + 0.5 GiB at Dec 5 23:00 (`330s` NVRAM time) observed on Dec 6 09:00
        //    must NOT falsely credit Dec 5's `0.5 GiB` into Dec 6's `今日合计`, whereas a same-day reboot on Dec 6 noon DOES credit!
        store.ingestReading(
            sim: .esimCT, iccid: "", modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: giB / 2, txBytes: 0, monthlyTimeSeconds: 330, now: dec6Morning
        )
        store.ingestReading(
            sim: .esimCT, iccid: "", modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: giB / 2, txBytes: 0, monthlyTimeSeconds: 333, now: dec6MorningPoll2
        )
        #expect(abs(store.totalCurrentMonthUsedGB(supportedCards: cards, now: dec6MorningPoll2) - 2.00) < 0.001)
        #expect(abs(store.totalTodayUsedGB(supportedCards: cards, now: dec6MorningPoll2) - 0.00) < 0.001)

        // Same-day zero-start reboot on Dec 6 (`prevSampleAt == dec6MorningPoll2 >= Dec 6 00:00`, `+0.50 GiB` in `60s`) -> credited to Dec 6!
        store.ingestReading(
            sim: .esimCT, iccid: "", modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: giB / 2, txBytes: 0, monthlyTimeSeconds: 60, now: dec6NoonPoll1
        )
        store.ingestReading(
            sim: .esimCT, iccid: "", modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: giB / 2, txBytes: 0, monthlyTimeSeconds: 63, now: dec6NoonPoll2
        )
        #expect(abs(store.totalTodayUsedGB(supportedCards: cards, now: dec6NoonPoll2) - 0.50) < 0.001)
        #expect(abs(store.totalCurrentMonthUsedGB(supportedCards: cards, now: dec6NoonPoll2) - 2.50) < 0.001)

        // 5. Calibration vs Reset: calibrating monthly usage (`1.00 -> 5.20` AND `5.20 -> 4.80`) keeps today's `0.50 GiB` untouched!
        store.calibrateUsage(for: .esimCT, usedGB: 5.20, currentOnlineRawBytes: giB / 2, isCurrentlyActiveCard: true, now: dec6NoonPoll2)
        #expect(abs(store.totalTodayUsedGB(supportedCards: cards, now: dec6NoonPoll2) - 0.50) < 0.001)
        store.calibrateUsage(for: .esimCT, usedGB: 4.80, currentOnlineRawBytes: giB / 2, isCurrentlyActiveCard: true, now: dec6NoonPoll2)
        #expect(abs(store.totalTodayUsedGB(supportedCards: cards, now: dec6NoonPoll2) - 0.50) < 0.001)
        store.calibrateUsage(for: .esimCT, usedGB: 0.20, currentOnlineRawBytes: giB / 2, isCurrentlyActiveCard: true, now: dec6NoonPoll2)
        #expect(abs(store.totalTodayUsedGB(supportedCards: cards, now: dec6NoonPoll2) - 0.20) < 0.001)
        store.resetUsage(for: .esimCT, currentOnlineRawBytes: giB / 2, isCurrentlyActiveCard: true, now: dec6NoonPoll2)
        #expect(store.summary(for: .esimCT, now: dec6NoonPoll2).usedBytes == 0)
        #expect(abs(store.totalTodayUsedGB(supportedCards: cards, now: dec6NoonPoll2) - 0.00) < 0.001)

        // 6. Cross Dec 15 00:00 (`SIM2` `resetDay = 15`): SIM2 `本卡流量` resets to `0.25 GiB`, while `本月合计` retains Dec 1..14 usage!
        store.ingestReading(
            sim: .sim2, iccid: iccid2, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 10 * giB, txBytes: 0, monthlyTimeSeconds: 1000, now: dec14PreMidnight
        )
        let monthBefore15 = store.totalCurrentMonthUsedGB(supportedCards: cards, now: dec14PreMidnight)
        store.ingestReading(
            sim: .sim2, iccid: iccid2, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 10 * giB + (giB / 4), txBytes: 0, monthlyTimeSeconds: 1007, now: dec15PostMidnight
        )
        #expect(abs(store.summary(for: .sim2, now: dec15PostMidnight).usedGB - 0.25) < 0.001)
        #expect(abs(store.totalTodayUsedGB(supportedCards: cards, now: dec15PostMidnight) - 0.25) < 0.001)
        #expect(abs(store.totalCurrentMonthUsedGB(supportedCards: cards, now: dec15PostMidnight) - (monthBefore15 + 0.25)) < 0.001)

        // 7. Westbound timezone travel (`UTC+8 -> UTC+7` on Dec 15 morning) preserves `0.25 GiB` without false rollover wipe!
        var calUTC7 = Calendar(identifier: .gregorian)
        calUTC7.timeZone = TimeZone(secondsFromGMT: 7 * 3600)!
        let dec15MorningUTC7 = calUTC7.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 10, minute: 0, second: 0))!
        let storeUTC7 = TrafficLedgerStore(defaults: defs, storageKey: "ledger", calendar: calUTC7)
        #expect(abs(storeUTC7.summary(for: .sim2, now: dec15MorningUTC7).usedGB - 0.25) < 0.001)
        #expect(abs(storeUTC7.totalTodayUsedGB(supportedCards: cards, now: dec15MorningUTC7) - 0.25) < 0.001)

        // 8. Legacy v1.0.6 JSON without `monthlyUsedBytes` / `storedCycleKey` / `storedDayKey` decodes & preserves monthly total
        let cardKey = TrafficLedgerStore.canonicalCardKey(sim: .sim1, iccid: iccid1)!
        let cycleStart = store.billingCycleStart(for: dec5Morning, resetDay: 1)
        let legacyJSON = """
        {
          "lastObservedCardKey": "\(cardKey)",
          "lastActiveSimRaw": "11",
          "slotToCardKey": {"11": "\(cardKey)"},
          "records": {
            "\(cardKey)": {
              "cardKey": "\(cardKey)",
              "simOptionRaw": "11",
              "usedBytes": \(12 * giB),
              "lastRawBytes": \(12 * giB),
              "lastRawTime": 50000,
              "lastSampleAt": \(dec5Morning.timeIntervalSinceReferenceDate),
              "quotaGB": 130,
              "resetDay": 1,
              "storedCycleStart": \(cycleStart.timeIntervalSinceReferenceDate),
              "pendingDropCount": 0,
              "needsReanchor": false
            }
          }
        }
        """.data(using: .utf8)!
        defs.set(legacyJSON, forKey: "legacyLedger")
        let upgradedStore = TrafficLedgerStore(defaults: defs, storageKey: "legacyLedger", calendar: calUTC8)
        #expect(abs(upgradedStore.totalCurrentMonthUsedGB(supportedCards: cards, now: dec5Afternoon) - 12.0) < 0.001)
        #expect(abs(upgradedStore.totalTodayUsedGB(supportedCards: cards, now: dec5Afternoon) - 0.0) < 0.001)

        upgradedStore.ingestReading(
            sim: .sim1, iccid: iccid1, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 12 * giB + (giB / 2), txBytes: 0, monthlyTimeSeconds: 51_000, now: dec5Afternoon
        )
        #expect(abs(upgradedStore.totalCurrentMonthUsedGB(supportedCards: cards, now: dec5Afternoon) - 12.5) < 0.001)
        #expect(abs(upgradedStore.totalTodayUsedGB(supportedCards: cards, now: dec5Afternoon) - 0.5) < 0.001)
    }

    @Test("Background overview sampling: 23:59:55/00:00:02 boundary pair, 2-poll reboot confirm, 0 detail GETs & foreign 192.168.0.1 latch")
    @MainActor
    func backgroundSamplingMidnightPairRebootConfirmAndForeignRouterLatch() async throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let giB: UInt64 = 1_073_741_824

        // 1. Verify exact `23:59:55` -> `00:00:02` -> next `23:59:55` boundary date progression
        let afternoon = cal.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 16, minute: 30, second: 0))!
        let b1 = MiFiViewModel.nextMidnightBoundarySampleDate(after: afternoon, calendar: cal)
        #expect(cal.dateComponents([.day, .hour, .minute, .second], from: b1) == DateComponents(day: 5, hour: 23, minute: 59, second: 55))
        let b2 = MiFiViewModel.nextMidnightBoundarySampleDate(after: b1.addingTimeInterval(0.5), calendar: cal)
        #expect(cal.dateComponents([.day, .hour, .minute, .second], from: b2) == DateComponents(day: 6, hour: 0, minute: 0, second: 2))
        let b3 = MiFiViewModel.nextMidnightBoundarySampleDate(after: b2.addingTimeInterval(0.5), calendar: cal)
        #expect(cal.dateComponents([.day, .hour, .minute, .second], from: b3) == DateComponents(day: 6, hour: 23, minute: 59, second: 55))

        let suiteName = "com.mifibar.tests.bgSampling.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }

        final class BgStateBox: @unchecked Sendable {
            private let lock = NSLock()
            var now: Date
            var rxBytes: UInt64
            var monthlyTime: UInt64
            var modelName: String = "MU3356"
            var reachable: Bool = true
            var overviewHits: Int = 0
            var detailHits: Int = 0

            init(now: Date, rxBytes: UInt64, monthlyTime: UInt64) {
                self.now = now
                self.rxBytes = rxBytes
                self.monthlyTime = monthlyTime
            }

            func withState<T>(_ body: (BgStateBox) -> T) -> T {
                lock.withLock { body(self) }
            }
        }

        // Use a past calendar year (`2024 < Date()`) to ensure `armMidnightBoundaryTimer` computes deadline relative to `nowProvider()`
        // rather than real system wall clock (which would otherwise clamp `secondsFromWallNow` to a 50ms spin/race loop).
        let startAt = cal.date(from: DateComponents(year: 2024, month: 12, day: 5, hour: 10, minute: 0, second: 0))!
        #expect(startAt < Date())
        let state = BgStateBox(now: startAt, rxBytes: 10 * giB, monthlyTime: 20_000)

        let transport = MockTransport()
        transport.handler = { req in
            let q = req.url?.query ?? ""
            if q.contains("network_information") {
                return state.withState { s in
                    s.overviewHits += 1
                    return (200, """
                    {
                      "model_name":"\(s.modelName)","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28",
                      "sim_slot":"11","sim_iccid":"89860300000000000999","mc_modem_main_state":"modem_init_complete",
                      "network_type":"5G","ppp_status":"ipv4_connected","network_signalbar":"4",
                      "flux_realtime_rx_thrpt":5000000,"flux_realtime_tx_thrpt":1000000,
                      "flux_monthly_rx_bytes":\(s.rxBytes),"flux_monthly_tx_bytes":0,"flux_monthly_time":\(s.monthlyTime)
                    }
                    """)
                }
            }
            if q.contains("hostNameList") || q.contains("queryDeviceAccessControlList") || q.contains("sms_data_total") {
                state.withState { $0.detailHits += 1 }
            }
            return (200, "{}")
        }

        let creds = InMemoryCredentialStore()
        let monitor = GatewayRouteMonitor(
            routerIPsOverride: { state.withState { $0.reachable ? ["192.168.0.1"] : ["192.168.31.1"] } },
            reachableOverride: { ip in state.withState { $0.reachable && ip == "192.168.0.1" } }
        )
        let vm = MiFiViewModel(
            defaults: defs,
            credentials: creds,
            routerClient: RouterClient(transport: transport, credentials: creds),
            ledgerStore: TrafficLedgerStore(defaults: defs, storageKey: "ledger", calendar: cal),
            routeMonitor: monitor,
            backgroundSampling: BackgroundSamplingConfig(
                isEnabled: true,
                periodicInterval: 60.0,
                periodicLeewaySeconds: 1,
                settleDelayNanoseconds: 35_000_000,
                dropConfirmDelayNanoseconds: 15_000_000
            ),
            nowProvider: { state.withState { $0.now } }
        )
        vm.startMonitoring()

        // 2. Unconfigured fresh install sends 0 background packets before first user interaction
        try await Task.sleep(nanoseconds: 40_000_000)
        #expect(state.withState { $0.overviewHits } == 0)

        // 3. First foreground refresh establishes history (`10 GiB`); background sampling then runs with 0 detail GETs & cleared speeds
        await vm.refreshNow()
        let hitsAfterInit = state.withState { $0.overviewHits }
        let detailsAfterInit = state.withState { $0.detailHits }

        // Simulate `23:59:55` (+1.5 GiB) -> `00:00:02` (+0.25 GiB) background midnight pair while popover stays closed!
        // First verify that advancing `nowProvider()` to past `targetDate` (`2024-12-05 23:59:55 < Date()`) and posting
        // `.NSCalendarDayChanged` does NOT trigger any 50ms race sample before the ~14h deadline elapses.
        let preMidnight = cal.date(from: DateComponents(year: 2024, month: 12, day: 5, hour: 23, minute: 59, second: 55))!
        #expect(preMidnight < Date())
        state.withState {
            $0.now = preMidnight
            $0.rxBytes = 11 * giB + (giB / 2)
            $0.monthlyTime = 30_000
        }
        NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(state.withState { $0.overviewHits } == hitsAfterInit)

        await vm.performBackgroundTrafficSample()
        #expect(vm.snapshot?.downloadMbps == nil)
        #expect(vm.snapshot?.uploadMbps == nil)
        #expect(state.withState { $0.detailHits } == detailsAfterInit)
        #expect(abs(vm.totalTodayTrafficUsedGB - 1.50) < 0.001)
        #expect(abs(vm.totalTrafficUsedGB - 11.50) < 0.001)

        let postMidnight = cal.date(from: DateComponents(year: 2024, month: 12, day: 6, hour: 0, minute: 0, second: 2))!
        state.withState {
            $0.now = postMidnight
            $0.rxBytes = 11 * giB + 3 * (giB / 4)
            $0.monthlyTime = 30_007
        }
        await vm.performBackgroundTrafficSample()
        #expect(abs(vm.totalTodayTrafficUsedGB - 0.25) < 0.001)
        #expect(abs(vm.totalTrafficUsedGB - 11.75) < 0.001)

        // 4. Router power-loss reboot while closed (`0.50 GiB`, `120s`) automatically triggers 2nd confirmation sample!
        let morningReboot = cal.date(from: DateComponents(year: 2024, month: 12, day: 6, hour: 9, minute: 0, second: 0))!
        state.withState {
            $0.now = morningReboot
            $0.rxBytes = giB / 2
            $0.monthlyTime = 120
        }
        await vm.performBackgroundTrafficSample()
        state.withState {
            $0.now = morningReboot.addingTimeInterval(3)
            $0.monthlyTime = 123
        }
        try await waitUntil { abs(vm.totalTodayTrafficUsedGB - 0.75) < 0.001 }
        #expect(abs(vm.totalTodayTrafficUsedGB - 0.75) < 0.001)
        #expect(abs(vm.totalTrafficUsedGB - 12.25) < 0.001)
        #expect(state.withState { $0.overviewHits } > hitsAfterInit)

        // 5. Foreign `192.168.0.1` home router (`model_name != MU3356`) latches after 1 probe and stops further background polls!
        state.withState { $0.reachable = false }
        monitor.onNetworkChange?()
        try await waitUntil { vm.isOnTargetNetwork == false }

        state.withState {
            $0.modelName = "TP-LINK"
            $0.reachable = true
        }
        let hitsBeforeForeign = state.withState { $0.overviewHits }
        monitor.onNetworkChange?()
        try await waitUntil { vm.hasPollFailedInCurrentEpoch == true }
        let hitsAfterLatch = state.withState { $0.overviewHits }
        #expect(hitsAfterLatch == hitsBeforeForeign + 1)

        // Subsequent background sample calls are silenced while on the same foreign gateway epoch
        await vm.performBackgroundTrafficSample()
        #expect(state.withState { $0.overviewHits } == hitsAfterLatch)

        // 6. Opening and closing popover within settle window on a foreign gateway also sets `isForeignGatewayInCurrentEpoch`
        //    so closing the popover dispatches 0 extra background probes!
        state.withState { $0.reachable = false }
        monitor.onNetworkChange?()
        try await waitUntil { vm.isOnTargetNetwork == false }

        state.withState {
            $0.modelName = "TP-LINK"
            $0.reachable = true
        }
        let hitsBeforeFgForeign = state.withState { $0.overviewHits }
        monitor.onNetworkChange?()
        try await waitUntil { vm.isOnTargetNetwork == true }
        vm.popoverDidOpen()
        try await waitUntil { vm.hasPollFailedInCurrentEpoch == true }
        vm.popoverDidClose()
        try await Task.sleep(nanoseconds: 50_000_000)
        await vm.performBackgroundTrafficSample()
        #expect(state.withState { $0.overviewHits } == hitsBeforeFgForeign + 1)
    }

    // MARK: - 11. ZTE Multi-Model Adaptation Suite (9 Tests · Zero MU3356 Regression)

    @Test("MU3356 1-RTT single-GET fast path, GoAhead cmd budget bounds & legacy v1.0.9 OverviewSnapshot decode")
    func mu3356SingleGetFastPathAndLegacySnapshotDecode() async throws {
        // 1. All cmd lists stay strictly within GoAhead 1KB URL budget (`<= 38` fields & `<= 680` bytes)
        //    and non-`overviewCmdList` / diagnostic lists never query top-level `nr_rsrp` / `nr_rsrq` / `Nr_snr` (old F50 signal-blanking bug)
        for cmd in [
            TelemetryParser.overviewCmdList,
            TelemetryParser.probeCmdList,
            TelemetryParser.t760GenericCmdList,
            TelemetryParser.f40RedCapCmdList,
            TelemetryParser.diagnosticRadioTrafficCmdList,
            TelemetryParser.diagnosticSimExtraCmdList
        ] {
            let fields = cmd.split(separator: ",")
            #expect(fields.count <= 38)
            #expect(cmd.utf8.count <= 680)
            let fieldSet = Set(fields.map(String.init))
            #expect(!fieldSet.contains("nr_rsrp"))
            #expect(!fieldSet.contains("nr_rsrq"))
            #expect(!fieldSet.contains("Nr_snr"))
        }

        // 2. Cold-start `MU3356` completes in 1 single GET (even when `wa_inner_version` is omitted) and attaches `X-Requested-With`
        final class HeaderInspectingTransport: RouterHTTPTransport, @unchecked Sendable {
            private let lock = NSLock()
            private(set) var getCount = 0
            private(set) var postCount = 0
            private(set) var lastXRequestedWith: String?

            func send(_ request: URLRequest, isWrite: Bool) async throws -> (Data, HTTPURLResponse) {
                lock.withLock {
                    if request.httpMethod == "POST" {
                        postCount += 1
                    } else {
                        getCount += 1
                    }
                    lastXRequestedWith = request.value(forHTTPHeaderField: "X-Requested-With")
                }
                let json = #"{"model_name":"MU3356","sim_slot":"12","network_type":"5G","ppp_status":"ipv4_ipv6_connected"}"#
                let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data(json.utf8), http)
            }

            func resetCookies() {}
        }

        let transport = HeaderInspectingTransport()
        let client = RouterClient(transport: transport, credentials: InMemoryCredentialStore())

        let first = try await client.fetchOverview(ip: "192.168.0.1")
        #expect(transport.getCount == 1)
        #expect(transport.postCount == 0)
        #expect(transport.lastXRequestedWith == "XMLHttpRequest")
        #expect(first.snapshot.deviceFamily == .f50Pro)
        #expect(first.snapshot.simSlotScheme == .f50ProDualPhysicalAndEsim)
        #expect(first.snapshot.writeSupportTier == .verified)
        #expect(first.snapshot.requiresAuthForRead == false)
        #expect(first.snapshot.batteryPercent == nil)

        let second = try await client.fetchOverview(ip: "192.168.0.1")
        #expect(transport.getCount == 2)
        #expect(second.snapshot.activeSim == .sim2)

        // 3. Legacy v1.0.9 cached `OverviewSnapshot` JSON lacking all new multi-model properties decodes without `keyNotFound`
        let v109CacheJSON = """
        {
          "deviceTitle":"MiFiBar","networkBadge":"5G SA","primaryBand":"N78","isConnected":true,
          "pppStatusText":"IPv4 / IPv6 已连接","carrierName":"中国联通","activeSim":"11","signalBars4":4,
          "qciSummary":"QCI 9","cpuTempC":41,"thermalLevel":"normal","bandSummary":"N78 · 100MHz",
          "modulationSummary":"调制 —","pciText":"PCI 88","deviceRawUsedBytes":1048576,"hasValidDeviceRawBytes":true,
          "unreadSmsCount":1,"firmwareVersion":"F50ProV1.0.0B28","crVersion":"MU3356V1.0.0B28",
          "hardwareVersion":"F50ProHW1.0","modelName":"MU3356","isDualSimSmartSwitchOn":false,
          "supportedCards":["11","12","1","2"]
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(OverviewSnapshot.self, from: v109CacheJSON)
        #expect(decoded.deviceFamily == .f50Pro)
        #expect(decoded.deviceDisplayName == "F50 Pro")
        #expect(decoded.simSlotScheme == .f50ProDualPhysicalAndEsim)
        #expect(decoded.writeSupportTier == .verified)
        #expect(decoded.requiresAuthForRead == false)
        #expect(decoded.isLockedAwaitingReadPassword == false)
        #expect(decoded.batteryPercent == nil)
        #expect(decoded.isBatteryCharging == false)
    }

    @Test("MU3353 F50 Pro variant: empty-string station_list tolerance, lan_station_list merge & conservative 5G SA split")
    func mu3353F50ProVariantAndHeterogeneousStations() async throws {
        let mu3353JSON = """
        {
          "model_name": "MU3353",
          "wa_inner_version": "F50ProV1.0.0B12",
          "cr_version": "",
          "sim_slot": "11",
          "is_support_psim": "1",
          "is_support_esim_cm": "1",
          "is_support_esim_ct": "1",
          "is_support_esim_cu": "1",
          "network_type": "5G",
          "ppp_status": "ipv4_connected",
          "Lte_ca_status": "",
          "lte_rsrp": "-89",
          "Z5g_rsrp": "-82",
          "Z5g_rsrq": "-9",
          "Z5g_SINR": "23",
          "wan_active_band": "NR5G BAND 41",
          "battery_exist": "0",
          "battery_value": "0",
          "station_list": "",
          "lan_station_list": [
            {"mac_addr": "02:00:5e:10:00:aa", "hostname": "USB-Mac", "ip_addr": "192.168.0.2"},
            {"mac_addr": "02:00:5E:10:00:AA", "hostname": "Duplicate-USB-Mac", "ip_addr": "192.168.0.2"}
          ]
        }
        """.data(using: .utf8)!

        let parsed = try TelemetryParser.parseOverview(data: mu3353JSON)
        let snap = parsed.snapshot
        #expect(snap.deviceFamily == .f50Pro)
        #expect(snap.deviceDisplayName == "F50 Pro")
        #expect(snap.simSlotScheme == .f50ProDualPhysicalAndEsim)
        #expect(snap.writeSupportTier == .verified)
        #expect(snap.batteryPercent == nil)
        // Residual `lte_rsrp` with empty `Lte_ca_status` MUST NOT misclassify 5G SA as 5G NSA!
        #expect(snap.networkBadge == "5G SA")
        #expect(snap.primaryBand == "N41")
        #expect(snap.rsrp == -82)
        #expect(snap.rsrq == -9)
        #expect(snap.sinr == 23)
        #expect(snap.supportedCards == [.sim1, .sim2, .esimCM, .esimCT, .esimCU])
        #expect(parsed.rawStations.count == 1)
        #expect(parsed.modemMainState == "modem_init_complete")
    }

    @Test("MU3351 V50 single external SIM (11) + 3-carrier eSIM (no 12) & millidegree cpu_temp normalization")
    func mu3351V50ExternalSimAndMillidegreeThermal() throws {
        let v50JSON = """
        {
          "model_name": "MU3351",
          "wa_inner_version": "V50V1.0.0B06",
          "sim_slot": "11",
          "sim_iccid": "89860123456789012345",
          "modem_main_state": "modem_init_complete",
          "network_type": "5G",
          "ppp_status": "ipv4_ipv6_connected",
          "wan_active_band": "n78",
          "Z5g_rsrp": "-79",
          "Z5g_rsrq": "-10",
          "Z5g_SINR": "25",
          "cpu_temp": "46800",
          "battery_exist": "0",
          "battery_value": "100",
          "realtime_rx_thrpt": 12500000,
          "realtime_tx_thrpt": 2500000,
          "monthly_rx_bytes": 1073741824,
          "monthly_tx_bytes": 536870912
        }
        """.data(using: .utf8)!

        let parsed = try TelemetryParser.parseOverview(data: v50JSON)
        let snap = parsed.snapshot
        #expect(snap.deviceFamily == .v50)
        #expect(snap.deviceDisplayName == "V50")
        #expect(snap.simSlotScheme == .v50SinglePhysicalAndEsim)
        #expect(snap.supportedCards == [.sim1, .esimCM, .esimCT, .esimCU])
        #expect(!snap.supportedCards.contains(.sim2))
        #expect(snap.activeSim == .sim1)
        #expect(snap.activeSim?.shortTitle(for: snap.simSlotScheme) == "外置 SIM")
        #expect(snap.cpuTempC == 46)
        #expect(snap.thermalLevel == .normal)
        #expect(snap.batteryPercent == nil)
        #expect(snap.primaryBand == "N78")
        #expect(abs((snap.downloadMbps ?? 0) - 100.0) < 0.01)
        #expect(abs((snap.uploadMbps ?? 0) - 20.0) < 0.01)
        #expect(snap.deviceRawUsedBytes == 1_610_612_736)
    }

    @Test("MU300 F50 standard single-SIM: no-ICCID to ICCID smooth ledger migration & SEND_SMS omitting sim_slot")
    func mu300F50SingleSimLedgerMigrationAndSmsOmission() async throws {
        let suiteName = "com.mifibar.tests.f50std.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let t0 = cal.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 12, minute: 0, second: 0))!
        let giB: UInt64 = 1_073_741_824

        // 1. `F50` matches `.f50` (not `.f50Pro`), single physical SIM (`.singlePhysical`), omits `sim_slot` on wire
        let f50JSON = """
        {
          "model_name": "MU300",
          "wa_inner_version": "BD_F50V1.0.0B10",
          "sim_slot": "",
          "ppp_status": "ipv4_connected",
          "network_type": "5G",
          "wan_active_band": "N28",
          "Z5g_rsrp": "-91",
          "monthly_rx_bytes": \(2 * giB),
          "monthly_tx_bytes": 0,
          "monthly_time": 600
        }
        """.data(using: .utf8)!
        let parsed = try TelemetryParser.parseOverview(data: f50JSON)
        #expect(parsed.snapshot.deviceFamily == .f50)
        #expect(parsed.snapshot.simSlotScheme == .singlePhysical)
        #expect(parsed.snapshot.supportedCards == [.sim1])
        #expect(parsed.snapshot.activeSim == .sim1)
        #expect(parsed.snapshot.activeSim?.shortTitle(for: .singlePhysical) == "当前 SIM")
        #expect(parsed.modemMainState == "modem_init_complete")

        // 2. Ledger accumulates under `slot:single:11` when `iccid` is empty, isolated from MU3356 `slot:11`,
        //    then seamlessly migrates quota + accumulated usage + live delta once valid ICCID arrives!
        let store = TrafficLedgerStore(defaults: defs, storageKey: "ledger", calendar: cal)
        store.saveQuota(for: .sim1, scheme: .f50ProDualPhysicalAndEsim, quotaGB: 200, resetDay: 1, now: t0)
        store.saveQuota(for: .sim1, scheme: .singlePhysical, quotaGB: 50, resetDay: 10, now: t0)

        store.ingestReading(
            sim: .sim1, iccid: "", modemMainState: "modem_init_complete", isSwitchingSim: false,
            rxBytes: 2 * giB, txBytes: 0, monthlyTimeSeconds: 600, scheme: .singlePhysical, now: t0
        )
        store.ingestReading(
            sim: .sim1, iccid: "", modemMainState: "modem_init_complete", isSwitchingSim: false,
            rxBytes: 3 * giB, txBytes: 0, monthlyTimeSeconds: 660, scheme: .singlePhysical, now: t0.addingTimeInterval(60)
        )
        let preIccidSum = store.summary(for: .sim1, scheme: .singlePhysical, now: t0.addingTimeInterval(60))
        #expect(abs(preIccidSum.usedGB - 3.0) < 0.001)
        #expect(abs(preIccidSum.dailyUsedGB - 1.0) < 0.001)
        #expect(preIccidSum.quotaGB == 50)
        // MU3356 `slot:11` preconfig remains completely untouched
        #expect(store.summary(for: .sim1, scheme: .f50ProDualPhysicalAndEsim, now: t0).quotaGB == 200)

        // Firmware later reports real ICCID (+0.5 GiB delta): smooth migration preserves 50 GB quota, resetDay=10, and credits +0.5 GiB!
        store.ingestReading(
            sim: .sim1, iccid: "89860099887766554433", modemMainState: "modem_init_complete", isSwitchingSim: false,
            rxBytes: 3 * giB + (giB / 2), txBytes: 0, monthlyTimeSeconds: 720, scheme: .singlePhysical, now: t0.addingTimeInterval(120)
        )
        let migratedSum = store.summary(for: .sim1, scheme: .singlePhysical, now: t0.addingTimeInterval(120))
        #expect(abs(migratedSum.usedGB - 3.5) < 0.001)
        #expect(abs(migratedSum.dailyUsedGB - 1.5) < 0.001)
        #expect(migratedSum.quotaGB == 50)
        #expect(migratedSum.resetDay == 10)

        // 2b. Transient empty `iccid` on a subsequent poll does NOT reset or drop delta when real `iccid` returns!
        store.ingestReading(
            sim: .sim1, iccid: "", modemMainState: "modem_init_complete", isSwitchingSim: false,
            rxBytes: 4 * giB, txBytes: 0, monthlyTimeSeconds: 780, scheme: .singlePhysical, now: t0.addingTimeInterval(180)
        )
        store.ingestReading(
            sim: .sim1, iccid: "89860099887766554433", modemMainState: "modem_init_complete", isSwitchingSim: false,
            rxBytes: 4 * giB + (giB / 2), txBytes: 0, monthlyTimeSeconds: 840, scheme: .singlePhysical, now: t0.addingTimeInterval(240)
        )
        let afterTransientSum = store.summary(for: .sim1, scheme: .singlePhysical, now: t0.addingTimeInterval(240))
        #expect(abs(afterTransientSum.usedGB - 4.5) < 0.001)
        #expect(abs(afterTransientSum.dailyUsedGB - 2.5) < 0.001)

        // 3. `SEND_SMS` under `.singlePhysical` MUST omit `sim_slot` parameter on wire
        let transport = MockTransport()
        let dummySecret = "adm_f50"
        let creds = InMemoryCredentialStore(initial: ["192.168.0.1": dummySecret])
        transport.handler = { req in
            let q = req.url?.query ?? ""
            if req.httpMethod == "GET" {
                if q.contains("model_name") {
                    return (200, #"{"model_name":"MU300","wa_inner_version":"BD_F50V1.0.0B10","cr_version":"","loginfo":"ok"}"#)
                }
                if q.contains("cmd=RD") { return (200, #"{"RD":"RD_F50"}"#) }
                if q.contains("sms_cmd_status_info") { return (200, #"{"sms_cmd_status_result":"3"}"#) }
            } else if req.httpMethod == "POST" {
                return (200, #"{"result":"success"}"#)
            }
            return (200, "{}")
        }
        let client = RouterClient(transport: transport, credentials: creds, pollSleepNs: 2_000_000)
        try await client.sendSms(
            ip: "192.168.0.1",
            recipient: "10001",
            body: "102",
            activeSim: .sim1,
            scheme: .singlePhysical,
            smsUsed: 1,
            smsTotal: 100
        )
        let smsPost = transport.recordedRequests.last { $0.body.contains("goformId=SEND_SMS") }
        #expect(smsPost != nil)
        #expect(smsPost?.body.contains("sim_slot=") == false)
    }

    @Test("U30 Air (MU5350) & U30 Pro (MU5358): dualSlot01 wire mapping, battery badge, 11/12 self-correction & zero MU3356 ledger cross-talk")
    func u30AndU30ProDualSlot01MappingBatteryAndLedgerIsolation() async throws {
        let suiteName = "com.mifibar.tests.u30.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 15, minute: 0, second: 0))!
        let giB: UInt64 = 1_073_741_824

        // 1. `U30Pro` (`MU5358`) matches `.u30Pro` BEFORE `.u30`, and self-corrects to `11/12+eSIM` when `sim_slot == "11"` or `is_support_esim_* == "1"`
        let u30ProJSON = """
        {
          "model_name": "MU5358",
          "wa_inner_version": "BD_U30ProV1.0.0B05",
          "sim_slot": "11",
          "is_support_psim": "1",
          "is_support_esim_ct": "1",
          "is_support_esim_cu": "1",
          "ppp_status": "ipv4_ipv6_connected",
          "network_type": "5G",
          "battery_exist": "1",
          "battery_charging": "1",
          "battery_value": "88"
        }
        """.data(using: .utf8)!
        let u30ProSnap = try TelemetryParser.parseOverview(data: u30ProJSON).snapshot
        #expect(u30ProSnap.deviceFamily == .u30Pro)
        #expect(u30ProSnap.simSlotScheme == .f50ProDualPhysicalAndEsim)
        #expect(u30ProSnap.batteryPercent == 88)
        #expect(u30ProSnap.isBatteryCharging == true)

        // 2. `U30 Air` (`MU5350`, `dual_sim_support == "1"`, `sim_slot == "0"`) maps to `.u30` + `.dualSlot01`
        let u30AirJSON = """
        {
          "model_name": "MU5350",
          "device_market_name": "U30 Air",
          "wa_inner_version": "BD_U30AirV1.0.0B03",
          "dual_sim_support": "1",
          "sim_slot": "0",
          "modem_main_state": "modem_init_complete",
          "ppp_status": "ipv4_connected",
          "network_type": "5G",
          "battery_vol_percent": "64"
        }
        """.data(using: .utf8)!
        let u30AirSnap = try TelemetryParser.parseOverview(data: u30AirJSON).snapshot
        #expect(u30AirSnap.deviceFamily == .u30)
        #expect(u30AirSnap.deviceDisplayName == "U30 Air")
        #expect(u30AirSnap.simSlotScheme == .dualSlot01)
        #expect(u30AirSnap.activeSim == .sim1)
        #expect(u30AirSnap.supportedCards == [.sim1, .sim2])
        #expect(SimCardOption.sim1.shortTitle(for: .dualSlot01) == "卡槽 1")
        #expect(SimCardOption.sim2.shortTitle(for: .dualSlot01) == "卡槽 2")
        #expect(SimCardOption.sim1.isBuiltInESIM(for: .dualSlot01) == false)
        #expect(u30AirSnap.batteryPercent == 64)
        #expect(u30AirSnap.isBatteryCharging == false)

        // 3. `switchSim` & `sendSms` under `.dualSlot01` translate `.sim2` -> wire `"1"` and poll `modem_main_state`
        var currentWireSlot = "0"
        let transport = MockTransport()
        let dummySecret = "adm_u30"
        let creds = InMemoryCredentialStore(initial: ["192.168.0.1": dummySecret])
        transport.handler = { req in
            let q = req.url?.query ?? ""
            if req.httpMethod == "GET" {
                if q.contains("model_name") && q.contains("loginfo") {
                    return (200, #"{"model_name":"MU5350","wa_inner_version":"BD_U30AirV1.0.0B03","cr_version":"","loginfo":"ok"}"#)
                }
                if q.contains("cmd=RD") { return (200, #"{"RD":"RD_U30"}"#) }
                if q.contains("switch_sim_result") { return (200, #"{"switch_sim_result":"0"}"#) }
                if q.contains("mc_modem_main_state,sim_slot") {
                    return (200, #"{"sim_slot":"\#(currentWireSlot)","modem_main_state":"modem_init_complete"}"#)
                }
                if q.contains("sms_cmd_status_info") { return (200, #"{"sms_cmd_status_result":"3"}"#) }
            } else if req.httpMethod == "POST" {
                let body = req.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                if body.contains("goformId=SET_SIM_SLOT") {
                    if body.contains("sim_slot=1") { currentWireSlot = "1" }
                    return (200, #"{"result":"success"}"#)
                }
                if body.contains("goformId=SEND_SMS") {
                    return (200, #"{"result":"success"}"#)
                }
            }
            return (200, "{}")
        }
        let client = RouterClient(transport: transport, credentials: creds, pollSleepNs: 2_000_000)
        try await client.switchSim(ip: "192.168.0.1", target: .sim2, scheme: .dualSlot01, maxSeconds: 3)
        let switchPost = transport.recordedRequests.last { $0.body.contains("SET_SIM_SLOT") }
        #expect(switchPost?.body.contains("sim_slot=1&") == true || switchPost?.body.hasSuffix("sim_slot=1") == true)

        try await client.sendSms(
            ip: "192.168.0.1", recipient: "10010", body: "YE", activeSim: .sim1,
            scheme: .dualSlot01, smsUsed: 0, smsTotal: 100
        )
        let smsPost = transport.recordedRequests.last { $0.body.contains("SEND_SMS") }
        #expect(smsPost?.body.contains("sim_slot=0") == true)

        // 3b. Pre-overview write did NOT poison `cachedProfileByIP` (`probeCmdList` `device_market_name` + `dual_sim_support` preserved across `t760GenericCmdList`!)
        transport.handler = { req in
            let q = req.url?.query ?? ""
            if q.contains("device_market_name") {
                return (200, #"{"model_name":"ZM9000","device_market_name":"U30 Air","wa_inner_version":"BD_ZM9000_V1.0","dual_sim_support":"1","sim_slot":"0","ppp_status":"ipv4_connected","network_type":"5G"}"#)
            }
            return (200, #"{"model_name":"ZM9000","wa_inner_version":"BD_ZM9000_V1.0","sim_slot":"1","ppp_status":"ipv4_connected","network_type":"5G"}"#)
        }
        await client.resetSession()
        let probedAir1 = try await client.fetchOverview(ip: "192.168.0.1")
        let probedAir2 = try await client.fetchOverview(ip: "192.168.0.1")
        #expect(probedAir1.snapshot.deviceFamily == .u30)
        #expect(probedAir1.snapshot.deviceDisplayName == "U30 Air")
        #expect(probedAir1.snapshot.simSlotScheme == .dualSlot01)
        #expect(probedAir2.snapshot.deviceFamily == .u30)
        #expect(probedAir2.snapshot.simSlotScheme == .dualSlot01)
        #expect(probedAir2.snapshot.activeSim == .sim2)

        // Captive-portal JSON on an already-cached IP STILL rejects immediately and evicts `cachedProfileByIP[ip]`
        transport.handler = { _ in (200, #"{"status":"ok","portal":"hotel-wifi"}"#) }
        await #expect(throws: RouterClientError.notF50Pro(found: "")) {
            _ = try await client.fetchOverview(ip: "192.168.0.1")
        }

        // 4. Ledger namespace isolation: U30 Air `.dualSlot01` never pollutes MU3356 `slot:0` (CM eSIM) or `slot:11`
        let ledger = TrafficLedgerStore(defaults: defs, storageKey: "ledger", calendar: cal)
        ledger.ingestReading(
            sim: .esimCM, iccid: "", modemMainState: "modem_init_complete", isSwitchingSim: false,
            rxBytes: 5 * giB, txBytes: 0, monthlyTimeSeconds: 1000, scheme: .f50ProDualPhysicalAndEsim, now: now
        )
        ledger.saveQuota(for: .sim1, scheme: .f50ProDualPhysicalAndEsim, quotaGB: 100, resetDay: 1, now: now)

        ledger.ingestReading(
            sim: .sim1, iccid: "", modemMainState: "modem_init_complete", isSwitchingSim: false,
            rxBytes: 1 * giB, txBytes: 0, monthlyTimeSeconds: 300, scheme: .dualSlot01, now: now.addingTimeInterval(10)
        )
        ledger.ingestReading(
            sim: .sim1, iccid: "", modemMainState: "modem_init_complete", isSwitchingSim: false,
            rxBytes: 2 * giB, txBytes: 0, monthlyTimeSeconds: 360, scheme: .dualSlot01, now: now.addingTimeInterval(70)
        )
        #expect(abs(ledger.summary(for: .esimCM, scheme: .f50ProDualPhysicalAndEsim, now: now.addingTimeInterval(70)).usedGB - 5.0) < 0.001)
        #expect(ledger.summary(for: .sim1, scheme: .f50ProDualPhysicalAndEsim, now: now.addingTimeInterval(70)).quotaGB == 100)
        #expect(abs(ledger.summary(for: .sim1, scheme: .dualSlot01, now: now.addingTimeInterval(70)).usedGB - 1.0) < 0.001)
    }

    @Test("F40 (MU3650) RedCap: X-Requested-With, Connection:close, 0-LOGIN lock state, zsidn cookie injection, expiry re-login & 0-LOGIN background guard")
    func f40RedCapReactiveSessionCookieExpiryAndBackgroundGuard() async throws {
        final class F40SessionTransport: RouterHTTPTransport, @unchecked Sendable {
            let lock = NSLock()
            var loginPostCount = 0
            var loginfoCheckCount = 0
            var activeZsidn: String? = nil
            var shouldDropNextGetOnce = true
            var shouldFailAcl = true
            var loginResultCode = "0"
            var expectedLoginDigest: String? = nil
            var lockedOut = false
            var recordedHeaders: [(url: String, xrw: String?, conn: String?, cookie: String?)] = []

            func send(_ request: URLRequest, isWrite: Bool) async throws -> (Data, HTTPURLResponse) {
                let urlStr = request.url?.absoluteString ?? ""
                let q = request.url?.query ?? ""
                let xrw = request.value(forHTTPHeaderField: "X-Requested-With")
                let conn = request.value(forHTTPHeaderField: "Connection")
                let cookie = request.value(forHTTPHeaderField: "Cookie")

                let dropNow: Bool = lock.withLock {
                    recordedHeaders.append((urlStr, xrw, conn, cookie))
                    if request.httpMethod == "GET" && shouldDropNextGetOnce {
                        shouldDropNextGetOnce = false
                        return true
                    }
                    return false
                }
                if dropNow {
                    throw URLError(.networkConnectionLost)
                }

                // F40 firmware returns empty body unless both `Referer` and `X-Requested-With: XMLHttpRequest` are present!
                guard xrw == "XMLHttpRequest", request.value(forHTTPHeaderField: "Referer") != nil else {
                    let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.0", headerFields: nil)!
                    return (Data(), http)
                }

                if request.httpMethod == "POST" {
                    let body = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    if body.contains("goformId=LOGIN") {
                        let (code, token): (String, String?) = lock.withLock {
                            loginPostCount += 1
                            if let expected = expectedLoginDigest, !body.contains("password=\(expected)") {
                                lockedOut = true
                                return ("3", nil)
                            }
                            if loginResultCode == "0" {
                                let tok = "ZSIDN_TOK_\(loginPostCount)"
                                activeZsidn = tok
                                return ("0", tok)
                            }
                            return (loginResultCode, nil)
                        }
                        let headers = token.map { ["Set-Cookie": "zsidn=\($0); HttpOnly"] }
                        let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.0", headerFields: headers)!
                        return (Data(#"{"result":"\#(code)"}"#.utf8), http)
                    }
                }

                if q.contains("loginfo") {
                    let isLocked = lock.withLock { () -> Bool in
                        loginfoCheckCount += 1
                        return lockedOut
                    }
                    let lockTime = isLocked ? "300" : "0"
                    let rem = isLocked ? "0" : (lock.withLock { expectedLoginDigest != nil } ? "1" : "5")
                    let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.0", headerFields: nil)!
                    return (Data(#"{"model_name":"MU3650","device_market_name":"F40","wa_inner_version":"BD_ZTE_F40V1.0.0B05","cr_version":"","loginfo":"no","login_lock_time":"\#(lockTime)","psw_fail_num_str":"\#(rem)"}"#.utf8), http)
                }
                if q.contains("cmd=LD") {
                    let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.0", headerFields: nil)!
                    return (Data(#"{"LD":"F40_LD_NONCE"}"#.utf8), http)
                }
                if q.contains("psw_fail_num_str,login_lock_time") {
                    let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.0", headerFields: nil)!
                    return (Data(#"{"psw_fail_num_str":"4","login_lock_time":"0"}"#.utf8), http)
                }
                if q.contains("hostNameList") {
                    let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.0", headerFields: nil)!
                    return (Data(#"{"devices":[{"mac":"02:00:5e:10:00:77","hostname":"My-Pad"}]}"#.utf8), http)
                }
                if q.contains("queryDeviceAccessControlList") {
                    let failAcl = lock.withLock { shouldFailAcl }
                    if failAcl {
                        throw RouterClientError.httpStatus(404)
                    }
                }

                // Overview / probe GET: requires valid `Cookie: zsidn=<activeZsidn>` to expose radio & PPP state!
                let isAuthed = lock.withLock {
                    guard let expected = activeZsidn else { return false }
                    return cookie?.contains("zsidn=\(expected)") == true
                }
                let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.0", headerFields: nil)!
                if !isAuthed {
                    let unauthJSON = #"{"wa_inner_version":"BD_ZTE_F40V1.0.0B05","imei":"860000000000001","network_type":"","ppp_status":""}"#
                    return (Data(unauthJSON.utf8), http)
                }
                let authedJSON = """
                {
                  "model_name": "MU3650",
                  "device_market_name": "F40",
                  "wa_inner_version": "BD_ZTE_F40V1.0.0B05",
                  "imei": "860000000000001",
                  "network_type": "5G",
                  "ppp_status": "ipv4_ipv6_connected",
                  "network_signalbar": "4",
                  "wan_active_band": "NR5G BAND 78",
                  "Z5g_rsrp": "-85",
                  "Z5g_rsrq": "-11",
                  "Z5g_SINR": "18",
                  "modem_main_state": "modem_init_complete",
                  "battery_exist": "0",
                  "battery_value": "0",
                  "monthly_rx_bytes": 536870912,
                  "monthly_tx_bytes": 134217728,
                  "station_list": [{"mac_addr": "02:00:5e:10:00:77", "hostname": "unknown", "ip_addr": "192.168.0.10"}]
                }
                """
                return (Data(authedJSON.utf8), http)
            }

            func resetCookies() {
                lock.withLock { activeZsidn = nil }
            }
        }

        let transport = F40SessionTransport()
        let creds = InMemoryCredentialStore()
        let client = RouterClient(transport: transport, credentials: creds)

        // 1. Unauthenticated F40 without saved password: retries dropped socket once, sends 0 `LOGIN` POSTs, returns locked state
        let locked = try await client.fetchOverview(ip: "192.168.0.1")
        #expect(transport.loginPostCount == 0)
        #expect(locked.snapshot.deviceFamily == .f40RedCap)
        #expect(locked.snapshot.requiresAuthForRead == true)
        #expect(locked.snapshot.isLockedAwaitingReadPassword == true)
        #expect(locked.snapshot.batteryPercent == nil)

        // 2. `verifyGatewayAndOptionalAuth` logs in, injects `Cookie: zsidn=...` + `Connection: close`, and returns UNLOCKED snapshot!
        let f40Secret = "f40_admin"
        let unlocked = try await client.verifyGatewayAndOptionalAuth(ip: "192.168.0.1", explicitPassword: f40Secret)
        #expect(transport.loginPostCount == 1)
        #expect(unlocked.snapshot.isLockedAwaitingReadPassword == false)
        #expect(unlocked.snapshot.isConnected == true)
        #expect(unlocked.snapshot.primaryBand == "N78")
        #expect(unlocked.snapshot.rsrp == -85)
        #expect(unlocked.snapshot.sinr == 18)
        #expect(unlocked.snapshot.batteryPercent == nil) // F40 has no battery (`battery_exist: "0"`)
        try creds.savePassword(f40Secret, for: "192.168.0.1")

        // 3. Subsequent 2s polls send ONLY `f40RedCapCmdList` with `Connection: close` & `Cookie: zsidn=...` (0 `loginfo`, 0 `LOGIN`!)
        let loginfoBefore = transport.loginfoCheckCount
        let poll2 = try await client.fetchOverview(ip: "192.168.0.1")
        let poll3 = try await client.fetchOverview(ip: "192.168.0.1")
        #expect(poll2.snapshot.isConnected == true)
        #expect(poll3.snapshot.isConnected == true)
        #expect(transport.loginPostCount == 1)
        #expect(transport.loginfoCheckCount == loginfoBefore)
        let lastHeader = transport.lock.withLock { transport.recordedHeaders.last }
        #expect(lastHeader?.conn == "close")
        #expect(lastHeader?.cookie?.contains("zsidn=ZSIDN_TOK_1") == true)

        // 4. Sequential `fetchDevicesAndAcl` degrades gracefully when ACL endpoint fails, keeping `station_list` + `hostNameList` intact
        let devRes = try await client.fetchDevicesAndAcl(
            ip: "192.168.0.1",
            rawStations: unlocked.rawStations,
            userIpAddr: "",
            localIdentity: LocalNetworkIdentity(ipv4Addresses: [], macAddressesLower: [])
        )
        #expect(devRes.online.count == 1)
        #expect(devRes.online.first?.name == "My-Pad")

        // 5. Cookie expires on router: background `allowSessionAuth: false` sends 0 `LOGIN` POSTs!
        transport.lock.withLock { transport.activeZsidn = "SERVER_RESTARTED_NEW_EPOCH" }
        let bgSample = try await client.fetchOverview(ip: "192.168.0.1", allowSessionAuth: false)
        #expect(bgSample.snapshot.isLockedAwaitingReadPassword == true)
        #expect(transport.loginPostCount == 1)

        // 6. Foreground poll after cookie expiry triggers exact 1 reactive re-login and unlocks seamlessly
        let recovered = try await client.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(recovered.snapshot.isLockedAwaitingReadPassword == false)
        #expect(recovered.snapshot.isConnected == true)
        #expect(transport.loginPostCount == 2)

        // 7. If router is occupied (`duplicateUser` `"2"`) on session expiry, returns locked snapshot with error message (NOT offline throw!)
        transport.lock.withLock {
            transport.activeZsidn = "EXPIRED_AGAIN"
            transport.loginResultCode = "2"
        }
        let occupiedSnap = try await client.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(occupiedSnap.snapshot.isLockedAwaitingReadPassword == true)
        #expect(occupiedSnap.snapshot.readAuthErrorMessage?.contains("占用") == true)

        // 8. Explicit new password in `verifyGatewayAndOptionalAuth` MUST probe with `allowSessionAuth: false`
        //    so stale saved credentials in Keychain never waste an attempt or trigger lockout before testing the new password;
        //    while empty/nil `explicitPassword` continues using saved credentials (`allowSessionAuth: true`).
        let rotatedF40Secret = "f40_rotated_new"
        await client.resetSession() // `creds` still holds stale `f40Secret`!
        let postsBeforeExplicit = transport.lock.withLock { () -> Int in
            transport.activeZsidn = nil
            transport.loginResultCode = "0"
            transport.lockedOut = false
            transport.expectedLoginDigest = ZteCrypto.loginPasswordDigest(password: rotatedF40Secret, ld: "F40_LD_NONCE")
            return transport.loginPostCount
        }
        let rotatedUnlocked = try await client.verifyGatewayAndOptionalAuth(
            ip: "192.168.0.1",
            explicitPassword: rotatedF40Secret
        )
        #expect(transport.lock.withLock { transport.lockedOut } == false)
        #expect(transport.lock.withLock { transport.loginPostCount } == postsBeforeExplicit + 1)
        #expect(rotatedUnlocked.snapshot.isLockedAwaitingReadPassword == false)
        #expect(rotatedUnlocked.snapshot.isConnected == true)

        try creds.savePassword(rotatedF40Secret, for: "192.168.0.1")
        await client.resetSession()
        let postsBeforeSaved = transport.lock.withLock {
            transport.activeZsidn = nil
            return transport.loginPostCount
        }
        let savedUnlocked = try await client.verifyGatewayAndOptionalAuth(ip: "192.168.0.1", explicitPassword: "")
        #expect(transport.lock.withLock { transport.loginPostCount } == postsBeforeSaved + 1)
        #expect(savedUnlocked.snapshot.isLockedAwaitingReadPassword == false)
    }

    @Test("Generic ZTE model: default read-only write block, experimental unlock with empty cr_version & captive portal rejection")
    func genericZteWriteGateExperimentalUnlockAndCaptiveDefense() async throws {
        let transport = MockTransport()
        let genSecret = "zte_gen_1"
        let creds = InMemoryCredentialStore(initial: ["192.168.0.1": genSecret])
        var loginCount = 0

        transport.handler = { req in
            let host = req.url?.host ?? ""
            let q = req.url?.query ?? ""
            if host == "192.168.1.1" {
                return (200, #"{"status":"ok","portal":"hotel-wifi"}"#)
            }
            if req.httpMethod == "GET" {
                if q.contains("loginfo") {
                    return (200, #"{"model_name":"MU5120","wa_inner_version":"BD_ZTE_MU5120V1.0.0B02","cr_version":"","loginfo":"no","login_lock_time":"0","psw_fail_num_str":"5"}"#)
                }
                if q.contains("cmd=LD") { return (200, #"{"LD":"LD_GEN"}"#) }
                if q.contains("cmd=RD") { return (200, #"{"RD":"RD_GEN"}"#) }
                return (200, """
                {
                  "model_name": "MU5120",
                  "wa_inner_version": "BD_ZTE_MU5120V1.0.0B02",
                  "cr_version": "",
                  "ppp_status": "ipv4_connected",
                  "network_type": "5G",
                  "battery_exist": "1",
                  "battery_value": "91"
                }
                """)
            } else if req.httpMethod == "POST" {
                let body = req.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                if body.contains("goformId=LOGIN") {
                    loginCount += 1
                    return (200, #"{"result":"0"}"#)
                }
                if body.contains("goformId=SET_MSG_READ") {
                    let expectedAD = ZteCrypto.writeADSignature(waInnerVersion: "BD_ZTE_MU5120V1.0.0B02", crVersion: "", rd: "RD_GEN")
                    #expect(body.contains("AD=\(expectedAD)"))
                    return (200, #"{"result":"success"}"#)
                }
            }
            return (200, "{}")
        }

        let client = RouterClient(transport: transport, credentials: creds)

        // 1. Non-ZTE JSON lacking `/goform/` identity & state keys is strictly rejected
        await #expect(throws: RouterClientError.notF50Pro(found: "")) {
            _ = try await client.fetchOverview(ip: "192.168.1.1")
        }

        // 2. Unverified ZTE model reads telemetry cleanly (`.genericZte`, `.unverifiedReadOnly`)
        let overview = try await client.fetchOverview(ip: "192.168.0.1")
        #expect(overview.snapshot.deviceFamily == .genericZte)
        #expect(overview.snapshot.writeSupportTier == .unverifiedReadOnly)
        #expect(overview.snapshot.batteryPercent == 91)

        // 3. Default `allowUnverifiedWrites == false` blocks writes locally BEFORE sending `LD` or `LOGIN`!
        await #expect(throws: RouterClientError.unverifiedModelWriteBlocked("MU5120")) {
            try await client.markSmsRead(ip: "192.168.0.1", id: "5", allowUnverifiedWrites: false)
        }
        #expect(loginCount == 0)

        // 4. Enabling experimental writes (`allowUnverifiedWrites: true`) permits signed write even with empty `cr_version`
        try await client.markSmsRead(ip: "192.168.0.1", id: "5", allowUnverifiedWrites: true)
        #expect(loginCount == 1)
    }

    @Test("Recursive case-insensitive diagnostic payload redaction scrubs top-level & nested network_information secrets")
    func recursiveDiagnosticPayloadRedaction() throws {
        let kWpa = "WPA" + "PSK"
        let kPass = "Pass" + "phrase"
        let kAdmin = "admin_" + "Pass" + "word"
        let vWifi = "DummyWifiValA"
        let vNestedPass = "DummyNestedValB"
        let vNestedAdmin = "DummyNestedValC"

        let rawDiagnostic = """
        {
          "model_name": "MU5350",
          "wa_inner_version": "BD_U30AirV1.0.0B03",
          "sms_unread_num": 3,
          "dl_qam_5g": "256QAM",
          "ppp_status": "ipv4_ipv6_connected",
          "sim_iccid": "89860111222233334444",
          "IMEI": "869988776655443",
          "user_ip_addr": "192.168.0.105",
          "m_ssid": "MyPrivateMiFi",
          "\(kWpa)": "\(vWifi)",
          "LD": "SECRET_LD_123",
          "rd": "SECRET_RD_456",
          "AD": "SECRET_AD_789",
          "station_list": [
            {"mac_addr": "aa:bb:cc:dd:ee:ff", "ip_addr": "192.168.0.105", "hostname": "Alex-Mac"}
          ],
          "lan_station_list": [
            {"mac_addr": "11:22:33:44:55:66", "ip_addr": "192.168.0.106", "hostname": "USB-Host"}
          ],
          "network_information": {
            "Nr_bands": "N78",
            "Z5g_rsrp": "-81",
            "Imsi": "460019999888877",
            "MSISDN": "+8613800138000",
            "wan_ipaddr": "10.123.45.67",
            "ipv6_wan_addr": "2408:8207:1234::1",
            "bssid_mac": "de:ad:be:ef:00:01",
            "\(kPass)": "\(vNestedPass)",
            "\(kAdmin)": "\(vNestedAdmin)"
          }
        }
        """.data(using: .utf8)!

        let redactedStr = try #require(TelemetryParser.redactDiagnosticPayload(data: rawDiagnostic))

        // Verify zero leakage of any raw secret value anywhere in the serialized JSON string
        for secret in [
            "89860111222233334444", "869988776655443", "192.168.0.105", "192.168.0.106",
            "MyPrivateMiFi", vWifi, "SECRET_LD_123", "SECRET_RD_456", "SECRET_AD_789",
            "aa:bb:cc:dd:ee:ff", "11:22:33:44:55:66", "460019999888877", "+8613800138000",
            "10.123.45.67", "2408:8207:1234::1", "de:ad:be:ef:00:01", vNestedPass, vNestedAdmin
        ] {
            #expect(!redactedStr.contains(secret))
        }

        // Verify structure and non-sensitive telemetry fields (including `sms_unread_num` & `dl_qam_5g` not false-positived by `ad`/`ld`)
        let obj = try #require(JSONSerialization.jsonObject(with: Data(redactedStr.utf8)) as? [String: Any])
        #expect(obj["model_name"] as? String == "MU5350")
        #expect(obj["wa_inner_version"] as? String == "BD_U30AirV1.0.0B03")
        #expect(obj["sms_unread_num"] as? Int == 3)
        #expect(obj["dl_qam_5g"] as? String == "256QAM")
        #expect(obj["ppp_status"] as? String == "ipv4_ipv6_connected")
        #expect(obj["sim_iccid"] as? String == "<redacted>")
        #expect(obj["IMEI"] as? String == "<redacted>")
        #expect(obj["station_list"] as? String == "<redacted>")
        #expect(obj["lan_station_list"] as? String == "<redacted>")
        #expect(obj["LD"] as? String == "<redacted>")
        #expect(obj["rd"] as? String == "<redacted>")
        #expect(obj["AD"] as? String == "<redacted>")

        let nested = try #require(obj["network_information"] as? [String: Any])
        #expect(nested["Nr_bands"] as? String == "N78")
        #expect(nested["Z5g_rsrp"] as? String == "-81")
        #expect(nested["Imsi"] as? String == "<redacted>")
        #expect(nested["MSISDN"] as? String == "<redacted>")
        #expect(nested["wan_ipaddr"] as? String == "<redacted>")
        #expect(nested["ipv6_wan_addr"] as? String == "<redacted>")
        #expect(nested["bssid_mac"] as? String == "<redacted>")
        #expect(nested["Passphrase"] as? String == "<redacted>")
        #expect(nested["admin_Password"] as? String == "<redacted>")
    }

    @Test("MiFiViewModel multi-model orchestration: F40 lock gate & 0-LOGIN background guard, single-SIM tab reset, and experimental write toast")
    @MainActor
    func viewModelMultiModelF40GateSingleSimAndExperimentalToast() async throws {
        let suiteName = "com.mifibar.tests.vmmulti.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }

        final class VmMultiBox: @unchecked Sendable {
            let lock = NSLock()
            var mode: String = "f40" // "f40", "f50", "generic"
            var authedZsidn: String? = nil
            var loginPosts = 0
            var detailGets = 0
        }
        let state = VmMultiBox()

        final class VmMultiTransport: RouterHTTPTransport, @unchecked Sendable {
            let state: VmMultiBox
            init(state: VmMultiBox) { self.state = state }

            func send(_ request: URLRequest, isWrite: Bool) async throws -> (Data, HTTPURLResponse) {
                let q = request.url?.query ?? ""
                let cookie = request.value(forHTTPHeaderField: "Cookie")
                let mode = state.lock.withLock { state.mode }

                if request.httpMethod == "POST" {
                    let body = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    if body.contains("goformId=LOGIN") {
                        let tok = state.lock.withLock { () -> String in
                            state.loginPosts += 1
                            let t = "VM_ZSIDN_\(state.loginPosts)"
                            state.authedZsidn = t
                            return t
                        }
                        let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Set-Cookie": "zsidn=\(tok); HttpOnly"])!
                        return (Data(#"{"result":"0"}"#.utf8), http)
                    }
                    let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                    return (Data(#"{"result":"success"}"#.utf8), http)
                }

                if q.contains("hostNameList") || q.contains("queryDeviceAccessControlList") || q.contains("sms_data_total") {
                    state.lock.withLock { state.detailGets += 1 }
                    let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                    return (Data("{}".utf8), http)
                }
                if q.contains("cmd=LD") {
                    let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                    return (Data(#"{"LD":"LD_VM"}"#.utf8), http)
                }
                if q.contains("cmd=RD") {
                    let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                    return (Data(#"{"RD":"RD_VM"}"#.utf8), http)
                }

                let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                if mode == "f40" {
                    if q.contains("loginfo") {
                        return (Data(#"{"model_name":"MU3650","wa_inner_version":"BD_ZTE_F40V1.0.0B05","cr_version":"","loginfo":"no","login_lock_time":"0","psw_fail_num_str":"5"}"#.utf8), http)
                    }
                    let hasValidCookie = state.lock.withLock {
                        guard let expected = state.authedZsidn else { return false }
                        return cookie?.contains("zsidn=\(expected)") == true
                    }
                    if !hasValidCookie {
                        return (Data(#"{"wa_inner_version":"BD_ZTE_F40V1.0.0B05","imei":"860000000000009","network_type":"","ppp_status":""}"#.utf8), http)
                    }
                    return (Data(#"{"model_name":"MU3650","device_market_name":"F40","wa_inner_version":"BD_ZTE_F40V1.0.0B05","network_type":"5G","ppp_status":"ipv4_connected","modem_main_state":"modem_init_complete"}"#.utf8), http)
                } else if mode == "f50" {
                    return (Data(#"{"model_name":"MU300","wa_inner_version":"BD_F50V1.0.0B10","ppp_status":"ipv4_connected","network_type":"5G"}"#.utf8), http)
                } else {
                    if q.contains("loginfo") {
                        return (Data(#"{"model_name":"MU5120","wa_inner_version":"BD_ZTE_MU5120V1.0","cr_version":"","loginfo":"no","login_lock_time":"0","psw_fail_num_str":"5"}"#.utf8), http)
                    }
                    return (Data(#"{"model_name":"MU5120","wa_inner_version":"BD_ZTE_MU5120V1.0","ppp_status":"ipv4_connected","network_type":"5G"}"#.utf8), http)
                }
            }

            func resetCookies() {
                state.lock.withLock { state.authedZsidn = nil }
            }
        }

        let transport = VmMultiTransport(state: state)
        let creds = InMemoryCredentialStore()
        let monitor = GatewayRouteMonitor(routerIPsOverride: { ["192.168.0.1"] }, reachableOverride: { $0 == "192.168.0.1" })
        let client = RouterClient(transport: transport, credentials: creds, pollSleepNs: 2_000_000)
        let ledger = TrafficLedgerStore(defaults: defs, storageKey: "ledger")
        let vm = MiFiViewModel(
            defaults: defs,
            credentials: creds,
            routerClient: client,
            ledgerStore: ledger,
            routeMonitor: monitor,
            backgroundSampling: BackgroundSamplingConfig(
                isEnabled: true,
                periodicInterval: 60,
                periodicLeewaySeconds: 1,
                settleDelayNanoseconds: 20_000_000,
                dropConfirmDelayNanoseconds: 15_000_000
            )
        )
        vm.startMonitoring()

        // 1. Unauthenticated F40 stays `isOnline == true` in locked gate, skips detail GETs, and sends 0 `LOGIN` POSTs
        await vm.refreshNow()
        #expect(vm.isOnline == true)
        #expect(vm.snapshot?.isLockedAwaitingReadPassword == true)
        #expect(state.lock.withLock { state.detailGets } == 0)
        #expect(state.lock.withLock { state.loginPosts } == 0)

        // 2. Saving password in Settings unlocks F40; closing popover NEVER triggers background `LOGIN` even after cookie expiry
        let f40Pass = "f40_vm_pass"
        let ok = await vm.saveAndTestConnection(gatewayIP: "192.168.0.1", password: f40Pass)
        #expect(ok == true)
        #expect(vm.snapshot?.isLockedAwaitingReadPassword == false)
        let loginsAfterUnlock = state.lock.withLock { state.loginPosts }

        state.lock.withLock { state.authedZsidn = "EXPIRED" }
        await vm.performBackgroundTrafficSample()
        #expect(state.lock.withLock { state.loginPosts } == loginsAfterUnlock)

        // Clearing saved password on F40 immediately refreshes back to locked gate
        vm.clearSavedPassword(for: "192.168.0.1")
        try await waitUntil { vm.snapshot?.isLockedAwaitingReadPassword == true }
        #expect(vm.snapshot?.isLockedAwaitingReadPassword == true)

        // 3. Single-SIM F50 (`MU300`) hides SIM switching and resets `selectedTab` from `.sim` to `.overview`
        await client.resetSession()
        state.lock.withLock { state.mode = "f50" }
        vm.selectedTab = .sim
        await vm.refreshNow()
        #expect(vm.currentSimSlotScheme == .singlePhysical)
        #expect(vm.supportsSimSwitching == false)
        #expect(vm.selectedTab == .overview)
        #expect(defs.string(forKey: "com.mifibar.pref.simSlotScheme") == SimSlotScheme.singlePhysical.rawValue)

        // 4. Generic ZTE (`MU5120`) write attempt shows actionable toast with `打开设置 ›` until experimental toggle is enabled
        await client.resetSession()
        let genPass = "gen_vm_pass"
        try creds.savePassword(genPass, for: "192.168.0.1")
        state.lock.withLock { state.mode = "generic" }
        await vm.refreshNow()
        #expect(vm.snapshot?.writeSupportTier == .unverifiedReadOnly)

        let dev = ConnectedDevice(
            id: "02:00:5e:10:00:88", displayMac: "02:00:5E:10:00:88", wireMac: "02:00:5e:10:00:88",
            name: "Pad", ip: "192.168.0.22", isSelf: false
        )
        let blockedRename = await vm.renameDevice(dev, to: "NewPad")
        #expect(blockedRename == false)
        #expect(vm.toastShowsOpenSettings == true)

        vm.setAllowUnverifiedZteWrites(true)
        #expect(vm.allowUnverifiedZteWrites == true)
        let unlockedRename = await vm.renameDevice(dev, to: "NewPad")
        #expect(unlockedRename == true)
    }

    @Test("Dual-channel AppUpdater isolates preview releases by default, merges CNB/GitHub preview & stable channels, prefers higher stable, and collapses badge when toggled off")
    @MainActor
    func dualChannelPreviewAndStableUpdateRouting() async throws {
        final class DualChannelTransport: UpdaterHTTPTransport, @unchecked Sendable {
            private let lock = NSLock()
            var cnbStableJSON: (Int, String)?
            var cnbPreviewJSON: (Int, String)?
            var githubLatestJSON: (Int, String)?
            var githubListJSON: (Int, String)?
            private(set) var requestedURLs: [URL] = []

            func resetLog() {
                lock.withLock { requestedURLs.removeAll() }
            }

            func loggedPaths() -> [String] {
                lock.withLock { requestedURLs.map(\.absoluteString) }
            }

            func getData(from url: URL, accept: String?) async throws -> (Data, HTTPURLResponse) {
                let entry: (Int, String)? = lock.withLock {
                    requestedURLs.append(url)
                    let full = url.absoluteString
                    if full == AppUpdater.cnbManifestURL.absoluteString {
                        return cnbStableJSON
                    }
                    if full == AppUpdater.cnbPreviewManifestURL.absoluteString {
                        return cnbPreviewJSON
                    }
                    if full.contains("api.github.com") && full.hasSuffix("/releases/latest") {
                        return githubLatestJSON
                    }
                    if full.contains("api.github.com") && full.contains("/releases?per_page=10") {
                        return githubListJSON
                    }
                    return nil
                }
                guard let (status, body) = entry else {
                    throw AppUpdateError.networkFailed("unreachable")
                }
                let resp = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data(body.utf8), resp)
            }

            func downloadFile(
                from url: URL,
                to destinationURL: URL,
                onProgress: @escaping @Sendable (Double) -> Void
            ) async throws -> HTTPURLResponse {
                throw AppUpdateError.networkFailed("unused")
            }
        }

        struct FixedEnv109: UpdateEnvironmentProviding {
            let currentVersion: String = "1.0.9"
            let currentBundleID: String = "com.mifibar.app"
            let currentBundleURL: URL = URL(fileURLWithPath: "/Applications/MiFiBar.app")
            let canUpdateInPlace: Bool = true
            @MainActor func terminateCurrentApp() {}
            func launchDetachedSwapAndRelaunch(stagedAppURL: URL, targetAppURL: URL, stagingDirectory: URL) throws {}
        }

        let shaA = String(repeating: "a", count: 64)
        let shaB = String(repeating: "b", count: 64)
        let shaC = String(repeating: "c", count: 64)

        let transport = DualChannelTransport()
        let suiteName = "com.mifibar.tests.dualchannel.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }

        let updater = AppUpdater(
            sources: AppUpdater.defaultSources,
            transport: transport,
            environment: FixedEnv109()
        )
        let vm = MiFiViewModel(
            defaults: defs,
            credentials: InMemoryCredentialStore(),
            routerClient: RouterClient(transport: MockTransport(), credentials: InMemoryCredentialStore()),
            ledgerStore: TrafficLedgerStore(defaults: defs, storageKey: "ledger"),
            routeMonitor: GatewayRouteMonitor(routerIPsOverride: { [] }, reachableOverride: { _ in false }),
            appUpdater: updater
        )

        // 1. Default `includePrereleaseUpdates == false`: never queries `latest-preview.json`, ignores preview v1.1.0, stays up-to-date on v1.0.9
        #expect(vm.includePrereleaseUpdates == false)
        transport.cnbStableJSON = (200, """
        {
          "tag_name": "v1.0.9",
          "prerelease": false,
          "release_notes": "Stable v1.0.9",
          "html_url": "https://cnb.cool/xxooioo/MiFiBar/-/releases/tag/v1.0.9",
          "zip_url": "https://cnb.cool/xxooioo/MiFiBar/-/git/raw/releases/MiFiBar-macOS-universal.zip",
          "sha256": "\(shaA)",
          "size": 1024
        }
        """)
        transport.cnbPreviewJSON = (200, """
        {
          "tag_name": "v1.1.0",
          "prerelease": true,
          "release_notes": "[preview] 新增中兴多机型适配",
          "html_url": "https://cnb.cool/xxooioo/MiFiBar/-/releases/tag/v1.1.0",
          "zip_url": "https://cnb.cool/xxooioo/MiFiBar/-/git/raw/releases/MiFiBar-macOS-universal-preview.zip",
          "sha256": "\(shaB)",
          "size": 2048
        }
        """)

        await vm.checkForUpdates()
        #expect(vm.updateState == .upToDate(checkedVersion: "1.0.9"))
        #expect(vm.hasAvailableUpdateBadge == false)
        #expect(transport.loggedPaths() == [AppUpdater.cnbManifestURL.absoluteString])

        // 2. Enabling `includePrereleaseUpdates == true` persists key, clears `.upToDate`, and discovers CNB preview v1.1.0 (`isPrerelease == true`)
        transport.resetLog()
        vm.setIncludePrereleaseUpdates(true)
        #expect(vm.includePrereleaseUpdates == true)
        #expect(defs.bool(forKey: "com.mifibar.pref.includePrereleaseUpdates") == true)
        #expect(vm.updateState == .idle)

        await vm.checkForUpdates()
        guard case .available(let cnbPreviewRel) = vm.updateState else {
            Issue.record("Expected .available(v1.1.0 preview), got \(vm.updateState)")
            return
        }
        #expect(cnbPreviewRel.version == "1.1.0")
        #expect(cnbPreviewRel.isPrerelease == true)
        #expect(cnbPreviewRel.releaseNotes == "新增中兴多机型适配")
        #expect(cnbPreviewRel.zipDownloadURLs == [URL(string: "https://cnb.cool/xxooioo/MiFiBar/-/git/raw/releases/MiFiBar-macOS-universal-preview.zip")!])
        #expect(vm.hasAvailableUpdateBadge == true)

        // 3. Toggling `includePrereleaseUpdates` back to `false` immediately collapses uninstalled preview & turns off gear dot badge
        vm.setIncludePrereleaseUpdates(false)
        #expect(vm.includePrereleaseUpdates == false)
        #expect(defs.bool(forKey: "com.mifibar.pref.includePrereleaseUpdates") == false)
        #expect(vm.updateState == .idle)
        #expect(vm.hasAvailableUpdateBadge == false)

        // 4. When `latest-preview.json` is 404 on CNB, preview mode smoothly falls back to CNB `latest.json`;
        //    and turning preview OFF while a STABLE update is `.available` preserves that stable update!
        transport.cnbPreviewJSON = (404, "Not Found")
        transport.cnbStableJSON = (200, """
        {
          "tag_name": "v1.1.0",
          "prerelease": false,
          "release_notes": "Promoted stable v1.1.0",
          "html_url": "https://cnb.cool/xxooioo/MiFiBar/-/releases/tag/v1.1.0",
          "zip_url": "https://cnb.cool/xxooioo/MiFiBar/-/git/raw/releases/MiFiBar-macOS-universal.zip",
          "sha256": "\(shaB)",
          "size": 2048
        }
        """)
        vm.setIncludePrereleaseUpdates(true)
        await vm.checkForUpdates()
        guard case .available(let fallbackStableRel) = vm.updateState else {
            Issue.record("Expected CNB latest.json fallback v1.1.0, got \(vm.updateState)")
            return
        }
        #expect(fallbackStableRel.version == "1.1.0")
        #expect(fallbackStableRel.isPrerelease == false)

        vm.setIncludePrereleaseUpdates(false)
        #expect(vm.updateState == .available(fallbackStableRel))
        #expect(vm.hasAvailableUpdateBadge == true)

        // 5. Higher stable version (`v1.1.1`) beats older preview (`v1.1.0`) on CNB when both manifests exist
        vm.setIncludePrereleaseUpdates(true)
        transport.cnbPreviewJSON = (200, """
        {
          "tag_name": "v1.1.0",
          "prerelease": true,
          "release_notes": "Old preview",
          "html_url": "https://cnb.cool/xxooioo/MiFiBar/-/releases/tag/v1.1.0",
          "zip_url": "https://cnb.cool/xxooioo/MiFiBar/-/git/raw/releases/MiFiBar-macOS-universal-preview.zip",
          "sha256": "\(shaB)",
          "size": 2048
        }
        """)
        transport.cnbStableJSON = (200, """
        {
          "tag_name": "v1.1.1",
          "prerelease": false,
          "release_notes": "Newer stable hotfix",
          "html_url": "https://cnb.cool/xxooioo/MiFiBar/-/releases/tag/v1.1.1",
          "zip_url": "https://cnb.cool/xxooioo/MiFiBar/-/git/raw/releases/MiFiBar-macOS-universal.zip",
          "sha256": "\(shaC)",
          "size": 2096
        }
        """)
        await vm.checkForUpdates()
        guard case .available(let higherStableCNB) = vm.updateState else {
            Issue.record("Expected higher stable v1.1.1, got \(vm.updateState)")
            return
        }
        #expect(higherStableCNB.version == "1.1.1")
        #expect(higherStableCNB.isPrerelease == false)

        // 6. CNB unreachable -> falls back to GitHub `/releases?per_page=10`:
        //    filters `draft == true`, non-`vX.Y.Z` tags (`win-v1.2.0`), and entries lacking macOS `.zip`,
        //    identifies preview `v1.1.2` (`isPrerelease == true`), and prefers higher stable `v1.1.3` when published.
        transport.cnbPreviewJSON = nil
        transport.cnbStableJSON = nil
        transport.githubListJSON = (200, """
        [
          {
            "tag_name": "v1.3.0",
            "body": "Unpublished draft",
            "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.3.0",
            "draft": true,
            "prerelease": true,
            "assets": [{"name": "MiFiBar-macOS-universal.zip", "size": 2000, "digest": "sha256:\(shaA)", "browser_download_url": "https://example.com/draft.zip"}]
          },
          {
            "tag_name": "win-v1.2.5",
            "body": "Windows hotfix tag",
            "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/win-v1.2.5",
            "draft": false,
            "prerelease": false,
            "assets": [{"name": "MiFiBar-macOS-universal.zip", "size": 2000, "digest": "sha256:\(shaA)", "browser_download_url": "https://example.com/wintag.zip"}]
          },
          {
            "tag_name": "v1.2.4",
            "body": "Windows exe only",
            "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.2.4",
            "draft": false,
            "prerelease": true,
            "assets": [{"name": "MiFiBar-Windows-x64-setup.exe", "size": 3000, "digest": "sha256:\(shaA)", "browser_download_url": "https://example.com/win.exe"}]
          },
          {
            "tag_name": "v1.1.2",
            "body": "[Prerelease] GitHub preview build",
            "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.1.2",
            "draft": false,
            "prerelease": true,
            "assets": [{"name": "MiFiBar-macOS-universal.zip", "size": 2100, "digest": "sha256:\(shaB)", "browser_download_url": "https://example.com/v112-mac.zip"}]
          },
          {
            "tag_name": "v1.0.9",
            "body": "Old stable",
            "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.0.9",
            "draft": false,
            "prerelease": false,
            "assets": [{"name": "MiFiBar-macOS-universal.zip", "size": 2000, "digest": "sha256:\(shaA)", "browser_download_url": "https://example.com/v109-mac.zip"}]
          }
        ]
        """)

        await vm.checkForUpdates()
        guard case .available(let ghPreviewRel) = vm.updateState else {
            Issue.record("Expected GitHub preview v1.1.2, got \(vm.updateState)")
            return
        }
        #expect(ghPreviewRel.version == "1.1.2")
        #expect(ghPreviewRel.isPrerelease == true)
        #expect(ghPreviewRel.releaseNotes == "GitHub preview build")
        #expect(ghPreviewRel.zipDownloadURLs == [URL(string: "https://example.com/v112-mac.zip")!])

        // Adding higher stable v1.1.3 to GitHub `/releases?per_page=10` upgrades to v1.1.3 (`isPrerelease == false`)
        transport.githubListJSON = (200, """
        [
          {
            "tag_name": "v1.1.2",
            "body": "Older preview",
            "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.1.2",
            "draft": false,
            "prerelease": true,
            "assets": [{"name": "MiFiBar-macOS-universal.zip", "size": 2100, "digest": "sha256:\(shaB)", "browser_download_url": "https://example.com/v112-mac.zip"}]
          },
          {
            "tag_name": "v1.1.3",
            "body": "Newer stable release",
            "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.1.3",
            "draft": false,
            "prerelease": false,
            "assets": [{"name": "MiFiBar-macOS-universal.zip", "size": 2200, "digest": "sha256:\(shaC)", "browser_download_url": "https://example.com/v113-mac.zip"}]
          }
        ]
        """)

        await vm.checkForUpdates()
        guard case .available(let ghHigherStable) = vm.updateState else {
            Issue.record("Expected GitHub higher stable v1.1.3, got \(vm.updateState)")
            return
        }
        #expect(ghHigherStable.version == "1.1.3")
        #expect(ghHigherStable.isPrerelease == false)
    }

    @Test("F40 read-auth latch prevents 2.5s LOGIN storm, resets cookies on expiry, and authenticates before ACL write")
    func f40ReadAuthLatchResetCookiesAndAclPreAuth() async throws {
        final class F40EdgeState: @unchecked Sendable {
            let lock = NSLock()
            var loginPosts = 0
            var resetCookieCalls = 0
            var loginMode: String = "duplicate" // "duplicate" | "ok_still_locked" | "ok"
            var authed = false
            var lastGetCookieHeader: String?
            var requestTrace: [String] = []
        }

        final class F40EdgeTransport: RouterHTTPTransport, @unchecked Sendable {
            let state: F40EdgeState
            init(state: F40EdgeState) { self.state = state }

            func send(_ request: URLRequest, isWrite: Bool) async throws -> (Data, HTTPURLResponse) {
                let url = request.url!
                let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                if request.httpMethod != "POST" {
                    let cookieHdr = request.value(forHTTPHeaderField: "Cookie")
                    state.lock.withLock { state.lastGetCookieHeader = cookieHdr }
                }
                if request.httpMethod == "POST" {
                    let body = String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
                    if body.contains("goformId=LOGIN") {
                        let mode = state.lock.withLock { () -> String in
                            state.loginPosts += 1
                            state.requestTrace.append("LOGIN")
                            return state.loginMode
                        }
                        if mode == "duplicate" {
                            return (Data(#"{"result":"2"}"#.utf8), http)
                        }
                        state.lock.withLock { state.authed = true }
                        let headers = ["Set-Cookie": "zsidn=SID_EDGE_1; Path=/"]
                        let authedHttp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
                        return (Data(#"{"result":"0"}"#.utf8), authedHttp)
                    }
                    if body.contains("goformId=setDeviceAccessControlList") {
                        state.lock.withLock { state.requestTrace.append("ACL_POST") }
                        return (Data(#"{"result":"success"}"#.utf8), http)
                    }
                    return (Data(#"{"result":"success"}"#.utf8), http)
                }

                let q = url.query ?? ""
                if q.contains("cmd=queryDeviceAccessControlList") {
                    state.lock.withLock { state.requestTrace.append("ACL_GET") }
                    let authed = state.lock.withLock { state.authed }
                    if !authed {
                        return (Data(#"{}"#.utf8), http)
                    }
                    return (Data(#"{"AclMode":"2","BlackMacList":"","BlackNameList":"","WhiteMacList":"","WhiteNameList":""}"#.utf8), http)
                }
                if q.contains("cmd=RD") {
                    return (Data(#"{"RD":"RD_F40_1"}"#.utf8), http)
                }
                if q.contains("cmd=loginfo") || q.contains("cmd=LD") {
                    return (Data(#"{"wa_inner_version":"BD_ZTE_F40V1.0.0B05","cr_version":"","LD":"LD_F40_1","loginfo":"no","login_lock_time":"0","psw_fail_num_str":"5"}"#.utf8), http)
                }
                let (authed, mode) = state.lock.withLock { (state.authed, state.loginMode) }
                if !authed || mode == "ok_still_locked" {
                    return (Data(#"{"wa_inner_version":"BD_ZTE_F40V1.0.0B05","imei":"860000000000009","network_type":"","ppp_status":""}"#.utf8), http)
                }
                return (Data(#"{"model_name":"MU3650","device_market_name":"F40","wa_inner_version":"BD_ZTE_F40V1.0.0B05","network_type":"5G","ppp_status":"ipv4_connected","modem_main_state":"modem_init_complete"}"#.utf8), http)
            }

            func resetCookies() {
                state.lock.withLock {
                    state.resetCookieCalls += 1
                    state.authed = false
                }
            }
        }

        let state = F40EdgeState()
        let transport = F40EdgeTransport(state: state)
        let creds = InMemoryCredentialStore()
        try creds.savePassword("f40_secret", for: "192.168.0.1")
        let client = RouterClient(transport: transport, credentials: creds, pollSleepNs: 1_000_000)

        // 1. `duplicateUser` on read-auth latches error across subsequent 2.5s polls (0 extra LOGINs) and preserves message
        let first = try await client.fetchOverview(ip: "192.168.0.1")
        #expect(first.snapshot.isLockedAwaitingReadPassword == true)
        #expect(first.snapshot.readAuthErrorMessage?.contains("网页后台") == true)
        #expect(state.lock.withLock { state.loginPosts } == 1)

        let second = try await client.fetchOverview(ip: "192.168.0.1")
        #expect(second.snapshot.isLockedAwaitingReadPassword == true)
        #expect(second.snapshot.readAuthErrorMessage == first.snapshot.readAuthErrorMessage)
        #expect(state.lock.withLock { state.loginPosts } == 1)

        // 2. Clearing read-auth latch permits a fresh attempt; if post-login re-fetch stays locked, session flag resets & latches
        await client.clearReadAuthLatch(for: "192.168.0.1")
        state.lock.withLock { state.loginMode = "ok_still_locked" }
        let third = try await client.fetchOverview(ip: "192.168.0.1")
        #expect(third.snapshot.isLockedAwaitingReadPassword == true)
        #expect(state.lock.withLock { state.loginPosts } == 2)
        // Next poll stays latched without hammering LOGIN again, AND stale Cookie header was cleared
        _ = try await client.fetchOverview(ip: "192.168.0.1")
        #expect(state.lock.withLock { state.loginPosts } == 2)
        #expect(state.lock.withLock { state.lastGetCookieHeader } == nil)

        // 2b. `verifyGatewayAndOptionalAuth` with `explicitPassword: nil` unconditionally clears read-auth latch and unlocks via saved password
        state.lock.withLock {
            state.loginMode = "ok"
            state.authed = false
        }
        let verifiedWithSaved = try await client.verifyGatewayAndOptionalAuth(ip: "192.168.0.1", explicitPassword: nil)
        #expect(verifiedWithSaved.snapshot.isLockedAwaitingReadPassword == false)
        #expect(state.lock.withLock { state.loginPosts } == 3)

        // 3. Cookie expiry on active session -> must call `resetCookies()` before re-login
        let resetsBeforeExpiry = state.lock.withLock { state.resetCookieCalls }

        // Expire session server-side while client believes read session is active
        state.lock.withLock { state.authed = false }
        let relogged = try await client.fetchOverview(ip: "192.168.0.1")
        #expect(relogged.snapshot.isLockedAwaitingReadPassword == false)
        #expect(state.lock.withLock { state.resetCookieCalls } == resetsBeforeExpiry + 1)

        // 4. F40 `blockDevice` authenticates BEFORE reading ACL (`LOGIN` precedes `ACL_GET`)
        state.lock.withLock {
            state.authed = false
            state.requestTrace.removeAll()
        }
        let targetDev = ConnectedDevice(
            id: "aa:bb:cc:dd:ee:11",
            displayMac: "AA:BB:CC:DD:EE:11",
            wireMac: "aa:bb:cc:dd:ee:11",
            name: "GuestPhone",
            ip: "192.168.0.55",
            isSelf: false
        )
        let selfIdentity = LocalNetworkIdentity(ipv4Addresses: ["192.168.0.10"], macAddressesLower: ["11:22:33:44:55:66"])
        try await client.blockDevice(
            ip: "192.168.0.1",
            device: targetDev,
            userIpAddr: "192.168.0.10",
            localIdentity: selfIdentity
        )
        let trace = state.lock.withLock { state.requestTrace }
        #expect(trace == ["LOGIN", "ACL_GET", "ACL_POST"])
    }

    @Test("Multi-model fixes: Lte_ca_status inactive tokens, NR band LTE filter, empty SIM caps, F50 Pro name, MU3353 T760 route & multi-batch diagnostics")
    func multiModelRadioSimSlotAclAndRedactionFixes() async throws {
        // 1. Non-MU3356 `Lte_ca_status` inactive values must NOT misclassify 5G SA as 5G NSA
        for inactiveStatus in ["0", "off", "OFF", "deactivated", "ca_deactivated", "false", "inactive"] {
            let json = """
            {
              "model_name": "MU5120",
              "wa_inner_version": "BD_ZTE_MU5120V1.0",
              "network_type": "5G",
              "ppp_status": "ipv4_connected",
              "nr5g_action_band": "n78",
              "Lte_ca_status": "\(inactiveStatus)"
            }
            """
            let parsed = try TelemetryParser.parseOverview(data: Data(json.utf8))
            #expect(parsed.snapshot.networkBadge == "5G SA", "Lte_ca_status=\(inactiveStatus) must stay 5G SA")
        }

        // 2. `extractNrBandFromWanActiveBand` rejects LTE/4G/FDD/TDD/B* tokens while keeping pure NR bands
        let lteOnlyPayload = Data("""
        {
          "model_name": "MU5120",
          "wa_inner_version": "BD_ZTE_MU5120V1.0",
          "network_type": "5G",
          "ppp_status": "ipv4_connected",
          "wan_active_band": "LTE BAND 3"
        }
        """.utf8)
        let lteOnlyParsed = try TelemetryParser.parseOverview(data: lteOnlyPayload)
        #expect(lteOnlyParsed.snapshot.primaryBand != "B3")

        let pureNrPayload = Data("""
        {
          "model_name": "MU5120",
          "wa_inner_version": "BD_ZTE_MU5120V1.0",
          "network_type": "5G",
          "ppp_status": "ipv4_connected",
          "wan_active_band": "NR5G_SA_n78"
        }
        """.utf8)
        let pureNrParsed = try TelemetryParser.parseOverview(data: pureNrPayload)
        #expect(pureNrParsed.snapshot.primaryBand == "N78")

        // 3. `resolveSimSlotScheme` ignores empty capability keys and preserves fallbackScheme
        let coldDualProfile = ZteDeviceProfile(
            family: .u30,
            displayName: "U30 Air",
            simSlotScheme: .dualSlot01,
            writeSupportTier: .verified,
            requiresAuthForRead: false,
            defaultSupportedCards: [.sim1, .sim2],
            probedModelName: "MU5350"
        )
        let emptyCapPayload = Data("""
        {
          "model_name": "MU5350",
          "wa_inner_version": "BD_ZTE_U30AIRV1.0",
          "dual_sim_support": "",
          "is_support_psim": "",
          "sim_slot": "0",
          "network_type": "5G",
          "ppp_status": "ipv4_connected"
        }
        """.utf8)
        let emptyCapParsed = try TelemetryParser.parseOverview(data: emptyCapPayload, expectedProfile: coldDualProfile)
        #expect(emptyCapParsed.snapshot.simSlotScheme == .dualSlot01)

        // 4. `device_market_name` containing `"F50 Pro"` matches `.f50Pro` (never `.f50`)
        let marketPayload = Data("""
        {
          "model_name": "UNKNOWN_DEV",
          "device_market_name": "ZTE F50 Pro 5G",
          "wa_inner_version": "BD_TEST",
          "network_type": "5G",
          "ppp_status": "ipv4_connected"
        }
        """.utf8)
        let marketParsed = try TelemetryParser.parseOverview(data: marketPayload)
        #expect(marketParsed.snapshot.deviceFamily == .f50Pro)

        // 5. `normalizeBandToken` leading empty delimiter (`;N78`) & `parseBlacklistEntries` malformed/duplicate MAC filter
        let leadingSemiPayload = Data("""
        {
          "model_name": "MU3356",
          "wa_inner_version": "BD_ZTE_F50PROV1.0.0B28",
          "network_type": "5G",
          "ppp_status": "ipv4_connected",
          "Nr_bands": ";n78"
        }
        """.utf8)
        let leadingSemiParsed = try TelemetryParser.parseOverview(data: leadingSemiPayload)
        #expect(leadingSemiParsed.snapshot.primaryBand == "N78")

        let aclResp = TelemetryParser.AclWireResponse(
            aclMode: "2",
            blackMacList: "aa:bb:cc:dd:ee:01;invalid;00:00:00:00:00:00;AA:BB:CC:DD:EE:01;aa:bb:cc:dd:ee:02",
            blackNameList: "Phone1;Bad;Zero;DupPhone1;Phone2",
            hasCompleteFields: true
        )
        let blocked = TelemetryParser.parseBlacklistEntries(acl: aclResp, hostNameOverrides: [:])
        #expect(blocked.map { $0.wireMac } == ["aa:bb:cc:dd:ee:01", "aa:bb:cc:dd:ee:02"])

        // 6. MU3353 routes through `t760GenericCmdList` (cold start = 2 GETs, steady state = 1 GET)
        //    so fallback `Z5g_*` / `wan_active_band` / `monthly_*` / `cpu_temp` keys work while preserving
        //    cold-start `hardware_version` and SIM capability flags (`is_support_esim_cm`).
        final class Mu3353Transport: RouterHTTPTransport, @unchecked Sendable {
            let lock = NSLock()
            var queries: [String] = []
            var failDiagnosticSimBatch = false
            func send(_ request: URLRequest, isWrite: Bool) async throws -> (Data, HTTPURLResponse) {
                let q = request.url?.query ?? ""
                lock.withLock { queries.append(q) }
                let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                if q.contains("Z5g_rsrp") {
                    return (Data(#"{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","network_type":"SA","ppp_status":"ipv4_ipv6_connected","Z5g_rsrp":"-83","Z5g_rsrq":"-9","Z5g_SINR":"21","wan_active_band":"NR5G BAND 78","monthly_rx_bytes":"3000","monthly_tx_bytes":"2000","cpu_temp":"45000","network_information":""}"#.utf8), http)
                }
                if q.contains("device_market_name") {
                    return (Data(#"{"model_name":"MU3353","device_market_name":"F50 Pro","imei":"860000111122223","sim_iccid":"89860123456789012345","hardware_version":"HW_3353_REV2"}"#.utf8), http)
                }
                if q.contains("nr5g_action_band") {
                    return (Data(#"{"nr5g_action_band":"n78","nr5g_pci":"123","pm_sensor_mdm":"44","realtime_rx_bytes":"1200","Z5g_rsrp":""}"#.utf8), http)
                }
                if q.contains("cur_sim_slot") {
                    if lock.withLock({ failDiagnosticSimBatch }) {
                        throw URLError(.timedOut)
                    }
                    return (Data(#"{"cur_sim_slot":"1","sim_card_type":"esim","user_ip_addr":"192.168.0.55"}"#.utf8), http)
                }
                // Initial `overviewCmdList` probe
                return (Data(#"{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","hardware_version":"HW_3353_REV2","is_support_psim":"1","is_support_esim_cm":"1","is_support_esim_ct":"1","is_support_esim_cu":"1","network_type":"SA","ppp_status":"ipv4_ipv6_connected","network_information":"","cpu_temperature":"","flux_monthly_rx_bytes":"","flux_monthly_tx_bytes":""}"#.utf8), http)
            }
            func resetCookies() {}
        }
        let mu3353Transport = Mu3353Transport()
        let mu3353Client = RouterClient(transport: mu3353Transport, credentials: InMemoryCredentialStore())
        let coldRes = try await mu3353Client.fetchOverview(ip: "192.168.0.1")
        let coldQueries = mu3353Transport.lock.withLock { mu3353Transport.queries }
        #expect(coldQueries.count == 2)
        #expect(coldQueries[0].contains("network_information") && !coldQueries[0].contains("Z5g_rsrp"))
        #expect(coldQueries[1].contains("Z5g_rsrp") && coldQueries[1].contains("monthly_rx_bytes"))
        #expect(coldRes.snapshot.deviceFamily == .f50Pro)
        #expect(coldRes.snapshot.hardwareVersion == "HW_3353_REV2")
        #expect(coldRes.snapshot.primaryBand == "N78")
        #expect(coldRes.snapshot.rsrp == -83)
        #expect(coldRes.snapshot.sinr == 21)
        #expect(coldRes.snapshot.cpuTempC == 45)
        #expect(coldRes.rxBytes == 3000)
        #expect(coldRes.txBytes == 2000)
        #expect(coldRes.snapshot.supportedCards == [.sim1, .sim2, .esimCM, .esimCT, .esimCU])

        let warmRes = try await mu3353Client.fetchOverview(ip: "192.168.0.1")
        let warmQueries = mu3353Transport.lock.withLock { mu3353Transport.queries }
        #expect(warmQueries.count == 3)
        #expect(warmQueries[2].contains("Z5g_rsrp"))
        #expect(warmRes.snapshot.hardwareVersion == "HW_3353_REV2")
        #expect(warmRes.snapshot.supportedCards == [.sim1, .sim2, .esimCM, .esimCT, .esimCU])

        // 6b. Multi-batch diagnostic snapshot merges all supplementary cmd lists without duplicates,
        //     preserves non-empty values over empty strings, redacts PII recursively, and tolerates optional batch failure.
        mu3353Transport.lock.withLock { mu3353Transport.queries.removeAll() }
        let mergedDiag = try await mu3353Client.fetchRedactedDiagnosticJSON(ip: "192.168.0.1")
        let diagQueries = mu3353Transport.lock.withLock { mu3353Transport.queries }
        #expect(diagQueries.count == 5)
        #expect(Set(diagQueries).count == 5)
        let mergedObj = try #require(JSONSerialization.jsonObject(with: Data(mergedDiag.utf8)) as? [String: Any])
        #expect(mergedObj["Z5g_rsrp"] as? String == "-83") // NOT overwritten by empty "" from `nr5g_action_band` batch
        #expect(mergedObj["nr5g_action_band"] as? String == "n78")
        #expect(mergedObj["pm_sensor_mdm"] as? String == "44")
        #expect(mergedObj["cur_sim_slot"] as? String == "1")
        #expect(mergedObj["hardware_version"] as? String == "HW_3353_REV2")
        #expect(mergedObj["imei"] as? String == "<redacted>")
        #expect(mergedObj["sim_iccid"] as? String == "<redacted>")
        #expect(mergedObj["user_ip_addr"] as? String == "<redacted>")

        mu3353Transport.lock.withLock { mu3353Transport.failDiagnosticSimBatch = true }
        let degradedDiag = try await mu3353Client.fetchRedactedDiagnosticJSON(ip: "192.168.0.1")
        let degradedObj = try #require(JSONSerialization.jsonObject(with: Data(degradedDiag.utf8)) as? [String: Any])
        #expect(degradedObj["Z5g_rsrp"] as? String == "-83")
        #expect(degradedObj["nr5g_action_band"] as? String == "n78")
        #expect(degradedObj["cur_sim_slot"] == nil)

        // 7. Diagnostic redaction scrubs `ppp_passwd` and `zsidn`
        let diagJSON = Data(#"{"model_name":"MU3356","ppp_passwd":"s3cr3t","zsidn":"SESSION123","nested":{"user_passwd":"abc"}}"#.utf8)
        let redacted = try #require(TelemetryParser.redactDiagnosticPayload(data: diagJSON))
        #expect(!redacted.contains("s3cr3t"))
        #expect(!redacted.contains("SESSION123"))
        #expect(!redacted.contains("\"abc\""))

        // 8. POST `URLError` (`.cannotConnectToHost` and `.timedOut`) map cleanly to localized `RouterClientError`
        final class FailingPostTransport: RouterHTTPTransport, @unchecked Sendable {
            let errorCode: URLError.Code
            init(errorCode: URLError.Code) { self.errorCode = errorCode }
            func send(_ request: URLRequest, isWrite: Bool) async throws -> (Data, HTTPURLResponse) {
                if request.httpMethod == "POST" {
                    throw URLError(errorCode)
                }
                let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data(#"{"model_name":"MU3356","wa_inner_version":"BD_ZTE_F50PROV1.0.0B28","cr_version":"CR_1","LD":"LD_1","loginfo":"no","login_lock_time":"0","psw_fail_num_str":"5"}"#.utf8), http)
            }
            func resetCookies() {}
        }
        let failCreds = InMemoryCredentialStore()
        try failCreds.savePassword("pw", for: "192.168.0.1")
        let failClient = RouterClient(transport: FailingPostTransport(errorCode: .cannotConnectToHost), credentials: failCreds)
        do {
            try await failClient.renameDevice(ip: "192.168.0.1", wireMac: "aa:bb:cc:dd:ee:01", newName: "Test")
            Issue.record("Expected RouterClientError.networkFailure")
        } catch RouterClientError.networkFailure(let msg) {
            #expect(msg.contains("无法连接 192.168.0.1"))
        }

        let timeoutClient = RouterClient(transport: FailingPostTransport(errorCode: .timedOut), credentials: failCreds)
        do {
            try await timeoutClient.renameDevice(ip: "192.168.0.1", wireMac: "aa:bb:cc:dd:ee:01", newName: "Test")
            Issue.record("Expected RouterClientError.operationTimedOut")
        } catch RouterClientError.operationTimedOut {
            // Expected localized timeout error
        }
    }

    @Test("SmsComposerHelper CRLF normalization, recipient validation, and ZteDateFormatter exact DateFormatter equivalence")
    func smsCrlfNormalizationAndFastDateFormatterEquivalence() throws {
        // 1. CRLF and CR normalize identically to LF in count and UCS-2BE hex encoding
        let crlf = "Hi\r\n世界\r!"
        let lf = "Hi\n世界\n!"
        #expect(SmsComposerHelper.counterInfo(for: crlf) == SmsComposerHelper.counterInfo(for: lf))
        #expect(SmsComposerHelper.counterInfo(for: crlf).codeUnits == 7)
        #expect(SmsComposerHelper.encodeUnicodeHex(crlf) == SmsComposerHelper.encodeUnicodeHex(lf))

        // 2. `isValidRecipient` rejects punctuation-only / overlong inputs and accepts valid numbers
        #expect(SmsComposerHelper.isValidRecipient("+++") == false)
        #expect(SmsComposerHelper.isValidRecipient("***") == false)
        #expect(SmsComposerHelper.isValidRecipient("") == false)
        #expect(SmsComposerHelper.isValidRecipient("123456789012345678901") == false)
        #expect(SmsComposerHelper.isValidRecipient("+8610086") == true)
        #expect(SmsComposerHelper.isValidRecipient("*#06#") == true)

        // 3. `ZteDateFormatter.formatDisplayTime` matches legacy `DateFormatter` byte-for-byte across dates & timezones
        func legacyFormat(_ date: Date, now: Date, calendar: Calendar) -> String {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.calendar = calendar
            df.timeZone = calendar.timeZone
            if calendar.isDate(date, inSameDayAs: now) {
                df.dateFormat = "HH:mm"
                return df.string(from: date)
            }
            if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
               calendar.isDate(date, inSameDayAs: yesterday) {
                df.dateFormat = "HH:mm"
                return "昨天 \(df.string(from: date))"
            }
            let yearNow = calendar.component(.year, from: now)
            let yearMsg = calendar.component(.year, from: date)
            df.dateFormat = (yearNow == yearMsg) ? "MM/dd HH:mm" : "yy/MM/dd HH:mm"
            return df.string(from: date)
        }

        for tzSeconds in [8 * 3600, 0, -5 * 3600] {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(secondsFromGMT: tzSeconds)!
            let quarterHours = tzSeconds / 900
            let tzToken = quarterHours >= 0 ? String(format: "+%02d", quarterHours) : String(format: "%03d", quarterHours)
            let now = cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 14, minute: 30, second: 0))!
            let rawSamples: [String] = [
                "26,06,15,00,00,00,\(tzToken)",
                "26,06,15,09,05,00,\(tzToken)",
                "26,06,15,23,59,00,\(tzToken)",
                "26,06,14,00,00,00,\(tzToken)",
                "26,06,14,23,59,00,\(tzToken)",
                "26,01,01,08,07,00,\(tzToken)",
                "25,12,31,23,59,00,\(tzToken)",
            ]
            for raw in rawSamples {
                let parsedDate = try #require(ZteDateFormatter.parseSmsDate(raw))
                let fast = ZteDateFormatter.formatDisplayTime(raw, now: now, calendar: cal)
                let legacy = legacyFormat(parsedDate, now: now, calendar: cal)
                #expect(fast == legacy, "Mismatch for \(raw) in tz \(tzSeconds): \(fast) vs \(legacy)")
            }
        }
    }

    @Test("AppUpdater handles mac-v* tags, excludes .exe.sha256, falls back to GitHub list on single-platform hotfix, and guards cancel/writeLock")
    @MainActor
    func appUpdaterMacTagsExeShaExclusionHotfixFallbackAndCancelRace() async throws {
        let zipPayload = Data("fake-mac-zip-payload".utf8)
        let zipSha = SHA256.hash(data: zipPayload).map { String(format: "%02x", $0) }.joined()

        final class UpdaterEdgeTransport: UpdaterHTTPTransport, @unchecked Sendable {
            let lock = NSLock()
            let zipPayload: Data
            let zipSha: String
            var slowDownload: Bool = false
            var githubListHits: Int = 0
            var downloadedFromBackup: Bool = false

            init(zipPayload: Data, zipSha: String) {
                self.zipPayload = zipPayload
                self.zipSha = zipSha
            }

            func getData(from url: URL, accept: String?) async throws -> (Data, HTTPURLResponse) {
                let s = url.absoluteString
                let http200 = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                if s.contains("cnb.example/latest.json") {
                    let body = """
                    {
                      "tag_name": "mac-v1.2.0",
                      "zip_url": "https://cnb.example/broken-primary.zip",
                      "sha256": "\(zipSha)",
                      "size": \(zipPayload.count),
                      "release_notes": "macOS hotfix",
                      "html_url": "https://cnb.example/releases/mac-v1.2.0"
                    }
                    """
                    return (Data(body.utf8), http200)
                }
                if s.contains("/releases/latest") {
                    // Simulate `/releases/latest` pointing to a Windows-only hotfix tag `win-v1.2.1`
                    let body = """
                    {
                      "tag_name": "win-v1.2.1",
                      "body": "Windows hotfix",
                      "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/win-v1.2.1",
                      "draft": false,
                      "prerelease": false,
                      "assets": [
                        {"name": "MiFiBar-Windows-x64-setup.exe", "size": 999, "browser_download_url": "https://gh.example/win.exe"},
                        {"name": "MiFiBar-Windows-x64-setup.exe.sha256", "size": 64, "browser_download_url": "https://gh.example/win.exe.sha256"}
                      ]
                    }
                    """
                    return (Data(body.utf8), http200)
                }
                if s.contains("/releases?per_page=10") {
                    lock.withLock { githubListHits += 1 }
                    let body = """
                    [
                      {
                        "tag_name": "win-v1.2.1",
                        "body": "Windows only",
                        "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/win-v1.2.1",
                        "draft": false,
                        "prerelease": false,
                        "assets": [
                          {"name": "MiFiBar-macOS-universal.zip", "size": 999, "browser_download_url": "https://gh.example/wrong-win.zip"}
                        ]
                      },
                      {
                        "tag_name": "mac-v1.2.0",
                        "body": "macOS hotfix",
                        "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/mac-v1.2.0",
                        "draft": false,
                        "prerelease": false,
                        "assets": [
                          {"name": "MiFiBar-macOS-universal.zip", "size": \(zipPayload.count), "browser_download_url": "https://gh.example/mac-v1.2.0.zip"},
                          {"name": "MiFiBar-Windows-x64-setup.exe.sha256", "size": 64, "browser_download_url": "https://gh.example/win.exe.sha256"},
                          {"name": "MiFiBar-macOS-universal.zip.sha256", "size": 64, "browser_download_url": "https://gh.example/mac-v1.2.0.zip.sha256"}
                        ]
                      }
                    ]
                    """
                    return (Data(body.utf8), http200)
                }
                if s.contains("mac-v1.2.0.zip.sha256") {
                    return (Data("\(zipSha)  MiFiBar-macOS-universal.zip\n".utf8), http200)
                }
                let http404 = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data(), http404)
            }

            func downloadFile(
                from url: URL,
                to destinationURL: URL,
                onProgress: @escaping @Sendable (Double) -> Void
            ) async throws -> HTTPURLResponse {
                if lock.withLock({ slowDownload }) {
                    onProgress(0.25)
                    try await Task.sleep(nanoseconds: 80_000_000)
                    onProgress(0.85)
                    throw CancellationError()
                }
                if url.absoluteString.contains("broken-primary.zip") {
                    throw AppUpdateError.networkFailed("primary down")
                }
                if url.absoluteString.contains("gh.example/mac-v1.2.0.zip") {
                    lock.withLock { downloadedFromBackup = true }
                    onProgress(1.0)
                    try zipPayload.write(to: destinationURL)
                    return HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                }
                throw AppUpdateError.networkFailed("unexpected url")
            }
        }

        final class MockPassVerifier: BundlePackageVerifying, @unchecked Sendable {
            func unpackAndVerify(
                zipURL: URL,
                stagingDirectory: URL,
                expectedBundleID: String,
                expectedVersion: String
            ) throws -> URL {
                let staged = stagingDirectory.appendingPathComponent("MiFiBar.app", isDirectory: true)
                try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
                return staged
            }
        }

        final class MockUpdateEnv: UpdateEnvironmentProviding, @unchecked Sendable {
            let currentVersion = "1.1.1"
            let currentBundleID = "com.mifibar.app"
            let currentBundleURL = URL(fileURLWithPath: "/Applications/MiFiBar.app")
            let canUpdateInPlace = true
            let lock = NSLock()
            var swapLaunched = false
            var terminated = false
            func launchDetachedSwapAndRelaunch(stagedAppURL: URL, targetAppURL: URL, stagingDirectory: URL) throws {
                lock.withLock { swapLaunched = true }
            }
            @MainActor func terminateCurrentApp() {
                lock.withLock { terminated = true }
            }
        }

        let transport = UpdaterEdgeTransport(zipPayload: zipPayload, zipSha: zipSha)
        let ghSource = GitHubReleaseSource(owner: "xxooioo", repo: "MiFiBar", name: "GitHub")
        let cnbSource = StaticManifestUpdateSource(
            name: "CNB",
            manifestURL: URL(string: "https://cnb.example/latest.json")!
        )

        // 1. GitHub `fetchRelease(matchingVersion: "1.2.0")` parses `mac-v1.2.0`, ignores `win-v1.2.1`, and excludes `.exe.sha256`
        let matched = try await ghSource.fetchRelease(matchingVersion: "1.2.0", using: transport, includePrerelease: false)
        #expect(matched?.version == "1.2.0")
        #expect(matched?.sha256DownloadURLs.map(\.absoluteString) == ["https://gh.example/mac-v1.2.0.zip.sha256"])

        // 2. `downloadVerifyAndInstall` falls back from broken CNB primary URL to GitHub `mac-v1.2.0` AND honors `canProceedBeforeTerminate`
        let env = MockUpdateEnv()
        let updater = AppUpdater(
            sources: [cnbSource, ghSource],
            transport: transport,
            verifier: MockPassVerifier(),
            environment: env
        )
        let rel = try await updater.checkForUpdates(includePrerelease: false)
        #expect(rel?.version == "1.2.0")

        do {
            try await updater.downloadVerifyAndInstall(
                release: rel!,
                canProceedBeforeTerminate: { false },
                onStageChange: { _ in }
            )
            Issue.record("Expected writeOperationInProgress when canProceedBeforeTerminate returns false")
        } catch AppUpdateError.writeOperationInProgress {
            // Expected: backup downloaded & verified, but swap was aborted cleanly before termination!
            #expect(transport.lock.withLock { transport.downloadedFromBackup } == true)
            #expect(env.lock.withLock { env.swapLaunched } == false)
            #expect(env.lock.withLock { env.terminated } == false)
        }

        // 3. Cancelling download in MiFiViewModel never reverts `.available` back to `.downloading`
        let suiteName = "com.mifibar.tests.updatercancel.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }
        transport.lock.withLock { transport.slowDownload = true }

        let vm = MiFiViewModel(
            defaults: defs,
            credentials: InMemoryCredentialStore(),
            routerClient: RouterClient(transport: MockTransport(), credentials: InMemoryCredentialStore()),
            ledgerStore: TrafficLedgerStore(defaults: defs, storageKey: "ledger"),
            routeMonitor: GatewayRouteMonitor(routerIPsOverride: { [] }, reachableOverride: { _ in false }),
            appUpdater: updater
        )
        await vm.checkForUpdates()
        guard case .available(let found) = vm.updateState else {
            Issue.record("Expected .available before cancel test")
            return
        }
        let installTask = Task { await vm.installAvailableUpdate() }
        try await Task.sleep(nanoseconds: 25_000_000)
        vm.cancelUpdateDownload()
        await installTask.value
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(vm.updateState == .available(found))
    }

    @Test("TrafficLedgerStore coalesces idle delta==0 writes, flushes cleanly, and preserves net delta across ICCID recovery")
    func trafficLedgerIdleCoalescingAndIccidRecoveryDelta() {
        let suiteName = "com.mifibar.tests.ledgerperf.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let store = TrafficLedgerStore(defaults: defs, storageKey: "ledger", calendar: cal)
        let giB: UInt64 = 1_073_741_824

        let t0 = cal.date(from: DateComponents(year: 2026, month: 6, day: 10, hour: 23, minute: 50, second: 0))!
        store.ingestReading(
            sim: .sim1,
            iccid: "89860111222233334444",
            modemMainState: "modem_init_complete",
            isSwitchingSim: false,
            rxBytes: 10 * giB,
            txBytes: 0,
            monthlyTimeSeconds: 3600,
            scheme: .singlePhysical,
            now: t0
        )
        #expect(store.hasPendingCoalescedWrite == false)

        // 1. Pure idle `delta == 0` tick 5 seconds later coalesces without immediate UserDefaults write
        let tIdle = t0.addingTimeInterval(5)
        store.ingestReading(
            sim: .sim1,
            iccid: "89860111222233334444",
            modemMainState: "modem_init_complete",
            isSwitchingSim: false,
            rxBytes: 10 * giB,
            txBytes: 0,
            monthlyTimeSeconds: 3605,
            scheme: .singlePhysical,
            now: tIdle
        )
        #expect(store.hasPendingCoalescedWrite == true)

        // Explicit flush clears pending flag
        store.flushIfNeeded(now: tIdle)
        #expect(store.hasPendingCoalescedWrite == false)

        // Idle tick >= 60s later flushes automatically
        let t65 = tIdle.addingTimeInterval(65)
        store.ingestReading(
            sim: .sim1,
            iccid: "89860111222233334444",
            modemMainState: "modem_init_complete",
            isSwitchingSim: false,
            rxBytes: 10 * giB,
            txBytes: 0,
            monthlyTimeSeconds: 3670,
            scheme: .singlePhysical,
            now: t65
        )
        #expect(store.hasPendingCoalescedWrite == false)

        // 2. Temporary empty ICCID during reboot accumulates post-reboot usage on `fallbackSlotKey`, then ICCID recovers
        let tDrop1 = cal.date(from: DateComponents(year: 2026, month: 6, day: 11, hour: 0, minute: 5, second: 0))!
        store.ingestReading(
            sim: .sim1,
            iccid: "",
            modemMainState: "modem_init_complete",
            isSwitchingSim: false,
            rxBytes: 1 * giB,
            txBytes: 0,
            monthlyTimeSeconds: 120,
            scheme: .singlePhysical,
            now: tDrop1
        )
        store.ingestReading(
            sim: .sim1,
            iccid: "",
            modemMainState: "modem_init_complete",
            isSwitchingSim: false,
            rxBytes: 2 * giB,
            txBytes: 0,
            monthlyTimeSeconds: 180,
            scheme: .singlePhysical,
            now: tDrop1.addingTimeInterval(60)
        )
        // ICCID comes back at 2.5 GiB -> must preserve 1 GiB accumulated during fallback + 0.5 GiB new delta = 11.5 GiB total (not 10 GiB!)
        let tRecover = tDrop1.addingTimeInterval(120)
        store.ingestReading(
            sim: .sim1,
            iccid: "89860111222233334444",
            modemMainState: "modem_init_complete",
            isSwitchingSim: false,
            rxBytes: (2 * giB) + (giB / 2),
            txBytes: 0,
            monthlyTimeSeconds: 240,
            scheme: .singlePhysical,
            now: tRecover
        )
        let summary = store.summary(for: .sim1, scheme: .singlePhysical, now: tRecover)
        #expect(abs(summary.usedGB - 11.5) < 0.01)
    }

    @Test("MiFiViewModel throttles volatile cachedSnapshot writes to >=60s, flushes on close, and persists core metadata immediately")
    @MainActor
    func cachedSnapshot60sCoalescingAndCoreMetadataFlush() async throws {
        let suiteName = "com.mifibar.tests.snapcoalesce.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }

        final class SnapshotCoalesceState: @unchecked Sendable {
            let lock = NSLock()
            var currentTime: Date
            var rsrp: Int = -90
            var cpuTemp: Int = 40
            var firmware: String = "F50ProV1.0.0B28"
            init(t0: Date) { self.currentTime = t0 }
        }

        let t0 = Date(timeIntervalSince1970: 1_780_000_000)
        let state = SnapshotCoalesceState(t0: t0)

        let transport = MockTransport()
        transport.handler = { _ in
            let (curRsrp, curTemp, curFw) = state.lock.withLock { (state.rsrp, state.cpuTemp, state.firmware) }
            let json = """
            {
              "model_name": "MU3356",
              "cr_version": "MU3356V1.0.0B28",
              "wa_inner_version": "\(curFw)",
              "hardware_version": "F50ProHW1.0",
              "is_support_psim": "1",
              "is_support_esim_ct": "1",
              "is_support_esim_cu": "1",
              "sim_slot": "12",
              "sim_iccid": "89860300000000000001",
              "mc_modem_main_state": "modem_init_complete",
              "ppp_status": "ppp_connected",
              "network_type": "5G",
              "network_provider_fullname": "中国电信",
              "network_signalbar": "4",
              "network_information": {
                "nr_rsrp": "\(curRsrp)",
                "Nr_snr": "18",
                "nr_rsrq": "-10",
                "Nr_bands": "78",
                "Nr_band_widths": "100000",
                "Nr_pci": "120"
              },
              "cpu_temperature": "\(curTemp)",
              "flux_monthly_rx_bytes": 1000000000,
              "flux_monthly_tx_bytes": 200000000,
              "flux_monthly_time": 70000,
              "flux_realtime_rx_thrpt": 1200000,
              "flux_realtime_tx_thrpt": 100000,
              "sms_unread_num": 0,
              "station_list": []
            }
            """
            return (200, json)
        }

        let creds = InMemoryCredentialStore()
        let client = RouterClient(transport: transport, credentials: creds)
        let ledger = TrafficLedgerStore(defaults: defs, storageKey: "ledger")
        let monitor = GatewayRouteMonitor(
            routerIPsOverride: { ["192.168.0.1"] },
            reachableOverride: { $0 == "192.168.0.1" }
        )
        let vm = MiFiViewModel(
            defaults: defs,
            credentials: creds,
            routerClient: client,
            ledgerStore: ledger,
            routeMonitor: monitor,
            backgroundSampling: .disabled,
            nowProvider: { state.lock.withLock { state.currentTime } }
        )
        defer { vm.stopMonitoring() }

        func decodedCachedSnapshot() -> OverviewSnapshot? {
            guard let data = defs.data(forKey: "com.mifibar.cache.snapshot") else { return nil }
            return try? JSONDecoder().decode(OverviewSnapshot.self, from: data)
        }

        vm.popoverDidOpen()
        await vm.refreshNow()
        #expect(vm.isOnline == true)
        #expect(decodedCachedSnapshot()?.rsrp == -90.0)

        // Volatile changes at +45s (< 60s) update live snapshot but do NOT flush cachedSnapshot to UserDefaults
        state.lock.withLock {
            state.currentTime = t0.addingTimeInterval(45)
            state.rsrp = -82
            state.cpuTemp = 47
        }
        await vm.refreshNow()
        #expect(vm.snapshot?.rsrp == -82.0)
        #expect(vm.snapshot?.cpuTempC == 47)
        #expect(decodedCachedSnapshot()?.rsrp == -90.0)

        // At +61s (>= 60s), volatile snapshot flushes once
        state.lock.withLock {
            state.currentTime = t0.addingTimeInterval(61)
            state.rsrp = -78
        }
        await vm.refreshNow()
        #expect(decodedCachedSnapshot()?.rsrp == -78.0)

        // Subsequent volatile change (+65s) coalesces until popoverDidClose() flushes it
        state.lock.withLock {
            state.currentTime = t0.addingTimeInterval(65)
            state.rsrp = -74
        }
        await vm.refreshNow()
        #expect(decodedCachedSnapshot()?.rsrp == -78.0)

        vm.popoverDidClose()
        #expect(decodedCachedSnapshot()?.rsrp == -74.0)

        // Core metadata change (firmwareVersion) flushes immediately without waiting 60s
        state.lock.withLock {
            state.currentTime = t0.addingTimeInterval(68)
            state.firmware = "F50ProV1.0.0B29"
            state.rsrp = -72
        }
        vm.popoverDidOpen()
        await vm.refreshNow()
        #expect(vm.snapshot?.firmwareVersion == "F50ProV1.0.0B29")
        #expect(decodedCachedSnapshot()?.firmwareVersion == "F50ProV1.0.0B29")
        #expect(decodedCachedSnapshot()?.rsrp == -72.0)

        vm.popoverDidClose()
    }

    @Test("F40 verifyGatewayAndOptionalAuth with explicit new password skips stale saved password on initial probe")
    func f40VerifyGatewayExplicitPasswordSkipsStaleSavedPasswordProbe() async throws {
        let oldSecret = "f40_stale_old"
        let newSecret = "f40_fresh_new"
        let ldNonce = "F40_LD_LAST_ATTEMPT"
        let expectedNewDigest = ZteCrypto.loginPasswordDigest(password: newSecret, ld: ldNonce)

        final class F40StaleCredTransport: RouterHTTPTransport, @unchecked Sendable {
            let lock = NSLock()
            let ldNonce: String
            let expectedNewDigest: String
            var loginDigests: [String] = []
            var remainingAttempts: Int = 1
            var lockSeconds: Int = 0
            var activeZsidn: String?

            init(ldNonce: String, expectedNewDigest: String) {
                self.ldNonce = ldNonce
                self.expectedNewDigest = expectedNewDigest
            }

            func send(_ request: URLRequest, isWrite: Bool) async throws -> (Data, HTTPURLResponse) {
                let q = request.url?.query ?? ""
                let cookie = request.value(forHTTPHeaderField: "Cookie")

                if request.httpMethod == "POST" {
                    let bodyStr = String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
                    if bodyStr.contains("goformId=LOGIN") {
                        let postedDigest = bodyStr
                            .split(separator: "&")
                            .first(where: { $0.hasPrefix("password=") })
                            .map { String($0.dropFirst("password=".count)) } ?? ""
                        return lock.withLock {
                            loginDigests.append(postedDigest)
                            if postedDigest == expectedNewDigest && lockSeconds == 0 {
                                activeZsidn = "ZSIDN_FRESH_OK"
                                remainingAttempts = 5
                                let http = HTTPURLResponse(
                                    url: request.url!,
                                    statusCode: 200,
                                    httpVersion: "HTTP/1.0",
                                    headerFields: ["Set-Cookie": "zsidn=ZSIDN_FRESH_OK; HttpOnly"]
                                )!
                                return (Data(#"{"result":"0"}"#.utf8), http)
                            }
                            remainingAttempts = 0
                            lockSeconds = 300
                            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.0", headerFields: nil)!
                            return (Data(#"{"result":"3"}"#.utf8), http)
                        }
                    }
                }

                let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.0", headerFields: nil)!
                if q.contains("loginfo") {
                    let (rem, lockSec) = lock.withLock { (remainingAttempts, lockSeconds) }
                    return (
                        Data(#"{"model_name":"MU3650","device_market_name":"F40","wa_inner_version":"BD_ZTE_F40V1.0.0B05","cr_version":"","loginfo":"no","login_lock_time":"\#(lockSec)","psw_fail_num_str":"\#(rem)"}"#.utf8),
                        http
                    )
                }
                if q.contains("cmd=LD") {
                    return (Data(#"{"LD":"\#(ldNonce)"}"#.utf8), http)
                }
                if q.contains("psw_fail_num_str,login_lock_time") {
                    let (rem, lockSec) = lock.withLock { (remainingAttempts, lockSeconds) }
                    return (Data(#"{"psw_fail_num_str":"\#(rem)","login_lock_time":"\#(lockSec)"}"#.utf8), http)
                }

                let isAuthed = lock.withLock {
                    guard let z = activeZsidn else { return false }
                    return cookie?.contains("zsidn=\(z)") == true
                }
                if !isAuthed {
                    return (
                        Data(#"{"wa_inner_version":"BD_ZTE_F40V1.0.0B05","imei":"860000000000001","network_type":"","ppp_status":""}"#.utf8),
                        http
                    )
                }
                return (
                    Data(#"{"model_name":"MU3650","device_market_name":"F40","wa_inner_version":"BD_ZTE_F40V1.0.0B05","network_type":"5G","ppp_status":"ipv4_connected","network_signalbar":"4"}"#.utf8),
                    http
                )
            }

            func resetCookies() {
                lock.withLock { activeZsidn = nil }
            }
        }

        let transport = F40StaleCredTransport(ldNonce: ldNonce, expectedNewDigest: expectedNewDigest)
        let creds = InMemoryCredentialStore()
        try creds.savePassword(oldSecret, for: "192.168.0.1")
        let client = RouterClient(transport: transport, credentials: creds)

        // 1. Explicit new password must NOT let initial `fetchOverview` burn the last attempt with `oldSecret`!
        let unlocked = try await client.verifyGatewayAndOptionalAuth(
            ip: "192.168.0.1",
            explicitPassword: newSecret
        )
        #expect(unlocked.snapshot.deviceFamily == .f40RedCap)
        #expect(unlocked.snapshot.isLockedAwaitingReadPassword == false)
        #expect(unlocked.snapshot.isConnected == true)
        #expect(transport.lock.withLock { transport.loginDigests } == [expectedNewDigest])

        // 2. Empty/nil explicitPassword still uses `allowSessionAuth: true` to unlock via saved password
        try creds.savePassword(newSecret, for: "192.168.0.1")
        await client.resetSession()
        let unlockedViaEmpty = try await client.verifyGatewayAndOptionalAuth(
            ip: "192.168.0.1",
            explicitPassword: ""
        )
        #expect(unlockedViaEmpty.snapshot.isLockedAwaitingReadPassword == false)
        #expect(transport.lock.withLock { transport.loginDigests.count } == 2)
    }

    @Test("Traffic ledger possible-gap warning: distinguishes computer vs MiFi reboot, ignores awake quick reboot, flags offline/rollback gaps, and clears on calibrate/dismiss/new cycle")
    @MainActor
    func trafficLedgerPossibleGapLifecycleAndLegacyCompat() throws {
        let suiteName = "com.mifibar.tests.gaplifecycle.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let giB: UInt64 = 1_073_741_824
        let iccid = "89860300000000008888"

        // 0. Legacy v1.1.2 JSON without `gapCycleKey` / `lastGapAt` decodes cleanly with `hasPossibleGap == false`
        let legacyJSON = """
        {
          "lastObservedCardKey": "iccid:LEGACY",
          "lastActiveSimRaw": "12",
          "slotToCardKey": {"12": "iccid:LEGACY"},
          "records": {
            "iccid:LEGACY": {
              "cardKey": "iccid:LEGACY",
              "simOptionRaw": "12",
              "usedBytes": 1073741824,
              "storedCycleKey": 20261201,
              "monthlyUsedBytes": 1073741824,
              "storedMonthKey": 202612,
              "dailyUsedBytes": 0,
              "storedDayKey": 20261207,
              "lastRawBytes": 1073741824,
              "lastRawTime": 3600,
              "quotaGB": 100,
              "resetDay": 1,
              "storedCycleStart": 817747200,
              "pendingDropCount": 0,
              "needsReanchor": false
            }
          }
        }
        """.data(using: .utf8)!
        defs.set(legacyJSON, forKey: "legacyLedger")
        let legacyStore = TrafficLedgerStore(defaults: defs, storageKey: "legacyLedger", calendar: cal)
        let dec7Noon = cal.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 12, minute: 0, second: 0))!
        let legacySum = legacyStore.summary(for: .sim2, now: dec7Noon)
        #expect(abs(legacySum.usedGB - 1.0) < 0.001)
        #expect(legacySum.hasPossibleGap == false)

        let store = TrafficLedgerStore(defaults: defs, storageKey: "ledger", calendar: cal)
        let t0 = cal.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 9, minute: 0, second: 0))!

        // 1. Seed 10 GiB, then simulate pure computer reboot / 3h sleep while pocket Wi-Fi stays powered on (10 -> 13 GiB)
        store.ingestReading(
            sim: .sim2, iccid: iccid, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 10 * giB, txBytes: 0, monthlyTimeSeconds: 5_000, now: t0
        )
        let t1 = cal.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 12, minute: 0, second: 0))!
        store.ingestReading(
            sim: .sim2, iccid: iccid, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 13 * giB, txBytes: 0, monthlyTimeSeconds: 15_800, now: t1
        )
        let afterPcReboot = store.summary(for: .sim2, now: t1)
        #expect(abs(afterPcReboot.usedGB - 13.0) < 0.001)
        #expect(afterPcReboot.hasPossibleGap == false)

        // 2. Awake desk quick pocket Wi-Fi unplug/reboot (`preRebootBlindSeconds = 300s <= 600s`, `isZeroStart == true`) -> NO false alarm!
        let tAwakeDrop1 = t1.addingTimeInterval(330) // 12:05:30, router up 30s -> blind window = 300s
        let tAwakeDrop2 = t1.addingTimeInterval(333)
        store.ingestReading(
            sim: .sim2, iccid: iccid, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: UInt64(0.2 * Double(giB)), txBytes: 0, monthlyTimeSeconds: 30, now: tAwakeDrop1
        )
        store.ingestReading(
            sim: .sim2, iccid: iccid, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: UInt64(0.3 * Double(giB)), txBytes: 0, monthlyTimeSeconds: 33, now: tAwakeDrop2
        )
        let afterAwakeReboot = store.summary(for: .sim2, now: tAwakeDrop2)
        #expect(abs(afterAwakeReboot.usedGB - 13.3) < 0.001)
        #expect(afterAwakeReboot.hasPossibleGap == false)

        // Normal awake usage before closing lid (`0.3 -> 0.5 GiB`, `monthlyTime = 1500s` -> `13.5 GiB`, no gap)
        let tBeforeLidClose = cal.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 12, minute: 30, second: 0))!
        store.ingestReading(
            sim: .sim2, iccid: iccid, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: UInt64(0.5 * Double(giB)), txBytes: 0, monthlyTimeSeconds: 1_500, now: tBeforeLidClose
        )
        #expect(abs(store.summary(for: .sim2, now: tBeforeLidClose).usedGB - 13.5) < 0.001)
        #expect(store.summary(for: .sim2, now: tBeforeLidClose).hasPossibleGap == false)

        // 3. Laptop lid closed for ~1.5 hours, pocket Wi-Fi reboots 3 minutes before wake (`isZeroStart == true`, `preRebootBlindSeconds > 600s`)
        //    Post-reboot 0.2 GiB is recovered (13.7 GiB), AND `hasPossibleGap` flags pre-reboot blind window!
        let tLidWake1 = cal.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 14, minute: 6, second: 0))!
        let tLidWake2 = tLidWake1.addingTimeInterval(3)
        store.ingestReading(
            sim: .sim2, iccid: iccid, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: UInt64(0.1 * Double(giB)), txBytes: 0, monthlyTimeSeconds: 180, now: tLidWake1
        )
        #expect(store.summary(for: .sim2, now: tLidWake1).hasPossibleGap == false) // pending 2nd confirm
        store.ingestReading(
            sim: .sim2, iccid: iccid, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: UInt64(0.2 * Double(giB)), txBytes: 0, monthlyTimeSeconds: 183, now: tLidWake2
        )
        let lidGapSum = store.summary(for: .sim2, now: tLidWake2)
        #expect(abs(lidGapSum.usedGB - 13.7) < 0.001)
        #expect(lidGapSum.hasPossibleGap == true)
        #expect(lidGapSum.gapNoticeText(now: tLidWake2, calendar: cal).contains("今日 14:06"))
        #expect(lidGapSum.gapNoticeText(now: tLidWake2, calendar: cal).contains("随身 Wi-Fi 重启"))
        #expect(store.summary(for: .sim1, now: tLidWake2).hasPossibleGap == false) // SIM isolation

        // Dismiss clears warning and persists across reload
        store.dismissGapWarning(for: .sim2, now: tLidWake2)
        #expect(store.summary(for: .sim2, now: tLidWake2).hasPossibleGap == false)
        let reloadedAfterDismiss = TrafficLedgerStore(defaults: defs, storageKey: "ledger", calendar: cal)
        #expect(reloadedAfterDismiss.summary(for: .sim2, now: tLidWake2).hasPossibleGap == false)

        // Normal usage reaches 5.0 GiB raw (`monthlyTime = 18_000s` -> `18.5 GiB` cycle total) before overnight/long sleep
        let tAfternoon = cal.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 15, minute: 0, second: 0))!
        store.ingestReading(
            sim: .sim2, iccid: iccid, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 5 * giB, txBytes: 0, monthlyTimeSeconds: 18_000, now: tAfternoon
        )
        #expect(abs(store.summary(for: .sim2, now: tAfternoon).usedGB - 18.5) < 0.001)
        #expect(store.summary(for: .sim2, now: tAfternoon).hasPossibleGap == false)

        // 4. Long-sleep reboot (`monthlyTime = 7200s > 600s`, `isZeroStart == false`) -> conservative re-anchor (+0.1 GiB -> 18.6 GiB) + `hasPossibleGap == true`
        let tLong1 = cal.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 18, minute: 20, second: 0))!
        let tLong2 = tLong1.addingTimeInterval(3)
        store.ingestReading(
            sim: .sim2, iccid: iccid, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: UInt64(0.5 * Double(giB)), txBytes: 0, monthlyTimeSeconds: 7_200, now: tLong1
        )
        store.ingestReading(
            sim: .sim2, iccid: iccid, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: UInt64(0.6 * Double(giB)), txBytes: 0, monthlyTimeSeconds: 7_203, now: tLong2
        )
        #expect(abs(store.summary(for: .sim2, now: tLong2).usedGB - 18.6) < 0.001)
        #expect(store.summary(for: .sim2, now: tLong2).hasPossibleGap == true)

        // Mid-cycle `resetDay` edit (1 -> 15 on Dec 20) preserves active gap flag, then `calibrateUsage` clears it
        let dec20 = cal.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 10, minute: 0, second: 0))!
        #expect(store.summary(for: .sim2, now: dec20).gapNoticeText(now: dec20, calendar: cal).contains("12-07 18:20"))
        store.saveQuota(for: .sim2, quotaGB: 100, resetDay: 15, now: dec20)
        #expect(store.summary(for: .sim2, now: dec20).hasPossibleGap == true)

        store.calibrateUsage(for: .sim2, usedGB: 15.0, currentOnlineRawBytes: 2 * giB, isCurrentlyActiveCard: true, now: dec20)
        #expect(store.summary(for: .sim2, now: dec20).hasPossibleGap == false)

        // 5. Partial NVRAM rollback (`2 GiB -> 1.5 GiB -> 1.6 GiB`) flags gap; crossing `resetDay = 15` into Jan 15 cycle expires it automatically
        let dec21 = dec20.addingTimeInterval(3600)
        store.ingestReading(
            sim: .sim2, iccid: iccid, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: UInt64(1.5 * Double(giB)), txBytes: 0, monthlyTimeSeconds: 50_000, now: dec21
        )
        store.ingestReading(
            sim: .sim2, iccid: iccid, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: UInt64(1.6 * Double(giB)), txBytes: 0, monthlyTimeSeconds: 50_003, now: dec21.addingTimeInterval(3)
        )
        #expect(store.summary(for: .sim2, now: dec21.addingTimeInterval(3)).hasPossibleGap == true)

        let jan15 = cal.date(from: DateComponents(year: 2027, month: 1, day: 15, hour: 0, minute: 1, second: 0))!
        #expect(store.summary(for: .sim2, now: jan15).hasPossibleGap == false)

        // 6. ViewModel calibration jump & dismiss orchestration
        store.ingestReading(
            sim: .sim2, iccid: iccid, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 3 * giB, txBytes: 0, monthlyTimeSeconds: 60_000, now: jan15
        )
        store.ingestReading(
            sim: .sim2, iccid: iccid, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 2 * giB, txBytes: 0, monthlyTimeSeconds: 55_000, now: jan15.addingTimeInterval(60)
        )
        store.ingestReading(
            sim: .sim2, iccid: iccid, modemMainState: "modem_init_complete",
            isSwitchingSim: false, rxBytes: 2 * giB, txBytes: 0, monthlyTimeSeconds: 55_003, now: jan15.addingTimeInterval(63)
        )
        let vm = MiFiViewModel(
            defaults: defs,
            credentials: InMemoryCredentialStore(),
            routerClient: RouterClient(transport: MockTransport(), credentials: InMemoryCredentialStore()),
            ledgerStore: store,
            routeMonitor: GatewayRouteMonitor(routerIPsOverride: { [] }, reachableOverride: { _ in false }),
            nowProvider: { jan15.addingTimeInterval(65) }
        )
        #expect(vm.trafficSummary(for: .sim2).hasPossibleGap == true)
        vm.openSettingsForCalibration(card: .sim2)
        #expect(vm.isSettingsOpen == true)
        #expect(vm.consumePendingCalibrationCard() == .sim2)
        #expect(vm.consumePendingCalibrationCard() == nil)
        vm.dismissTrafficGapWarning(for: .sim2)
        #expect(vm.trafficSummary(for: .sim2).hasPossibleGap == false)
    }

    @Test("ReleaseNotesTextLayout measures multi-line notes accurately before layout() without zero-frame TextKit collapse")
    @MainActor
    func releaseNotesTextLayoutMeasuresMultiLineNotesBeforeLayout() {
        let textView = NSTextView(usingTextLayoutManager: false)
        #expect(textView.frame == .zero)
        ReleaseNotesTextLayout.configureReadOnlyTextView(textView)
        #expect(textView.textContainer?.widthTracksTextView == false)
        #expect(textView.textContainer?.heightTracksTextView == false)
        #expect(textView.isVerticallyResizable == false)

        let longNotes = """
        1. 增强「复制快照」多段诊断采集（双端）：设置页一键「复制快照」不再仅按当前缓存机型请求单一字段集，而是自动分批只读采集并按非空优先合并多套中兴常见信号、频段、流量、温度与卡槽备选字段，并执行整树递归脱敏，便于各类中兴新固件与变体机型一键反馈完整适配信息。
        2. 调整 F50 Pro 焕新版（MU3353）轮询字段通道（双端）：将 MU3353 从老版 MU3356 专属 37 字段列表拆出改走多机型通用字段列表（兼容 Z5g_* / wan_active_band / monthly_* / cpu_temp 等备选键），同时完整保留冷启动卡槽能力与硬件版本，且老版 MU3356 严格保持 1-RTT 零退化快速通道。
        """
        textView.textStorage?.setAttributedString(
            ReleaseNotesTextLayout.makeAttributedText(longNotes, textColor: .labelColor)
        )

        // Pre-layout measurement at `320 pt` width while `textView.frame == .zero` MUST wrap cleanly
        // (regression guard against `widthTracksTextView == true` clobbering `containerSize.width` to `-18` and collapsing box to `24 pt`).
        let longDocH = ReleaseNotesTextLayout.measureDocumentHeight(textView: textView, forWidth: 320)
        #expect((textView.textContainer?.containerSize.width ?? 0) == 300)
        #expect(longDocH > 124)
        #expect(ReleaseNotesTextLayout.clampedHeight(documentHeight: longDocH, maxHeight: 124) == 124)

        // Short 1-line note shrinks tightly without inflating to `124 pt`
        textView.textStorage?.setAttributedString(
            ReleaseNotesTextLayout.makeAttributedText("1. 修复更新说明单行截断问题。", textColor: .labelColor)
        )
        let shortDocH = ReleaseNotesTextLayout.measureDocumentHeight(textView: textView, forWidth: 320)
        #expect(shortDocH >= 24 && shortDocH <= 42)
        #expect(ReleaseNotesTextLayout.clampedHeight(documentHeight: shortDocH, maxHeight: 124) == shortDocH)

        // Medium 4-line note adapts cleanly between short and max cap
        let mediumNotes = "1. 第一行更新说明\n2. 第二行更新说明\n3. 第三行更新说明\n4. 第四行更新说明"
        textView.textStorage?.setAttributedString(
            ReleaseNotesTextLayout.makeAttributedText(mediumNotes, textColor: .labelColor)
        )
        let mediumDocH = ReleaseNotesTextLayout.measureDocumentHeight(textView: textView, forWidth: 320)
        #expect(mediumDocH > shortDocH + 30)
        #expect(mediumDocH < 124)
        #expect(ReleaseNotesTextLayout.clampedHeight(documentHeight: mediumDocH, maxHeight: 124) == mediumDocH)
    }

    @Test("MU3353 snapshot hardening: unknown-slot SMS, post-LOGIN cr_version AD refresh, alt station keys, empty redaction & opportunistic session read")
    func mu3353HardeningAndZeroRegression() async throws {
        // 1. Diagnostic command list budget & `loginfo` inclusion + redaction empty-value preservation
        let simExtraFields = TelemetryParser.diagnosticSimExtraCmdList.split(separator: ",")
        #expect(simExtraFields.contains("loginfo"))
        #expect(simExtraFields.count <= 38)
        #expect(TelemetryParser.diagnosticSimExtraCmdList.utf8.count <= 680)

        let mixedDiag = Data(#"""
        {
          "model_name": "MU3353",
          "wa_inner_version": "BD_CNMU3353V1.0.0B12",
          "station_list": "",
          "lan_station_list": [],
          "sim_iccid": "",
          "user_ip_addr": "   ",
          "imei": "860000111122223",
          "loginfo": "no"
        }
        """#.utf8)
        let mixedRedactedStr = try #require(TelemetryParser.redactDiagnosticPayload(data: mixedDiag))
        #expect(!mixedRedactedStr.contains("860000111122223"))
        let mixedObj = try #require(JSONSerialization.jsonObject(with: Data(mixedRedactedStr.utf8)) as? [String: Any])
        #expect(mixedObj["station_list"] as? String == "")
        #expect((mixedObj["lan_station_list"] as? [Any])?.isEmpty == true)
        #expect(mixedObj["sim_iccid"] as? String == "")
        #expect(mixedObj["user_ip_addr"] as? String == "")
        #expect(mixedObj["imei"] as? String == "<redacted>")
        #expect(mixedObj["loginfo"] as? String == "no")

        // 2. Tolerant station_list key fallback (`mac`/`ip`/`host_name`/`device_name`) with primary keys taking precedence
        let altStationJSON = Data(#"""
        {
          "model_name": "MU3353",
          "wa_inner_version": "BD_CNMU3353V1.0.0B12",
          "network_type": "SA",
          "ppp_status": "ipv4_ipv6_connected",
          "station_list": [
            {"mac": "aa:bb:cc:dd:ee:01", "ip": "192.168.0.21", "host_name": "Mac-Mini"},
            {"mac_addr": "aa:bb:cc:dd:ee:02", "mac": "11:22:33:44:55:66", "ip_addr": "192.168.0.22", "ip": "192.168.0.99", "hostname": "Primary-Host", "device_name": "Alt-Host"}
          ],
          "lan_station_list": [
            {"mac": "aa:bb:cc:dd:ee:03", "ip": "192.168.0.23", "device_name": "USB-Mac"}
          ]
        }
        """#.utf8)
        let altParsed = try TelemetryParser.parseOverview(data: altStationJSON)
        let devices = TelemetryParser.parseConnectedDevices(
            stations: altParsed.rawStations,
            hostNameOverrides: [:],
            userIpAddr: "192.168.0.23",
            localIPv4s: [],
            localMacsLower: []
        )
        #expect(devices.count == 3)
        #expect(devices.first(where: { $0.wireMac == "aa:bb:cc:dd:ee:01" })?.name == "Mac-Mini")
        #expect(devices.first(where: { $0.wireMac == "aa:bb:cc:dd:ee:01" })?.ip == "192.168.0.21")
        #expect(devices.first(where: { $0.wireMac == "aa:bb:cc:dd:ee:02" })?.name == "Primary-Host")
        #expect(devices.first(where: { $0.wireMac == "aa:bb:cc:dd:ee:02" })?.ip == "192.168.0.22")
        #expect(devices.first(where: { $0.wireMac == "aa:bb:cc:dd:ee:03" })?.name == "USB-Mac")
        #expect(devices.first(where: { $0.wireMac == "aa:bb:cc:dd:ee:03" })?.isSelf == true)

        // 3. MU3353 opportunistic single-shot session read + post-LOGIN `cr_version` refresh + `activeSim == nil` SMS
        final class Mu3353AuthTransport: RouterHTTPTransport, @unchecked Sendable {
            let lock = NSLock()
            var unlockOnAuth = true
            var activeZsidn: String?
            var loginCount = 0
            var postLoginVerFetches = 0
            var lastSendSmsBody: String?
            var lastSwitchBody: String?

            func send(_ request: URLRequest, isWrite: Bool) async throws -> (Data, HTTPURLResponse) {
                let q = request.url?.query ?? ""
                let cookie = request.value(forHTTPHeaderField: "Cookie")
                let isAuthed = lock.withLock {
                    guard let tok = activeZsidn else { return false }
                    return cookie?.contains("zsidn=\(tok)") == true
                }

                if request.httpMethod == "POST" {
                    let body = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    if body.contains("goformId=LOGIN") {
                        let tok = lock.withLock { () -> String in
                            loginCount += 1
                            let t = "MU3353_SID_\(loginCount)"
                            activeZsidn = t
                            return t
                        }
                        let http = HTTPURLResponse(
                            url: request.url!,
                            statusCode: 200,
                            httpVersion: "HTTP/1.1",
                            headerFields: ["Set-Cookie": "zsidn=\(tok); HttpOnly"]
                        )!
                        return (Data(#"{"result":"0"}"#.utf8), http)
                    }
                    if body.contains("goformId=web_http_enstr_set") {
                        let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                        return (Data(#"{"result":"success"}"#.utf8), http)
                    }
                    if body.contains("goformId=SEND_SMS") {
                        lock.withLock { lastSendSmsBody = body }
                        let expectedAD = ZteCrypto.writeADSignature(
                            waInnerVersion: "BD_CNMU3353V1.0.0B12",
                            crVersion: "CR_CNMU3353V1.0.0B12",
                            rd: "RD_3353"
                        )
                        let ok = body.contains("AD=\(expectedAD)")
                        let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                        return (Data((ok ? #"{"result":"success"}"# : #"{"result":"failure"}"#).utf8), http)
                    }
                    if body.contains("goformId=SIM_SWITCH_SIMCARD") {
                        lock.withLock { lastSwitchBody = body }
                        let expectedAD = ZteCrypto.writeADSignature(
                            waInnerVersion: "BD_CNMU3353V1.0.0B12",
                            crVersion: "CR_CNMU3353V1.0.0B12",
                            rd: "RD_3353"
                        )
                        let ok = body.contains("AD=\(expectedAD)")
                        let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                        return (Data((ok ? #"{"result":"success"}"# : #"{"result":"failure"}"#).utf8), http)
                    }
                }

                let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                if q.contains("cmd=LD") {
                    return (Data(#"{"LD":"LD_3353"}"#.utf8), http)
                }
                if q.contains("cmd=RD") {
                    return (Data(#"{"RD":"RD_3353"}"#.utf8), http)
                }
                if q.contains("cmd=web_crt_get") {
                    let spkiSingleLine = "-----BEGIN PUBLIC KEY-----MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA5wN4S1ZfVk23jmmJ4GMk52cz45UEV3Sd7J7vZkEkTCn4xAwsOMppFyigma8rtM3OvEGQ8ENAFaGPme3oAH2e5tr2zluC5KFicXndXX9bxZCLbuoJJrKM/HvIjP28Aye1G9g/olUT7h9yCIg7pLGRHxFlFa1PEMUp3D1Rh2Aj7ccTY7CvpeOvyqfaTx712IumezY8xdLFPayJvnW6v89xa241PnJE3V2tRcv4IBR97SpxDHEUI8P7KyNmYh8a0tloPdr+2LFK8dOQ3Icg3smLX5RQe5HqYyU7SeW8VYpVgee/aZrsNTRQHVlnrhS8WkVpxvRZ+4419vOBceWrMts1AwIDAQAB-----END PUBLIC KEY-----"
                    return (Data(#"{"result":"\#(spkiSingleLine)","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"CR_CNMU3353V1.0.0B12"}"#.utf8), http)
                }
                if q == "isTest=false&cmd=wa_inner_version,cr_version&multi_data=1" {
                    lock.withLock { postLoginVerFetches += 1 }
                    let crVal = isAuthed ? "CR_CNMU3353V1.0.0B12" : ""
                    return (Data(#"{"wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"\#(crVal)"}"#.utf8), http)
                }
                if q.contains("loginfo") {
                    let crVal = isAuthed ? "CR_CNMU3353V1.0.0B12" : ""
                    let logVal = isAuthed ? "ok" : "no"
                    return (Data(#"{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"\#(crVal)","loginfo":"\#(logVal)","login_lock_time":"0","psw_fail_num_str":"5"}"#.utf8), http)
                }
                if q.contains("sms_cmd_status_info") {
                    return (Data(#"{"sms_cmd_status_result":"3"}"#.utf8), http)
                }
                if q.contains("cmd=is_sim_switching") {
                    return (Data(#"{"is_sim_switching":"0"}"#.utf8), http)
                }
                if q.contains("cmd=mc_modem_main_state,simcard_active_slot_temp_web,modem_main_state") {
                    return (Data(#"{"mc_modem_main_state":"modem_init_complete","simcard_active_slot_temp_web":"0"}"#.utf8), http)
                }
                let shouldExpose = isAuthed && lock.withLock { unlockOnAuth }
                if q.contains("device_market_name") {
                    if shouldExpose {
                        return (Data(#"{"model_name":"MU3353","device_market_name":"F50 Pro","wa_inner_version":"BD_CNMU3353V1.0.0B12","hardware_version":"MU3353HW1.0","is_support_psim":"1","is_support_esim_cm":"1","is_support_esim_ct":"1","is_support_esim_cu":"1"}"#.utf8), http)
                    }
                    return (Data(#"{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12"}"#.utf8), http)
                }
                if shouldExpose {
                    return (Data(#"""
                    {
                      "model_name": "MU3353",
                      "wa_inner_version": "BD_CNMU3353V1.0.0B12",
                      "cr_version": "CR_CNMU3353V1.0.0B12",
                      "network_type": "SA",
                      "network_provider_fullname": "CMCC",
                      "network_signalbar": "5",
                      "ppp_status": "ipv4_ipv6_connected",
                      "mc_modem_main_state": "modem_init_complete",
                      "flux_realtime_rx_thrpt": "6113",
                      "flux_realtime_tx_thrpt": "3079",
                      "Z5g_rsrp": "-94",
                      "sim_slot": "11",
                      "flux_monthly_rx_bytes": "500000",
                      "flux_monthly_tx_bytes": "200000",
                      "station_list": [{"mac":"aa:bb:cc:dd:ee:01","ip":"192.168.0.21","host_name":"Mac-Mini"}]
                    }
                    """#.utf8), http)
                }
                return (Data(#"""
                {
                  "model_name": "MU3353",
                  "wa_inner_version": "BD_CNMU3353V1.0.0B12",
                  "cr_version": "",
                  "network_type": "SA",
                  "network_provider_fullname": "CMCC",
                  "network_signalbar": "5",
                  "ppp_status": "ipv4_ipv6_connected",
                  "mc_modem_main_state": "modem_init_complete",
                  "flux_realtime_rx_thrpt": "6113",
                  "flux_realtime_tx_thrpt": "3079",
                  "Z5g_rsrp": "-94",
                  "sim_slot": "",
                  "flux_monthly_rx_bytes": "",
                  "flux_monthly_tx_bytes": "",
                  "monthly_rx_bytes": "",
                  "monthly_tx_bytes": "",
                  "station_list": ""
                }
                """#.utf8), http)
            }

            func resetCookies() {
                lock.withLock { activeZsidn = nil }
            }
        }

        let transport = Mu3353AuthTransport()
        let creds = InMemoryCredentialStore()
        let client = RouterClient(transport: transport, credentials: creds, pollSleepNs: 1_000_000)

        // 3a. Without saved password: 0 LOGINs, speed & signal still readable
        let noPwd = try await client.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(transport.lock.withLock { transport.loginCount } == 0)
        #expect(noPwd.snapshot.rsrp == -94)
        #expect(noPwd.snapshot.activeSim == nil)
        #expect(noPwd.rxBytes == nil)

        // 3b. With saved password, closed-popover background sample (`allowSessionAuth: false`) MUST send 0 LOGINs
        try creds.savePassword("admin123", for: "192.168.0.1")
        let bgSample = try await client.fetchOverview(ip: "192.168.0.1", allowSessionAuth: false)
        #expect(transport.lock.withLock { transport.loginCount } == 0)
        #expect(bgSample.snapshot.activeSim == nil)

        // 3c. Open popover (`allowSessionAuth: true`) unlocks via 1 single LOGIN + post-auth cr_version & probe
        let unlocked = try await client.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(transport.lock.withLock { transport.loginCount } == 1)
        #expect(transport.lock.withLock { transport.postLoginVerFetches } == 1)
        #expect(unlocked.snapshot.activeSim == .sim1)
        #expect(unlocked.rxBytes == 500_000)
        #expect(unlocked.txBytes == 200_000)
        #expect(unlocked.snapshot.hardwareVersion == "MU3353HW1.0")
        #expect(unlocked.snapshot.supportedCards == [.sim1, .sim2, .esimCM, .esimCT, .esimCU])
        #expect(unlocked.rawStations.count == 1)

        // Subsequent warm poll reuses active cookie with 0 additional LOGINs
        let warmUnlocked = try await client.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(transport.lock.withLock { transport.loginCount } == 1)
        #expect(warmUnlocked.rxBytes == 500_000)

        // 3d. Cookie expiry reactively re-authenticates once
        transport.resetCookies()
        let reUnlocked = try await client.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(transport.lock.withLock { transport.loginCount } == 2)
        #expect(reUnlocked.snapshot.activeSim == .sim1)

        // 3e. `sendSms` when `activeSim == nil` omits `sim_slot` instead of throwing `.esimSmsDisabled`,
        //     and `switchSim` succeeds with post-LOGIN refreshed `cr_version` in AD signature
        await client.resetSession()
        try await client.sendSms(
            ip: "192.168.0.1",
            recipient: "10086",
            body: "CXLL",
            activeSim: nil,
            scheme: .f50ProDualPhysicalAndEsim,
            smsUsed: 0,
            smsTotal: 150
        )
        let smsBody = transport.lock.withLock { transport.lastSendSmsBody } ?? ""
        #expect(smsBody.contains("goformId=SEND_SMS"))
        #expect(!smsBody.contains("sim_slot="))

        // Explicit eSIM STILL blocked locally before hitting network
        await #expect(throws: RouterClientError.esimSmsDisabled) {
            try await client.sendSms(
                ip: "192.168.0.1",
                recipient: "10001",
                body: "CXLL",
                activeSim: .esimCT,
                scheme: .f50ProDualPhysicalAndEsim,
                smsUsed: 0,
                smsTotal: 150
            )
        }

        // `switchSim` succeeds using `SIM_SWITCH_SIMCARD` (`card_index=0`) + post-LOGIN refreshed `cr_version`
        await client.resetSession()
        try await client.switchSim(ip: "192.168.0.1", target: .sim1, scheme: .f50ProDualPhysicalAndEsim, maxSeconds: 2)
        let swBody = transport.lock.withLock { transport.lastSwitchBody } ?? ""
        #expect(swBody.contains("goformId=SIM_SWITCH_SIMCARD"))
        #expect(swBody.contains("card_index=0"))

        // 3f. When post-LOGIN telemetry is STILL empty (Hypothesis B), latch after 1 single LOGIN even across `clearReadAuthLatch`
        await client.resetSession()
        transport.lock.withLock {
            transport.unlockOnAuth = false
            transport.loginCount = 0
        }
        let stillEmpty1 = try await client.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(transport.lock.withLock { transport.loginCount } == 1)
        #expect(stillEmpty1.snapshot.activeSim == nil)
        await client.clearReadAuthLatch(for: "192.168.0.1")
        _ = try await client.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(transport.lock.withLock { transport.loginCount } == 1)

        // 3g. `verifyGatewayAndOptionalAuth` with explicit password unlocks partial-locked MU3353 immediately
        await client.resetSession()
        transport.lock.withLock {
            transport.unlockOnAuth = true
            transport.loginCount = 0
        }
        let verified = try await client.verifyGatewayAndOptionalAuth(ip: "192.168.0.1", explicitPassword: "new_password")
        #expect(transport.lock.withLock { transport.loginCount } == 1)
        #expect(verified.snapshot.activeSim == .sim1)
        #expect(verified.rxBytes == 500_000)

        // 4. MU3356 strict zero-regression: 1-RTT cold start, 1 GET warm poll, 0 LOGINs even with saved password
        let mu3356Transport = MockTransport()
        let mu3356Creds = InMemoryCredentialStore(initial: ["192.168.0.1": "admin123"])
        var mu3356Gets = 0
        var mu3356Posts = 0
        mu3356Transport.handler = { req in
            if req.httpMethod == "POST" {
                mu3356Posts += 1
                return (200, #"{"result":"0"}"#)
            }
            mu3356Gets += 1
            return (200, #"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","network_type":"5G","ppp_status":"ipv4_ipv6_connected","sim_slot":"12","flux_monthly_rx_bytes":"100","flux_monthly_tx_bytes":"50"}"#)
        }
        let mu3356Client = RouterClient(transport: mu3356Transport, credentials: mu3356Creds)
        let cold3356 = try await mu3356Client.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        let warm3356 = try await mu3356Client.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(mu3356Gets == 2)
        #expect(mu3356Posts == 0)
        #expect(cold3356.snapshot.modelName == "MU3356")
        #expect(warm3356.snapshot.activeSim == .sim2)
    }

    @Test("MU3353 red-team edge cases: auth-error latching & lockout guard, concurrent write cookie preservation, VM post-auth-empty latch, MU3356 0-extra-GET LOGIN & redaction types")
    @MainActor
    func mu3353RedTeamEdgeCasesAndConcurrency() async throws {
        // 1. Redaction edge types: `{}` -> `{}`, `null` -> `null`, non-empty `station_list` array -> `"<redacted>"`, numeric `imei` -> `"<redacted>"`
        let edgeDiag = Data(#"""
        {
          "model_name": "MU3353",
          "imei": 860000111122223,
          "sim_iccid": null,
          "mac_filter": {},
          "station_list": [{}]
        }
        """#.utf8)
        let edgeRedacted = try #require(TelemetryParser.redactDiagnosticPayload(data: edgeDiag))
        #expect(!edgeRedacted.contains("860000111122223"))
        let edgeObj = try #require(JSONSerialization.jsonObject(with: Data(edgeRedacted.utf8)) as? [String: Any])
        #expect(edgeObj["imei"] as? String == "<redacted>")
        #expect(edgeObj["sim_iccid"] is NSNull)
        #expect((edgeObj["mac_filter"] as? [String: Any])?.isEmpty == true)
        #expect(edgeObj["station_list"] as? String == "<redacted>")

        // 2. MU3356 write LOGIN when both `wa_inner_version` and `cr_version` are already non-empty MUST issue 0 post-LOGIN version GETs,
        //    and physical SIM1/SIM2 pass `sim_slot=11/12` unchanged.
        let mu3356WriteTransport = MockTransport()
        let mu3356WriteCreds = InMemoryCredentialStore(initial: ["192.168.0.1": "admin123"])
        let mu3356Lock = NSLock()
        var mu3356VerRefreshes = 0
        var mu3356SmsBodies: [String] = []
        mu3356WriteTransport.handler = { req in
            let q = req.url?.query ?? ""
            if req.httpMethod == "POST" {
                let body = req.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                if body.contains("goformId=LOGIN") {
                    return (200, #"{"result":"0"}"#)
                }
                if body.contains("goformId=SEND_SMS") {
                    mu3356Lock.withLock { mu3356SmsBodies.append(body) }
                    let expectedAD = ZteCrypto.writeADSignature(
                        waInnerVersion: "F50ProV1.0.0B28",
                        crVersion: "MU3356V1.0.0B28",
                        rd: "RD_3356"
                    )
                    return (200, body.contains("AD=\(expectedAD)") ? #"{"result":"success"}"# : #"{"result":"failure"}"#)
                }
            }
            if q == "isTest=false&cmd=wa_inner_version,cr_version&multi_data=1" {
                mu3356Lock.withLock { mu3356VerRefreshes += 1 }
                return (200, #"{"wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28"}"#)
            }
            if q.contains("loginfo") {
                return (200, #"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","loginfo":"no","login_lock_time":"0","psw_fail_num_str":"5"}"#)
            }
            if q.contains("cmd=LD") { return (200, #"{"LD":"LD_3356"}"#) }
            if q.contains("cmd=RD") { return (200, #"{"RD":"RD_3356"}"#) }
            if q.contains("sms_cmd_status_info") { return (200, #"{"sms_cmd_status_result":"3"}"#) }
            return (200, "{}")
        }
        let mu3356WriteClient = RouterClient(transport: mu3356WriteTransport, credentials: mu3356WriteCreds, pollSleepNs: 1_000_000)
        try await mu3356WriteClient.sendSms(
            ip: "192.168.0.1",
            recipient: "10086",
            body: "CXLL",
            activeSim: .sim1,
            scheme: .f50ProDualPhysicalAndEsim,
            smsUsed: 0,
            smsTotal: 150
        )
        try await mu3356WriteClient.sendSms(
            ip: "192.168.0.1",
            recipient: "10010",
            body: "CXLL",
            activeSim: .sim2,
            scheme: .f50ProDualPhysicalAndEsim,
            smsUsed: 1,
            smsTotal: 150
        )
        #expect(mu3356Lock.withLock { mu3356VerRefreshes } == 0)
        let recordedSmsBodies = mu3356Lock.withLock { mu3356SmsBodies }
        #expect(recordedSmsBodies.count == 2)
        #expect(recordedSmsBodies[0].contains("sim_slot=11"))
        #expect(recordedSmsBodies[1].contains("sim_slot=12"))

        // 3. MU3353 read-auth failures (`duplicateUser`, `badPassword`, `lockedOut`), post-LOGIN version-refresh failure fallback,
        //    and concurrent `fetchOverview` + `sendSms` cookie-preservation race
        final class EdgeMu3353Transport: RouterHTTPTransport, @unchecked Sendable {
            let lock = NSLock()
            var loginResultCode = "0"
            var lockTimeSeconds = "0"
            var remAttempts = "5"
            var failPostVerFetch = false
            var unlockOnAuth = true
            var pauseNextWarmOverviewUntilLogin = false
            var warmOverviewPaused = false
            var activeZsidn: String?
            var loginCount = 0
            var loginfoCount = 0
            var resetCookiesCount = 0

            func send(_ request: URLRequest, isWrite: Bool) async throws -> (Data, HTTPURLResponse) {
                let q = request.url?.query ?? ""
                let cookie = request.value(forHTTPHeaderField: "Cookie") ?? ""

                if request.httpMethod == "POST" {
                    let body = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    if body.contains("goformId=LOGIN") {
                        let (code, tok) = lock.withLock { () -> (String, String?) in
                            loginCount += 1
                            if loginResultCode == "0" {
                                let t = "EDGE_SID_\(loginCount)"
                                activeZsidn = t
                                return ("0", t)
                            }
                            return (loginResultCode, nil)
                        }
                        var headers: [String: String]? = nil
                        if let tok {
                            headers = ["Set-Cookie": "zsidn=\(tok); HttpOnly"]
                        }
                        let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
                        return (Data(#"{"result":"\#(code)"}"#.utf8), http)
                    }
                    if body.contains("goformId=web_http_enstr_set") {
                        let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                        return (Data(#"{"result":"success"}"#.utf8), http)
                    }
                    if body.contains("goformId=SEND_SMS") {
                        let hasValidCookie = lock.withLock {
                            guard let tok = activeZsidn else { return false }
                            return cookie.contains("zsidn=\(tok)")
                        }
                        let expectedAD = ZteCrypto.writeADSignature(
                            waInnerVersion: "BD_CNMU3353V1.0.0B12",
                            crVersion: lock.withLock({ failPostVerFetch }) ? "" : "CR_CNMU3353V1.0.0B12",
                            rd: "RD_EDGE"
                        )
                        let ok = hasValidCookie && body.contains("AD=\(expectedAD)")
                        let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                        return (Data((ok ? #"{"result":"success"}"# : #"{"result":"failure"}"#).utf8), http)
                    }
                }

                let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                if q.contains("cmd=LD") {
                    return (Data(#"{"LD":"LD_EDGE"}"#.utf8), http)
                }
                if q.contains("cmd=RD") {
                    // Yield slightly so an overlapping stale overview GET can resume before SEND_SMS posts
                    try? await Task.sleep(nanoseconds: 8_000_000)
                    let hasValidCookie = lock.withLock {
                        guard let tok = activeZsidn else { return false }
                        return cookie.contains("zsidn=\(tok)")
                    }
                    return (Data((hasValidCookie ? #"{"RD":"RD_EDGE"}"# : #"{"RD":""}"#).utf8), http)
                }
                if q.contains("cmd=web_crt_get") {
                    let spkiSingleLine = "-----BEGIN PUBLIC KEY-----MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA5wN4S1ZfVk23jmmJ4GMk52cz45UEV3Sd7J7vZkEkTCn4xAwsOMppFyigma8rtM3OvEGQ8ENAFaGPme3oAH2e5tr2zluC5KFicXndXX9bxZCLbuoJJrKM/HvIjP28Aye1G9g/olUT7h9yCIg7pLGRHxFlFa1PEMUp3D1Rh2Aj7ccTY7CvpeOvyqfaTx712IumezY8xdLFPayJvnW6v89xa241PnJE3V2tRcv4IBR97SpxDHEUI8P7KyNmYh8a0tloPdr+2LFK8dOQ3Icg3smLX5RQe5HqYyU7SeW8VYpVgee/aZrsNTRQHVlnrhS8WkVpxvRZ+4419vOBceWrMts1AwIDAQAB-----END PUBLIC KEY-----"
                    let cr = lock.withLock({ failPostVerFetch }) ? "" : "CR_CNMU3353V1.0.0B12"
                    return (Data(#"{"result":"\#(spkiSingleLine)","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"\#(cr)"}"#.utf8), http)
                }
                if q == "isTest=false&cmd=wa_inner_version,cr_version&multi_data=1" {
                    if lock.withLock({ failPostVerFetch }) {
                        // Return empty strings to verify existing non-empty `wa_inner_version` is NOT overwritten!
                        return (Data(#"{"wa_inner_version":"","cr_version":""}"#.utf8), http)
                    }
                    return (Data(#"{"wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"CR_CNMU3353V1.0.0B12"}"#.utf8), http)
                }
                if q.contains("psw_fail_num_str") && !q.contains("loginfo") {
                    return (Data(#"{"psw_fail_num_str":"4","login_lock_time":"0"}"#.utf8), http)
                }
                if q.contains("loginfo") {
                    let (lt, rem, isAuthed) = lock.withLock { () -> (String, String, Bool) in
                        loginfoCount += 1
                        let authed = activeZsidn.map { cookie.contains("zsidn=\($0)") } ?? false
                        return (lockTimeSeconds, remAttempts, authed)
                    }
                    let cr = isAuthed ? "CR_CNMU3353V1.0.0B12" : ""
                    let log = isAuthed ? "ok" : "no"
                    return (Data(#"{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"\#(cr)","loginfo":"\#(log)","login_lock_time":"\#(lt)","psw_fail_num_str":"\#(rem)"}"#.utf8), http)
                }
                if q.contains("sms_cmd_status_info") {
                    return (Data(#"{"sms_cmd_status_result":"3"}"#.utf8), http)
                }

                // Pause one warm overview GET until concurrent `sendSms` logs in, simulating cookie expiry mid-poll
                let shouldPause = lock.withLock { () -> Bool in
                    if pauseNextWarmOverviewUntilLogin && q.contains("Z5g_rsrp") {
                        pauseNextWarmOverviewUntilLogin = false
                        warmOverviewPaused = true
                        return true
                    }
                    return false
                }
                if shouldPause {
                    for _ in 0..<200 {
                        if lock.withLock({ activeZsidn != nil }) { break }
                        try? await Task.sleep(nanoseconds: 1_000_000)
                    }
                }

                let isAuthed = lock.withLock {
                    guard let tok = activeZsidn else { return false }
                    return cookie.contains("zsidn=\(tok)") && unlockOnAuth
                }
                if q.contains("device_market_name") {
                    return (Data(#"{"model_name":"MU3353","device_market_name":"F50 Pro","wa_inner_version":"BD_CNMU3353V1.0.0B12","hardware_version":"MU3353HW1.0"}"#.utf8), http)
                }
                if isAuthed {
                    return (Data(#"{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"CR_CNMU3353V1.0.0B12","network_type":"SA","ppp_status":"ipv4_ipv6_connected","mc_modem_main_state":"modem_init_complete","sim_slot":"11","flux_monthly_rx_bytes":"800000","flux_monthly_tx_bytes":"100000"}"#.utf8), http)
                }
                return (Data(#"{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"","network_type":"SA","network_signalbar":"5","ppp_status":"ipv4_ipv6_connected","mc_modem_main_state":"modem_init_complete","Z5g_rsrp":"-91","sim_slot":"","flux_monthly_rx_bytes":"","flux_monthly_tx_bytes":""}"#.utf8), http)
            }

            func resetCookies() {
                lock.withLock {
                    resetCookiesCount += 1
                    activeZsidn = nil
                }
            }
        }

        let edgeTransport = EdgeMu3353Transport()
        let edgeCreds = InMemoryCredentialStore(initial: ["192.168.0.1": "admin123"])
        let edgeClient = RouterClient(transport: edgeTransport, credentials: edgeCreds, pollSleepNs: 1_000_000)

        // 3a. `duplicateUser` ("2") keeps MU3353 online (no throw) and latches so subsequent 2.5s polls send 0 LOGIN & 0 loginfo;
        //     clearing latch after Web UI logout recovers cleanly.
        edgeTransport.lock.withLock { edgeTransport.loginResultCode = "2" }
        let dup1 = try await edgeClient.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(dup1.snapshot.rsrp == -91)
        #expect(edgeTransport.lock.withLock { edgeTransport.loginCount } == 1)
        #expect(edgeTransport.lock.withLock { edgeTransport.loginfoCount } == 1)
        _ = try await edgeClient.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(edgeTransport.lock.withLock { edgeTransport.loginCount } == 1)
        #expect(edgeTransport.lock.withLock { edgeTransport.loginfoCount } == 1)

        edgeTransport.lock.withLock { edgeTransport.loginResultCode = "0" }
        await edgeClient.clearReadAuthLatch(for: "192.168.0.1")
        let recovered = try await edgeClient.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(recovered.snapshot.activeSim == .sim1)
        #expect(edgeTransport.lock.withLock { edgeTransport.loginCount } == 2)

        // 3b. Concurrent `fetchOverview` (with expired `SID_2`) + `sendSms` (acquiring `SID_3` mid-flight):
        //     `maybeUnlockMU3353Overview` MUST NOT wipe `SID_3` via `resetCookies()`, completing both with 1 single LOGIN!
        edgeTransport.lock.withLock {
            edgeTransport.activeZsidn = nil
            edgeTransport.pauseNextWarmOverviewUntilLogin = true
            edgeTransport.warmOverviewPaused = false
            edgeTransport.resetCookiesCount = 0
        }
        async let racingOverview = edgeClient.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        for _ in 0..<200 {
            if edgeTransport.lock.withLock({ edgeTransport.warmOverviewPaused }) { break }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        try await edgeClient.sendSms(
            ip: "192.168.0.1",
            recipient: "10086",
            body: "CXLL",
            activeSim: nil,
            scheme: .f50ProDualPhysicalAndEsim,
            smsUsed: 0,
            smsTotal: 150
        )
        let raceResult = try await racingOverview
        #expect(raceResult.snapshot.activeSim == .sim1)
        #expect(edgeTransport.lock.withLock { edgeTransport.resetCookiesCount } == 0)
        #expect(edgeTransport.lock.withLock { edgeTransport.loginCount } == 3)

        // 3c. Post-LOGIN `wa_inner_version,cr_version` returning empty strings never clobbers pre-login `wa_inner_version`
        await edgeClient.resetSession()
        edgeTransport.lock.withLock {
            edgeTransport.failPostVerFetch = true
            edgeTransport.loginCount = 0
        }
        try await edgeClient.sendSms(
            ip: "192.168.0.1",
            recipient: "10086",
            body: "CXLL",
            activeSim: nil,
            scheme: .f50ProDualPhysicalAndEsim,
            smsUsed: 0,
            smsTotal: 150
        )
        #expect(edgeTransport.lock.withLock { edgeTransport.loginCount } == 1)
        edgeTransport.lock.withLock { edgeTransport.failPostVerFetch = false }

        // 3d. Wrong password ("3") latches and locally blocks repeated LOGIN even after `clearReadAuthLatch` (reopen/refresh lockout defense!)
        await edgeClient.resetSession()
        try edgeCreds.savePassword("wrong_pwd", for: "192.168.0.1")
        edgeTransport.lock.withLock {
            edgeTransport.loginResultCode = "3"
            edgeTransport.loginCount = 0
        }
        let bad1 = try await edgeClient.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(bad1.snapshot.isConnected == true)
        #expect(edgeTransport.lock.withLock { edgeTransport.loginCount } == 1)
        await edgeClient.clearReadAuthLatch(for: "192.168.0.1")
        let bad2 = try await edgeClient.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(bad2.snapshot.isConnected == true)
        #expect(edgeTransport.lock.withLock { edgeTransport.loginCount } == 1)

        // 3e. `lockedOut` (`psw_fail_num_str == "0"` and `login_lock_time > 0`) stays online with 0 LOGIN POSTs
        await edgeClient.resetSession()
        await edgeClient.clearRejectedLatch(for: "192.168.0.1")
        try edgeCreds.savePassword("admin123", for: "192.168.0.1")
        edgeTransport.lock.withLock {
            edgeTransport.loginResultCode = "0"
            edgeTransport.lockTimeSeconds = "120"
            edgeTransport.remAttempts = "0"
            edgeTransport.loginCount = 0
        }
        let lockedSnap = try await edgeClient.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(lockedSnap.snapshot.rsrp == -91)
        #expect(edgeTransport.lock.withLock { edgeTransport.loginCount } == 0)
        edgeTransport.lock.withLock {
            edgeTransport.lockTimeSeconds = "0"
            edgeTransport.remAttempts = "5"
        }

        // 4. `MiFiViewModel` full lifecycle when MU3353 telemetry stays empty post-LOGIN (`unlockOnAuth == false`):
        //    latch holds across `saveAndTestConnection` (trailing `refreshAfterWrite` + no-password test), `refreshNow`, and `popoverDidClose`/`popoverDidOpen`!
        let suiteName = "com.mifibar.tests.mu3353vm.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }

        await edgeClient.resetSession()
        await edgeClient.clearRejectedLatch(for: "192.168.0.1")
        edgeCreds.deletePassword(for: "192.168.0.1")
        edgeTransport.lock.withLock {
            edgeTransport.unlockOnAuth = false
            edgeTransport.loginCount = 0
        }
        let monitor = GatewayRouteMonitor(routerIPsOverride: { ["192.168.0.1"] }, reachableOverride: { $0 == "192.168.0.1" })
        let ledger = TrafficLedgerStore(defaults: defs, storageKey: "ledger")
        let vm = MiFiViewModel(
            defaults: defs,
            credentials: edgeCreds,
            routerClient: edgeClient,
            ledgerStore: ledger,
            routeMonitor: monitor,
            backgroundSampling: BackgroundSamplingConfig(
                isEnabled: false,
                periodicInterval: 60,
                periodicLeewaySeconds: 1,
                settleDelayNanoseconds: 0,
                dropConfirmDelayNanoseconds: 0
            )
        )

        let savedOk = await vm.saveAndTestConnection(gatewayIP: "192.168.0.1", password: "pwd_a")
        #expect(savedOk == true)
        #expect(vm.isOnline == true)
        #expect(edgeTransport.lock.withLock { edgeTransport.loginCount } == 1)

        await vm.refreshNow()
        #expect(edgeTransport.lock.withLock { edgeTransport.loginCount } == 1)

        vm.popoverDidOpen()
        try? await Task.sleep(nanoseconds: 25_000_000)
        vm.popoverDidClose()
        #expect(edgeTransport.lock.withLock { edgeTransport.loginCount } == 1)

        let retestNoPwdOk = await vm.saveAndTestConnection(gatewayIP: "192.168.0.1", password: nil)
        #expect(retestNoPwdOk == true)
        #expect(edgeTransport.lock.withLock { edgeTransport.loginCount } == 1)
    }

    @Test("Stale discovered release refreshes before install, self-heals mid-download CNB replacement & preview promotion, and allows 24h auto-check upgrade")
    @MainActor
    func staleUpdateRefreshesBeforeInstallMidDownloadAndOn24hAutoCheck() async throws {
        let zipV115 = Data("MIFIBAR-ZIP-V115".utf8)
        let shaV115 = SHA256.hash(data: zipV115).map { String(format: "%02x", $0) }.joined()
        let zipV116 = Data("MIFIBAR-ZIP-V116-NEW-LONGER-PAYLOAD".utf8)
        let shaV116 = SHA256.hash(data: zipV116).map { String(format: "%02x", $0) }.joined()
        let zipV117 = Data("MIFIBAR-ZIP-V117-STABLE-PROMOTED-PAYLOAD".utf8)
        let shaV117 = SHA256.hash(data: zipV117).map { String(format: "%02x", $0) }.joined()

        final class MutableCnbTransport: UpdaterHTTPTransport, @unchecked Sendable {
            let lock = NSLock()
            var stableManifest: (Int, String)?
            var previewManifest: (Int, String)?
            var stableZipBytes: Data?
            var previewZipBytes: Data?
            var githubListJSON: (Int, String)?
            var downloadRequests: [String] = []
            var manifestRequests: Int = 0

            func getData(from url: URL, accept: String?) async throws -> (Data, HTTPURLResponse) {
                let s = url.absoluteString
                let hit: (Int, String)? = lock.withLock {
                    if s == AppUpdater.cnbManifestURL.absoluteString {
                        manifestRequests += 1
                        return stableManifest
                    }
                    if s == AppUpdater.cnbPreviewManifestURL.absoluteString {
                        manifestRequests += 1
                        return previewManifest
                    }
                    if s.contains("api.github.com") && s.contains("/releases?per_page=10") {
                        return githubListJSON
                    }
                    return nil
                }
                guard let (code, body) = hit else {
                    throw AppUpdateError.networkFailed("unreachable \(s)")
                }
                let resp = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data(body.utf8), resp)
            }

            func downloadFile(
                from url: URL,
                to destinationURL: URL,
                onProgress: @escaping @Sendable (Double) -> Void
            ) async throws -> HTTPURLResponse {
                let s = url.absoluteString
                let bytes: Data? = lock.withLock {
                    downloadRequests.append(s)
                    if s.hasSuffix("MiFiBar-macOS-universal-preview.zip") {
                        return previewZipBytes
                    }
                    if s.hasSuffix("MiFiBar-macOS-universal.zip") {
                        return stableZipBytes
                    }
                    return nil
                }
                guard let payload = bytes else {
                    return HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
                }
                onProgress(0.5)
                try payload.write(to: destinationURL)
                onProgress(1.0)
                return HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            }
        }

        final class RecordingVerifier: BundlePackageVerifying, @unchecked Sendable {
            let lock = NSLock()
            var verifiedVersions: [String] = []

            func unpackAndVerify(
                zipURL: URL,
                stagingDirectory: URL,
                expectedBundleID: String,
                expectedVersion: String
            ) throws -> URL {
                lock.withLock { verifiedVersions.append(expectedVersion) }
                let staged = stagingDirectory.appendingPathComponent("MiFiBar.app", isDirectory: true)
                try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
                return staged
            }
        }

        final class MockInstallEnv: UpdateEnvironmentProviding, @unchecked Sendable {
            let currentVersion = "1.1.3"
            let currentBundleID = "com.mifibar.app"
            let currentBundleURL = URL(fileURLWithPath: "/Applications/MiFiBar.app")
            let lock = NSLock()
            var writable = true
            var installCount = 0
            var terminateCount = 0

            var canUpdateInPlace: Bool { lock.withLock { writable } }

            func launchDetachedSwapAndRelaunch(stagedAppURL: URL, targetAppURL: URL, stagingDirectory: URL) throws {
                lock.withLock { installCount += 1 }
                try? FileManager.default.removeItem(at: stagingDirectory)
            }

            @MainActor func terminateCurrentApp() {
                lock.withLock { terminateCount += 1 }
            }
        }

        final class ClockBox: @unchecked Sendable {
            private let lock = NSLock()
            private var now: Date
            init(_ start: Date) { self.now = start }
            func get() -> Date { lock.withLock { now } }
            func advance(_ sec: TimeInterval) { lock.withLock { now = now.addingTimeInterval(sec) } }
        }

        func manifestJSON(tag: String, prerelease: Bool, zipURL: String, sha: String, size: Int) -> String {
            """
            {
              "tag_name": "\(tag)",
              "prerelease": \(prerelease ? "true" : "false"),
              "release_notes": "Notes for \(tag)",
              "html_url": "https://cnb.cool/xxooioo/MiFiBar/-/releases/tag/\(tag)",
              "zip_url": "\(zipURL)",
              "sha256": "\(sha)",
              "size": \(size)
            }
            """
        }

        let stableZipURL = "https://cnb.cool/xxooioo/MiFiBar/-/git/raw/releases/MiFiBar-macOS-universal.zip"
        let previewZipURL = "https://cnb.cool/xxooioo/MiFiBar/-/git/raw/releases/MiFiBar-macOS-universal-preview.zip"

        let transport = MutableCnbTransport()
        transport.stableManifest = (200, manifestJSON(tag: "v1.1.3", prerelease: false, zipURL: stableZipURL, sha: shaV115, size: zipV115.count))
        transport.previewManifest = (200, manifestJSON(tag: "v1.1.5", prerelease: true, zipURL: previewZipURL, sha: shaV115, size: zipV115.count))
        transport.previewZipBytes = zipV115
        transport.stableZipBytes = zipV115

        let verifier = RecordingVerifier()
        let env = MockInstallEnv()
        let clock = ClockBox(Date(timeIntervalSince1970: 1_800_000_000))
        let updater = AppUpdater(
            sources: AppUpdater.defaultSources,
            transport: transport,
            verifier: verifier,
            environment: env
        )

        let suiteName = "com.mifibar.tests.staleupdate.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }

        let vm = MiFiViewModel(
            defaults: defs,
            credentials: InMemoryCredentialStore(),
            routerClient: RouterClient(transport: MockTransport(), credentials: InMemoryCredentialStore()),
            ledgerStore: TrafficLedgerStore(defaults: defs, storageKey: "ledger"),
            routeMonitor: GatewayRouteMonitor(routerIPsOverride: { [] }, reachableOverride: { _ in false }),
            appUpdater: updater,
            nowProvider: { clock.get() }
        )

        // 1. Auto-check discovers preview v1.1.5 while user leaves it uninstalled.
        vm.setIncludePrereleaseUpdates(true)
        vm.setAutoCheckUpdates(true)
        try await waitUntil {
            if case .available(let rel) = vm.updateState { return rel.version == "1.1.5" }
            return false
        }
        guard case .available(let cachedV115) = vm.updateState else {
            Issue.record("Expected .available(v1.1.5), got \(vm.updateState)")
            return
        }

        // 2. Developer publishes v1.1.6 overwriting the same mutable CNB preview URL & manifest.
        //    Clicking `installAvailableUpdate()` refreshes manifest first and installs v1.1.6 in 1 download!
        transport.lock.withLock {
            transport.previewManifest = (200, manifestJSON(tag: "v1.1.6", prerelease: true, zipURL: previewZipURL, sha: shaV116, size: zipV116.count))
            transport.previewZipBytes = zipV116
            transport.downloadRequests.removeAll()
        }
        await vm.installAvailableUpdate()
        #expect(verifier.lock.withLock { verifier.verifiedVersions } == ["1.1.6"])
        #expect(transport.lock.withLock { transport.downloadRequests.count } == 1)
        #expect(env.lock.withLock { env.installCount } == 1)
        #expect(env.lock.withLock { env.terminateCount } == 1)

        // 3. Direct `AppUpdater.downloadVerifyAndInstall` with stale v1.1.5 while CNB already swapped to v1.1.6
        //    (simulates mid-download replacement race): attempt 0 hits sizeMismatch -> refreshes -> retries & installs v1.1.6!
        var seenStageVersions: [String] = []
        transport.lock.withLock { transport.downloadRequests.removeAll() }
        try await updater.downloadVerifyAndInstall(
            release: cachedV115,
            includePrerelease: true,
            onStageChange: { stage in
                switch stage {
                case .downloading(let rel, _), .verifying(let rel), .installing(let rel):
                    seenStageVersions.append(rel.version)
                default:
                    break
                }
            }
        )
        #expect(seenStageVersions.contains("1.1.5"))
        #expect(seenStageVersions.contains("1.1.6"))
        #expect(verifier.lock.withLock { verifier.verifiedVersions.last } == "1.1.6")
        #expect(transport.lock.withLock { transport.downloadRequests.count } == 2)

        // 3b. Paired negative check: if feed metadata is UNCHANGED while bytes are tampered, MUST still fail checksumMismatch!
        let tamperedBytes = Data("CORRUPTED-SAME-LENGTH-AS-V116-XXXXX".utf8)
        #expect(tamperedBytes.count == zipV116.count)
        transport.lock.withLock {
            transport.previewZipBytes = tamperedBytes
            transport.downloadRequests.removeAll()
        }
        let freshV116 = try await updater.checkForUpdates(includePrerelease: true)!
        do {
            try await updater.downloadVerifyAndInstall(
                release: freshV116,
                includePrerelease: true,
                onStageChange: { _ in }
            )
            Issue.record("Expected checksumMismatch when feed is unchanged and payload is tampered")
        } catch AppUpdateError.checksumMismatch {
            #expect(transport.lock.withLock { transport.downloadRequests.count } == 1)
        }

        // 4. Preview-to-stable promotion (CNB deletes `-preview.zip` -> 404, points both manifests to stable `.zip`):
        //    even if a fresh VM holds stale `.failed(..., fallbackRelease: v1.1.6 preview)`,
        //    24h auto-check refreshes it to stable v1.1.7, and `installAvailableUpdate()` succeeds cleanly!
        let suiteName2 = "com.mifibar.tests.staleupdate2.\(UUID().uuidString)"
        let defs2 = UserDefaults(suiteName: suiteName2)!
        defer { defs2.removePersistentDomain(forName: suiteName2) }
        let vm2 = MiFiViewModel(
            defaults: defs2,
            credentials: InMemoryCredentialStore(),
            routerClient: RouterClient(transport: MockTransport(), credentials: InMemoryCredentialStore()),
            ledgerStore: TrafficLedgerStore(defaults: defs2, storageKey: "ledger"),
            routeMonitor: GatewayRouteMonitor(routerIPsOverride: { [] }, reachableOverride: { _ in false }),
            appUpdater: updater,
            nowProvider: { clock.get() }
        )
        vm2.setIncludePrereleaseUpdates(true)
        vm2.setAutoCheckUpdates(true)
        transport.lock.withLock {
            transport.previewZipBytes = zipV116
        }
        await vm2.checkForUpdates()
        guard case .available(let preV116) = vm2.updateState else {
            Issue.record("Expected .available(v1.1.6), got \(vm2.updateState)")
            return
        }
        #expect(preV116.isPrerelease == true)

        // Simulate earlier failed install (read-only) leaving `.failed(..., fallbackRelease: v1.1.6 preview)`
        env.lock.withLock { env.writable = false }
        await vm2.installAvailableUpdate()
        guard case .failed(_, let fb116) = vm2.updateState, fb116?.version == "1.1.6" else {
            Issue.record("Expected .failed with fallback v1.1.6, got \(vm2.updateState)")
            return
        }

        // Server promotes v1.1.7 stable and removes `-preview.zip` (404)
        transport.lock.withLock {
            transport.previewZipBytes = nil
            transport.stableZipBytes = zipV117
            let stable117 = manifestJSON(tag: "v1.1.7", prerelease: false, zipURL: stableZipURL, sha: shaV117, size: zipV117.count)
            transport.stableManifest = (200, stable117)
            transport.previewManifest = (200, stable117)
        }

        // After >= 24h, silent auto-check is NO LONGER blocked by `.failed(_, .some)` / `.available` and promotes to v1.1.7!
        clock.advance(MiFiViewModel.autoUpdateCheckInterval + 30)
        vm2.popoverDidOpen()
        try await waitUntil {
            if case .available(let rel) = vm2.updateState {
                return rel.version == "1.1.7" && !rel.isPrerelease && !vm2.isAutoUpdateCheckInFlight
            }
            return false
        }
        vm2.popoverDidClose()

        // Same-version `.failed(..., v1.1.7)` is preserved if remote v1.1.7 did not change on next 24h tick
        await vm2.installAvailableUpdate() // still read-only -> `.failed(bundleNotWritable, v1.1.7)`
        clock.advance(MiFiViewModel.autoUpdateCheckInterval + 30)
        let reqsBefore = transport.lock.withLock { transport.manifestRequests }
        vm2.popoverDidOpen()
        try await waitUntil {
            transport.lock.withLock { transport.manifestRequests } > reqsBefore && !vm2.isAutoUpdateCheckInFlight
        }
        vm2.popoverDidClose()
        guard case .failed(_, let still117) = vm2.updateState, still117?.version == "1.1.7" else {
            Issue.record("Expected unchanged .failed(v1.1.7) to remain intact, got \(vm2.updateState)")
            return
        }

        // Once writable again, clicking install succeeds cleanly on v1.1.7 stable!
        env.lock.withLock { env.writable = true }
        await vm2.installAvailableUpdate()
        #expect(verifier.lock.withLock { verifier.verifiedVersions.last } == "1.1.7")
        vm2.setAutoCheckUpdates(false)

        // 5. GitHub `fetchRelease(matchingVersion:includePrerelease: true)` matches a tag promoted to stable (`prerelease: false`)
        transport.lock.withLock {
            transport.githubListJSON = (200, """
            [
              {
                "tag_name": "v1.1.5",
                "body": "Promoted stable",
                "html_url": "https://github.com/xxooioo/MiFiBar/releases/tag/v1.1.5",
                "draft": false,
                "prerelease": false,
                "assets": [
                  {
                    "name": "MiFiBar-macOS-universal.zip",
                    "size": \(zipV115.count),
                    "digest": "sha256:\(shaV115)",
                    "browser_download_url": "https://github.com/xxooioo/MiFiBar/releases/download/v1.1.5/MiFiBar-macOS-universal.zip"
                  }
                ]
              }
            ]
            """)
        }
        let gh = GitHubReleaseSource(owner: "xxooioo", repo: "MiFiBar", name: "GitHub")
        let promotedMatch = try await gh.fetchRelease(matchingVersion: "1.1.5", using: transport, includePrerelease: true)
        #expect(promotedMatch?.version == "1.1.5")
        #expect(promotedMatch?.isPrerelease == false)

        // 6. Lagging mirror helper never downgrades higher GitHub release, while CNB rollback to currentVersion becomes `.upToDate`
        let ghHigher = AvailableRelease(
            version: "1.1.8",
            tagName: "v1.1.8",
            releaseNotes: "",
            htmlURL: URL(string: "https://github.com/xxooioo/MiFiBar/releases/tag/v1.1.8")!,
            zipDownloadURLs: [URL(string: "https://github.com/xxooioo/MiFiBar/releases/download/v1.1.8/MiFiBar-macOS-universal.zip")!],
            inlineSHA256Hex: shaV117
        )
        #expect(AppUpdater.shouldAdoptRefreshedRelease(freshV116, over: ghHigher) == false)
        #expect(AppUpdater.hasMutableDownloadURL(ghHigher) == false)
        #expect(AppUpdater.hasMutableDownloadURL(freshV116) == true)

        let suiteName3 = "com.mifibar.tests.staleupdate3.\(UUID().uuidString)"
        let defs3 = UserDefaults(suiteName: suiteName3)!
        defer { defs3.removePersistentDomain(forName: suiteName3) }
        let vm3 = MiFiViewModel(
            defaults: defs3,
            credentials: InMemoryCredentialStore(),
            routerClient: RouterClient(transport: MockTransport(), credentials: InMemoryCredentialStore()),
            ledgerStore: TrafficLedgerStore(defaults: defs3, storageKey: "ledger"),
            routeMonitor: GatewayRouteMonitor(routerIPsOverride: { [] }, reachableOverride: { _ in false }),
            appUpdater: updater,
            nowProvider: { clock.get() }
        )
        await vm3.checkForUpdates()
        transport.lock.withLock {
            let rolledBack = manifestJSON(tag: "v1.1.3", prerelease: false, zipURL: stableZipURL, sha: shaV115, size: zipV115.count)
            transport.stableManifest = (200, rolledBack)
            transport.previewManifest = (200, rolledBack)
        }
        await vm3.installAvailableUpdate()
        #expect(vm3.updateState == .upToDate(checkedVersion: "1.1.3"))

        vm.setAutoCheckUpdates(false)
    }

    @Test("MU3353 real firmware protocol: RED_ENCRYPT RSA+AES-256-GCM SMS, SIM_SWITCH_SIMCARD, activeSlotTempWeb, ThermSensorTemp_0 & pre-auth ACL")
    func mu3353RealFirmwareRedEncryptSmsSimSwitchAndTelemetry() async throws {
        // Generate real 2048-bit RSA keypair to verify PKCS#1 v1.5 `web_crt_get -> web_http_enstr_set` end-to-end
        let keyAttrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits: 2048
        ]
        let privKey = try #require(SecKeyCreateRandomKey(keyAttrs as CFDictionary, nil))
        let pubKey = try #require(SecKeyCopyPublicKey(privKey))
        let pubDer = try #require(SecKeyCopyExternalRepresentation(pubKey, nil) as Data?)
        let pubPem = "-----BEGIN RSA PUBLIC KEY-----\n\(pubDer.base64EncodedString())\n-----END RSA PUBLIC KEY-----"

        final class RealMu3353Transport: RouterHTTPTransport, @unchecked Sendable {
            let lock = NSLock()
            let privKey: SecKey
            let pubPem: String
            var activeZsidn: String?
            var serverAesKey: Data?
            var activeCardIndex: String = "0"
            var switchPollStep: Int = 0
            var targetIsEmptySlot: Bool = false
            var webEnstrCount: Int = 0
            var lastDecryptedSmsTo: String?
            var lastDecryptedSmsHexBody: String?
            var lastSwitchCardIndex: String?
            var lastAclPostBody: String?

            init(privKey: SecKey, pubPem: String) {
                self.privKey = privKey
                self.pubPem = pubPem
            }

            func send(_ request: URLRequest, isWrite: Bool) async throws -> (Data, HTTPURLResponse) {
                let q = request.url?.query ?? ""
                let cookie = request.value(forHTTPHeaderField: "Cookie") ?? ""
                let isAuthed: Bool = lock.withLock {
                    guard let tok = activeZsidn else { return false }
                    return cookie.contains("zsidn=\(tok)")
                }

                if request.httpMethod == "POST" {
                    let body = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    let pairs = Dictionary(
                        uniqueKeysWithValues: body.split(separator: "&").compactMap { kv -> (String, String)? in
                            let parts = kv.split(separator: "=", maxSplits: 1).map(String.init)
                            guard parts.count == 2 else { return nil }
                            return (parts[0].removingPercentEncoding ?? parts[0], parts[1].removingPercentEncoding ?? parts[1])
                        }
                    )
                    if pairs["goformId"] == "LOGIN" {
                        let expectedDigest = ZteCrypto.loginPasswordDigest(password: "new_sticker_pwd", ld: "LD_REAL_3353")
                        if pairs["password"] == expectedDigest {
                            let tok = "SID_REAL_\(UUID().uuidString)"
                            lock.withLock { activeZsidn = tok }
                            let http = HTTPURLResponse(
                                url: request.url!,
                                statusCode: 200,
                                httpVersion: "HTTP/1.1",
                                headerFields: ["Set-Cookie": "zsidn=\(tok); path=/; HttpOnly"]
                            )!
                            return (Data(#"{"result":"0"}"#.utf8), http)
                        }
                        let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                        return (Data(#"{"result":"3"}"#.utf8), http)
                    }

                    let expectedAD = ZteCrypto.writeADSignature(
                        waInnerVersion: "BD_CNMU3353V1.0.0B12",
                        crVersion: "CR_CNMU3353V1.0.0B12",
                        rd: "RD_REAL_3353"
                    )
                    let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                    guard isAuthed, pairs["AD"] == expectedAD else {
                        return (Data(#"{"result":"failure"}"#.utf8), http)
                    }

                    if pairs["goformId"] == "web_http_enstr_set" {
                        guard let enstr = pairs["web_enstr"],
                              let cipherData = Data(base64Encoded: enstr),
                              let plainData = SecKeyCreateDecryptedData(privKey, .rsaEncryptionPKCS1, cipherData as CFData, nil) as Data?,
                              let hexStr = String(data: plainData, encoding: .utf8),
                              hexStr.count == 64 else {
                            return (Data(#"{"result":"failure"}"#.utf8), http)
                        }
                        var rawBytes: [UInt8] = []
                        var idx = hexStr.startIndex
                        while idx < hexStr.endIndex {
                            let next = hexStr.index(idx, offsetBy: 2)
                            guard let b = UInt8(hexStr[idx..<next], radix: 16) else {
                                return (Data(#"{"result":"failure"}"#.utf8), http)
                            }
                            rawBytes.append(b)
                            idx = next
                        }
                        lock.withLock {
                            webEnstrCount += 1
                            serverAesKey = Data(rawBytes)
                        }
                        return (Data(#"{"result":"success"}"#.utf8), http)
                    }

                    if pairs["goformId"] == "SEND_SMS" {
                        if pairs["sim_slot"] != nil {
                            return (Data(#"{"result":"failure"}"#.utf8), http)
                        }
                        let key = lock.withLock { serverAesKey }
                        guard let key,
                              let encNum = pairs["Number"],
                              let encMsg = pairs["MessageBody"],
                              let decNum = ZteCrypto.aes256GcmRedDecrypt(encNum, key: key),
                              let decMsg = ZteCrypto.aes256GcmRedDecrypt(encMsg, key: key) else {
                            return (Data(#"{"result":"failure"}"#.utf8), http)
                        }
                        lock.withLock {
                            lastDecryptedSmsTo = decNum
                            lastDecryptedSmsHexBody = decMsg
                        }
                        return (Data(#"{"result":"success"}"#.utf8), http)
                    }

                    if pairs["goformId"] == "SIM_SWITCH_SIMCARD" {
                        guard let cardIdx = pairs["card_index"] else {
                            return (Data(#"{"result":"failure"}"#.utf8), http)
                        }
                        lock.withLock {
                            lastSwitchCardIndex = cardIdx
                            activeCardIndex = cardIdx
                            switchPollStep = 0
                        }
                        return (Data(#"{"result":"success"}"#.utf8), http)
                    }

                    if pairs["goformId"] == "setDeviceAccessControlList" {
                        lock.withLock { lastAclPostBody = body }
                        return (Data(#"{"result":"success"}"#.utf8), http)
                    }
                }

                let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                if q.contains("cmd=LD") {
                    return (Data(#"{"LD":"LD_REAL_3353"}"#.utf8), http)
                }
                if q.contains("cmd=RD") {
                    return (Data((isAuthed ? #"{"RD":"RD_REAL_3353"}"# : #"{"RD":""}"#).utf8), http)
                }
                if q.contains("cmd=web_crt_get") {
                    guard isAuthed else {
                        return (Data(#"{"web_crt_get":""}"#.utf8), http)
                    }
                    let obj: [String: String] = [
                        "result": pubPem,
                        "wa_inner_version": "BD_CNMU3353V1.0.0B12",
                        "cr_version": "CR_CNMU3353V1.0.0B12"
                    ]
                    return (try! JSONSerialization.data(withJSONObject: obj), http)
                }
                if q == "isTest=false&cmd=wa_inner_version,cr_version&multi_data=1" {
                    let cr = isAuthed ? "CR_CNMU3353V1.0.0B12" : ""
                    return (Data(#"{"wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"\#(cr)"}"#.utf8), http)
                }
                if q.contains("psw_fail_num_str") && !q.contains("loginfo") {
                    return (Data(#"{"psw_fail_num_str":"4","login_lock_time":"0"}"#.utf8), http)
                }
                if q.contains("loginfo") {
                    let cr = isAuthed ? "CR_CNMU3353V1.0.0B12" : ""
                    let log = isAuthed ? "ok" : ""
                    return (Data(#"{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"\#(cr)","loginfo":"\#(log)","login_lock_time":"-1","psw_fail_num_str":"5"}"#.utf8), http)
                }
                if q.contains("cmd=sms_data_total") {
                    let key = lock.withLock { serverAesKey }
                    guard isAuthed, let key else {
                        return (Data(#"{"messages":[]}"#.utf8), http)
                    }
                    let otpHex = SmsComposerHelper.encodeUnicodeHex("【中国电信】您的动态验证码为 654321，5分钟内有效。")
                    let numUtf16Hex = SmsComposerHelper.encodeUnicodeHex("10001")
                    let encBody1 = ZteCrypto.aes256GcmRedEncrypt(otpHex, key: key)!
                    let encNum1 = ZteCrypto.aes256GcmRedEncrypt(numUtf16Hex, key: key)!
                    let plainSentHex = SmsComposerHelper.encodeUnicodeHex("108")
                    let encBody2 = ZteCrypto.aes256GcmRedEncrypt(plainSentHex, key: key)!
                    let encNum2 = ZteCrypto.aes256GcmRedEncrypt("+8613800138000", key: key)!
                    let payload: [String: Any] = [
                        "messages": [
                            ["id": "12", "number": encNum1, "content": encBody1, "date": "26,12,18,15,30,00,+32", "tag": "1"],
                            ["id": "11", "number": encNum2, "content": encBody2, "date": "26,12,18,15,20,00,+32", "tag": "2"]
                        ]
                    ]
                    return (try! JSONSerialization.data(withJSONObject: payload), http)
                }
                if q.contains("cmd=sms_capacity_info") {
                    return (Data(#"{"sms_nv_total":"100","sms_nv_rev_total":"1","sms_nv_send_total":"1","sms_nv_draftbox_total":"0"}"#.utf8), http)
                }
                if q.contains("sms_cmd_status_info") {
                    return (Data(#"{"sms_cmd_status_result":"3"}"#.utf8), http)
                }
                if q.contains("cmd=is_sim_switching") {
                    let val = lock.withLock { () -> String in
                        switchPollStep += 1
                        return switchPollStep < 2 ? "1" : "0"
                    }
                    return (Data(#"{"is_sim_switching":"\#(val)"}"#.utf8), http)
                }
                if q.contains("cmd=mc_modem_main_state,simcard_active_slot_temp_web,modem_main_state") {
                    let (idx, empty) = lock.withLock { (activeCardIndex, targetIsEmptySlot) }
                    let st = empty ? "modem_sim_undetected" : "modem_init_complete"
                    return (Data(#"{"mc_modem_main_state":"\#(st)","simcard_active_slot_temp_web":"\#(idx)"}"#.utf8), http)
                }
                if q.contains("cmd=queryDeviceAccessControlList") {
                    guard isAuthed else {
                        return (Data(#"{"queryDeviceAccessControlList":""}"#.utf8), http)
                    }
                    return (Data(#"{"AclMode":"2","WhiteMacList":"","WhiteNameList":"","BlackMacList":"","BlackNameList":""}"#.utf8), http)
                }

                let cardIdx = lock.withLock { activeCardIndex }
                if isAuthed {
                    return (Data(#"""
                    {
                      "model_name": "MU3353",
                      "wa_inner_version": "BD_CNMU3353V1.0.0B12",
                      "cr_version": "CR_CNMU3353V1.0.0B12",
                      "hardware_version": "MU3353HW1.0",
                      "network_type": "SA",
                      "ppp_status": "ipv4_ipv6_connected",
                      "mc_modem_main_state": "modem_init_complete",
                      "network_signalbar": "4",
                      "network_provider_fullname": "CT",
                      "simcard_active_slot_temp_web": "\#(cardIdx)",
                      "usim_esim_type": "usim1_ct_cu_usim2",
                      "sim_smart_switch_enabled": "1",
                      "sim_iccid": "89860324991234567890",
                      "ThermSensorTemp_0": "48",
                      "flux_realtime_rx_thrpt": "125000",
                      "flux_realtime_tx_thrpt": "62500",
                      "flux_monthly_rx_bytes": "1073741824",
                      "flux_monthly_tx_bytes": "536870912",
                      "flux_monthly_time": "3600",
                      "sms_unread_num": "1",
                      "Z5g_rsrp": "-96",
                      "Z5g_rsrq": "-10",
                      "Z5g_SINR": "18.5",
                      "network_Z5g_CELLINFO_band": "n78",
                      "network_Z5g_CELL_ID": "01A2B3C",
                      "nr_multi_ca_scell_info": "0,120,2,n41,504990,100,1,-99,-11,14,-70;",
                      "ppp_qci": "9",
                      "ppp_5g_dl_qam": "256QAM",
                      "ppp_5g_ul_qam": "64QAM",
                      "user_ip_addr": "192.168.0.23",
                      "station_list": [{"mac_addr":"9e:3f:42:50:c5:47","hostname":"MacBook-Pro","ip_addr":"192.168.0.23"}]
                    }
                    """#.utf8), http)
                }

                // Unauthenticated live `BD_CNMU3353V1.0.0B12` payload
                return (Data(#"""
                {
                  "model_name": "MU3353",
                  "wa_inner_version": "BD_CNMU3353V1.0.0B12",
                  "cr_version": "",
                  "hardware_version": "",
                  "network_type": "SA",
                  "ppp_status": "ipv4_ipv6_connected",
                  "mc_modem_main_state": "modem_init_complete",
                  "network_signalbar": "4",
                  "network_provider_fullname": "CT",
                  "simcard_active_slot_temp_web": "\#(cardIdx)",
                  "usim_esim_type": "usim1_ct_cu_usim2",
                  "sim_smart_switch_enabled": "",
                  "sim_iccid": "",
                  "ThermSensorTemp_0": "",
                  "flux_realtime_rx_thrpt": "168",
                  "flux_realtime_tx_thrpt": "52",
                  "flux_monthly_rx_bytes": "",
                  "flux_monthly_tx_bytes": "",
                  "flux_monthly_time": "",
                  "sms_unread_num": "0",
                  "Z5g_rsrp": "-101",
                  "Z5g_rsrq": "",
                  "Z5g_SINR": "",
                  "network_Z5g_CELLINFO_band": "",
                  "station_list": ""
                }
                """#.utf8), http)
            }

            func resetCookies() {
                lock.withLock {
                    activeZsidn = nil
                    serverAesKey = nil
                }
            }
        }

        let transport = RealMu3353Transport(privKey: privKey, pubPem: pubPem)
        let creds = InMemoryCredentialStore()
        let client = RouterClient(transport: transport, credentials: creds, pollSleepNs: 1_000_000)

        // 1. Pre-login: `simcard_active_slot_temp_web: "0"` & `usim_esim_type: "usim1_ct_cu_usim2"` work immediately,
        //    and missing password surfaces clear inline prompt in `readAuthErrorMessage` (without full-screen lock!)
        let preLogin = try await client.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(preLogin.snapshot.activeSim == .sim1)
        #expect(preLogin.snapshot.supportedCards == [.sim1, .sim2, .esimCT, .esimCU])
        #expect(preLogin.snapshot.isLockedAwaitingReadPassword == false)
        #expect(preLogin.snapshot.readAuthErrorMessage?.contains("填写后台管理密码") == true)

        // 2. Old router's wrong password in Keychain tries once, latches, and surfaces error message across subsequent polls
        try creds.savePassword("old_mu3356_pwd", for: "192.168.0.1")
        let wrongPwd1 = try await client.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(wrongPwd1.snapshot.readAuthErrorMessage?.contains("密码错误") == true)
        let wrongPwd2 = try await client.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(wrongPwd2.snapshot.readAuthErrorMessage?.contains("密码错误") == true)

        // 3. Saving new MU3353 password via `verifyGatewayAndOptionalAuth` unlocks all telemetry + negotiates `web_http_enstr_set`!
        let unlocked = try await client.verifyGatewayAndOptionalAuth(ip: "192.168.0.1", explicitPassword: "new_sticker_pwd")
        try creds.savePassword("new_sticker_pwd", for: "192.168.0.1")
        await client.clearRejectedLatch(for: "192.168.0.1")
        #expect(unlocked.snapshot.readAuthErrorMessage == nil)
        #expect(unlocked.snapshot.activeSim == .sim1)
        #expect(unlocked.snapshot.cpuTempC == 48)
        #expect(unlocked.snapshot.primaryBand == "N78")
        #expect(unlocked.snapshot.bandSummary == "N78+N41")
        #expect(unlocked.snapshot.qciLabel == "QCI 9")
        #expect(unlocked.snapshot.compactModulationText == "256 / 64")
        #expect(unlocked.snapshot.sinr == 18.5)
        #expect(unlocked.snapshot.rsrq == -10)
        #expect(unlocked.snapshot.isDualSimSmartSwitchOn == true)
        #expect(unlocked.rawStations.count == 1)
        #expect(transport.lock.withLock { transport.webEnstrCount } == 1)

        // 4. `fetchSmsAndCapacity` decrypts AES-256-GCM Base64 `number` (both UTF-16 hex & ASCII) + `content` and extracts OTP
        let smsRes = try await client.fetchSmsAndCapacity(ip: "192.168.0.1")
        #expect(smsRes.items.count == 2)
        #expect(smsRes.items[0].number == "10001")
        #expect(smsRes.items[0].body.contains("654321"))
        #expect(smsRes.items[0].otpCode == "654321")
        #expect(smsRes.items[1].number == "+8613800138000")
        #expect(smsRes.items[1].body == "108")

        // Server rotating AES key mid-session triggers automatic 1-shot `web_http_enstr_set` re-negotiation
        let rotatedKey = ZteCrypto.generateRedEncryptSessionKey().rawKey
        transport.lock.withLock { transport.serverAesKey = rotatedKey }
        let smsAfterRotate = try await client.fetchSmsAndCapacity(ip: "192.168.0.1")
        #expect(smsAfterRotate.items[0].otpCode == "654321")
        #expect(transport.lock.withLock { transport.webEnstrCount } == 2)

        // 5. `sendSms`: built-in eSIM (`simcard_active_slot_temp_web == "1"`) is blocked locally; physical SIM encrypts Number & MessageBody!
        await #expect(throws: RouterClientError.esimSmsDisabled) {
            try await client.sendSms(
                ip: "192.168.0.1",
                recipient: "10001",
                body: "108",
                activeSim: SimCardOption.fromActiveSlotTempWeb("1"),
                scheme: .f50ProDualPhysicalAndEsim,
                smsUsed: 2,
                smsTotal: 100
            )
        }

        try await client.sendSms(
            ip: "192.168.0.1",
            recipient: "10001",
            body: "查询流量",
            activeSim: .sim1,
            scheme: .f50ProDualPhysicalAndEsim,
            smsUsed: 2,
            smsTotal: 100
        )
        #expect(transport.lock.withLock { transport.lastDecryptedSmsTo } == "10001")
        #expect(transport.lock.withLock { transport.lastDecryptedSmsHexBody } == SmsComposerHelper.encodeUnicodeHex("查询流量"))

        // 6. `switchSim` maps all MU3353 card indices (`SIM2 -> 4`, `电信 eSIM -> 1`, `联通 eSIM -> 3`) and detects empty SIM2
        try await client.switchSim(ip: "192.168.0.1", target: .esimCU, scheme: .f50ProDualPhysicalAndEsim, maxSeconds: 2)
        #expect(transport.lock.withLock { transport.lastSwitchCardIndex } == "3")
        let afterSwitch = try await client.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(afterSwitch.snapshot.activeSim == .esimCU)

        transport.lock.withLock { transport.targetIsEmptySlot = true }
        await #expect(throws: RouterClientError.simSlotEmpty) {
            try await client.switchSim(ip: "192.168.0.1", target: .sim2, scheme: .f50ProDualPhysicalAndEsim, maxSeconds: 2)
        }
        #expect(transport.lock.withLock { transport.lastSwitchCardIndex } == "4")

        // 7. `blockDevice` on cold MU3353 session authenticates BEFORE `queryDeviceAccessControlList`
        await client.resetSession()
        transport.resetCookies()
        let guest = ConnectedDevice(
            id: "aa:bb:cc:dd:ee:99",
            displayMac: "AA:BB:CC:DD:EE:99",
            wireMac: "aa:bb:cc:dd:ee:99",
            name: "GuestPad",
            ip: "192.168.0.88",
            isSelf: false
        )
        try await client.blockDevice(
            ip: "192.168.0.1",
            device: guest,
            userIpAddr: "192.168.0.23",
            localIdentity: LocalNetworkIdentity(ipv4Addresses: ["192.168.0.23"], macAddressesLower: ["9e:3f:42:50:c5:47"])
        )
        #expect(transport.lock.withLock { transport.lastAclPostBody }?.contains("aa%3Abb%3Acc%3Add%3Aee%3A99") == true)
    }

    @Test("Multi-device TrafficLedgerStore isolation: per-router slot bindings & totals, zero old-F50-Pro ghost bleed on MU3353, and cross-router same-ICCID inheritance")
    @MainActor
    func multiDeviceTrafficLedgerIsolationAndCrossDeviceSameSimInheritance() async throws {
        let suiteName = "com.mifibar.tests.multidevice.\(UUID().uuidString)"
        let defs = UserDefaults(suiteName: suiteName)!
        defer { defs.removePersistentDomain(forName: suiteName) }

        var tzCal = Calendar(identifier: .gregorian)
        tzCal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let t0 = tzCal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 12, minute: 0, second: 0))!
        let giB: UInt64 = 1_073_741_824

        // Step 1: Simulate existing v1.1.6 unscoped ledger from the user's OLD MU3356 F50 Pro with 2 physical SIMs + eSIM
        do {
            let legacyLedger = TrafficLedgerStore(defaults: defs, storageKey: "ledger", calendar: tzCal)
            legacyLedger.saveQuota(for: .sim1, quotaGB: 130, resetDay: 1, now: t0)
            legacyLedger.ingestReading(
                sim: .sim1,
                iccid: "89860111111111111111",
                modemMainState: "modem_init_complete",
                isSwitchingSim: false,
                rxBytes: 20 * giB,
                txBytes: 5 * giB,
                monthlyTimeSeconds: 7200,
                now: t0
            )
            legacyLedger.calibrateUsage(
                for: .sim1,
                usedGB: 21.48,
                currentOnlineRawBytes: 25 * giB,
                isCurrentlyActiveCard: true,
                now: t0
            )

            legacyLedger.saveQuota(for: .sim2, quotaGB: 70, resetDay: 1, now: t0)
            legacyLedger.ingestReading(
                sim: .sim2,
                iccid: "89860222222222222222",
                modemMainState: "modem_init_complete",
                isSwitchingSim: false,
                rxBytes: 18 * giB,
                txBytes: 2 * giB,
                monthlyTimeSeconds: 3600,
                now: t0
            )
            legacyLedger.calibrateUsage(
                for: .sim2,
                usedGB: 20.16,
                currentOnlineRawBytes: 20 * giB,
                isCurrentlyActiveCard: true,
                now: t0
            )

            legacyLedger.saveQuota(for: .esimCT, quotaGB: 50, resetDay: 1, now: t0)
            legacyLedger.calibrateUsage(for: .esimCT, usedGB: 3.0, now: t0)
        }

        // Step 2: User connects brand-new MU3353 (`mac: 5c:ff:a9:73:05:15`) before entering password
        final class MultiRouterState: @unchecked Sendable {
            let lock = NSLock()
            var activeMac: String = "5c:ff:a9:73:05:15"
            var jsonPayload: String = ""
        }
        let state = MultiRouterState()
        state.jsonPayload = #"""
        {
          "model_name": "MU3353",
          "wa_inner_version": "BD_CNMU3353V1.0.0B12",
          "cr_version": "",
          "network_type": "SA",
          "ppp_status": "ipv4_ipv6_connected",
          "mc_modem_main_state": "modem_init_complete",
          "network_signalbar": "4",
          "network_provider_fullname": "CT",
          "simcard_active_slot_temp_web": "0",
          "usim_esim_type": "usim1_ct_cu_usim2",
          "sim_iccid": "",
          "flux_monthly_rx_bytes": "",
          "flux_monthly_tx_bytes": ""
        }
        """#

        let transport = MockTransport()
        transport.handler = { _ in
            (200, state.lock.withLock { state.jsonPayload })
        }
        let creds = InMemoryCredentialStore()
        let client = RouterClient(transport: transport, credentials: creds)
        let ledger = TrafficLedgerStore(defaults: defs, storageKey: "ledger", calendar: tzCal)
        let monitor = GatewayRouteMonitor(
            routerIPsOverride: { ["192.168.0.1"] },
            reachableOverride: { $0 == "192.168.0.1" },
            gatewayMacOverride: { _ in state.lock.withLock { state.activeMac } }
        )
        let vm = MiFiViewModel(
            defaults: defs,
            credentials: creds,
            routerClient: client,
            ledgerStore: ledger,
            routeMonitor: monitor,
            nowProvider: { t0.addingTimeInterval(60) }
        )

        await vm.refreshNow()
        #expect(vm.snapshot?.activeSim == .sim1)
        // Unauthenticated MU3353 MUST NOT show old MU3356's SIM1 (21.48/130), SIM2 (20.16/70), or eSIM (3.0/50)!
        #expect(vm.trafficSummary(for: .sim1).usedBytes == 0)
        #expect(vm.trafficSummary(for: .sim1).quotaGB == 0)
        #expect(vm.trafficSummary(for: .sim2).usedBytes == 0)
        #expect(vm.trafficSummary(for: .sim2).quotaGB == 0)
        #expect(vm.trafficSummary(for: .esimCT).usedBytes == 0)
        #expect(vm.totalTrafficUsedGB == 0)
        #expect(vm.totalTodayTrafficUsedGB == 0)

        // Step 3: User moves physical SIM1 (`89860111111111111111`) from old MU3356 into new MU3353 & unlocks MU3353
        //         (new MU3353's hardware counter is only 1 GiB, much smaller than old MU3356's 25 GiB!)
        state.lock.withLock {
            state.jsonPayload = #"""
            {
              "model_name": "MU3353",
              "wa_inner_version": "BD_CNMU3353V1.0.0B12",
              "cr_version": "CR_CNMU3353V1.0.0B12",
              "network_type": "SA",
              "ppp_status": "ipv4_ipv6_connected",
              "mc_modem_main_state": "modem_init_complete",
              "network_signalbar": "4",
              "network_provider_fullname": "CT",
              "simcard_active_slot_temp_web": "0",
              "usim_esim_type": "usim1_ct_cu_usim2",
              "sim_iccid": "89860111111111111111",
              "flux_monthly_rx_bytes": "\#(giB)",
              "flux_monthly_tx_bytes": "0",
              "flux_monthly_time": "120"
            }
            """#
        }
        await vm.refreshNow()
        let inheritedSim1 = vm.trafficSummary(for: .sim1)
        #expect(abs(inheritedSim1.usedGB - 21.48) < 0.01)
        #expect(inheritedSim1.quotaGB == 130)
        #expect(inheritedSim1.hasPossibleGap == false)
        // Empty SIM2 and built-in eSIM on MU3353 remain completely isolated (`0.00 GB`)!
        #expect(vm.trafficSummary(for: .sim2).usedBytes == 0)
        #expect(vm.trafficSummary(for: .sim2).quotaGB == 0)
        #expect(vm.trafficSummary(for: .esimCT).usedBytes == 0)
        #expect(abs(vm.totalTrafficUsedGB - 21.48) < 0.01)

        // Consuming +1.50 GiB on MU3353 accumulates smoothly onto the inherited 21.48 GiB -> 22.98 GiB!
        state.lock.withLock {
            state.jsonPayload = #"""
            {
              "model_name": "MU3353",
              "wa_inner_version": "BD_CNMU3353V1.0.0B12",
              "cr_version": "CR_CNMU3353V1.0.0B12",
              "network_type": "SA",
              "ppp_status": "ipv4_ipv6_connected",
              "mc_modem_main_state": "modem_init_complete",
              "network_signalbar": "4",
              "network_provider_fullname": "CT",
              "simcard_active_slot_temp_web": "0",
              "usim_esim_type": "usim1_ct_cu_usim2",
              "sim_iccid": "89860111111111111111",
              "flux_monthly_rx_bytes": "\#(2 * giB)",
              "flux_monthly_tx_bytes": "\#(giB / 2)",
              "flux_monthly_time": "180"
            }
            """#
        }
        await vm.refreshNow()
        #expect(abs(vm.trafficSummary(for: .sim1).usedGB - 22.98) < 0.01)
        #expect(abs(vm.totalTodayTrafficUsedGB - 1.50) < 0.01)
        #expect(abs(vm.totalTrafficUsedGB - 22.98) < 0.01)

        // Step 4: User switches Wi-Fi back to their OLD MU3356 (`mac: aa:bb:cc:11:22:33`, active SIM2):
        //         Old MU3356 keeps its remaining cards (`SIM2` 20.16/70 GB, `电信 eSIM` 3.00/50 GB), while its now-empty
        //         `SIM1` slot is unbound (`0.00 GB` / no quota) because physical SIM1 (`89860111111111111111`) was moved
        //         into `MU3353` — and `本月合计`/`今日合计` MUST NOT double-count the moved card!
        await client.resetSession()
        state.lock.withLock {
            state.activeMac = "aa:bb:cc:11:22:33"
            state.jsonPayload = #"""
            {
              "model_name": "MU3356",
              "wa_inner_version": "F50ProV1.0.0B28",
              "cr_version": "MU3356V1.0.0B28",
              "network_type": "5G",
              "ppp_status": "ipv4_ipv6_connected",
              "mc_modem_main_state": "modem_init_complete",
              "sim_slot": "12",
              "sim_iccid": "89860222222222222222",
              "flux_monthly_rx_bytes": "\#(18 * giB)",
              "flux_monthly_tx_bytes": "\#(2 * giB)",
              "flux_monthly_time": "3660"
            }
            """#
        }
        await vm.refreshNow()
        #expect(abs(vm.trafficSummary(for: .sim2).usedGB - 20.16) < 0.01)
        #expect(vm.trafficSummary(for: .sim2).quotaGB == 70)
        #expect(abs(vm.trafficSummary(for: .esimCT).usedGB - 3.0) < 0.01)
        #expect(vm.trafficSummary(for: .esimCT).quotaGB == 50)
        #expect(vm.trafficSummary(for: .sim1).usedBytes == 0)
        #expect(vm.trafficSummary(for: .sim1).quotaGB == 0)
        #expect(abs(vm.totalTrafficUsedGB - 23.16) < 0.01)
        #expect(vm.totalTodayTrafficUsedGB == 0)

        // Step 4b: Moving physical SIM1 (`89860111111111111111`) BACK into old MU3356 immediately restores its
        //          22.98/130 GB ledger on MU3356 and unbinds it from MU3353!
        state.lock.withLock {
            state.jsonPayload = #"""
            {
              "model_name": "MU3356",
              "wa_inner_version": "F50ProV1.0.0B28",
              "cr_version": "MU3356V1.0.0B28",
              "network_type": "5G",
              "ppp_status": "ipv4_ipv6_connected",
              "mc_modem_main_state": "modem_init_complete",
              "sim_slot": "11",
              "sim_iccid": "89860111111111111111",
              "flux_monthly_rx_bytes": "\#(5 * giB)",
              "flux_monthly_tx_bytes": "0",
              "flux_monthly_time": "300"
            }
            """#
        }
        await vm.refreshNow()
        #expect(abs(vm.trafficSummary(for: .sim1).usedGB - 22.98) < 0.01)
        #expect(vm.trafficSummary(for: .sim1).quotaGB == 130)
        #expect(abs(vm.totalTrafficUsedGB - 46.14) < 0.01)

        // Verify MU3353's SIM1 slot was automatically unbound when SIM1 moved back to MU3356
        let mu3353Scope = "mac:\(ZteCrypto.shortCardHash("5c:ff:a9:73:05:15"))"
        ledger.setActiveDeviceScope(mu3353Scope, canClaimLegacySlots: false)
        #expect(ledger.summary(for: .sim1, now: t0.addingTimeInterval(60)).usedBytes == 0)
        #expect(ledger.summary(for: .sim1, now: t0.addingTimeInterval(60)).quotaGB == 0)
        let oldMu3356Scope = "mac:\(ZteCrypto.shortCardHash("aa:bb:cc:11:22:33"))"
        ledger.setActiveDeviceScope(oldMu3356Scope, canClaimLegacySlots: true)

        // Step 4c: Self-healing persisted stale cross-device bindings on reload (upgrade from older build where
        //          both `mac:OLD` and `mac:NEW` still referenced the moved `iccid:*` in `deviceSlotToCardKey`)
        do {
            let healSuite = "com.mifibar.tests.crossDeviceHeal.\(UUID().uuidString)"
            let healDefs = UserDefaults(suiteName: healSuite)!
            defer { healDefs.removePersistentDomain(forName: healSuite) }
            let movedKey = "iccid:\(ZteCrypto.shortCardHash("89860111111111111111"))"
            let stayKey = "iccid:\(ZteCrypto.shortCardHash("89860222222222222222"))"
            let staleJson = #"""
            {
              "lastObservedCardKey": "\#(stayKey)",
              "lastActiveSimRaw": "12",
              "slotToCardKey": { "11": "\#(movedKey)", "12": "\#(stayKey)" },
              "deviceSlotToCardKey": {
                "mac:OLD": { "11": "\#(movedKey)", "12": "\#(stayKey)" },
                "mac:NEW": { "11": "\#(movedKey)" }
              },
              "deviceLastActiveSimRaw": { "mac:OLD": "12", "mac:NEW": "11" },
              "deviceLastObservedCardKey": { "mac:OLD": "\#(stayKey)", "mac:NEW": "\#(movedKey)" },
              "legacyOwnerDeviceScope": "mac:OLD",
              "records": {
                "\#(movedKey)": {
                  "cardKey": "\#(movedKey)",
                  "simOptionRaw": "11",
                  "usedBytes": \#(UInt64(23 * giB)),
                  "storedCycleKey": 20261201,
                  "monthlyUsedBytes": \#(UInt64(23 * giB)),
                  "storedMonthKey": 202612,
                  "dailyUsedBytes": \#(UInt64(1 * giB)),
                  "storedDayKey": 20261218,
                  "lastRawBytes": \#(UInt64(2 * giB)),
                  "quotaGB": 130,
                  "resetDay": 1,
                  "storedCycleStart": \#(t0.timeIntervalSinceReferenceDate),
                  "pendingDropCount": 0,
                  "needsReanchor": false,
                  "lastDeviceScope": "mac:NEW"
                },
                "\#(stayKey)": {
                  "cardKey": "\#(stayKey)",
                  "simOptionRaw": "12",
                  "usedBytes": \#(UInt64(20 * giB)),
                  "storedCycleKey": 20261201,
                  "monthlyUsedBytes": \#(UInt64(20 * giB)),
                  "storedMonthKey": 202612,
                  "dailyUsedBytes": 0,
                  "storedDayKey": 20261218,
                  "lastRawBytes": \#(UInt64(20 * giB)),
                  "quotaGB": 70,
                  "resetDay": 1,
                  "storedCycleStart": \#(t0.timeIntervalSinceReferenceDate),
                  "pendingDropCount": 0,
                  "needsReanchor": false,
                  "lastDeviceScope": "mac:OLD"
                }
              }
            }
            """#
            healDefs.set(Data(staleJson.utf8), forKey: "ledger")
            let healedLedger = TrafficLedgerStore(defaults: healDefs, storageKey: "ledger", calendar: tzCal)
            healedLedger.setActiveDeviceScope("mac:OLD", canClaimLegacySlots: true)
            #expect(healedLedger.summary(for: .sim1, now: t0).usedBytes == 0)
            #expect(healedLedger.summary(for: .sim1, now: t0).quotaGB == 0)
            #expect(abs(healedLedger.summary(for: .sim2, now: t0).usedGB - 20.0) < 0.01)
            #expect(healedLedger.summary(for: .sim2, now: t0).quotaGB == 70)
            #expect(abs(healedLedger.totalCurrentMonthUsedGB(now: t0) - 20.0) < 0.01)
            #expect(healedLedger.totalTodayUsedGB(now: t0) == 0)

            healedLedger.setActiveDeviceScope("mac:NEW", canClaimLegacySlots: false)
            #expect(abs(healedLedger.summary(for: .sim1, now: t0).usedGB - 23.0) < 0.01)
            #expect(healedLedger.summary(for: .sim1, now: t0).quotaGB == 130)
            #expect(abs(healedLedger.totalTodayUsedGB(now: t0) - 1.0) < 0.01)
        }

        // Step 5: Connecting a SECOND identical MU3356 unit (`mac: dd:ee:ff:44:55:66`) with a fresh SIM card (`4 GiB` device counter)
        //         keeps Unit 2 isolated from Unit 1's SIM2 & eSIM while importing Unit 2's initial 4 GiB counter!
        await client.resetSession()
        state.lock.withLock {
            state.activeMac = "dd:ee:ff:44:55:66"
            state.jsonPayload = #"""
            {
              "model_name": "MU3356",
              "wa_inner_version": "F50ProV1.0.0B28",
              "cr_version": "MU3356V1.0.0B28",
              "network_type": "5G",
              "ppp_status": "ipv4_ipv6_connected",
              "mc_modem_main_state": "modem_init_complete",
              "sim_slot": "11",
              "sim_iccid": "89860999999999999999",
              "flux_monthly_rx_bytes": "\#(3 * giB)",
              "flux_monthly_tx_bytes": "\#(1 * giB)",
              "flux_monthly_time": "900"
            }
            """#
        }
        await vm.refreshNow()
        #expect(abs(vm.trafficSummary(for: .sim1).usedGB - 4.0) < 0.01)
        #expect(vm.trafficSummary(for: .sim2).usedBytes == 0)
        #expect(vm.trafficSummary(for: .esimCT).usedBytes == 0)
        #expect(abs(vm.totalTrafficUsedGB - 4.0) < 0.01)
    }

    @Test("MU3353 live-device regressions: non-zero psw_fail_num_str with login_lock_time=258, standalone station_list, {} web_http_enstr_set & 0041 UTF-16 hex SMS")
    @MainActor
    func mu3353PostLoginCooldownStandaloneStationsAndHexSmsRegression() async throws {
        let keyAttrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits: 2048
        ]
        let privKey = try #require(SecKeyCreateRandomKey(keyAttrs as CFDictionary, nil))
        let pubKey = try #require(SecKeyCopyPublicKey(privKey))
        let pubDer = try #require(SecKeyCopyExternalRepresentation(pubKey, nil) as Data?)
        let pubPem = "-----BEGIN RSA PUBLIC KEY-----\n\(pubDer.base64EncodedString())\n-----END RSA PUBLIC KEY-----"

        final class LiveQuirkMu3353Transport: RouterHTTPTransport, @unchecked Sendable {
            let lock = NSLock()
            let privKey: SecKey
            let pubPem: String
            var activeZsidn: String?
            var serverAesKey: Data?
            var remAttempts: String = "5"
            var lockTimeSec: String = "258" // Live MU3353 active timer even when psw_fail_num_str == "5"!

            init(privKey: SecKey, pubPem: String) {
                self.privKey = privKey
                self.pubPem = pubPem
            }

            func send(_ request: URLRequest, isWrite: Bool) async throws -> (Data, HTTPURLResponse) {
                let q = request.url?.query ?? ""
                let cookie = request.value(forHTTPHeaderField: "Cookie") ?? ""
                let isAuthed: Bool = lock.withLock {
                    guard let tok = activeZsidn else { return false }
                    return cookie.contains("zsidn=\(tok)")
                }
                let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!

                if request.httpMethod == "POST" {
                    let body = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    let pairs = Dictionary(
                        uniqueKeysWithValues: body.split(separator: "&").compactMap { kv -> (String, String)? in
                            let parts = kv.split(separator: "=", maxSplits: 1).map(String.init)
                            guard parts.count == 2 else { return nil }
                            return (parts[0].removingPercentEncoding ?? parts[0], parts[1].removingPercentEncoding ?? parts[1])
                        }
                    )
                    if pairs["goformId"] == "LOGIN" {
                        let expectedDigest = ZteCrypto.loginPasswordDigest(password: "sticker_ok", ld: "LD_QUIRK")
                        if pairs["password"] == expectedDigest {
                            let tok = "SID_Q_\(UUID().uuidString)"
                            lock.withLock {
                                activeZsidn = tok
                                remAttempts = "5"
                                lockTimeSec = "299"
                            }
                            let loginHttp = HTTPURLResponse(
                                url: request.url!,
                                statusCode: 200,
                                httpVersion: "HTTP/1.1",
                                headerFields: ["Set-Cookie": "zsidn=\(tok); path=/; HttpOnly"]
                            )!
                            return (Data(#"{"result":"0"}"#.utf8), loginHttp)
                        }
                        lock.withLock {
                            remAttempts = "4"
                            lockTimeSec = "300"
                        }
                        return (Data(#"{"result":"3"}"#.utf8), http)
                    }
                    if pairs["goformId"] == "web_http_enstr_set" {
                        guard isAuthed,
                              let enstr = pairs["web_enstr"],
                              let cipherData = Data(base64Encoded: enstr),
                              let plainData = SecKeyCreateDecryptedData(privKey, .rsaEncryptionPKCS1, cipherData as CFData, nil) as Data?,
                              let hexStr = String(data: plainData, encoding: .utf8),
                              hexStr.count == 64 else {
                            return (Data(#"{"result":"failure"}"#.utf8), http)
                        }
                        var rawBytes: [UInt8] = []
                        var idx = hexStr.startIndex
                        while idx < hexStr.endIndex {
                            let next = hexStr.index(idx, offsetBy: 2)
                            guard let b = UInt8(hexStr[idx..<next], radix: 16) else {
                                return (Data(#"{"result":"failure"}"#.utf8), http)
                            }
                            rawBytes.append(b)
                            idx = next
                        }
                        lock.withLock { serverAesKey = Data(rawBytes) }
                        // Live `he()` in `service.js` does not require `"result":"success"` (`{}` or `{"result":""}` is valid)
                        return (Data(#"{}"#.utf8), http)
                    }
                    return (Data(#"{"result":"failure"}"#.utf8), http)
                }

                if q.contains("cmd=LD") {
                    return (Data(#"{"LD":"LD_QUIRK"}"#.utf8), http)
                }
                if q.contains("cmd=RD") {
                    return (Data((isAuthed ? #"{"RD":"RD_QUIRK"}"# : #"{"RD":""}"#).utf8), http)
                }
                if q.contains("cmd=web_crt_get") {
                    guard isAuthed else { return (Data(#"{"web_crt_get":""}"#.utf8), http) }
                    let obj: [String: String] = [
                        "result": pubPem,
                        "wa_inner_version": "BD_CNMU3353V1.0.0B12",
                        "cr_version": "CR_CNMU3353V1.0.0B12"
                    ]
                    return (try! JSONSerialization.data(withJSONObject: obj), http)
                }
                if q.contains("psw_fail_num_str") && !q.contains("loginfo") {
                    let (rem, lt) = lock.withLock { (remAttempts, lockTimeSec) }
                    return (Data(#"{"psw_fail_num_str":"\#(rem)","login_lock_time":"\#(lt)"}"#.utf8), http)
                }
                if q.contains("loginfo") {
                    let (rem, lt) = lock.withLock { (remAttempts, lockTimeSec) }
                    let cr = isAuthed ? "CR_CNMU3353V1.0.0B12" : ""
                    let log = isAuthed ? "ok" : ""
                    return (Data(#"{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"\#(cr)","loginfo":"\#(log)","login_lock_time":"\#(lt)","psw_fail_num_str":"\#(rem)"}"#.utf8), http)
                }
                // Standalone `cmd=station_list` WITHOUT `multi_data=1`
                if q == "isTest=false&cmd=station_list" {
                    guard isAuthed else { return (Data(#"{"station_list":""}"#.utf8), http) }
                    return (Data(#"{"station_list":[{"mac_addr":"9e:3f:42:50:c5:47","hostname":"MacBook-Pro","ip_addr":"192.168.0.23","ssid_index":"2"}]}"#.utf8), http)
                }
                if q == "isTest=false&cmd=lan_station_list" {
                    guard isAuthed else { return (Data(#"{"lan_station_list":""}"#.utf8), http) }
                    return (Data(#"{"lan_station_list":[{"mac_addr":"aa:bb:cc:dd:ee:02","hostname":"USB-Client","ip_addr":"192.168.0.55"}]}"#.utf8), http)
                }
                if q.contains("cmd=hostNameList") {
                    guard isAuthed else { return (Data(#"{"devices":[]}"#.utf8), http) }
                    return (Data(#"{"devices":[{"mac":"9e:3f:42:50:c5:47","hostname":"我的 Mac"}]}"#.utf8), http)
                }
                if q.contains("cmd=queryDeviceAccessControlList") {
                    guard isAuthed else { return (Data(#"{}"#.utf8), http) }
                    return (Data(#"{"AclMode":"2","WhiteMacList":"","WhiteNameList":"","BlackMacList":"","BlackNameList":""}"#.utf8), http)
                }
                if q.contains("cmd=sms_capacity_info") {
                    guard isAuthed else {
                        return (Data(#"{"sms_nv_total":"100","sms_sim_total":"40","sms_nv_rev_total":"0","sms_nv_send_total":"0","sms_nv_draftbox_total":"0","sms_sim_rev_total":"0","sms_sim_send_total":"0","sms_sim_draftbox_total":"0"}"#.utf8), http)
                    }
                    return (Data(#"{"sms_nv_total":"100","sms_sim_total":"40","sms_nv_rev_total":"1","sms_nv_send_total":"0","sms_nv_draftbox_total":"0","sms_sim_rev_total":"1","sms_sim_send_total":"0","sms_sim_draftbox_total":"0"}"#.utf8), http)
                }
                if q.contains("cmd=sms_data_total") {
                    let key = lock.withLock { serverAesKey }
                    guard isAuthed, let key else {
                        return (Data(#"{"sms_data_total":""}"#.utf8), http)
                    }
                    if q.contains("mem_store=0") {
                        let encSimNum = ZteCrypto.aes256GcmRedEncrypt("10001", key: key)!
                        let encSimBody = ZteCrypto.aes256GcmRedEncrypt(SmsComposerHelper.encodeUnicodeHex("SIM历史短信"), key: key)!
                        return (Data(#"{"messages":[{"id":"2","number":"\#(encSimNum)","content":"\#(encSimBody)","date":"26,12,17,12,00,00,+32","tag":"0","received_all_concat_sms":"1"}]}"#.utf8), http)
                    }
                    // `"5427"` (UTF-16BE `"吧"`) is ALSO valid Base64 of valid UTF-8 bytes `[0xE7, 0x8D, 0xBB]` (`"獻"`):
                    // `decodeRedDecryptedSmsContent` MUST decode UTF-16BE Hex first!
                    let encNvNum = ZteCrypto.aes256GcmRedEncrypt("10000", key: key)!
                    let encNvBody = ZteCrypto.aes256GcmRedEncrypt("5427", key: key)!
                    let encAlphaBody = ZteCrypto.aes256GcmRedEncrypt("0041", key: key)!
                    return (Data(#"{"messages":[{"id":"9","number":"\#(encNvNum)","content":"\#(encNvBody)","date":"26,12,18,17,35,00,+32","tag":"1","received_all_concat_sms":"1"},{"id":"8","number":"CMCC","content":"\#(encAlphaBody)","date":"26,12,18,17,30,00,+32","tag":"0","received_all_concat_sms":"1"}]}"#.utf8), http)
                }

                // `multi_data=1` overview ALWAYS returns `"station_list": ""` on live MU3353 even when logged in!
                if isAuthed {
                    return (Data(#"""
                    {
                      "model_name": "MU3353",
                      "wa_inner_version": "BD_CNMU3353V1.0.0B12",
                      "cr_version": "CR_CNMU3353V1.0.0B12",
                      "hardware_version": "MU3353HW1.0",
                      "network_type": "SA",
                      "ppp_status": "ipv4_ipv6_connected",
                      "mc_modem_main_state": "modem_init_complete",
                      "network_signalbar": "4",
                      "network_provider_fullname": "CT",
                      "simcard_active_slot_temp_web": "0",
                      "usim_esim_type": "usim1_ct_cu_usim2",
                      "sim_iccid": "89860324991234567890",
                      "ThermSensorTemp_0": "45",
                      "flux_monthly_rx_bytes": "1073741824",
                      "flux_monthly_tx_bytes": "536870912",
                      "flux_monthly_time": "3600",
                      "sms_unread_num": "0",
                      "sms_dev_unread_num": "1",
                      "sms_sim_unread_num": "0",
                      "Z5g_rsrp": "-96",
                      "Z5g_rsrq": "-16",
                      "Z5g_SINR": "-4",
                      "network_Z5g_CELLINFO_band": "n1",
                      "ppp_qci": "9",
                      "ppp_5g_dl_qam": "QPSK",
                      "ppp_5g_ul_qam": "64QAM",
                      "user_ip_addr": "192.168.0.23",
                      "station_list": ""
                    }
                    """#.utf8), http)
                }
                return (Data(#"""
                {
                  "model_name": "MU3353",
                  "wa_inner_version": "BD_CNMU3353V1.0.0B12",
                  "cr_version": "",
                  "network_type": "SA",
                  "ppp_status": "ipv4_ipv6_connected",
                  "mc_modem_main_state": "modem_init_complete",
                  "network_signalbar": "4",
                  "network_provider_fullname": "CT",
                  "simcard_active_slot_temp_web": "0",
                  "usim_esim_type": "usim1_ct_cu_usim2",
                  "flux_monthly_rx_bytes": "",
                  "flux_monthly_tx_bytes": "",
                  "sms_unread_num": "0",
                  "Z5g_rsrp": "-96",
                  "station_list": ""
                }
                """#.utf8), http)
            }

            func resetCookies() {
                lock.withLock {
                    activeZsidn = nil
                    serverAesKey = nil
                }
            }
        }

        let suiteName = "com.mifibar.tests.mu3353quirk.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        final class MutableNow: @unchecked Sendable {
            let lock = NSLock()
            var now: Date
            init(_ now: Date) { self.now = now }
            func get() -> Date { lock.withLock { now } }
            func advance(_ sec: TimeInterval) { lock.withLock { now = now.addingTimeInterval(sec) } }
        }

        let transport = LiveQuirkMu3353Transport(privKey: privKey, pubPem: pubPem)
        let creds = InMemoryCredentialStore(initial: ["192.168.0.1": "old_wrong_pwd"])
        let clock = MutableNow(Date(timeIntervalSince1970: 1_766_050_000))
        let client = RouterClient(
            transport: transport,
            credentials: creds,
            pollSleepNs: 1_000_000,
            nowProvider: { clock.get() }
        )
        let ledger = TrafficLedgerStore(defaults: defaults, storageKey: "ledger.mu3353quirk")
        let routeMonitor = GatewayRouteMonitor(
            routerIPsOverride: { ["192.168.0.1"] },
            reachableOverride: { $0 == "192.168.0.1" },
            gatewayMacOverride: { _ in "5c:ff:a9:73:05:15" }
        )
        let vm = MiFiViewModel(
            defaults: defaults,
            credentials: creds,
            routerClient: client,
            ledgerStore: ledger,
            routeMonitor: routeMonitor,
            backgroundSampling: .disabled,
            nowProvider: { clock.get() }
        )
        vm.popoverDidOpen()
        defer { vm.popoverDidClose() }

        // 1. Initial poll with stale old-router password fails once (`remAttempts = 4`, `lockTimeSec = 300`):
        //    MUST report badPassword ("密码错误"), NOT false "保护冷却"!
        await vm.refreshNow()
        #expect(vm.snapshot?.readAuthErrorMessage?.contains("保护冷却") != true)
        #expect(vm.snapshot?.readAuthErrorMessage?.contains("密码错误") == true)

        // 2. Saving the right password while `lockTimeSec == 300` & `remAttempts == 4` succeeds immediately (no 300s block!),
        //    and unlocks telemetry, standalone `station_list` connected devices, and `"0041"` -> `"A"` + SIM SMS!
        let saved = await vm.saveAndTestConnection(gatewayIP: "192.168.0.1", password: "sticker_ok")
        #expect(saved == true)
        #expect(vm.snapshot?.readAuthErrorMessage == nil)
        #expect(vm.snapshot?.cpuTempC == 45)
        #expect(vm.snapshot?.unreadSmsCount == 1)
        #expect(vm.onlineDevices.count == 2)
        #expect(vm.onlineDevices.first?.name == "我的 Mac")
        #expect(vm.onlineDevices.first?.isSelf == true)
        #expect(vm.onlineDevices.last?.name == "USB-Client")
        #expect(vm.smsItems.count == 3)
        #expect(vm.smsItems[0].body == "吧")
        #expect(vm.smsItems[1].number == "CMCC")
        #expect(vm.smsItems[1].body == "A")
        #expect(vm.smsItems[2].body == "SIM历史短信")

        // 3. Browser Web UI login kicks `activeZsidn` while `login_lock_time` is `258` and `psw_fail_num_str` is `"5"`:
        //    next poll MUST re-authenticate seamlessly with 0 false "保护冷却" banner, and keep `onlineDevices` intact!
        transport.lock.withLock {
            transport.activeZsidn = nil
            transport.serverAesKey = nil
            transport.lockTimeSec = "258"
            transport.remAttempts = "5"
        }
        await vm.refreshNow()
        #expect(vm.snapshot?.readAuthErrorMessage == nil)
        #expect(vm.snapshot?.cpuTempC == 45)
        #expect(vm.onlineDevices.count == 2)

        // 4. Paired positive case: genuine 5-strike lockout (`psw_fail_num_str == "0"` and `login_lock_time == "120"`)
        //    DOES surface "保护冷却", and automatically recovers once cooldown expires without re-entering password!
        transport.lock.withLock {
            transport.activeZsidn = nil
            transport.serverAesKey = nil
            transport.remAttempts = "0"
            transport.lockTimeSec = "120"
        }
        await vm.refreshNow()
        #expect(vm.snapshot?.readAuthErrorMessage?.contains("保护冷却") == true)

        transport.lock.withLock {
            transport.remAttempts = "5"
            transport.lockTimeSec = "-1"
        }
        // Without calling `clearReadAuthLatch` / `refreshNow()`, advancing past cooldown automatically expires the latch on normal poll:
        clock.advance(60)
        let stillCooling = try await client.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(stillCooling.snapshot.readAuthErrorMessage?.contains("60") == true)
        clock.advance(65)
        let autoUnlocked = try await client.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(autoUnlocked.snapshot.readAuthErrorMessage == nil)
        #expect(autoUnlocked.snapshot.cpuTempC == 45)
    }

    @Test("MU3353 write fixes: EDIT_HOSTNAME preserves station_list MAC casing, exact-case hostNameList precedence, single-line/escaped/raw-LF SPKI PEM, session-reuse cr_version refresh & zero plaintext SEND_SMS fallback")
    @MainActor
    func mu3353RenameCasePreservationAndRedEncryptSmsHardening() async throws {
        // 1. RSA PEM/DER edge-format parsing: single-line SPKI, doubly-escaped `\n`, bare Base64, and Hex DER
        let keyAttrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits: 2048
        ]
        let privKey = try #require(SecKeyCreateRandomKey(keyAttrs as CFDictionary, nil))
        let pubKey = try #require(SecKeyCopyPublicKey(privKey))
        let pkcs1Der = try #require(SecKeyCopyExternalRepresentation(pubKey, nil) as Data?)

        // Wrap PKCS#1 RSAPublicKey DER in X.509 SubjectPublicKeyInfo (SEQUENCE { algId(rsaEncryption, NULL), BIT STRING(0x00 || pkcs1) })
        func derLength(_ n: Int) -> [UInt8] {
            if n < 0x80 { return [UInt8(n)] }
            if n < 0x100 { return [0x81, UInt8(n)] }
            return [0x82, UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)]
        }
        let algId: [UInt8] = [0x30, 0x0D, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01, 0x05, 0x00]
        let bitStringBody = [UInt8(0x00)] + Array(pkcs1Der)
        let bitString = [UInt8(0x03)] + derLength(bitStringBody.count) + bitStringBody
        let spkiBody = algId + bitString
        let spkiDer = Data([UInt8(0x30)] + derLength(spkiBody.count) + spkiBody)
        let spkiB64 = spkiDer.base64EncodedString()
        let spkiHex = spkiDer.map { String(format: "%02x", $0) }.joined()

        let singleLineSpkiPem = "-----BEGIN PUBLIC KEY-----\(spkiB64)-----END PUBLIC KEY-----"
        let escapedNewlineSpkiPem = "-----BEGIN PUBLIC KEY-----\\n\(spkiB64)\\n-----END PUBLIC KEY-----"
        let multiLineSpkiPem = "-----BEGIN PUBLIC KEY-----\n\(spkiB64)\n-----END PUBLIC KEY-----"

        let sampleSecret = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
        for pemVariant in [singleLineSpkiPem, escapedNewlineSpkiPem, multiLineSpkiPem, spkiB64, spkiHex] {
            let ct = try #require(ZteCrypto.rsaEncryptPKCS1Base64(plaintextUTF8: sampleSecret, publicKeyPEM: pemVariant))
            let ctData = try #require(Data(base64Encoded: ct))
            let ptData = try #require(SecKeyCreateDecryptedData(privKey, .rsaEncryptionPKCS1, ctData as CFData, nil) as Data?)
            #expect(String(data: ptData, encoding: .utf8) == sampleSecret)
        }

        // 2. `EDIT_HOSTNAME` preserves uppercase `station_list.mac_addr` casing & `hostNameList` prefers exact-case match
        final class Mu3353WriteFixTransport: RouterHTTPTransport, @unchecked Sendable {
            let lock = NSLock()
            let privKey: SecKey
            let rawMultilineSpkiPem: String
            var activeZsidn: String?
            var serverAesKey: Data?
            var crtMode: String = "raw_lf_result" // "raw_lf_result" | "web_crt_get_key" | "empty"
            var omitCrOnLoginfo: Bool = false
            var failNextSendSms: Bool = false
            var hostEntries: [(mac: String, hostname: String)] = [
                ("9E:3F:42:50:C5:47", "大写匹配名"),
                ("9e:3f:42:50:c5:47", "旧小写残留名")
            ]
            var lastRenameMac: String?
            var sendSmsBodies: [String] = []
            var webEnstrCount: Int = 0
            var lastDecryptedSmsTo: String?
            var lastDecryptedSmsHex: String?

            init(privKey: SecKey, rawMultilineSpkiPem: String) {
                self.privKey = privKey
                self.rawMultilineSpkiPem = rawMultilineSpkiPem
            }

            func send(_ request: URLRequest, isWrite: Bool) async throws -> (Data, HTTPURLResponse) {
                let q = request.url?.query ?? ""
                let cookie = request.value(forHTTPHeaderField: "Cookie") ?? ""
                let isAuthed = lock.withLock {
                    activeZsidn.map { cookie.contains("zsidn=\($0)") } ?? false
                }
                let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!

                if request.httpMethod == "POST" {
                    let body = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    let pairs = Dictionary(
                        uniqueKeysWithValues: body.split(separator: "&").compactMap { kv -> (String, String)? in
                            let parts = kv.split(separator: "=", maxSplits: 1).map(String.init)
                            guard parts.count == 2 else { return nil }
                            return (parts[0].removingPercentEncoding ?? parts[0], parts[1].removingPercentEncoding ?? parts[1])
                        }
                    )
                    if pairs["goformId"] == "LOGIN" {
                        let tok = "SID_WF_\(UUID().uuidString)"
                        lock.withLock { activeZsidn = tok }
                        let loginHttp = HTTPURLResponse(
                            url: request.url!,
                            statusCode: 200,
                            httpVersion: "HTTP/1.1",
                            headerFields: ["Set-Cookie": "zsidn=\(tok); HttpOnly"]
                        )!
                        return (Data(#"{"result":"0"}"#.utf8), loginHttp)
                    }
                    let expectedAD = ZteCrypto.writeADSignature(
                        waInnerVersion: "BD_CNMU3353V1.0.0B12",
                        crVersion: "CR_CNMU3353V1.0.0B12",
                        rd: "RD_WF_3353"
                    )
                    guard isAuthed, pairs["AD"] == expectedAD else {
                        return (Data(#"{"result":"failure"}"#.utf8), http)
                    }
                    if pairs["goformId"] == "EDIT_HOSTNAME" {
                        let submittedMac = pairs["mac"] ?? ""
                        let submittedName = pairs["hostname"] ?? ""
                        lock.withLock {
                            lastRenameMac = submittedMac
                            if let idx = hostEntries.firstIndex(where: { $0.mac == submittedMac }) {
                                hostEntries[idx] = (submittedMac, submittedName)
                            } else {
                                hostEntries.append((submittedMac, submittedName))
                            }
                        }
                        return (Data(#"{"result":"success"}"#.utf8), http)
                    }
                    if pairs["goformId"] == "web_http_enstr_set" {
                        guard let enstr = pairs["web_enstr"],
                              let cipherData = Data(base64Encoded: enstr),
                              let plainData = SecKeyCreateDecryptedData(privKey, .rsaEncryptionPKCS1, cipherData as CFData, nil) as Data?,
                              let hexStr = String(data: plainData, encoding: .utf8),
                              hexStr.count == 64 else {
                            return (Data(#"{"result":"failure"}"#.utf8), http)
                        }
                        var rawBytes: [UInt8] = []
                        var idx = hexStr.startIndex
                        while idx < hexStr.endIndex {
                            let next = hexStr.index(idx, offsetBy: 2)
                            guard let b = UInt8(hexStr[idx..<next], radix: 16) else {
                                return (Data(#"{"result":"failure"}"#.utf8), http)
                            }
                            rawBytes.append(b)
                            idx = next
                        }
                        lock.withLock {
                            webEnstrCount += 1
                            serverAesKey = Data(rawBytes)
                        }
                        return (Data(#"{"result":"success"}"#.utf8), http)
                    }
                    if pairs["goformId"] == "SEND_SMS" {
                        let shouldFail = lock.withLock { () -> Bool in
                            sendSmsBodies.append(body)
                            if failNextSendSms {
                                failNextSendSms = false
                                return true
                            }
                            return false
                        }
                        if shouldFail {
                            return (Data(#"{"result":"failure"}"#.utf8), http)
                        }
                        let key = lock.withLock { serverAesKey }
                        guard let key,
                              let encNum = pairs["Number"],
                              let encMsg = pairs["MessageBody"],
                              let decNum = ZteCrypto.aes256GcmRedDecrypt(encNum, key: key),
                              let decMsg = ZteCrypto.aes256GcmRedDecrypt(encMsg, key: key) else {
                            return (Data(#"{"result":"failure"}"#.utf8), http)
                        }
                        lock.withLock {
                            lastDecryptedSmsTo = decNum
                            lastDecryptedSmsHex = decMsg
                        }
                        return (Data(#"{"result":"success"}"#.utf8), http)
                    }
                    return (Data(#"{"result":"failure"}"#.utf8), http)
                }

                if q.contains("cmd=LD") { return (Data(#"{"LD":"LD_WF"}"#.utf8), http) }
                if q.contains("cmd=RD") { return (Data(#"{"RD":"RD_WF_3353"}"#.utf8), http) }
                if q.contains("cmd=sms_cmd_status_info") { return (Data(#"{"sms_cmd_status_result":"3"}"#.utf8), http) }
                if q == "isTest=false&cmd=wa_inner_version,cr_version&multi_data=1" {
                    return (Data(#"{"wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"CR_CNMU3353V1.0.0B12"}"#.utf8), http)
                }
                if q.contains("cmd=web_crt_get") {
                    let mode = lock.withLock { crtMode }
                    if mode == "empty" {
                        return (Data(#"{"web_crt_get":""}"#.utf8), http)
                    }
                    if mode == "web_crt_get_key" {
                        let single = rawMultilineSpkiPem.replacingOccurrences(of: "\n", with: "")
                        return (Data(#"{"web_crt_get":"\#(single)"}"#.utf8), http)
                    }
                    // Intentionally emit raw unescaped `\n` bytes inside JSON string literal (C `snprintf` firmware quirk!)
                    let rawJson = "{\"result\":\"\(rawMultilineSpkiPem)\",\"wa_inner_version\":\"BD_CNMU3353V1.0.0B12\",\"cr_version\":\"CR_CNMU3353V1.0.0B12\"}"
                    return (Data(rawJson.utf8), http)
                }
                if q.contains("loginfo") {
                    let omitCr = lock.withLock { omitCrOnLoginfo }
                    let cr = (isAuthed && !omitCr) ? "CR_CNMU3353V1.0.0B12" : ""
                    let log = isAuthed ? "ok" : ""
                    return (Data(#"{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"\#(cr)","loginfo":"\#(log)","login_lock_time":"-1","psw_fail_num_str":"5"}"#.utf8), http)
                }
                if q == "isTest=false&cmd=station_list" {
                    return (Data(#"{"station_list":[{"mac_addr":"9E:3F:42:50:C5:47","hostname":"MacBook-Pro","ip_addr":"192.168.0.23","ssid_index":"2"}]}"#.utf8), http)
                }
                if q == "isTest=false&cmd=lan_station_list" {
                    return (Data(#"{"lan_station_list":[]}"#.utf8), http)
                }
                if q.contains("cmd=hostNameList") {
                    let items = lock.withLock { hostEntries }
                        .map { #"{"mac":"\#($0.mac)","hostname":"\#($0.hostname)"}"# }
                        .joined(separator: ",")
                    return (Data(#"{"devices":[\#(items)]}"#.utf8), http)
                }
                if q.contains("cmd=queryDeviceAccessControlList") {
                    return (Data(#"{"AclMode":"2","WhiteMacList":"","WhiteNameList":"","BlackMacList":"","BlackNameList":""}"#.utf8), http)
                }
                return (Data(#"{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"CR_CNMU3353V1.0.0B12","network_type":"SA","ppp_status":"ipv4_ipv6_connected","mc_modem_main_state":"modem_init_complete","simcard_active_slot_temp_web":"0","usim_esim_type":"PSIM;CT;CU","flux_monthly_rx_bytes":"100","flux_monthly_tx_bytes":"50","station_list":""}"#.utf8), http)
            }

            func resetCookies() {
                lock.withLock {
                    activeZsidn = nil
                    serverAesKey = nil
                }
            }
        }

        let suiteName = "com.mifibar.tests.mu3353writefix.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let transport = Mu3353WriteFixTransport(privKey: privKey, rawMultilineSpkiPem: multiLineSpkiPem)
        let creds = InMemoryCredentialStore(initial: ["192.168.0.1": "admin_ok"])
        let client = RouterClient(transport: transport, credentials: creds, pollSleepNs: 1_000_000)
        let ledger = TrafficLedgerStore(defaults: defaults, storageKey: "ledger.mu3353writefix")
        let routeMonitor = GatewayRouteMonitor(
            routerIPsOverride: { ["192.168.0.1"] },
            reachableOverride: { $0 == "192.168.0.1" },
            gatewayMacOverride: { _ in "5c:ff:a9:73:05:99" }
        )
        let vm = MiFiViewModel(
            defaults: defaults,
            credentials: creds,
            routerClient: client,
            ledgerStore: ledger,
            routeMonitor: routeMonitor,
            backgroundSampling: .disabled
        )
        vm.popoverDidOpen()
        defer { vm.popoverDidClose() }
        vm.selectedTab = .devices
        await vm.refreshNow()

        // 2a. Exact-case `hostNameList` match wins over trailing stale lowercase entry
        let dev = try #require(vm.onlineDevices.first)
        #expect(dev.wireMac == "9e:3f:42:50:c5:47")
        #expect(dev.rawWireMac == "9E:3F:42:50:C5:47")
        #expect(dev.name == "大写匹配名")

        // 2b. Renaming sends uppercase `9E:3F:42:50:C5:47` (matching `station_list.mac_addr`) so Web UI `e.mac == t` updates too!
        let renamed = await vm.renameDevice(dev, to: "书房 Mac")
        #expect(renamed == true)
        #expect(transport.lock.withLock { transport.lastRenameMac } == "9E:3F:42:50:C5:47")
        #expect(vm.onlineDevices.first?.name == "书房 Mac")
        vm.popoverDidClose()

        // 3. `sendSms` negotiates key from raw-LF JSON `web_crt_get`, AND succeeds even when session-reuse `loginfo` omits `cr_version`!
        transport.lock.withLock { transport.omitCrOnLoginfo = true }
        try await client.sendSms(
            ip: "192.168.0.1",
            recipient: "18066084615",
            body: "你好",
            activeSim: .sim1,
            scheme: .f50ProDualPhysicalAndEsim,
            smsUsed: 0,
            smsTotal: 100
        )
        #expect(transport.lock.withLock { transport.webEnstrCount } >= 1)
        #expect(transport.lock.withLock { transport.lastDecryptedSmsTo } == "18066084615")
        #expect(transport.lock.withLock { transport.lastDecryptedSmsHex } == "4F60597D")

        // 4. Stale key rejection (`{"result":"failure"}`): MUST NOT auto-retry non-idempotent POST,
        //    evicts cached key, and next manual `sendSms` re-negotiates via `web_crt_get` fallback key and succeeds!
        let countBeforeFail = transport.lock.withLock { transport.sendSmsBodies.count }
        let enstrBeforeFail = transport.lock.withLock { transport.webEnstrCount }
        transport.lock.withLock {
            transport.failNextSendSms = true
            transport.crtMode = "web_crt_get_key"
        }
        await #expect(throws: RouterClientError.self) {
            try await client.sendSms(
                ip: "192.168.0.1",
                recipient: "18066084615",
                body: "测试1",
                activeSim: .sim1,
                scheme: .f50ProDualPhysicalAndEsim,
                smsUsed: 0,
                smsTotal: 100
            )
        }
        #expect(transport.lock.withLock { transport.sendSmsBodies.count } == countBeforeFail + 1)

        try await client.sendSms(
            ip: "192.168.0.1",
            recipient: "18066084615",
            body: "测试2",
            activeSim: .sim1,
            scheme: .f50ProDualPhysicalAndEsim,
            smsUsed: 0,
            smsTotal: 100
        )
        #expect(transport.lock.withLock { transport.webEnstrCount } == enstrBeforeFail + 1)
        #expect(transport.lock.withLock { transport.lastDecryptedSmsHex } == SmsComposerHelper.encodeUnicodeHex("测试2"))

        // 5. Empty `web_crt_get` on `MU3353` MUST fail explicitly and NEVER fall back to plaintext `SEND_SMS`!
        await client.resetSession()
        transport.lock.withLock { transport.crtMode = "empty" }
        let countBeforeBlocked = transport.lock.withLock { transport.sendSmsBodies.count }
        do {
            try await client.sendSms(
                ip: "192.168.0.1",
                recipient: "18066084615",
                body: "禁止明文",
                activeSim: .sim1,
                scheme: .f50ProDualPhysicalAndEsim,
                smsUsed: 0,
                smsTotal: 100
            )
            Issue.record("Expected MU3353 sendSms to fail when RED_ENCRYPT key negotiation fails")
        } catch let err as RouterClientError {
            if case .writeRejected(let msg) = err {
                #expect(msg.contains("短信加密通道协商失败"))
            } else {
                Issue.record("Unexpected error: \(err)")
            }
        }
        #expect(transport.lock.withLock { transport.sendSmsBodies.count } == countBeforeBlocked)
    }

    @Test("MU3353 carrier short-code normalization (CT/CMCC/CUCC/CBN -> Chinese) and idle QAM 0 suppression")
    func mu3353CarrierCodeNormalizationAndIdleQamZeroGuard() throws {
        let cases: [(raw: String, expected: String)] = [
            ("CT", "中国电信"),
            ("ct", "中国电信"),
            ("CHN-CT", "中国电信"),
            ("CMCC", "中国移动"),
            ("CUCC", "中国联通"),
            ("CBN", "中国广电"),
            ("SoftBank", "SoftBank"),
            ("", "未注册运营商")
        ]
        for item in cases {
            let json = #"""
            {
              "model_name": "MU3353",
              "wa_inner_version": "BD_CNMU3353V1.0.0B12",
              "cr_version": "CR_CNMU3353V1.0.0B12",
              "network_type": "SA",
              "ppp_status": "ipv4_ipv6_connected",
              "mc_modem_main_state": "modem_init_complete",
              "network_signalbar": "4",
              "network_provider_fullname": "\#(item.raw)",
              "simcard_active_slot_temp_web": "0",
              "usim_esim_type": "usim1_ct_cu",
              "Z5g_rsrp": "-105",
              "Z5g_SINR": "-5",
              "Z5g_rsrq": "-17",
              "network_Z5g_CELLINFO_band": "1",
              "ppp_qci": "9",
              "ppp_5g_dl_qam": "0",
              "ppp_5g_ul_qam": "0"
            }
            """#
            let parsed = try TelemetryParser.parseOverview(data: Data(json.utf8))
            #expect(parsed.snapshot.carrierName == item.expected)
            #expect(parsed.snapshot.modulationSummary == "调制 —")
            #expect(parsed.snapshot.compactModulationText == nil)
        }

        // Verify `mu3353CmdList` stays within GoAhead 680B budget and parses 5G SA/NSA `bandwidth` / `nr5g_nsa_bandwidth`
        #expect(TelemetryParser.mu3353CmdList.utf8.count <= 680)
        let mu3353Fields = Set(TelemetryParser.mu3353CmdList.split(separator: ",").map(String.init))
        #expect(mu3353Fields.contains("bandwidth"))
        #expect(mu3353Fields.contains("nr5g_nsa_bandwidth"))

        let bwCases: [(netType: String, bw: String, nsaBw: String, expectedBandSummary: String)] = [
            ("SA", "40", "", "N1 · 40MHz"),
            ("SA", "40MHz", "", "N1 · 40MHz"),
            ("SA", "100 MHz", "", "N1 · 100MHz"),
            ("SA", "40000", "", "N1 · 40MHz"),
            ("SA", "0", "", "N1"),
            ("ENDC", "20", "100MHz", "B3+N1 · 100MHz")
        ]
        for bwCase in bwCases {
            let json = #"""
            {
              "model_name": "MU3353",
              "wa_inner_version": "BD_CNMU3353V1.0.0B12",
              "cr_version": "CR_CNMU3353V1.0.0B12",
              "network_type": "\#(bwCase.netType)",
              "ppp_status": "ipv4_ipv6_connected",
              "mc_modem_main_state": "modem_init_complete",
              "network_signalbar": "4",
              "network_provider_fullname": "CT",
              "simcard_active_slot_temp_web": "0",
              "usim_esim_type": "usim1_ct_cu",
              "Z5g_rsrp": "-97",
              "Z5g_SINR": "-4",
              "Z5g_rsrq": "-17",
              "network_Z5g_CELLINFO_band": "1",
              "wan_active_band": "LTE BAND 3",
              "bandwidth": "\#(bwCase.bw)",
              "nr5g_nsa_bandwidth": "\#(bwCase.nsaBw)",
              "ppp_qci": "9"
            }
            """#
            let parsed = try TelemetryParser.parseOverview(data: Data(json.utf8))
            #expect(parsed.snapshot.bandSummary == bwCase.expectedBandSummary)
            #expect(parsed.snapshot.qciLabel == "QCI 9")
        }
    }

    // MARK: - 57. S2: macOS Keychain read denial latch prevents 2.5s prompt storm and recovers on manual refresh

    @Test("S2: Keychain read denial latches MU3353 & F40 to 1 readPassword across 3 polls and recovers on refreshNow / clearReadAuthLatch")
    @MainActor
    func keychainReadDenialPreventsStormAndRecoversOnManualRefresh() async throws {
        final class DeniedOnceCredentialStore: CredentialStoring, @unchecked Sendable {
            let lock = NSLock()
            var denyNext = true
            var readCount = 0
            var resetCount = 0
            var storedPassword: String

            init(password: String) {
                self.storedPassword = password
            }

            func hasPassword(for gatewayIP: String) -> Bool { true }

            func readPassword(for gatewayIP: String) -> String? {
                lock.withLock {
                    readCount += 1
                    if denyNext {
                        return nil
                    }
                    return storedPassword
                }
            }

            func savePassword(_ password: String, for gatewayIP: String) throws {
                lock.withLock {
                    storedPassword = password
                    denyNext = false
                }
            }

            func deletePassword(for gatewayIP: String) {
                lock.withLock {
                    storedPassword = ""
                    denyNext = false
                }
            }

            func wasReadDenied(for gatewayIP: String) -> Bool {
                lock.withLock { denyNext }
            }

            func resetAccessDenial(for gatewayIP: String) {
                lock.withLock {
                    resetCount += 1
                    denyNext = false
                }
            }
        }

        // 1. MU3353: 3 consecutive foreground polls invoke `readPassword` ONLY ONCE, 0 LOGIN POSTs, then `clearReadAuthLatch` recovers!
        let mu3353Transport = MockTransport()
        let mu3353Lock = NSLock()
        var mu3353Authed = false
        var mu3353LoginCount = 0
        mu3353Transport.handler = { req in
            let q = req.url?.query ?? ""
            if req.httpMethod == "POST" {
                let body = req.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                if body.contains("goformId=LOGIN") {
                    mu3353Lock.withLock {
                        mu3353LoginCount += 1
                        mu3353Authed = true
                    }
                    return (200, #"{"result":"0"}"#)
                }
                return (200, "{}")
            }
            if q.contains("cmd=LD") { return (200, #"{"LD":"LD_S2"}"#) }
            if q.contains("cmd=web_crt_get") { return (200, #"{"web_crt_get":""}"#) }
            if q.contains("loginfo") {
                return (200, #"{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"CR_CNMU3353V1.0.0B12","loginfo":"","login_lock_time":"-1","psw_fail_num_str":"5"}"#)
            }
            let authed = mu3353Lock.withLock { mu3353Authed }
            if authed {
                return (200, #"{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"CR_CNMU3353V1.0.0B12","hardware_version":"MU3353HW1.0","network_type":"SA","ppp_status":"ipv4_ipv6_connected","mc_modem_main_state":"modem_init_complete","network_signalbar":"4","network_provider_fullname":"CT","simcard_active_slot_temp_web":"0","usim_esim_type":"PSIM;CT;CU","ThermSensorTemp_0":"44","flux_monthly_rx_bytes":"100","flux_monthly_tx_bytes":"50"}"#)
            }
            return (200, #"{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"","network_type":"SA","ppp_status":"ipv4_ipv6_connected","mc_modem_main_state":"modem_init_complete","network_signalbar":"4","network_provider_fullname":"CT","simcard_active_slot_temp_web":"0","usim_esim_type":"PSIM;CT;CU","flux_monthly_rx_bytes":"","flux_monthly_tx_bytes":""}"#)
        }

        let muCreds = DeniedOnceCredentialStore(password: "secret_s2_ok")
        let muClient = RouterClient(transport: mu3353Transport, credentials: muCreds, pollSleepNs: 1_000_000)

        for _ in 0..<3 {
            let res = try await muClient.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
            #expect(res.snapshot.readAuthErrorMessage?.contains("钥匙串访问被拒绝") == true)
        }
        #expect(muCreds.lock.withLock { muCreds.readCount } == 1)
        #expect(mu3353Lock.withLock { mu3353LoginCount } == 0)

        // Manual refresh / `clearReadAuthLatch` resets Keychain denial and unlocks seamlessly
        await muClient.clearReadAuthLatch(for: "192.168.0.1")
        let unlocked = try await muClient.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(muCreds.lock.withLock { muCreds.resetCount } == 1)
        #expect(unlocked.snapshot.readAuthErrorMessage == nil)
        #expect(unlocked.snapshot.cpuTempC == 44)
        #expect(mu3353Lock.withLock { mu3353LoginCount } == 1)

        // 2. F40 RedCap: same 1-shot readPassword latch across 3 polls, then recovers on `clearReadAuthLatch`
        let f40Transport = MockTransport()
        let f40Lock = NSLock()
        var f40Authed = false
        var f40LoginCount = 0
        f40Transport.handler = { req in
            let q = req.url?.query ?? ""
            if req.httpMethod == "POST" {
                f40Lock.withLock {
                    f40LoginCount += 1
                    f40Authed = true
                }
                return (200, #"{"result":"0"}"#)
            }
            if q.contains("cmd=LD") { return (200, #"{"LD":"LD_F40"}"#) }
            if q.contains("loginfo") {
                return (200, #"{"model_name":"MU3650","device_market_name":"F40","wa_inner_version":"BD_F40V1.0","cr_version":"CR_F40","loginfo":"","login_lock_time":"-1","psw_fail_num_str":"5"}"#)
            }
            let authed = f40Lock.withLock { f40Authed }
            if authed {
                return (200, #"{"model_name":"MU3650","device_market_name":"F40","wa_inner_version":"BD_F40V1.0","cr_version":"CR_F40","network_type":"SA","ppp_status":"ipv4_connected","mc_modem_main_state":"modem_init_complete","network_signalbar":"4","network_provider_fullname":"CT","sim_slot":"11","flux_monthly_rx_bytes":"500","flux_monthly_tx_bytes":"200"}"#)
            }
            return (200, #"{"model_name":"MU3650","device_market_name":"F40","wa_inner_version":"BD_F40V1.0","cr_version":"","imei":"860000000000001","network_type":"","ppp_status":""}"#)
        }
        let f40Creds = DeniedOnceCredentialStore(password: "f40_pwd_ok")
        let f40Client = RouterClient(transport: f40Transport, credentials: f40Creds, pollSleepNs: 1_000_000)

        for _ in 0..<3 {
            let res = try await f40Client.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
            #expect(res.snapshot.isLockedAwaitingReadPassword == true)
            #expect(res.snapshot.readAuthErrorMessage?.contains("钥匙串访问被拒绝") == true)
        }
        #expect(f40Creds.lock.withLock { f40Creds.readCount } == 1)
        #expect(f40Lock.withLock { f40LoginCount } == 0)

        await f40Client.clearReadAuthLatch(for: "192.168.0.1")
        let f40Unlocked = try await f40Client.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(f40Unlocked.snapshot.isLockedAwaitingReadPassword == false)
        #expect(f40Unlocked.snapshot.readAuthErrorMessage == nil)
        #expect(f40Lock.withLock { f40LoginCount } == 1)
    }

    // MARK: - 58. S3 + S5 + M6 + Low#2: Upgrade-safe init scope, ARP retention & model->mac upgrade, cross-device delayed ICCID, offline preconfig

    @Test("S3+S5+M6: init() never claims legacy scope before HTTP, sticky MAC across ARP miss, model->mac upgrade, cross-device delayed ICCID & MU3353 offline preconfig")
    @MainActor
    func ledgerUpgradeInitSafeScopeRetentionModelToMacCrossDeviceDelayAndOfflinePreconfig() async throws {
        var tzCal = Calendar(identifier: .gregorian)
        tzCal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let t0 = tzCal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 12, minute: 0, second: 0))!
        let giB: UInt64 = 1_073_741_824

        // Helper to seed a v1.1.7 unscoped MU3356 ledger + cached MU3356 snapshot (with stale readAuthErrorMessage) and NO cachedDeviceScope
        func makeV117UpgradeFixtures(suite: String) throws -> (UserDefaults, TrafficLedgerStore) {
            let defs = UserDefaults(suiteName: suite)!
            let seedLedger = TrafficLedgerStore(defaults: defs, storageKey: "ledger", calendar: tzCal)
            seedLedger.saveQuota(for: .sim1, quotaGB: 130, resetDay: 1, now: t0)
            seedLedger.ingestReading(
                sim: .sim1, iccid: "89860111111111111111", modemMainState: "modem_init_complete",
                isSwitchingSim: false, rxBytes: 21 * giB, txBytes: 0, monthlyTimeSeconds: 1000, now: t0
            )
            seedLedger.saveQuota(for: .sim2, quotaGB: 70, resetDay: 1, now: t0)
            seedLedger.ingestReading(
                sim: .sim2, iccid: "89860222222222222222", modemMainState: "modem_init_complete",
                isSwitchingSim: false, rxBytes: 20 * giB, txBytes: 0, monthlyTimeSeconds: 1000, now: t0
            )
            seedLedger.calibrateUsage(for: .sim2, usedGB: 20.0, currentOnlineRawBytes: 20 * giB, isCurrentlyActiveCard: true, now: t0)
            seedLedger.saveQuota(for: .esimCT, quotaGB: 50, resetDay: 1, now: t0)
            seedLedger.calibrateUsage(for: .esimCT, usedGB: 3.0, currentOnlineRawBytes: 3 * giB, isCurrentlyActiveCard: true, now: t0)
            seedLedger.flushIfNeeded(now: t0)

            var cachedSnap = try TelemetryParser.parseOverview(data: Data(#"""
            {"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","network_type":"5G","ppp_status":"ipv4_ipv6_connected","mc_modem_main_state":"modem_init_complete","sim_slot":"12","sim_iccid":"89860222222222222222"}
            """#.utf8)).snapshot
            cachedSnap.readAuthErrorMessage = "stale transient error"
            defs.set("192.168.0.1", forKey: "com.mifibar.pref.gatewayIP")
            defs.set("192.168.0.1", forKey: "com.mifibar.cache.snapshotIP")
            defs.set(try JSONEncoder().encode(cachedSnap), forKey: "com.mifibar.cache.snapshot")
            defs.removeObject(forKey: "com.mifibar.cache.deviceScope")
            return (defs, TrafficLedgerStore(defaults: defs, storageKey: "ledger", calendar: tzCal))
        }

        final class ArpStateBox: @unchecked Sendable {
            private let lock = NSLock()
            private var _arpMac: String?
            private var _isNew3353: Bool
            private var _rxNow: UInt64
            init(arpMac: String? = nil, isNew3353: Bool = false, rxNow: UInt64 = 0) {
                _arpMac = arpMac
                _isNew3353 = isNew3353
                _rxNow = rxNow
            }
            var arpMac: String? {
                get { lock.withLock { _arpMac } }
                set { lock.withLock { _arpMac = newValue } }
            }
            var isNew3353: Bool {
                get { lock.withLock { _isNew3353 } }
                set { lock.withLock { _isNew3353 = newValue } }
            }
            var rxNow: UInt64 {
                get { lock.withLock { _rxNow } }
                set { lock.withLock { _rxNow = newValue } }
            }
        }

        // S3-A: Offline upgrade launch (ARP nil) -> init() clears stale readAuthErrorMessage, does NOT claim legacyOwner,
        //       then reconnecting to real MU3356 (ARP returns real MAC) preserves legacy SIM1/SIM2/eSIM!
        do {
            let suite = "com.mifibar.tests.s3a.\(UUID().uuidString)"
            let (defs, ledger) = try makeV117UpgradeFixtures(suite: suite)
            defer { defs.removePersistentDomain(forName: suite) }

            let box = ArpStateBox(arpMac: nil)
            let transport = MockTransport()
            transport.handler = { _ in
                (200, #"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","network_type":"5G","ppp_status":"ipv4_ipv6_connected","mc_modem_main_state":"modem_init_complete","sim_slot":"12","sim_iccid":"89860222222222222222","flux_monthly_rx_bytes":"\#(20 * giB)","flux_monthly_tx_bytes":"0","flux_monthly_time":"1100"}"#)
            }
            let client = RouterClient(transport: transport, credentials: InMemoryCredentialStore(), pollSleepNs: 1_000_000)
            let monitor = GatewayRouteMonitor(
                routerIPsOverride: { ["192.168.0.1"] },
                reachableOverride: { $0 == "192.168.0.1" },
                gatewayMacOverride: { _ in box.arpMac }
            )
            let vm = MiFiViewModel(
                defaults: defs, credentials: InMemoryCredentialStore(), routerClient: client,
                ledgerStore: ledger, routeMonitor: monitor, backgroundSampling: .disabled, nowProvider: { t0 }
            )
            #expect(vm.snapshot?.readAuthErrorMessage == nil)
            #expect(ledger.activeDeviceScope == nil)
            #expect(defs.string(forKey: "com.mifibar.cache.deviceScope") == nil)
            #expect(abs(vm.trafficSummary(for: .esimCT).usedGB - 3.0) < 0.01)

            // Now come online on real MU3356 with real MAC
            box.arpMac = "AA:BB:CC:11:22:33"
            await vm.refreshNow()
            let expectedOldScope = "mac:\(ZteCrypto.shortCardHash("aa:bb:cc:11:22:33"))"
            #expect(ledger.activeDeviceScope == expectedOldScope)
            #expect(abs(vm.trafficSummary(for: .sim1).usedGB - 21.0) < 0.01)
            #expect(abs(vm.trafficSummary(for: .sim2).usedGB - 20.0) < 0.01)
            #expect(abs(vm.trafficSummary(for: .esimCT).usedGB - 3.0) < 0.01)
        }

        // S3-B: Upgrading while connected to brand-new MU3353 (ARP returns MU3353 MAC) MUST NOT let MU3353 hijack old MU3356 legacy ledger!
        do {
            let suite = "com.mifibar.tests.s3b.\(UUID().uuidString)"
            let (defs, ledger) = try makeV117UpgradeFixtures(suite: suite)
            defer { defs.removePersistentDomain(forName: suite) }

            let box = ArpStateBox(arpMac: "5c:ff:a9:73:05:15", isNew3353: true)
            let transport = MockTransport()
            transport.handler = { _ in
                if box.isNew3353 {
                    return (200, #"{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"CR_CNMU3353V1.0.0B12","network_type":"SA","ppp_status":"ipv4_ipv6_connected","mc_modem_main_state":"modem_init_complete","simcard_active_slot_temp_web":"1","usim_esim_type":"PSIM;CT;CU","flux_monthly_rx_bytes":"\#(giB)","flux_monthly_tx_bytes":"0","flux_monthly_time":"120"}"#)
                }
                return (200, #"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","network_type":"5G","ppp_status":"ipv4_ipv6_connected","mc_modem_main_state":"modem_init_complete","sim_slot":"12","sim_iccid":"89860222222222222222","flux_monthly_rx_bytes":"\#(20 * giB)","flux_monthly_tx_bytes":"0","flux_monthly_time":"1200"}"#)
            }
            let client = RouterClient(transport: transport, credentials: InMemoryCredentialStore(), pollSleepNs: 1_000_000)
            let monitor = GatewayRouteMonitor(
                routerIPsOverride: { ["192.168.0.1"] },
                reachableOverride: { $0 == "192.168.0.1" },
                gatewayMacOverride: { _ in box.arpMac }
            )
            let vm = MiFiViewModel(
                defaults: defs, credentials: InMemoryCredentialStore(), routerClient: client,
                ledgerStore: ledger, routeMonitor: monitor, backgroundSampling: .disabled, nowProvider: { t0 }
            )
            // Immediately after init(), NO legacy claim happened yet
            #expect(ledger.activeDeviceScope == nil)

            // First real HTTP poll sees MU3353 -> MU3353 gets its own isolated 1 GiB eSIM ledger (NOT old MU3356's 3 GiB!)
            await vm.refreshNow()
            #expect(abs(vm.trafficSummary(for: .esimCT).usedGB - 1.0) < 0.01)
            #expect(vm.trafficSummary(for: .sim2).usedBytes == 0)

            // Switching back to old MU3356 restores ALL old SIM1/SIM2/eSIM records intact!
            await client.resetSession()
            box.isNew3353 = false
            box.arpMac = "aa:bb:cc:11:22:33"
            await vm.refreshNow()
            #expect(abs(vm.trafficSummary(for: .sim1).usedGB - 21.0) < 0.01)
            #expect(abs(vm.trafficSummary(for: .sim2).usedGB - 20.0) < 0.01)
            #expect(abs(vm.trafficSummary(for: .esimCT).usedGB - 3.0) < 0.01)
        }

        // S5-A + S5-B: Cold start `model:MU3353@192.168.0.1` -> ARP arrives -> upgrades to `mac:<hash>`;
        //              subsequent transient ARP `nil` stays sticky on `mac:<hash>` without splitting back to `model:`!
        do {
            let suite = "com.mifibar.tests.s5ab.\(UUID().uuidString)"
            let defs = UserDefaults(suiteName: suite)!
            defer { defs.removePersistentDomain(forName: suite) }

            let box = ArpStateBox(arpMac: nil, rxNow: 5 * giB)
            let transport = MockTransport()
            transport.handler = { _ in
                let rx = box.rxNow
                return (200, #"{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"CR_CNMU3353V1.0.0B12","network_type":"SA","ppp_status":"ipv4_ipv6_connected","mc_modem_main_state":"modem_init_complete","simcard_active_slot_temp_web":"1","usim_esim_type":"PSIM;CT;CU","flux_monthly_rx_bytes":"\#(rx)","flux_monthly_tx_bytes":"0","flux_monthly_time":"300"}"#)
            }
            let ledger = TrafficLedgerStore(defaults: defs, storageKey: "ledger", calendar: tzCal)
            let client = RouterClient(transport: transport, credentials: InMemoryCredentialStore(), pollSleepNs: 1_000_000)
            let monitor = GatewayRouteMonitor(
                routerIPsOverride: { ["192.168.0.1"] },
                reachableOverride: { $0 == "192.168.0.1" },
                gatewayMacOverride: { _ in box.arpMac }
            )
            let vm = MiFiViewModel(
                defaults: defs, credentials: InMemoryCredentialStore(), routerClient: client,
                ledgerStore: ledger, routeMonitor: monitor, backgroundSampling: .disabled, nowProvider: { t0 }
            )
            await vm.refreshNow()
            #expect(ledger.activeDeviceScope == "model:MU3353@192.168.0.1")
            vm.saveLocalQuota(for: .esimCT, quotaGB: 50, resetDay: 5)
            #expect(abs(vm.trafficSummary(for: .esimCT).usedGB - 5.0) < 0.01)

            // ARP arrives -> one-time upgrade `model:MU3353@192.168.0.1` -> `mac:<hash>` with +0.5 GiB live delta preserved!
            box.arpMac = "5C:FF:A9:73:05:15"
            box.rxNow = 5 * giB + giB / 2
            await vm.refreshNow()
            let expectedMacScope = "mac:\(ZteCrypto.shortCardHash("5c:ff:a9:73:05:15"))"
            #expect(ledger.activeDeviceScope == expectedMacScope)
            #expect(abs(vm.trafficSummary(for: .esimCT).usedGB - 5.5) < 0.01)
            #expect(vm.trafficSummary(for: .esimCT).quotaGB == 50)
            #expect(vm.trafficSummary(for: .esimCT).resetDay == 5)

            // Transient ARP miss (`nil`) stays sticky on `mac:<hash>` and keeps accumulating +0.25 GiB -> 5.75 GiB!
            box.arpMac = nil
            box.rxNow = 5 * giB + (3 * giB) / 4
            await vm.refreshNow()
            #expect(ledger.activeDeviceScope == expectedMacScope)
            #expect(abs(vm.trafficSummary(for: .esimCT).usedGB - 5.75) < 0.01)
        }

        // S5-C: Cross-device SIM move into `.dualSlot01` with delayed ICCID MUST NOT pollute counters or flag `hasPossibleGap`!
        do {
            let suite = "com.mifibar.tests.s5c.\(UUID().uuidString)"
            let defs = UserDefaults(suiteName: suite)!
            defer { defs.removePersistentDomain(forName: suite) }

            let ledger = TrafficLedgerStore(defaults: defs, storageKey: "ledger", calendar: tzCal)
            ledger.setActiveDeviceScope("mac:dev1", canClaimLegacySlots: true)
            ledger.saveQuota(for: .sim1, scheme: .f50ProDualPhysicalAndEsim, quotaGB: 100, resetDay: 1, now: t0)
            ledger.ingestReading(
                sim: .sim1, iccid: "89860111111111111111", modemMainState: "modem_init_complete",
                isSwitchingSim: false, rxBytes: 20 * giB, txBytes: 0, monthlyTimeSeconds: 3600,
                scheme: .f50ProDualPhysicalAndEsim, now: t0
            )
            #expect(abs(ledger.summary(for: .sim1, scheme: .f50ProDualPhysicalAndEsim, now: t0).usedGB - 20.0) < 0.01)

            // Move physical SIM1 into Device 2 (`.dualSlot01`): Tick 1 arrives without ICCID (`3 GiB` counter on Device 2)
            ledger.setActiveDeviceScope("mac:dev2", canClaimLegacySlots: false)
            ledger.ingestReading(
                sim: .sim1, iccid: "", modemMainState: "modem_init_complete",
                isSwitchingSim: false, rxBytes: 3 * giB, txBytes: 0, monthlyTimeSeconds: 600,
                scheme: .dualSlot01, now: t0.addingTimeInterval(60)
            )
            // Tick 2: real ICCID arrives (`3.2 GiB` on Device 2) -> MUST stay 20.0 GiB (NO +3 GiB pollution, NO false gap!)
            ledger.ingestReading(
                sim: .sim1, iccid: "89860111111111111111", modemMainState: "modem_init_complete",
                isSwitchingSim: false, rxBytes: 3 * giB + giB / 5, txBytes: 0, monthlyTimeSeconds: 660,
                scheme: .dualSlot01, now: t0.addingTimeInterval(120)
            )
            let afterMove = ledger.summary(for: .sim1, scheme: .dualSlot01, now: t0.addingTimeInterval(120))
            #expect(abs(afterMove.usedGB - 20.0) < 0.01)
            #expect(afterMove.quotaGB == 100)
            #expect(afterMove.hasPossibleGap == false)

            // Tick 3: +0.5 GiB on Device 2 accumulates cleanly -> 20.5 GiB
            ledger.ingestReading(
                sim: .sim1, iccid: "89860111111111111111", modemMainState: "modem_init_complete",
                isSwitchingSim: false, rxBytes: 3 * giB + (7 * giB) / 10, txBytes: 0, monthlyTimeSeconds: 720,
                scheme: .dualSlot01, now: t0.addingTimeInterval(180)
            )
            let afterDelta = ledger.summary(for: .sim1, scheme: .dualSlot01, now: t0.addingTimeInterval(180))
            #expect(abs(afterDelta.usedGB - 20.5) < 0.01)
            #expect(afterDelta.hasPossibleGap == false)
        }

        // M6: Fresh install with pure offline preconfig preserves quota & calibration when first connected device is MU3353!
        do {
            let suite = "com.mifibar.tests.m6.\(UUID().uuidString)"
            let defs = UserDefaults(suiteName: suite)!
            defer { defs.removePersistentDomain(forName: suite) }

            let ledger = TrafficLedgerStore(defaults: defs, storageKey: "ledger", calendar: tzCal)
            // Pure offline preconfiguration (`activeDeviceScope == nil`, zero sampled history)
            ledger.saveQuota(for: .sim1, quotaGB: 120, resetDay: 15, now: t0)
            ledger.saveQuota(for: .esimCT, quotaGB: 50, resetDay: 5, now: t0)
            ledger.calibrateUsage(for: .esimCT, usedGB: 8.5, currentOnlineRawBytes: nil, isCurrentlyActiveCard: false, now: t0)

            // First connected device is MU3353 (`canClaimLegacySlots == false`)
            ledger.setActiveDeviceScope("mac:fresh3353", canClaimLegacySlots: false)
            ledger.ingestReading(
                sim: .sim1, iccid: "89860399999999999999", modemMainState: "modem_init_complete",
                isSwitchingSim: false, rxBytes: 2 * giB, txBytes: 0, monthlyTimeSeconds: 300, now: t0
            )
            let sim1 = ledger.summary(for: .sim1, now: t0)
            #expect(sim1.quotaGB == 120)
            #expect(sim1.resetDay == 15)
            #expect(abs(sim1.usedGB - 2.0) < 0.01)

            let esim = ledger.summary(for: .esimCT, now: t0)
            #expect(esim.quotaGB == 50)
            #expect(esim.resetDay == 5)
            #expect(abs(esim.usedGB - 8.5) < 0.01)
        }
    }

    // MARK: - 59. S4 + M1 + M3 + Low#1: Auth latch in tab queries, RED_ENCRYPT debounce/JSON check, device swap eviction & cold ACL guard

    @Test("S4+M1+M3+Low#1: Tab auth latching, steady-state 0-loginfo, RED_ENCRYPT HTML rejection & retry debounce, swap eviction, cold ACL 0-LOGIN & F40 cooldown")
    @MainActor
    func mu3353AuthLatchDeviceSwapEvictionColdAclAndRedEncryptValidation() async throws {
        // 1. Cold-cache `blockDevice` on `MU3356` with incomplete `{}` ACL sends 0 LOGIN POSTs;
        //    cold-cache `blockDevice` on `MU3353` with wrong password propagates `.badPassword` (not generic ACL error)!
        let guest = ConnectedDevice(
            id: "aa:bb:cc:dd:ee:44", displayMac: "AA:BB:CC:DD:EE:44", wireMac: "aa:bb:cc:dd:ee:44",
            name: "Guest", ip: "192.168.0.44", isSelf: false
        )
        let localId = LocalNetworkIdentity(ipv4Addresses: ["192.168.0.23"], macAddressesLower: ["9e:3f:42:50:c5:47"])

        let t3356 = MockTransport()
        t3356.handler = { req in
            let q = req.url?.query ?? ""
            if q.contains("queryDeviceAccessControlList") { return (200, "{}") }
            if q.contains("model_name") {
                return (200, #"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28"}"#)
            }
            return (200, "{}")
        }
        let c3356 = RouterClient(transport: t3356, credentials: InMemoryCredentialStore(initial: ["192.168.0.1": "wrong"]), pollSleepNs: 1_000_000)
        await #expect(throws: RouterClientError.self) {
            try await c3356.blockDevice(ip: "192.168.0.1", device: guest, userIpAddr: "192.168.0.23", localIdentity: localId)
        }
        #expect(!t3356.recordedRequests.contains(where: { $0.method == "POST" && $0.body.contains("goformId=LOGIN") }))

        let t3353 = MockTransport()
        t3353.handler = { req in
            let q = req.url?.query ?? ""
            if req.httpMethod == "POST" { return (200, #"{"result":"3"}"#) }
            if q.contains("queryDeviceAccessControlList") { return (200, #"{"queryDeviceAccessControlList":""}"#) }
            if q.contains("cmd=LD") { return (200, #"{"LD":"LD_ACL"}"#) }
            if q.contains("psw_fail_num_str") && !q.contains("loginfo") {
                return (200, #"{"psw_fail_num_str":"4","login_lock_time":"300"}"#)
            }
            if q.contains("model_name") {
                return (200, #"{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"","loginfo":"","login_lock_time":"-1","psw_fail_num_str":"5"}"#)
            }
            return (200, "{}")
        }
        let c3353 = RouterClient(transport: t3353, credentials: InMemoryCredentialStore(initial: ["192.168.0.1": "wrong"]), pollSleepNs: 1_000_000)
        do {
            try await c3353.blockDevice(ip: "192.168.0.1", device: guest, userIpAddr: "192.168.0.23", localIdentity: localId)
            Issue.record("Expected cold MU3353 blockDevice to propagate badPassword")
        } catch let err as RouterClientError {
            if case .badPassword(let rem) = err {
                #expect(rem == 4)
            } else {
                Issue.record("Expected .badPassword, got \(err)")
            }
        }

        // 2. S4 + Low#1: Unlocked MU3353 sets `hasActiveReadSessionByIP` -> steady-state `fetchDevicesAndAcl` sends 0 `loginfo` GETs;
        //    HTML `web_http_enstr_set` response is rejected and debounced so repeated `fetchSmsAndCapacity` calls do not loop `web_http_enstr_set`!
        let spkiPem = "-----BEGIN PUBLIC KEY-----\nMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA5wN4S1ZfVk23jmmJ4GMk\n52cz45UEV3Sd7J7vZkEkTCn4xAwsOMppFyigma8rtM3OvEGQ8ENAFaGPme3oAH2e\n5tr2zluC5KFicXndXX9bxZCLbuoJJrKM/HvIjP28Aye1G9g/olUT7h9yCIg7pLGR\nHxFlFa1PEMUp3D1Rh2Aj7ccTY7CvpeOvyqfaTx712IumezY8xdLFPayJvnW6v89x\na241PnJE3V2tRcv4IBR97SpxDHEUI8P7KyNmYh8a0tloPdr+2LFK8dOQ3Icg3smL\nX5RQe5HqYyU7SeW8VYpVgee/aZrsNTRQHVlnrhS8WkVpxvRZ+4419vOBceWrMts1\nAwIDAQAB\n-----END PUBLIC KEY-----"
        let s4Lock = NSLock()
        var s4LoginfoCount = 0
        var s4EnstrPostCount = 0
        var s4EnstrResponse = "<html>500 Internal Error</html>"
        var s4SwapTo3356 = false
        let tS4 = MockTransport()
        tS4.handler = { req in
            let q = req.url?.query ?? ""
            if req.httpMethod == "POST" {
                let body = req.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                if body.contains("web_http_enstr_set") {
                    let resp = s4Lock.withLock { () -> String in
                        s4EnstrPostCount += 1
                        return s4EnstrResponse
                    }
                    return (200, resp)
                }
                return (200, #"{"result":"0"}"#)
            }
            if q.contains("loginfo") {
                s4Lock.withLock { s4LoginfoCount += 1 }
                return (200, #"{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"CR_CNMU3353V1.0.0B12","loginfo":"ok","login_lock_time":"-1","psw_fail_num_str":"5"}"#)
            }
            if q.contains("cmd=web_crt_get") {
                return (200, #"{"web_crt_get":"\#(spkiPem.replacingOccurrences(of: "\n", with: "\\n"))"}"#)
            }
            if q.contains("cmd=RD") { return (200, #"{"RD":"RD_S4"}"#) }
            if q.contains("cmd=station_list") { return (200, #"{"station_list":[]}"#) }
            if q.contains("cmd=lan_station_list") { return (200, #"{"lan_station_list":[]}"#) }
            if q.contains("cmd=hostNameList") { return (200, #"{"devices":[]}"#) }
            if q.contains("cmd=queryDeviceAccessControlList") {
                return (200, #"{"AclMode":"2","WhiteMacList":"","WhiteNameList":"","BlackMacList":"","BlackNameList":""}"#)
            }
            if q.contains("cmd=sms_capacity_info") {
                return (200, #"{"sms_nv_total":"100","sms_nv_rev_total":"0","sms_nv_send_total":"0","sms_nv_draftbox_total":"0"}"#)
            }
            if q.contains("cmd=sms_data_total") { return (200, #"{"messages":[]}"#) }
            if s4Lock.withLock({ s4SwapTo3356 }) {
                return (200, #"{"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","network_type":"5G","ppp_status":"ipv4_ipv6_connected","mc_modem_main_state":"modem_init_complete","sim_slot":"11","flux_monthly_rx_bytes":"10","flux_monthly_tx_bytes":"5"}"#)
            }
            return (200, #"{"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"CR_CNMU3353V1.0.0B12","network_type":"SA","ppp_status":"ipv4_ipv6_connected","mc_modem_main_state":"modem_init_complete","simcard_active_slot_temp_web":"0","usim_esim_type":"PSIM;CT;CU","flux_monthly_rx_bytes":"100","flux_monthly_tx_bytes":"50"}"#)
        }
        let cS4 = RouterClient(transport: tS4, credentials: InMemoryCredentialStore(initial: ["192.168.0.1": "admin_s4"]), pollSleepNs: 1_000_000)

        // Warm unlocked MU3353 overview marks session active -> steady-state `fetchDevicesAndAcl` sends 0 `loginfo` GETs!
        _ = try await cS4.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        _ = try await cS4.fetchDevicesAndAcl(ip: "192.168.0.1", rawStations: [], userIpAddr: "192.168.0.23", localIdentity: localId)
        #expect(s4Lock.withLock { s4LoginfoCount } == 0)

        // Repeated `fetchSmsAndCapacity` when `web_http_enstr_set` returns HTML rejects HTML & debounces to 1 negotiation!
        _ = try await cS4.fetchSmsAndCapacity(ip: "192.168.0.1")
        _ = try await cS4.fetchSmsAndCapacity(ip: "192.168.0.1")
        _ = try await cS4.fetchSmsAndCapacity(ip: "192.168.0.1")
        #expect(s4Lock.withLock { s4EnstrPostCount } == 1)

        // Unknown non-empty rejection code `"denied"` on `web_http_enstr_set` is also rejected by `sendSms` (zero plaintext fallback)
        s4Lock.withLock { s4EnstrResponse = #"{"result":"denied"}"# }
        await #expect(throws: RouterClientError.self) {
            try await cS4.sendSms(ip: "192.168.0.1", recipient: "10001", body: "hi", activeSim: .sim1, smsUsed: 0, smsTotal: 100)
        }

        // M1.3: `resetSession(preservingIP: "192.168.0.1")` keeps cached SMS result for kept IP;
        // M3.1: Same-IP swap from MU3353 -> MU3356 triggers full eviction and switches cleanly to MU3356!
        await cS4.resetSession(preservingIP: "192.168.0.1")
        s4Lock.withLock { s4SwapTo3356 = true }
        let swapped = try await cS4.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(swapped.snapshot.modelName == "MU3356")

        // 3. M1.1: F40 reactive re-login `.lockedOut` sets timed cooldown latch and auto-expires once clock advances
        final class TestClockBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: Date
            init(_ value: Date) { self.value = value }
            var now: Date {
                get { lock.withLock { value } }
                set { lock.withLock { value = newValue } }
            }
        }
        let clockBox = TestClockBox(Date(timeIntervalSince1970: 1_800_000_000))
        let f40StateLock = NSLock()
        var f40UnlockedOnce = false
        var f40Expired = false
        var f40StillLockedOut = true
        let tF40 = MockTransport()
        tF40.handler = { req in
            let q = req.url?.query ?? ""
            if req.httpMethod == "POST" {
                f40StateLock.withLock {
                    f40UnlockedOnce = true
                    f40Expired = false
                }
                return (200, #"{"result":"0"}"#)
            }
            if q.contains("cmd=LD") { return (200, #"{"LD":"LD_F40_M1"}"#) }
            if q.contains("loginfo") {
                let locked = f40StateLock.withLock { f40StillLockedOut && f40Expired }
                if locked {
                    return (200, #"{"model_name":"MU3650","device_market_name":"F40","wa_inner_version":"BD_F40V1.0","cr_version":"CR_F40","loginfo":"","login_lock_time":"120","psw_fail_num_str":"0"}"#)
                }
                return (200, #"{"model_name":"MU3650","device_market_name":"F40","wa_inner_version":"BD_F40V1.0","cr_version":"CR_F40","loginfo":"","login_lock_time":"-1","psw_fail_num_str":"5"}"#)
            }
            let (unlocked, expired) = f40StateLock.withLock { (f40UnlockedOnce, f40Expired) }
            if unlocked && !expired {
                return (200, #"{"model_name":"MU3650","device_market_name":"F40","wa_inner_version":"BD_F40V1.0","cr_version":"CR_F40","network_type":"SA","ppp_status":"ipv4_connected","mc_modem_main_state":"modem_init_complete","network_signalbar":"4","network_provider_fullname":"CT","sim_slot":"11","flux_monthly_rx_bytes":"50","flux_monthly_tx_bytes":"25"}"#)
            }
            return (200, #"{"model_name":"MU3650","device_market_name":"F40","wa_inner_version":"BD_F40V1.0","cr_version":"","imei":"860000000000001","network_type":"","ppp_status":""}"#)
        }
        let cF40 = RouterClient(
            transport: tF40,
            credentials: InMemoryCredentialStore(initial: ["192.168.0.1": "f40_pass"]),
            pollSleepNs: 1_000_000,
            nowProvider: { clockBox.now }
        )
        let firstF40 = try await cF40.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(firstF40.snapshot.isLockedAwaitingReadPassword == false)

        // Cookie expires while router is locked out for 120s
        f40StateLock.withLock { f40Expired = true }
        let latchedF40 = try await cF40.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(latchedF40.snapshot.readAuthErrorMessage?.contains("保护冷却") == true)

        // At +60s still cooling with ~60s countdown
        f40StateLock.withLock { f40StillLockedOut = false }
        clockBox.now = clockBox.now.addingTimeInterval(60)
        let midF40 = try await cF40.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(midF40.snapshot.readAuthErrorMessage?.contains("60") == true)

        // At +125s cooldown auto-expires and unlocks without re-entering password!
        clockBox.now = clockBox.now.addingTimeInterval(65)
        let recoveredF40 = try await cF40.fetchOverview(ip: "192.168.0.1", allowSessionAuth: true)
        #expect(recoveredF40.snapshot.isLockedAwaitingReadPassword == false)
        #expect(recoveredF40.snapshot.readAuthErrorMessage == nil)
    }

    // MARK: - 60. S6 + M1.2 + M4 + M5 + Low#3: Cmd budget, PSIM, LTE bw fallback, "5427" collision, alphanumeric sender, temp & carrier/QAM

    @Test("S6+M1.2+M4+M5+Low#3: mu3353CmdList <=38 fields with sms_dev/sim_unread_num, PSIM slot retention, LTE bw fallback, 5427 collision, alphanumeric sender, ThermSensorTemp_0 fallback & carrier/QAM tokens")
    func parserAuditFixesCmdBudgetPsimLteBwCollision5427AlphanumericSenderAndTempFallback() throws {
        // S6.1: `mu3353CmdList` strictly <= 38 fields & <= 680 bytes, with `sms_dev_unread_num` & `sms_sim_unread_num`
        let fields = TelemetryParser.mu3353CmdList.split(separator: ",").map(String.init)
        let fieldSet = Set(fields)
        #expect(fields.count <= 38)
        #expect(TelemetryParser.mu3353CmdList.utf8.count <= 680)
        #expect(fieldSet.contains("sms_dev_unread_num"))
        #expect(fieldSet.contains("sms_sim_unread_num"))
        #expect(!fieldSet.contains("nr_rsrp"))
        #expect(!fieldSet.contains("nr_rsrq"))
        #expect(!fieldSet.contains("Nr_snr"))
        #expect(!fieldSet.contains("station_list"))
        #expect(!fieldSet.contains("cpu_temp"))
        #expect(!fieldSet.contains("monthly_rx_bytes"))
        #expect(!fieldSet.contains("monthly_tx_bytes"))

        // S6.2: `usim_esim_type: "PSIM;CT;CU"` retains `.sim1` even after switching active slot to eSIM CT (`"1"`)
        let psimJson = #"""
        {
          "model_name": "MU3353",
          "wa_inner_version": "BD_CNMU3353V1.0.0B12",
          "cr_version": "CR_CNMU3353V1.0.0B12",
          "network_type": "SA",
          "ppp_status": "ipv4_ipv6_connected",
          "mc_modem_main_state": "modem_init_complete",
          "network_signalbar": "4",
          "network_provider_fullname": "--",
          "Operator": "CHN-CMCC",
          "simcard_active_slot_temp_web": "1",
          "usim_esim_type": "PSIM;CT;CU",
          "cpu_temp": "--",
          "ThermSensorTemp_0": "46",
          "Z5g_rsrp": "-95",
          "ppp_5g_dl_qam": "0QAM",
          "ppp_5g_ul_qam": "255"
        }
        """#
        let psimParsed = try TelemetryParser.parseOverview(data: Data(psimJson.utf8))
        #expect(psimParsed.snapshot.activeSim == .esimCT)
        #expect(psimParsed.snapshot.supportedCards == [.sim1, .esimCT, .esimCU])
        // M5: invalid non-empty `cpu_temp: "--"` does not mask valid `ThermSensorTemp_0: "46"`
        #expect(psimParsed.snapshot.cpuTempC == 46)
        // Low#3: placeholder `"--"` falls back to `Operator: "CHN-CMCC"` -> `"中国移动"`, and `"0QAM"`/`"255"` suppressed
        #expect(psimParsed.snapshot.carrierName == "中国移动")
        #expect(psimParsed.snapshot.compactModulationText == nil)

        // Low#3: additional carrier short codes (`CTCC`, `CHN-CBN`) & `"QAM0"` suppression
        for (code, expected) in [("CTCC", "中国电信"), ("CHN-CBN", "中国广电")] {
            let carrierJson = #"""
            {"model_name":"MU3353","wa_inner_version":"BD_CNMU3353V1.0.0B12","cr_version":"CR_CNMU3353V1.0.0B12","network_type":"SA","ppp_status":"ipv4_ipv6_connected","mc_modem_main_state":"modem_init_complete","network_provider_fullname":"\#(code)","simcard_active_slot_temp_web":"0","usim_esim_type":"PSIM;CT;CU","ppp_5g_dl_qam":"QAM0","ppp_5g_ul_qam":"0"}
            """#
            let p = try TelemetryParser.parseOverview(data: Data(carrierJson.utf8))
            #expect(p.snapshot.carrierName == expected)
            #expect(p.snapshot.compactModulationText == nil)
        }

        // M1.2: 4G LTE `Lte_bands_widths: "0"` falls back to `bandwidth: "20MHz"` -> `"B3 · 20MHz"`
        let lteBwJson = #"""
        {
          "model_name": "MU3353",
          "wa_inner_version": "BD_CNMU3353V1.0.0B12",
          "cr_version": "CR_CNMU3353V1.0.0B12",
          "network_type": "LTE",
          "ppp_status": "ipv4_ipv6_connected",
          "mc_modem_main_state": "modem_init_complete",
          "network_signalbar": "4",
          "network_provider_fullname": "CT",
          "simcard_active_slot_temp_web": "0",
          "usim_esim_type": "PSIM;CT;CU",
          "wan_active_band": "LTE BAND 3",
          "Lte_bands_widths": "0",
          "bandwidth": "20MHz",
          "network_lte_rsrp": "-92"
        }
        """#
        let lteParsed = try TelemetryParser.parseOverview(data: Data(lteBwJson.utf8))
        #expect(lteParsed.snapshot.bandSummary == "B3 · 20MHz")

        // M4: Real Base64-UTF8 collision vector `"5427"` (UTF-16BE `"吧"` vs Base64 UTF-8 `"獻"`) + alphanumeric senders `"CMCC"` / `"Apple"`
        let (aesKey, _) = ZteCrypto.generateRedEncryptSessionKey()
        let enc5427 = ZteCrypto.aes256GcmRedEncrypt("5427", key: aesKey)!
        let smsJson = #"""
        {"messages":[
          {"id":"3","number":"CMCC","content":"5427","date":"26,12,18,18,00,00,+32","tag":"1","received_all_concat_sms":"1"},
          {"id":"2","number":"Apple","content":"\#(enc5427)","date":"26,12,18,17,55,00,+32","tag":"0","received_all_concat_sms":"1"}
        ]}
        """#
        let withKey = TelemetryParser.parseSmsListWithStatus(data: Data(smsJson.utf8), redEncryptKey: aesKey, decoder: JSONDecoder())
        #expect(withKey.hadDecryptionFailure == false)
        #expect(withKey.items.count == 2)
        #expect(withKey.items[0].number == "CMCC")
        #expect(withKey.items[0].body == "吧")
        #expect(withKey.items[1].number == "Apple")
        #expect(withKey.items[1].body == "吧")

        let plainOnly = TelemetryParser.parseSmsListWithStatus(data: Data(#"{"messages":[{"id":"1","number":"10001","content":"5427","date":"26,12,18,18,00,00,+32","tag":"1","received_all_concat_sms":"1"}]}"#.utf8), redEncryptKey: nil, decoder: JSONDecoder())
        #expect(plainOnly.hadDecryptionFailure == false)
        #expect(plainOnly.items.first?.body == "吧")
    }

    // MARK: - 61. Full 4-carrier normalization (UNICOM/MOBILE/TELECOM/BROADNET/PLMN/5G suffixes) & MU3353 Operator query

    @Test("Carrier normalization covers all 4 Chinese carriers + suffixes + PLMNs + MU3353 Operator fallback without corrupting overseas carriers")
    func carrierNormalizationAllFourChineseCarriersAndOperatorFallback() throws {
        // 1. Verify `mu3353CmdList` includes `Operator` within <=38 fields & <=680 bytes and leaves `overviewCmdList` untouched
        let mu3353Fields = TelemetryParser.mu3353CmdList.split(separator: ",").map(String.init)
        let mu3353FieldSet = Set(mu3353Fields)
        #expect(mu3353Fields.count <= 38)
        #expect(TelemetryParser.mu3353CmdList.utf8.count <= 680)
        #expect(mu3353FieldSet.contains("Operator"))
        #expect(mu3353FieldSet.contains("network_provider_fullname"))
        #expect(mu3353FieldSet.contains("sms_dev_unread_num"))
        #expect(mu3353FieldSet.contains("sms_sim_unread_num"))
        #expect(!mu3353FieldSet.contains("nr_rsrp"))
        #expect(!mu3353FieldSet.contains("nr_rsrq"))
        #expect(!mu3353FieldSet.contains("Nr_snr"))
        #expect(TelemetryParser.overviewCmdList.split(separator: ",").count == 37)
        #expect(TelemetryParser.overviewCmdList.utf8.count == 556)

        // 2. All 4 Chinese carriers (variants, radio-tech suffixes, PLMNs) + overseas non-corruption
        let cases: [(provider: String, op: String, expected: String)] = [
            // China Unicom
            ("UNICOM", "", "中国联通"),
            ("unicom", "", "中国联通"),
            ("UNICOM 5G", "", "中国联通"),
            ("UNICOM-5G", "", "中国联通"),
            ("UNICOM_4G", "", "中国联通"),
            ("UNICOM5G", "", "中国联通"),
            ("UNICOM 5G-A", "", "中国联通"),
            ("UNICOM5G-A", "", "中国联通"),
            ("UNICOM 5G SA", "", "中国联通"),
            ("UNI-COM", "", "中国联通"),
            ("CHINAUNICOM", "", "中国联通"),
            ("CHINA UNICOM 4G LTE", "", "中国联通"),
            ("CHN-CU", "", "中国联通"),
            ("CHN-CUCC", "", "中国联通"),
            ("CU-GSM", "", "中国联通"),
            ("46001", "", "中国联通"),
            ("460 06", "", "中国联通"),
            ("中国联通 5G", "", "中国联通"),
            // China Mobile
            ("MOBILE", "", "中国移动"),
            ("CMCC 5G", "", "中国移动"),
            ("CMCC5G", "", "中国移动"),
            ("CMCC 5G-A", "", "中国移动"),
            ("CHINA MOBILE 5G", "", "中国移动"),
            ("CHINAMOBILE", "", "中国移动"),
            ("CHN-CM", "", "中国移动"),
            ("CHN-CMCC", "", "中国移动"),
            ("CHN-MOBILE", "", "中国移动"),
            ("46000", "", "中国移动"),
            ("460-02", "", "中国移动"),
            ("中国移动5G", "", "中国移动"),
            // China Telecom
            ("TELECOM", "", "中国电信"),
            ("TELECOM 5G", "", "中国电信"),
            ("CT5G", "", "中国电信"),
            ("CTCC 4G+", "", "中国电信"),
            ("CHINATELECOM", "", "中国电信"),
            ("CHN-CTCC", "", "中国电信"),
            ("CT-VOLTE", "", "中国电信"),
            ("46011", "", "中国电信"),
            ("460 03", "", "中国电信"),
            ("中国电信 5G-A", "", "中国电信"),
            // China Broadnet
            ("BROADNET", "", "中国广电"),
            ("BROADNET 5G", "", "中国广电"),
            ("CHINABROADNET", "", "中国广电"),
            ("CBN 5G", "", "中国广电"),
            ("CBN5G", "", "中国广电"),
            ("CHN-CBN", "", "中国广电"),
            ("46015", "", "中国广电"),
            ("中国广电5G", "", "中国广电"),
            // Operator fallback when network_provider_fullname is unknown or placeholder
            ("UNKN-U", "CUCC", "中国联通"),
            ("--", "CMCC", "中国移动"),
            ("", "SoftBank", "SoftBank"),
            ("--", "--", "未注册运营商"),
            // Overseas / non-mainland carriers preserved verbatim (zero false positives)
            ("T-Mobile 5G", "", "T-Mobile 5G"),
            ("SoftBank 5G", "SoftBank", "SoftBank 5G"),
            ("CMHK", "", "CMHK"),
            ("China Mobile HK", "", "China Mobile HK"),
            ("CUSA", "", "CUSA"),
            ("5G-A", "", "5G-A")
        ]

        for item in cases {
            let json = #"""
            {
              "model_name": "MU3353",
              "wa_inner_version": "BD_CNMU3353V1.0.0B12",
              "cr_version": "CR_CNMU3353V1.0.0B12",
              "network_type": "LTE",
              "ppp_status": "ipv4_ipv6_connected",
              "mc_modem_main_state": "modem_init_complete",
              "network_signalbar": "4",
              "network_provider_fullname": "\#(item.provider)",
              "Operator": "\#(item.op)",
              "simcard_active_slot_temp_web": "4",
              "usim_esim_type": "usim1_ct_cu_usim2"
            }
            """#
            let parsed = try TelemetryParser.parseOverview(data: Data(json.utf8))
            #expect(parsed.snapshot.carrierName == item.expected, "provider='\(item.provider)' op='\(item.op)'")
        }

        // 3. MU3356 fast path also normalizes UNICOM/MOBILE while preserving overseas names verbatim
        for (raw, expected) in [("UNICOM", "中国联通"), ("MOBILE 5G", "中国移动"), ("T-Mobile 5G", "T-Mobile 5G")] {
            let fastJson = #"""
            {"model_name":"MU3356","wa_inner_version":"F50ProV1.0.0B28","cr_version":"MU3356V1.0.0B28","network_type":"5G","ppp_status":"ipv4_ipv6_connected","mc_modem_main_state":"modem_init_complete","sim_slot":"12","network_provider_fullname":"\#(raw)"}
            """#
            let parsed = try TelemetryParser.parseOverview(data: Data(fastJson.utf8))
            #expect(parsed.snapshot.carrierName == expected)
        }
    }
}
