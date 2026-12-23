import Foundation

public struct ParsedOverviewResult: Equatable, Sendable {
    public var snapshot: OverviewSnapshot
    public var modemMainState: String
    public var simIccid: String
    public var rxBytes: UInt64?
    public var txBytes: UInt64?
    public var monthlyTimeSeconds: UInt64?
    public var userIpAddr: String
    public var rawStations: [RawStationEntry]
    public var radioCellIdentity: String?
    public var loginfo: String = ""
}

public struct RawStationEntry: Decodable, Equatable, Sendable {
    public var mac_addr: FlexibleScalar?
    public var hostname: FlexibleScalar?
    public var ip_addr: FlexibleScalar?

    public init(
        mac_addr: FlexibleScalar? = nil,
        hostname: FlexibleScalar? = nil,
        ip_addr: FlexibleScalar? = nil
    ) {
        self.mac_addr = mac_addr
        self.hostname = hostname
        self.ip_addr = ip_addr
    }

    private enum CodingKeys: String, CodingKey {
        case mac_addr, mac
        case hostname, host_name, device_name
        case ip_addr, ip
    }

    private static func firstNonEmpty(_ candidates: FlexibleScalar?...) -> FlexibleScalar? {
        for item in candidates {
            if let item, !item.trimmed.isEmpty {
                return item
            }
        }
        return candidates.compactMap { $0 }.first
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let primaryMac = try? c.decodeIfPresent(FlexibleScalar.self, forKey: .mac_addr)
        let altMac = try? c.decodeIfPresent(FlexibleScalar.self, forKey: .mac)
        let primaryHost = try? c.decodeIfPresent(FlexibleScalar.self, forKey: .hostname)
        let altHost1 = try? c.decodeIfPresent(FlexibleScalar.self, forKey: .host_name)
        let altHost2 = try? c.decodeIfPresent(FlexibleScalar.self, forKey: .device_name)
        let primaryIp = try? c.decodeIfPresent(FlexibleScalar.self, forKey: .ip_addr)
        let altIp = try? c.decodeIfPresent(FlexibleScalar.self, forKey: .ip)

        self.mac_addr = Self.firstNonEmpty(primaryMac, altMac)
        self.hostname = Self.firstNonEmpty(primaryHost, altHost1, altHost2)
        self.ip_addr = Self.firstNonEmpty(primaryIp, altIp)
    }
}

/// Parses unauthenticated GET payloads from ZTE F50 Pro (`MU3356` / `F50ProV1.0.0B28`).
///
/// Hardware telemetry quirks verified on device:
/// - Router JSON mixes numbers and strings across fields; always decode scalars via `FlexibleScalar`.
/// - `flux_realtime_rx_bytes` / `flux_realtime_tx_bytes` stay permanently `0` due to hardware fast-path offloading;
///   always use `flux_monthly_rx_bytes` + `flux_monthly_tx_bytes` for byte accounting (`flux_realtime_*_thrpt` works for live speed).
/// - Poll unread SMS count strictly via `sms_unread_num` (never pass `sms_received_flag_flag=0`).
public enum TelemetryParser {
    /// Original 37-field `MU3356` fast-path command list (`641` bytes) — kept byte-for-byte identical for 1-RTT zero regression.
    public static let overviewCmdList: String = [
        "network_information",
        "Lte_ca_status",
        "Nr_ca_status",
        "qci_4g",
        "qci_5g",
        "ul_qam_4g",
        "dl_qam_4g",
        "ul_qam_5g",
        "dl_qam_5g",
        "network_type",
        "ppp_status",
        "network_signalbar",
        "network_provider_fullname",
        "flux_realtime_rx_thrpt",
        "flux_realtime_tx_thrpt",
        "sim_slot",
        "sim_iccid",
        "mc_modem_main_state",
        "sms_unread_num",
        "cpu_temperature",
        "dl_ambr",
        "ul_ambr",
        "flux_monthly_rx_bytes",
        "flux_monthly_tx_bytes",
        "flux_monthly_time",
        "wa_inner_version",
        "cr_version",
        "hardware_version",
        "model_name",
        "dual_sim_smart_switch",
        "dual_sim_support",
        "is_support_psim",
        "is_support_esim_cm",
        "is_support_esim_ct",
        "is_support_esim_cu",
        "user_ip_addr",
        "station_list"
    ].joined(separator: ",")

    public static let f50ProOverviewCmdList: String = overviewCmdList

    /// Compact 17-field capability probe (`<= 280` bytes) for ambiguous non-`MU3356` ZTE models.
    public static let probeCmdList: String = [
        "model_name",
        "device_market_name",
        "wa_inner_version",
        "cr_version",
        "hardware_version",
        "imei",
        "network_type",
        "ppp_status",
        "mc_modem_main_state",
        "modem_main_state",
        "sim_slot",
        "dual_sim_support",
        "is_support_psim",
        "is_support_esim_cm",
        "is_support_esim_ct",
        "is_support_esim_cu",
        "battery_exist"
    ].joined(separator: ",")

    /// Generic T760 multi-model command list (`38` fields, `609` bytes <= GoAhead 1KB limit).
    /// NEVER request top-level `nr_rsrp`, `nr_rsrq`, or `Nr_snr` here (blanks 5G signal inside `network_information` on older F50 firmware).
    public static let t760GenericCmdList: String = [
        "network_information",
        "Z5g_rsrp",
        "Z5g_rsrq",
        "Z5g_SINR",
        "wan_active_band",
        "Lte_ca_status",
        "Nr_ca_status",
        "network_type",
        "ppp_status",
        "network_signalbar",
        "network_provider_fullname",
        "flux_realtime_rx_thrpt",
        "flux_realtime_tx_thrpt",
        "realtime_rx_thrpt",
        "realtime_tx_thrpt",
        "flux_monthly_rx_bytes",
        "flux_monthly_tx_bytes",
        "flux_monthly_time",
        "monthly_rx_bytes",
        "monthly_tx_bytes",
        "monthly_time",
        "sim_slot",
        "sim_iccid",
        "mc_modem_main_state",
        "modem_main_state",
        "sms_unread_num",
        "cpu_temperature",
        "cpu_temp",
        "battery_exist",
        "battery_charging",
        "battery_value",
        "battery_vol_percent",
        "wa_inner_version",
        "cr_version",
        "model_name",
        "user_ip_addr",
        "station_list",
        "lan_station_list"
    ].joined(separator: ",")

    /// ASR1903 5G RedCap (`F40` / `MU3650` / `U25S`) command list (`38` fields, `584` bytes).
    public static let f40RedCapCmdList: String = [
        "model_name",
        "device_market_name",
        "wa_inner_version",
        "cr_version",
        "dual_sim_support",
        "imei",
        "network_information",
        "network_type",
        "ppp_status",
        "network_signalbar",
        "network_provider_fullname",
        "wan_active_band",
        "Z5g_rsrp",
        "Z5g_rsrq",
        "Z5g_SINR",
        "lte_rsrp",
        "lte_rsrq",
        "lte_snr",
        "flux_realtime_rx_thrpt",
        "flux_realtime_tx_thrpt",
        "realtime_rx_thrpt",
        "realtime_tx_thrpt",
        "flux_monthly_rx_bytes",
        "flux_monthly_tx_bytes",
        "flux_monthly_time",
        "monthly_rx_bytes",
        "monthly_tx_bytes",
        "monthly_time",
        "sim_slot",
        "sim_iccid",
        "mc_modem_main_state",
        "modem_main_state",
        "sms_unread_num",
        "cpu_temperature",
        "battery_exist",
        "battery_charging",
        "battery_value",
        "station_list"
    ].joined(separator: ",")

    /// F50 Pro Refresh (`MU3353` / `ufi/MU3353` `USE_NEW_NV` + `IS_SUPPORT_RED_ENCRYPT`) command list (`38` fields, `624` bytes <= 680 budget).
    /// Queries `Operator`, `simcard_active_slot_temp_web`, `usim_esim_type`, `ThermSensorTemp_0`, `sms_dev_unread_num`, `sms_sim_unread_num`, `network_Z5g_CELLINFO_band`, `bandwidth`, `nr5g_nsa_bandwidth`, `network_lte_rsrp`, and `ppp_5g_*_qam`.
    public static let mu3353CmdList: String = [
        "model_name",
        "wa_inner_version",
        "cr_version",
        "hardware_version",
        "network_type",
        "ppp_status",
        "mc_modem_main_state",
        "network_signalbar",
        "network_provider_fullname",
        "Operator",
        "simcard_active_slot_temp_web",
        "usim_esim_type",
        "sim_smart_switch_enabled",
        "sim_iccid",
        "ThermSensorTemp_0",
        "flux_realtime_rx_thrpt",
        "flux_realtime_tx_thrpt",
        "flux_monthly_rx_bytes",
        "flux_monthly_tx_bytes",
        "flux_monthly_time",
        "sms_dev_unread_num",
        "sms_sim_unread_num",
        "Z5g_rsrp",
        "Z5g_rsrq",
        "Z5g_SINR",
        "network_Z5g_CELLINFO_band",
        "network_Z5g_CELL_ID",
        "nr_multi_ca_scell_info",
        "bandwidth",
        "nr5g_nsa_bandwidth",
        "network_lte_rsrp",
        "lte_rsrq",
        "network_sinr",
        "wan_active_band",
        "ppp_qci",
        "ppp_5g_dl_qam",
        "ppp_5g_ul_qam",
        "user_ip_addr"
    ].joined(separator: ",")

    /// Diagnostic-only supplementary radio, traffic, and thermal fields (`34` fields, `<= 580` bytes).
    /// NEVER request top-level `nr_rsrp`, `nr_rsrq`, or `Nr_snr` here (old F50 signal-blanking guard).
    public static let diagnosticRadioTrafficCmdList: String = [
        "Z5g_pci",
        "Z5g_sinr",
        "Z5g_snr",
        "network_Z5g_CELLINFO_band",
        "nr5g_action_band",
        "nr5g_pci",
        "nr5g_rsrp",
        "nr5g_rsrq",
        "nr5g_snr",
        "nr5g_sinr",
        "lte_rsrp",
        "network_lte_rsrp",
        "lte_rsrq",
        "lte_snr",
        "network_sinr",
        "lte_pci",
        "lte_ca_pcell_band",
        "network_provider",
        "Operator",
        "realtime_rx_bytes",
        "realtime_tx_bytes",
        "realtime_time",
        "flux_realtime_rx_bytes",
        "flux_realtime_tx_bytes",
        "flux_realtime_time",
        "total_rx_bytes",
        "total_tx_bytes",
        "flux_total_rx_bytes",
        "flux_total_tx_bytes",
        "ThermSensorTemp_0",
        "wifi_chip_temp",
        "pm_sensor_mdm",
        "pm_modem_5g",
        "modem_temp"
    ].joined(separator: ",")

    /// Diagnostic-only supplementary SIM slot, eSIM, thermal, auth-state, and daily/total traffic fields (`29` fields, `<= 510` bytes).
    public static let diagnosticSimExtraCmdList: String = [
        "simcard_active_slot_temp_web",
        "usim_esim_type",
        "sim_smart_switch_enabled",
        "cur_sim_slot",
        "sim_select",
        "sim_card_type",
        "sim_card_slot",
        "current_sim_slot",
        "active_sim_slot",
        "sim_status",
        "sim_slot_status",
        "dual_sim_slot",
        "esim_status",
        "esim_card_slot",
        "esim_switch",
        "sim_esim_switch",
        "sim_modes",
        "sim_switch_status",
        "sim_type",
        "simcard_roam",
        "psim_select",
        "chip_select",
        "device_temp",
        "soc_temp",
        "thermal_temp",
        "flux_daily_rx_bytes",
        "flux_daily_tx_bytes",
        "flux_monthly_total_bytes",
        "loginfo"
    ].joined(separator: ",")

    internal struct OverviewWirePayload: Decodable {
        var station_list: [RawStationEntry]?
        var lan_station_list: [RawStationEntry]?
        var network_information: [String: FlexibleScalar]?
        var scalars: [String: FlexibleScalar]

        struct DynamicKey: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init?(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: DynamicKey.self)
            var map: [String: FlexibleScalar] = [:]
            map.reserveCapacity(container.allKeys.count)
            var stations: [RawStationEntry]? = nil
            var lanStations: [RawStationEntry]? = nil
            var nestedNet: [String: FlexibleScalar]? = nil

            for key in container.allKeys {
                if key.stringValue == "station_list" {
                    stations = try? container.decode([RawStationEntry].self, forKey: key)
                } else if key.stringValue == "lan_station_list" {
                    lanStations = try? container.decode([RawStationEntry].self, forKey: key)
                } else if key.stringValue == "network_information",
                          let sub = try? container.decode([String: FlexibleScalar].self, forKey: key) {
                    nestedNet = sub
                } else if let val = try? container.decode(FlexibleScalar.self, forKey: key) {
                    map[key.stringValue] = val
                }
            }
            self.station_list = stations
            self.lan_station_list = lanStations
            self.network_information = nestedNet
            self.scalars = map
        }

        func scalar(_ key: String) -> FlexibleScalar? {
            if let v = scalars[key], !v.trimmed.isEmpty {
                return v
            }
            return network_information?[key] ?? scalars[key]
        }

        func string(_ key: String) -> String {
            scalar(key)?.trimmed ?? ""
        }

        func hasKey(_ key: String) -> Bool {
            scalars[key] != nil || network_information?[key] != nil
        }

        func mergedStations() -> [RawStationEntry] {
            let primary = station_list ?? []
            let secondary = lan_station_list ?? []
            if secondary.isEmpty {
                return primary
            }
            var merged: [RawStationEntry] = []
            merged.reserveCapacity(primary.count + secondary.count)
            var seenMacs = Set<String>()
            for entry in primary + secondary {
                let rawMac = entry.mac_addr?.trimmed ?? ""
                if let norm = MacAddressHelper.normalize(rawMac) {
                    guard !seenMacs.contains(norm.wireLower) else { continue }
                    seenMacs.insert(norm.wireLower)
                }
                merged.append(entry)
            }
            return merged
        }
    }

    public enum ParseError: LocalizedError, Equatable, Sendable {
        case invalidJSON
        case modelMismatch(found: String)

        public var errorDescription: String? {
            switch self {
            case .invalidJSON:
                return "无法解析设备响应数据"
            case .modelMismatch(let found):
                return found.isEmpty ? "未能识别到受支持的中兴随身 Wi-Fi" : "目标网关型号不受支持 (\(found))"
            }
        }
    }

    // MARK: - Multi-Model Profile Identification

    private static let foreignVendorSubstrings: [String] = [
        "TP-LINK", "TPLINK", "ASUS", "NETGEAR", "HUAWEI", "HONOR", "XIAOMI", "REDMI",
        "MERCURY", "TENDA", "OPENWRT", "LEDE", "MIKROTIK", "UBNT", "UBIQUITI", "CISCO",
        "LINKSYS", "DLINK", "D-LINK", "H3C", "RUIJIE", "ARUBA", "PHICOMM", "SYNOLOGY"
    ]

    private static let foreignModelPrefixes: [String] = [
        "AX", "AC", "RT-", "TL-", "DIR-", "WNDR", "GL-"
    ]

    private static func isExplicitForeignRouterModel(_ upperModel: String) -> Bool {
        guard !upperModel.isEmpty else { return false }
        if foreignVendorSubstrings.contains(where: { upperModel.contains($0) }) {
            return true
        }
        if foreignModelPrefixes.contains(where: { upperModel.hasPrefix($0) }) {
            return true
        }
        return false
    }

    internal static func decodeOverviewWire(
        data: Data,
        decoder: JSONDecoder = JSONDecoder()
    ) throws -> OverviewWirePayload {
        guard let wire = try? decoder.decode(OverviewWirePayload.self, from: data) else {
            throw ParseError.invalidJSON
        }
        return wire
    }

    internal static func hasUnauthenticatedZteHint(wire: OverviewWirePayload) -> Bool {
        !wire.string("wa_inner_version").isEmpty || !wire.string("cr_version").isEmpty
    }

    public static func hasUnauthenticatedZteHint(data: Data) -> Bool {
        guard let wire = try? decodeOverviewWire(data: data) else {
            return false
        }
        return hasUnauthenticatedZteHint(wire: wire)
    }

    public static func identifyProfile(
        data: Data,
        allowAuthSubset: Bool = false,
        fallbackProfile: ZteDeviceProfile? = nil
    ) throws -> ZteDeviceProfile {
        let wire = try decodeOverviewWire(data: data)
        return try identifyProfile(from: wire, allowAuthSubset: allowAuthSubset, fallbackProfile: fallbackProfile)
    }

    internal static func identifyProfile(
        from wire: OverviewWirePayload,
        allowAuthSubset: Bool = false,
        fallbackProfile: ZteDeviceProfile? = nil
    ) throws -> ZteDeviceProfile {
        let modelName = wire.string("model_name")
        let marketName = wire.string("device_market_name")
        let waVersion = wire.string("wa_inner_version")
        let crVersion = wire.string("cr_version")
        let hardwareVersion = wire.string("hardware_version")
        let resolvedHwVersion: String? = !hardwareVersion.isEmpty ? hardwareVersion : fallbackProfile?.hardwareVersion
        let imei = wire.string("imei")

        let upperModel = modelName.uppercased()
        let upperMarket = marketName.uppercased()
        let upperWa = waVersion.uppercased()
        let upperCr = crVersion.uppercased()

        // 0. Fast-path absolute priority for `MU3356`
        if modelName == "MU3356" {
            let cards = resolveSupportedCards(wire: wire, family: .f50Pro, scheme: .f50ProDualPhysicalAndEsim, fallbackCards: fallbackProfile?.defaultSupportedCards)
            return ZteDeviceProfile(
                family: .f50Pro,
                displayName: "F50 Pro",
                simSlotScheme: .f50ProDualPhysicalAndEsim,
                writeSupportTier: .verified,
                requiresAuthForRead: false,
                defaultSupportedCards: cards,
                probedModelName: "MU3356",
                hardwareVersion: resolvedHwVersion
            )
        }

        // 1. Reject explicit non-ZTE routers and contradictory spoofed/mocked foreign `model_name`
        if isExplicitForeignRouterModel(upperModel) {
            throw ParseError.modelMismatch(found: modelName)
        }
        if !upperModel.isEmpty,
           (upperWa.contains("F50PRO") || upperCr.contains("MU3356")),
           upperModel != "MU3356" && upperModel != "MU3353" && !upperModel.contains("F50") {
            throw ParseError.modelMismatch(found: modelName)
        }

        // 2. Match the 7 verified ZTE families in strict longest-prefix-first order (`F50Pro` before `F50`, `U30Pro` before `U30`)
        let matchedFamilyAndName: (ZteDeviceFamily, String, WriteSupportTier, Bool)? = {
            if upperModel == "MU3353"
                || upperMarket.contains("F50 PRO") || upperMarket.contains("F50PRO")
                || upperWa.contains("F50PRO") || upperWa.contains("MU3356") || upperWa.contains("MU3353")
                || upperCr.contains("MU3356") || upperCr.contains("MU3353") {
                return (.f50Pro, "F50 Pro", .verified, false)
            }

            if upperModel == "MU5358" || upperModel == "MU5353" || upperModel == "U5353"
                || upperMarket.contains("U30 PRO") || upperMarket.contains("U30PRO")
                || upperWa.contains("U30PRO") || upperWa.contains("MU5358") || upperWa.contains("MU5353") || upperWa.contains("U5353") {
                return (.u30Pro, "U30 Pro", .verified, false)
            }

            if upperModel == "MU3351"
                || upperMarket == "V50" || upperMarket.contains("ZTE V50")
                || upperWa.hasPrefix("V50") || upperWa.contains("_V50") || upperWa.contains("MU3351") {
                return (.v50, "V50", .verified, false)
            }

            if upperModel == "MU5350"
                || upperMarket == "U30" || upperMarket.contains("U30 AIR") || upperMarket.contains("U30AIR") || upperMarket == "U20"
                || upperWa.hasPrefix("U30") || upperWa.contains("_U30")
                || upperWa.hasPrefix("U20") || upperWa.contains("_U20")
                || upperWa.contains("MU5350") {
                let name: String
                if upperMarket.contains("AIR") || upperWa.contains("AIR") {
                    name = "U30 Air"
                } else if upperMarket.contains("U20") || upperWa.hasPrefix("U20") || upperWa.contains("_U20") {
                    name = "U20"
                } else {
                    name = "U30"
                }
                return (.u30, name, .verified, false)
            }

            if upperModel == "MU5352"
                || upperMarket == "M3" || upperMarket.contains("流量大师")
                || upperWa.hasPrefix("MU5352") || upperWa.contains("_MU5352")
                || upperWa.hasPrefix("M3") || upperWa.contains("_M3") {
                return (.m3, "M3", .verified, false)
            }

            if upperModel == "MU3650"
                || upperMarket == "F40" || upperMarket == "U25S" || upperMarket.contains("F40") || upperMarket.contains("U25S")
                || upperWa.contains("F40") || upperWa.contains("MU3650") || upperWa.contains("U25S") {
                let name = (upperMarket.contains("U25S") || upperWa.contains("U25S")) ? "U25S" : "F40"
                return (.f40RedCap, name, .verified, true)
            }

            if upperModel == "MU300"
                || upperMarket == "F50"
                || upperWa.hasPrefix("F50") || upperWa.contains("_F50") || upperWa.contains("MU300") {
                return (.f50, "F50", .verified, false)
            }

            return nil
        }()

        if let (family, displayName, tier, requiresReadAuth) = matchedFamilyAndName {
            let scheme = resolveSimSlotScheme(wire: wire, family: family, fallbackScheme: fallbackProfile?.family == family ? fallbackProfile?.simSlotScheme : nil)
            let cards = resolveSupportedCards(wire: wire, family: family, scheme: scheme, fallbackCards: fallbackProfile?.family == family ? fallbackProfile?.defaultSupportedCards : nil)
            let inferredProbedModel: String? = {
                if !modelName.isEmpty { return modelName }
                if upperWa.contains("MU3353") || upperCr.contains("MU3353") { return "MU3353" }
                if upperWa.contains("MU3356") || upperCr.contains("MU3356") { return "MU3356" }
                return fallbackProfile?.probedModelName
            }()
            return ZteDeviceProfile(
                family: family,
                displayName: displayName,
                simSlotScheme: scheme,
                writeSupportTier: tier,
                requiresAuthForRead: requiresReadAuth,
                defaultSupportedCards: cards,
                probedModelName: inferredProbedModel,
                hardwareVersion: resolvedHwVersion
            )
        }

        // 3a. If auth subset lacked model/version strings on a known cached IP, fall back to cached profile
        if allowAuthSubset,
           modelName.isEmpty, marketName.isEmpty, waVersion.isEmpty,
           let fallbackProfile {
            return fallbackProfile
        }

        // 3b. Strict `/goform/` identity + state fingerprint check (captive portal & home router defense — even on cached IPs!)
        let hasZteIdentity = !waVersion.isEmpty || !modelName.isEmpty || !marketName.isEmpty
        let hasZteStateFingerprint: Bool = {
            if allowAuthSubset {
                return wire.hasKey("loginfo")
                    || wire.hasKey("login_lock_time")
                    || wire.hasKey("psw_fail_num_str")
                    || fallbackProfile != nil
            }
            return wire.hasKey("ppp_status")
                || wire.hasKey("network_type")
                || wire.hasKey("mc_modem_main_state")
                || wire.hasKey("modem_main_state")
                || wire.hasKey("sim_slot")
                || !imei.isEmpty
                || wire.hasKey("LD")
                || wire.hasKey("loginfo")
        }()

        guard hasZteIdentity && hasZteStateFingerprint else {
            let found = !modelName.isEmpty ? modelName : marketName
            throw ParseError.modelMismatch(found: found)
        }

        // 3c. Preserve verified family discovered via `probeCmdList` (`device_market_name`) when subsequent `t760GenericCmdList` omits `device_market_name`
        if !allowAuthSubset,
           let fallbackProfile,
           fallbackProfile.family != .genericZte,
           !wire.hasKey("device_market_name"),
           (fallbackProfile.probedModelName ?? "") == modelName {
            let scheme = resolveSimSlotScheme(wire: wire, family: fallbackProfile.family, fallbackScheme: fallbackProfile.simSlotScheme)
            let cards = resolveSupportedCards(wire: wire, family: fallbackProfile.family, scheme: scheme, fallbackCards: fallbackProfile.defaultSupportedCards)
            return ZteDeviceProfile(
                family: fallbackProfile.family,
                displayName: fallbackProfile.displayName,
                simSlotScheme: scheme,
                writeSupportTier: fallbackProfile.writeSupportTier,
                requiresAuthForRead: fallbackProfile.requiresAuthForRead,
                defaultSupportedCards: cards,
                probedModelName: !modelName.isEmpty ? modelName : fallbackProfile.probedModelName,
                hardwareVersion: resolvedHwVersion
            )
        }

        let genericName = !marketName.isEmpty ? marketName : (!modelName.isEmpty ? modelName : waVersion)
        let scheme = resolveSimSlotScheme(wire: wire, family: .genericZte, fallbackScheme: fallbackProfile?.family == .genericZte ? fallbackProfile?.simSlotScheme : nil)
        let cards = resolveSupportedCards(wire: wire, family: .genericZte, scheme: scheme, fallbackCards: fallbackProfile?.family == .genericZte ? fallbackProfile?.defaultSupportedCards : nil)
        return ZteDeviceProfile(
            family: .genericZte,
            displayName: genericName,
            simSlotScheme: scheme,
            writeSupportTier: .unverifiedReadOnly,
            requiresAuthForRead: false,
            defaultSupportedCards: cards,
            probedModelName: !modelName.isEmpty ? modelName : fallbackProfile?.probedModelName,
            hardwareVersion: resolvedHwVersion
        )
    }

    private static func parseUsimEsimTypeCards(_ raw: String) -> [SimCardOption]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        let tokens = Set(trimmed.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        guard !tokens.isEmpty else { return nil }

        var cards: [SimCardOption] = []
        if tokens.contains("usim1") || tokens.contains("sim1") || tokens.contains("psim") || tokens.contains("psim1") {
            cards.append(.sim1)
        }
        if tokens.contains("usim2") || tokens.contains("sim2") || tokens.contains("psim2") {
            cards.append(.sim2)
        } else if tokens.contains("usim") && !tokens.contains("usim1") {
            // `home.js` treats bare `"usim"` as keeping both `#UsimDiv` and `#Usim2Div`
            if !cards.contains(.sim1) {
                cards.append(.sim1)
            }
            if !cards.contains(.sim2) {
                cards.append(.sim2)
            }
        }
        if tokens.contains("cm") || tokens.contains("esimcm") {
            cards.append(.esimCM)
        }
        if tokens.contains("ct") || tokens.contains("esimct") {
            cards.append(.esimCT)
        }
        if tokens.contains("cu") || tokens.contains("esimcu") {
            cards.append(.esimCU)
        }
        return cards.isEmpty ? nil : cards
    }

    private static func resolveSimSlotScheme(
        wire: OverviewWirePayload,
        family: ZteDeviceFamily,
        fallbackScheme: SimSlotScheme?
    ) -> SimSlotScheme {
        let simSlot = wire.string("sim_slot")
        let tempWebSlot = wire.string("simcard_active_slot_temp_web")
        let usimEsimCards = parseUsimEsimTypeCards(wire.string("usim_esim_type"))
        let dualSim = wire.string("dual_sim_support")
        let psimFlag = wire.string("is_support_psim")
        let cmFlag = wire.string("is_support_esim_cm")
        let ctFlag = wire.string("is_support_esim_ct")
        let cuFlag = wire.string("is_support_esim_cu")
        let hasAnyEsimEnabled = (cmFlag == "1" || ctFlag == "1" || cuFlag == "1")
            || (usimEsimCards?.contains(where: { $0 == .esimCM || $0 == .esimCT || $0 == .esimCU }) == true)
        let isLiveSlot11Or12 = (simSlot == "11" || simSlot == "12" || tempWebSlot == "4")
        let hasExplicitCapabilityKeys = !dualSim.isEmpty
            || !psimFlag.isEmpty
            || !cmFlag.isEmpty
            || !ctFlag.isEmpty
            || !cuFlag.isEmpty
            || usimEsimCards != nil

        // Live self-correction: any model reporting `sim_slot` `11` or `12` (or `usim2` / `temp_web == "4"`) uses the dual-physical+eSIM scheme
        if family == .v50 {
            let hasSim2 = (simSlot == "12" || tempWebSlot == "4" || usimEsimCards?.contains(.sim2) == true)
            return hasSim2 ? .f50ProDualPhysicalAndEsim : .v50SinglePhysicalAndEsim
        }
        if let usimEsimCards {
            if family == .f50Pro || usimEsimCards.contains(.sim2) {
                return .f50ProDualPhysicalAndEsim
            }
            if hasAnyEsimEnabled {
                return .v50SinglePhysicalAndEsim
            }
            return usimEsimCards.count > 1 ? .dualSlot01 : .singlePhysical
        }
        if family == .f50Pro || isLiveSlot11Or12 || hasAnyEsimEnabled {
            return .f50ProDualPhysicalAndEsim
        }
        if !hasExplicitCapabilityKeys, let fallbackScheme {
            return fallbackScheme
        }

        switch family {
        case .f50Pro:
            return .f50ProDualPhysicalAndEsim
        case .v50:
            return .v50SinglePhysicalAndEsim
        case .f50:
            return .singlePhysical
        case .u30Pro, .u30, .m3, .f40RedCap, .genericZte:
            return dualSim == "1" ? .dualSlot01 : .singlePhysical
        }
    }

    private static func resolveSupportedCards(
        wire: OverviewWirePayload,
        family: ZteDeviceFamily,
        scheme: SimSlotScheme,
        fallbackCards: [SimCardOption]?
    ) -> [SimCardOption] {
        let simSlotRaw = wire.string("sim_slot")
        let activeSim = SimCardOption.fromWireSlot(simSlotRaw, scheme: scheme)
            ?? (simSlotRaw.isEmpty ? SimCardOption.fromActiveSlotTempWeb(wire.string("simcard_active_slot_temp_web")) : nil)
        if scheme != .singlePhysical && scheme != .dualSlot01,
           var usimEsimCards = parseUsimEsimTypeCards(wire.string("usim_esim_type")) {
            if let activeSim, !usimEsimCards.contains(activeSim) {
                usimEsimCards.append(activeSim)
            }
            return usimEsimCards
        }
        let psimFlag = wire.string("is_support_psim")
        let cmFlag = wire.string("is_support_esim_cm")
        let ctFlag = wire.string("is_support_esim_ct")
        let cuFlag = wire.string("is_support_esim_cu")
        let hasExplicitCapFlags = !psimFlag.isEmpty || !cmFlag.isEmpty || !ctFlag.isEmpty || !cuFlag.isEmpty

        switch scheme {
        case .singlePhysical:
            return [.sim1]
        case .dualSlot01:
            return [.sim1, .sim2]
        case .v50SinglePhysicalAndEsim:
            if !hasExplicitCapFlags, let fallbackCards, !fallbackCards.isEmpty {
                var cards = fallbackCards
                if let activeSim, !cards.contains(activeSim) { cards.append(activeSim) }
                return cards
            }
            var cards: [SimCardOption] = []
            if psimFlag != "0" {
                cards.append(.sim1)
            }
            if !cmFlag.isEmpty || !ctFlag.isEmpty || !cuFlag.isEmpty {
                if cmFlag == "1" { cards.append(.esimCM) }
                if ctFlag == "1" { cards.append(.esimCT) }
                if cuFlag == "1" { cards.append(.esimCU) }
            } else {
                cards.append(contentsOf: [.esimCM, .esimCT, .esimCU])
            }
            if let activeSim, !cards.contains(activeSim) {
                cards.append(activeSim)
            }
            return cards.isEmpty ? [.sim1, .esimCM, .esimCT, .esimCU] : cards
        case .f50ProDualPhysicalAndEsim:
            if !hasExplicitCapFlags, let fallbackCards, !fallbackCards.isEmpty {
                var cards = fallbackCards
                if let activeSim, !cards.contains(activeSim) { cards.append(activeSim) }
                return cards
            }
            var cards: [SimCardOption] = []
            if psimFlag.isEmpty || psimFlag == "1" {
                cards.append(.sim1)
                cards.append(.sim2)
            }
            let hasExplicitEsimFlags = !cmFlag.isEmpty || !ctFlag.isEmpty || !cuFlag.isEmpty
            if hasExplicitEsimFlags {
                if cmFlag == "1" { cards.append(.esimCM) }
                if ctFlag == "1" { cards.append(.esimCT) }
                if cuFlag == "1" { cards.append(.esimCU) }
            } else if family == .f50Pro {
                cards.append(.esimCT)
                cards.append(.esimCU)
            }
            if let activeSim, !cards.contains(activeSim) {
                cards.append(activeSim)
            }
            if cards.isEmpty {
                cards = family == .f50Pro ? SimCardOption.defaultSupportedCards : [.sim1, .sim2]
            }
            return cards
        }
    }

    // MARK: - Overview Parsing

    public static func parseOverview(
        data: Data,
        expectedProfile: ZteDeviceProfile? = nil
    ) throws -> ParsedOverviewResult {
        let wire = try decodeOverviewWire(data: data)
        return try parseOverview(wire: wire, expectedProfile: expectedProfile)
    }

    internal static func parseOverview(
        wire: OverviewWirePayload,
        expectedProfile: ZteDeviceProfile? = nil
    ) throws -> ParsedOverviewResult {
        let modelName = wire.string("model_name")

        // =========================================================================
        // ZERO-REGRESSION FAST PATH: `MU3356` (100% identical to v1.0.9 baseline)
        // =========================================================================
        if modelName == "MU3356" {
            let firmwareVersion = wire.string("wa_inner_version")
            let crVersion = wire.string("cr_version")
            let hardwareVersion = wire.string("hardware_version")
            let simSlotRaw = wire.string("sim_slot")
            let activeSim = SimCardOption(rawValue: simSlotRaw)
            let carrierName = normalizeCarrierName(wire.string("network_provider_fullname"))

            let pppRaw = wire.string("ppp_status").lowercased()
            let (isConnected, pppText) = formatPppStatus(pppRaw)

            let rawBars = wire.scalar("network_signalbar")?.intValue ?? 0
            let signalBars4 = mapSignalBarsTo4(rawBars)

            let rxThrpt = wire.scalar("flux_realtime_rx_thrpt")?.doubleValue ?? 0
            let txThrpt = wire.scalar("flux_realtime_tx_thrpt")?.doubleValue ?? 0
            let dlMbps = max(0, rxThrpt * 8.0 / 1_000_000.0)
            let ulMbps = max(0, txThrpt * 8.0 / 1_000_000.0)

            let cpuTemp = parseValidTemperature(wire.string("cpu_temperature"))
            let thermalLevel = classifyThermal(cpuTemp)

            let radio = parseRadioMetrics(wire: wire, isMU3356FastPath: true)

            let rxMonthly = wire.scalar("flux_monthly_rx_bytes")?.uint64Value
            let txMonthly = wire.scalar("flux_monthly_tx_bytes")?.uint64Value
            let hasValidRawBytes: Bool
            let rawTotalBytes: UInt64
            if let rx = rxMonthly, let tx = txMonthly {
                hasValidRawBytes = true
                rawTotalBytes = rx &+ tx
            } else {
                hasValidRawBytes = false
                rawTotalBytes = 0
            }

            let unreadLegacy = wire.scalar("sms_unread_num")?.intValue ?? 0
            let unreadDev = wire.scalar("sms_dev_unread_num")?.intValue ?? 0
            let unreadSim = wire.scalar("sms_sim_unread_num")?.intValue ?? 0
            let unreadSms = max(0, max(unreadLegacy, unreadDev + unreadSim))
            let isSmartSwitchOn = wire.string("dual_sim_smart_switch") == "1"

            var cards: [SimCardOption] = []
            let psimFlag = wire.string("is_support_psim")
            if psimFlag.isEmpty || psimFlag == "1" {
                cards.append(.sim1)
                cards.append(.sim2)
            }
            let cmFlag = wire.string("is_support_esim_cm")
            let ctFlag = wire.string("is_support_esim_ct")
            let cuFlag = wire.string("is_support_esim_cu")
            let hasExplicitEsimFlags = !cmFlag.isEmpty || !ctFlag.isEmpty || !cuFlag.isEmpty
            if hasExplicitEsimFlags {
                if cmFlag == "1" { cards.append(.esimCM) }
                if ctFlag == "1" { cards.append(.esimCT) }
                if cuFlag == "1" { cards.append(.esimCU) }
            } else {
                cards.append(.esimCT)
                cards.append(.esimCU)
            }
            if let activeSim, !cards.contains(activeSim) {
                cards.append(activeSim)
            }
            if cards.isEmpty {
                cards = SimCardOption.defaultSupportedCards
            }

            let snapshot = OverviewSnapshot(
                deviceTitle: "MiFiBar",
                networkBadge: radio.badge,
                primaryBand: radio.primaryBand,
                isConnected: isConnected,
                pppStatusText: pppText,
                carrierName: carrierName,
                activeSim: activeSim,
                signalBars4: radio.isNoService ? 0 : signalBars4,
                downloadMbps: dlMbps,
                uploadMbps: ulMbps,
                qciSummary: radio.qciSummary,
                cpuTempC: cpuTemp,
                thermalLevel: thermalLevel,
                bandSummary: radio.bandSummary,
                qciLabel: radio.qciLabel,
                compactModulationText: radio.compactModulationText,
                rsrp: radio.rsrp,
                rsrpGrade: radio.rsrpGrade,
                sinr: radio.sinr,
                sinrGrade: radio.sinrGrade,
                rsrq: radio.rsrq,
                rsrqGrade: radio.rsrqGrade,
                modulationSummary: radio.modulationSummary,
                pciText: radio.pciText,
                deviceRawUsedBytes: rawTotalBytes,
                hasValidDeviceRawBytes: hasValidRawBytes,
                unreadSmsCount: unreadSms,
                firmwareVersion: firmwareVersion,
                crVersion: crVersion,
                hardwareVersion: hardwareVersion,
                modelName: modelName,
                isDualSimSmartSwitchOn: isSmartSwitchOn,
                supportedCards: cards,
                deviceFamily: .f50Pro,
                deviceDisplayName: "F50 Pro",
                simSlotScheme: .f50ProDualPhysicalAndEsim,
                writeSupportTier: .verified,
                requiresAuthForRead: false,
                isLockedAwaitingReadPassword: false,
                readAuthErrorMessage: nil,
                batteryPercent: nil,
                isBatteryCharging: false
            )

            let cellIdentity: String? = radio.cellIdentity.map {
                "\(simSlotRaw)|\(radio.badge)|\($0)"
            }

            return ParsedOverviewResult(
                snapshot: snapshot,
                modemMainState: wire.string("mc_modem_main_state"),
                simIccid: wire.string("sim_iccid"),
                rxBytes: rxMonthly,
                txBytes: txMonthly,
                monthlyTimeSeconds: wire.scalar("flux_monthly_time")?.uint64Value,
                userIpAddr: wire.string("user_ip_addr"),
                rawStations: wire.station_list ?? [],
                radioCellIdentity: cellIdentity
            )
        }

        // =========================================================================
        // MULTI-MODEL PATH (Non-`MU3356` ZTE Families)
        // =========================================================================
        let profile = try identifyProfile(from: wire, allowAuthSubset: false, fallbackProfile: expectedProfile)
        let scheme = profile.simSlotScheme
        let cards = profile.defaultSupportedCards ?? resolveSupportedCards(wire: wire, family: profile.family, scheme: scheme, fallbackCards: nil)

        let firmwareVersion = wire.string("wa_inner_version")
        let crVersion = wire.string("cr_version")
        let rawHardwareVersion = wire.string("hardware_version")
        let hardwareVersion = !rawHardwareVersion.isEmpty
            ? rawHardwareVersion
            : (profile.hardwareVersion ?? expectedProfile?.hardwareVersion ?? "")
        let marketName = wire.string("device_market_name")
        let effectiveModelName = !modelName.isEmpty ? modelName : (!marketName.isEmpty ? marketName : profile.displayName)
        let simSlotRaw = wire.string("sim_slot")
        let activeSim = SimCardOption.fromWireSlot(simSlotRaw, scheme: scheme)
            ?? (simSlotRaw.isEmpty ? SimCardOption.fromActiveSlotTempWeb(wire.string("simcard_active_slot_temp_web")) : nil)

        // F40 / U25S (`ASR1903` RedCap) unauthenticated locked response detection:
        // When `zsidn` session cookie is absent/expired, `network_type` and `ppp_status` are both empty `""`
        // while `wa_inner_version` / `imei` / `model_name` identifies the unit.
        let rawNetType = wire.string("network_type")
        let rawPppStatus = wire.string("ppp_status")
        if profile.requiresAuthForRead && rawNetType.isEmpty && rawPppStatus.isEmpty {
            let lockedSnapshot = OverviewSnapshot(
                deviceTitle: "MiFiBar",
                networkBadge: "无服务",
                primaryBand: nil,
                isConnected: false,
                pppStatusText: "需验证管理密码",
                carrierName: "需登录读取状态",
                activeSim: activeSim,
                signalBars4: 0,
                downloadMbps: nil,
                uploadMbps: nil,
                qciSummary: "—",
                cpuTempC: nil,
                thermalLevel: .unknown,
                bandSummary: "—",
                qciLabel: nil,
                compactModulationText: nil,
                rsrp: nil,
                rsrpGrade: nil,
                sinr: nil,
                sinrGrade: nil,
                rsrq: nil,
                rsrqGrade: nil,
                modulationSummary: "调制 —",
                pciText: "PCI —",
                deviceRawUsedBytes: 0,
                hasValidDeviceRawBytes: false,
                unreadSmsCount: 0,
                firmwareVersion: firmwareVersion,
                crVersion: crVersion,
                hardwareVersion: hardwareVersion,
                modelName: effectiveModelName,
                isDualSimSmartSwitchOn: false,
                supportedCards: cards,
                deviceFamily: profile.family,
                deviceDisplayName: profile.displayName,
                simSlotScheme: scheme,
                writeSupportTier: profile.writeSupportTier,
                requiresAuthForRead: true,
                isLockedAwaitingReadPassword: true,
                readAuthErrorMessage: nil,
                batteryPercent: nil,
                isBatteryCharging: false
            )
            return ParsedOverviewResult(
                snapshot: lockedSnapshot,
                modemMainState: "",
                simIccid: "",
                rxBytes: nil,
                txBytes: nil,
                monthlyTimeSeconds: nil,
                userIpAddr: wire.string("user_ip_addr"),
                rawStations: [],
                radioCellIdentity: nil
            )
        }

        let carrierName = resolveCarrierName(
            provider: wire.string("network_provider_fullname"),
            operatorName: wire.string("Operator")
        )

        let pppLower = rawPppStatus.lowercased()
        let (isConnected, pppText) = formatPppStatus(pppLower)

        let rawBars = wire.scalar("network_signalbar")?.intValue ?? 0
        let signalBars4 = mapSignalBarsTo4(rawBars)

        let rxThrpt = wire.scalar("flux_realtime_rx_thrpt")?.doubleValue
            ?? wire.scalar("realtime_rx_thrpt")?.doubleValue
            ?? 0
        let txThrpt = wire.scalar("flux_realtime_tx_thrpt")?.doubleValue
            ?? wire.scalar("realtime_tx_thrpt")?.doubleValue
            ?? 0
        let dlMbps = max(0, rxThrpt * 8.0 / 1_000_000.0)
        let ulMbps = max(0, txThrpt * 8.0 / 1_000_000.0)

        let cpuTemp = parseMultiModelTemperature(wire.string("cpu_temperature"))
            ?? parseMultiModelTemperature(wire.string("cpu_temp"))
            ?? parseMultiModelTemperature(wire.string("ThermSensorTemp_0"))
            ?? parseMultiModelTemperature(wire.string("wifi_chip_temp"))
            ?? parseMultiModelTemperature(wire.string("pm_sensor_mdm"))
            ?? parseMultiModelTemperature(wire.string("pm_modem_5g"))
            ?? parseMultiModelTemperature(wire.string("modem_temp"))
        let thermalLevel = classifyThermal(cpuTemp)

        let radio = parseRadioMetrics(wire: wire, isMU3356FastPath: false)

        let rxMonthly = wire.scalar("flux_monthly_rx_bytes")?.uint64Value
            ?? wire.scalar("monthly_rx_bytes")?.uint64Value
        let txMonthly = wire.scalar("flux_monthly_tx_bytes")?.uint64Value
            ?? wire.scalar("monthly_tx_bytes")?.uint64Value
        let monthlyTime = wire.scalar("flux_monthly_time")?.uint64Value
            ?? wire.scalar("monthly_time")?.uint64Value

        let hasValidRawBytes: Bool
        let rawTotalBytes: UInt64
        if let rx = rxMonthly, let tx = txMonthly {
            hasValidRawBytes = true
            rawTotalBytes = rx &+ tx
        } else {
            hasValidRawBytes = false
            rawTotalBytes = 0
        }

        let unreadLegacy = wire.scalar("sms_unread_num")?.intValue ?? 0
        let unreadDev = wire.scalar("sms_dev_unread_num")?.intValue ?? 0
        let unreadSim = wire.scalar("sms_sim_unread_num")?.intValue ?? 0
        let unreadSms = max(0, max(unreadLegacy, unreadDev + unreadSim))
        let isSmartSwitchOn = wire.string("dual_sim_smart_switch") == "1"
            || wire.string("sim_smart_switch_enabled") == "1"

        // Battery guard (`§3.7`): prevent false `0%` on batteryless USB sticks (F50 Pro / V50 / F50 / F40)
        let batExist = wire.string("battery_exist")
        let isCharging = wire.string("battery_charging") == "1"
        let rawBatPercent = wire.scalar("battery_vol_percent")?.intValue ?? wire.scalar("battery_value")?.intValue
        let isBatteryFamily = (profile.family == .u30 || profile.family == .u30Pro || profile.family == .m3)
        let hasBattery = (batExist == "1") || isCharging || (batExist != "0" && isBatteryFamily && (rawBatPercent ?? 0) > 0)
        let batteryPercent: Int? = {
            guard hasBattery, let val = rawBatPercent, (0...100).contains(val) else { return nil }
            return val
        }()

        // `modem_main_state` fallback (`§3.5`): `mc_modem_main_state` -> `modem_main_state` -> connected `ppp_status`
        let modemState: String = {
            let mc = wire.string("mc_modem_main_state")
            if !mc.isEmpty { return mc }
            let legacy = wire.string("modem_main_state")
            if !legacy.isEmpty { return legacy }
            if isConnected { return "modem_init_complete" }
            return ""
        }()

        let snapshot = OverviewSnapshot(
            deviceTitle: "MiFiBar",
            networkBadge: radio.badge,
            primaryBand: radio.primaryBand,
            isConnected: isConnected,
            pppStatusText: pppText,
            carrierName: carrierName,
            activeSim: activeSim,
            signalBars4: radio.isNoService ? 0 : signalBars4,
            downloadMbps: dlMbps,
            uploadMbps: ulMbps,
            qciSummary: radio.qciSummary,
            cpuTempC: cpuTemp,
            thermalLevel: thermalLevel,
            bandSummary: radio.bandSummary,
            qciLabel: radio.qciLabel,
            compactModulationText: radio.compactModulationText,
            rsrp: radio.rsrp,
            rsrpGrade: radio.rsrpGrade,
            sinr: radio.sinr,
            sinrGrade: radio.sinrGrade,
            rsrq: radio.rsrq,
            rsrqGrade: radio.rsrqGrade,
            modulationSummary: radio.modulationSummary,
            pciText: radio.pciText,
            deviceRawUsedBytes: rawTotalBytes,
            hasValidDeviceRawBytes: hasValidRawBytes,
            unreadSmsCount: unreadSms,
            firmwareVersion: firmwareVersion,
            crVersion: crVersion,
            hardwareVersion: hardwareVersion,
            modelName: effectiveModelName,
            isDualSimSmartSwitchOn: isSmartSwitchOn,
            supportedCards: cards,
            deviceFamily: profile.family,
            deviceDisplayName: profile.displayName,
            simSlotScheme: scheme,
            writeSupportTier: profile.writeSupportTier,
            requiresAuthForRead: profile.requiresAuthForRead,
            isLockedAwaitingReadPassword: false,
            readAuthErrorMessage: nil,
            batteryPercent: batteryPercent,
            isBatteryCharging: batteryPercent != nil ? isCharging : false
        )

        let slotIdForCell = simSlotRaw.isEmpty ? (activeSim?.rawValue ?? "") : simSlotRaw
        let cellIdentity: String? = radio.cellIdentity.map {
            "\(slotIdForCell)|\(radio.badge)|\($0)"
        }

        return ParsedOverviewResult(
            snapshot: snapshot,
            modemMainState: modemState,
            simIccid: wire.string("sim_iccid"),
            rxBytes: rxMonthly,
            txBytes: txMonthly,
            monthlyTimeSeconds: monthlyTime,
            userIpAddr: wire.string("user_ip_addr"),
            rawStations: wire.mergedStations(),
            radioCellIdentity: cellIdentity,
            loginfo: wire.string("loginfo")
        )
    }

    // MARK: - Radio & Signal Classification

    private struct RadioMetrics {
        var badge: String
        var primaryBand: String?
        var cellIdentity: String?
        var isNoService: Bool
        var bandSummary: String
        var qciLabel: String?
        var compactModulationText: String?
        var rsrp: Double?
        var rsrpGrade: SignalGrade?
        var sinr: Double?
        var sinrGrade: SignalGrade?
        var rsrq: Double?
        var rsrqGrade: SignalGrade?
        var modulationSummary: String
        var pciText: String
        var qciSummary: String
    }

    private static let noServiceSet: Set<String> = [
        "", "no_service", "no service", "limited_service", "limited service", "limited_service_sa", "noservice"
    ]
    private static let saSet: Set<String> = ["5G", "SA", "NR5G-SA", "5G-SA", "NR5G", "NR"]
    private static let nsaSet: Set<String> = ["ENDC", "NR5G-NSA", "5G-NSA", "NSA"]
    // Note: ZTE `network_info.js` places "LTE-NSA" in 4G array (`Nr_*` are empty when idle on LTE anchor!)
    private static let lteSet: Set<String> = ["LTE", "LTE_CA", "LTE_A", "LTE-NSA", "EHRPD", "4G", "FDD-LTE", "TDD-LTE", "LTE+"]
    private static let inactiveCaStatusSet: Set<String> = ["0", "off", "deactivated", "ca_deactivated", "false", "inactive"]

    private static func parseRadioMetrics(wire: OverviewWirePayload, isMU3356FastPath: Bool) -> RadioMetrics {
        let rawType = wire.string("network_type")
        let lowerType = rawType.lowercased()
        let upperType = rawType.uppercased()

        if noServiceSet.contains(lowerType) {
            return RadioMetrics(
                badge: "无服务",
                primaryBand: nil,
                cellIdentity: nil,
                isNoService: true,
                bandSummary: "—",
                qciLabel: nil,
                compactModulationText: nil,
                rsrp: nil, rsrpGrade: nil,
                sinr: nil, sinrGrade: nil,
                rsrq: nil, rsrqGrade: nil,
                modulationSummary: "调制 —",
                pciText: "PCI —",
                qciSummary: "—"
            )
        }

        let dlAmbrKbps = wire.scalar("dl_ambr")?.uint64Value
            ?? (isMU3356FastPath ? nil : wire.scalar("ppp_dl_ambr")?.uint64Value)
            ?? 0
        let ulAmbrKbps = wire.scalar("ul_ambr")?.uint64Value
            ?? (isMU3356FastPath ? nil : wire.scalar("ppp_ul_ambr")?.uint64Value)
            ?? 0

        if saSet.contains(upperType) || nsaSet.contains(upperType) {
            let wanBandRaw = cleanMetricToken(wire.string("wan_active_band"))
            let lteCaRaw: String = {
                let primary = wire.string("Lte_ca_status")
                if !primary.isEmpty || isMU3356FastPath { return primary }
                return wire.string("wan_lte_ca")
            }()
            let isNSA: Bool = {
                if nsaSet.contains(upperType) { return true }
                if isMU3356FastPath { return false }
                if upperType == "SA" || upperType == "NR5G-SA" || upperType == "5G-SA" { return false }
                // Non-MU3356 conservative 5G split (`§3.8`): only classify generic `"5G"` as `"5G NSA"`
                // when `Lte_ca_status` / `wan_lte_ca` is genuinely active (excluding `"0"`/`"off"`/`"deactivated"`/`"false"`/`"inactive"`)
                // or `wan_active_band` explicitly signals ENDC/NSA (never misclassify 5G SA due to stale residual `lte_rsrp`).
                let lteCa = cleanMetricToken(lteCaRaw)
                let isLteCaActive = !lteCa.isEmpty && !inactiveCaStatusSet.contains(lteCa.lowercased())
                let upperWanBand = wanBandRaw.uppercased()
                return isLteCaActive || upperWanBand.contains("ENDC") || upperWanBand.contains("NSA")
            }()
            let badge = isNSA ? "5G NSA" : "5G SA"

            let rawNrBand: String = {
                let primary = cleanMetricToken(wire.string("Nr_bands"))
                if !primary.isEmpty || isMU3356FastPath { return primary }
                let cellInfoBand = cleanMetricToken(wire.string("network_Z5g_CELLINFO_band"))
                if !cellInfoBand.isEmpty { return cellInfoBand }
                return cleanMetricToken(wire.string("nr5g_action_band"))
            }()
            let nrFcn: String = {
                let primary = cleanArfcnToken(wire.string("Nr_fcn"))
                if !primary.isEmpty || isMU3356FastPath { return primary }
                return cleanArfcnToken(wire.string("network_Z5g_dlEarfcn"))
            }()
            let nrCellId: String = {
                let primary = cleanCellIdToken(wire.string("Nr_cell_id"))
                if !primary.isEmpty || isMU3356FastPath { return primary }
                return cleanCellIdToken(wire.string("network_Z5g_CELL_ID"))
            }()
            let primaryNrBand: String = {
                if let explicit = normalizeBandToken(rawNrBand, prefix: "N") {
                    return explicit
                }
                if !isMU3356FastPath, let fromWan = extractNrBandFromWanActiveBand(wanBandRaw) {
                    return fromWan
                }
                if let fcnInt = Int(nrFcn), let inferred = inferNrBandFromArfcn(fcnInt) {
                    return inferred
                }
                return ""
            }()

            let rawLteBand: String = {
                let primary = cleanMetricToken(wire.string("Lte_bands"))
                if !primary.isEmpty || isMU3356FastPath { return primary }
                return cleanMetricToken(wire.string("network_lte_ca_pcell_band"))
            }()
            let lteFcn = cleanArfcnToken(wire.string("Lte_fcn"))
            let lteCellId = cleanCellIdToken(wire.string("Lte_cell_id"))
            let primaryLteBand: String = {
                if let explicit = normalizeBandToken(rawLteBand, prefix: "B") {
                    return explicit
                }
                if !isMU3356FastPath, isNSA, let fromWan = extractLteBandFromWanActiveBand(wanBandRaw) {
                    return fromWan
                }
                if isNSA, let earfcnInt = Int(lteFcn), let inferred = inferLteBandFromEarfcn(earfcnInt) {
                    return inferred
                }
                return ""
            }()

            var nrScells = parseSecondaryCaBands(
                rawBands: wire.string("Nr_s_cell_bands"),
                caStatus: wire.string("Nr_ca_status"),
                prefix: "N"
            )
            if nrScells.isEmpty && !isMU3356FastPath {
                nrScells = parseMultiCaScellInfoBands(wire.string("nr_multi_ca_scell_info"), prefix: "N")
            }
            let lteScells: [String] = {
                guard isNSA else { return [] }
                let direct = parseSecondaryCaBands(
                    rawBands: wire.string("Lte_s_cell_bands"),
                    caStatus: lteCaRaw,
                    prefix: "B"
                )
                if !direct.isEmpty || isMU3356FastPath { return direct }
                return parseMultiCaScellInfoBands(wire.string("lte_multi_ca_scell_info"), prefix: "B")
            }()

            let nrBwKhz: Double? = {
                if let direct = wire.scalar("Nr_band_widths")?.doubleValue, direct > 0 {
                    return direct
                }
                guard !isMU3356FastPath else { return nil }
                if isNSA {
                    return parseBandwidthKhz(wire.string("nr5g_nsa_bandwidth"))
                        ?? parseBandwidthKhz(wire.string("bandwidth"))
                }
                return parseBandwidthKhz(wire.string("bandwidth"))
                    ?? parseBandwidthKhz(wire.string("nr5g_nsa_bandwidth"))
            }()
            let lteBwKhz: Double? = {
                if let direct = wire.scalar("Lte_bands_widths")?.doubleValue ?? wire.scalar("Lte_band_widths")?.doubleValue, direct > 0 {
                    return direct
                }
                guard !isMU3356FastPath else { return nil }
                return parseBandwidthKhz(wire.string("bandwidth"))
            }()
            let bandLabel: String
            if isNSA, !primaryLteBand.isEmpty, !primaryNrBand.isEmpty {
                let combo = ([primaryLteBand] + lteScells + [primaryNrBand] + nrScells).joined(separator: "+")
                bandLabel = formatBandAndBw(band: combo, bwKhz: nrBwKhz)
            } else if !primaryNrBand.isEmpty {
                let combo = ([primaryNrBand] + nrScells).joined(separator: "+")
                bandLabel = formatBandAndBw(band: combo, bwKhz: nrBwKhz)
            } else if isNSA, !primaryLteBand.isEmpty {
                let combo = ([primaryLteBand] + lteScells).joined(separator: "+")
                bandLabel = formatBandAndBw(band: combo, bwKhz: lteBwKhz)
            } else {
                bandLabel = "—"
            }

            let primaryForPill: String? = {
                if !primaryNrBand.isEmpty { return primaryNrBand }
                if isNSA && !primaryLteBand.isEmpty { return primaryLteBand }
                return nil
            }()

            let hasValidNrCell = !primaryNrBand.isEmpty || !nrCellId.isEmpty
            let useLteAnchorFallback = isNSA && !hasValidNrCell && !primaryLteBand.isEmpty

            // In 5G RRC Idle on F50 Pro, `nr_rsrp` empties to `""` while `Nr_signal_strength` retains live SSB-RSRP.
            // On other ZTE 5G / RedCap units, 5G metrics may be reported under `Z5g_rsrp` / `Z5g_rsrq` / `Z5g_SINR`.
            let nrRsrp: Double? = {
                if let direct = parseRsrp(wire.string("nr_rsrp")) {
                    return direct
                }
                if !isMU3356FastPath,
                   let z5g = parseRsrp(wire.string("Z5g_rsrp")) ?? parseRsrp(wire.string("z5g_rsrp")) {
                    return z5g
                }
                guard hasValidNrCell else { return nil }
                return parseRsrp(wire.string("Nr_signal_strength")) ?? parseRsrp(wire.string("nr_signal_strength"))
            }()
            let rsrp: Double? = nrRsrp ?? (useLteAnchorFallback ? (parseRsrp(wire.string("lte_rsrp")) ?? parseRsrp(wire.string("network_lte_rsrp"))) : nil)

            let directNrRsrq: Double? = {
                if let r = parseRsrq(wire.string("nr_rsrq")) { return r }
                if !isMU3356FastPath {
                    return parseRsrq(wire.string("Z5g_rsrq")) ?? parseRsrq(wire.string("z5g_rsrq"))
                }
                return nil
            }()
            let rsrq: Double? = directNrRsrq ?? (useLteAnchorFallback ? parseRsrq(wire.string("lte_rsrq")) : nil)

            let rawNrSnrStr: String = {
                let s1 = wire.string("Nr_snr")
                if !s1.isEmpty || isMU3356FastPath { return s1 }
                let s2 = wire.string("Z5g_SINR")
                if !s2.isEmpty { return s2 }
                let s3 = wire.string("Z5g_snr")
                if !s3.isEmpty { return s3 }
                let s4 = wire.string("Z5g_sinr")
                if !s4.isEmpty { return s4 }
                return wire.string("z5g_sinr")
            }()
            let nrSinr = parseSinr(rawNrSnrStr, hasValidCarrier: nrRsrp != nil || hasValidNrCell)
            let sinr: Double? = nrSinr ?? {
                guard useLteAnchorFallback else { return nil }
                let lteSnrPrimary = !wire.string("Lte_snr").isEmpty ? wire.string("Lte_snr") : wire.string("lte_snr")
                let lteSnrStr = !lteSnrPrimary.isEmpty ? lteSnrPrimary : wire.string("network_sinr")
                return parseSinr(lteSnrStr, hasValidCarrier: rsrp != nil || !primaryLteBand.isEmpty)
            }()

            let nrPciRaw: String = {
                let p1 = cleanMetricToken(wire.string("Nr_pci"))
                if !p1.isEmpty || isMU3356FastPath { return p1 }
                let p2 = cleanMetricToken(wire.string("Z5g_pci"))
                if !p2.isEmpty { return p2 }
                let hexPci = cleanMetricToken(wire.string("network_Z5g_PCI"))
                if !hexPci.isEmpty, let parsedHex = Int(hexPci, radix: 16) {
                    return String(parsedHex)
                }
                return ""
            }()
            let pci: String = {
                if hasValidNrCell || (!useLteAnchorFallback && !nrPciRaw.isEmpty) {
                    return nrPciRaw
                }
                if !nrPciRaw.isEmpty && nrPciRaw != "0" && nrPciRaw != "-1" && nrPciRaw != "65535" {
                    return nrPciRaw
                }
                guard useLteAnchorFallback else { return nrPciRaw }
                let ltePciRaw = !wire.string("Lte_pci").isEmpty ? wire.string("Lte_pci") : wire.string("lte_pci")
                return cleanMetricToken(ltePciRaw)
            }()
            let nrDlQam: String = {
                let primary = cleanQamToken(wire.string("dl_qam_5g"))
                if !primary.isEmpty || isMU3356FastPath { return primary }
                return cleanQamToken(wire.string("ppp_5g_dl_qam"))
            }()
            let fallback4gDlQam: String = {
                let primary = cleanQamToken(wire.string("dl_qam_4g"))
                if !primary.isEmpty || isMU3356FastPath { return primary }
                return cleanQamToken(wire.string("ppp_4g_dl_qam"))
            }()
            let dlQam = (!nrDlQam.isEmpty || !useLteAnchorFallback) ? nrDlQam : fallback4gDlQam
            let nrUlQam: String = {
                let primary = cleanQamToken(wire.string("ul_qam_5g"))
                if !primary.isEmpty || isMU3356FastPath { return primary }
                return cleanQamToken(wire.string("ppp_5g_ul_qam"))
            }()
            let fallback4gUlQam: String = {
                let primary = cleanQamToken(wire.string("ul_qam_4g"))
                if !primary.isEmpty || isMU3356FastPath { return primary }
                return cleanQamToken(wire.string("ppp_4g_ul_qam"))
            }()
            let ulQam = (!nrUlQam.isEmpty || !useLteAnchorFallback) ? nrUlQam : fallback4gUlQam
            let nrQci: String = {
                let primary = cleanMetricToken(wire.string("qci_5g"))
                if (!primary.isEmpty && primary != "0") || isMU3356FastPath { return primary }
                return cleanMetricToken(wire.string("ppp_qci"))
            }()
            let qci = ((!nrQci.isEmpty && nrQci != "0") || !useLteAnchorFallback) ? nrQci : cleanMetricToken(wire.string("qci_4g"))

            let cellIdKey: String? = {
                if isNSA {
                    let hasAny = !nrCellId.isEmpty || !nrFcn.isEmpty || !lteCellId.isEmpty || !lteFcn.isEmpty || !primaryLteBand.isEmpty
                    guard hasAny else { return nil }
                    return "\(primaryLteBand)|\(lteCellId)|\(lteFcn)|\(nrCellId)|\(nrFcn)"
                }
                guard !nrCellId.isEmpty || !nrFcn.isEmpty else { return nil }
                return "\(nrCellId)|\(nrFcn)"
            }()

            return RadioMetrics(
                badge: badge,
                primaryBand: primaryForPill,
                cellIdentity: cellIdKey,
                isNoService: false,
                bandSummary: bandLabel,
                qciLabel: formatQciLabel(qci),
                compactModulationText: formatCompactModulation(dl: dlQam, ul: ulQam),
                rsrp: rsrp, rsrpGrade: rsrp.map(gradeRsrp),
                sinr: sinr, sinrGrade: sinr.map(gradeSinr),
                rsrq: rsrq, rsrqGrade: rsrq.map(gradeRsrq),
                modulationSummary: formatModulation(dl: dlQam, ul: ulQam),
                pciText: pci.isEmpty ? "PCI —" : "PCI \(pci)",
                qciSummary: formatQciAndAmbr(qci: qci, dlKbps: dlAmbrKbps, ulKbps: ulAmbrKbps)
            )
        }

        if lteSet.contains(upperType) {
            let rawLteBand: String = {
                let primary = cleanMetricToken(wire.string("Lte_bands"))
                if !primary.isEmpty || isMU3356FastPath { return primary }
                let pcell = cleanMetricToken(wire.string("network_lte_ca_pcell_band"))
                if !pcell.isEmpty { return pcell }
                return cleanMetricToken(wire.string("lte_ca_pcell_band"))
            }()
            let wanBandRaw = cleanMetricToken(wire.string("wan_active_band"))
            let lteFcn: String = {
                let primary = cleanArfcnToken(wire.string("Lte_fcn"))
                if !primary.isEmpty || isMU3356FastPath { return primary }
                return cleanArfcnToken(wire.string("network_Z_dl_earfcn"))
            }()
            let lteCellId: String = {
                let primary = cleanCellIdToken(wire.string("Lte_cell_id"))
                if !primary.isEmpty || isMU3356FastPath { return primary }
                return cleanCellIdToken(wire.string("network_cell_id"))
            }()
            let primaryLteBand: String = {
                if let explicit = normalizeBandToken(rawLteBand, prefix: "B") {
                    return explicit
                }
                if !isMU3356FastPath, let fromWan = extractLteBandFromWanActiveBand(wanBandRaw) {
                    return fromWan
                }
                if let earfcnInt = Int(lteFcn), let inferred = inferLteBandFromEarfcn(earfcnInt) {
                    return inferred
                }
                return ""
            }()

            let lteCaStatus = !wire.string("Lte_ca_status").isEmpty ? wire.string("Lte_ca_status") : wire.string("wan_lte_ca")
            var lteScells = parseSecondaryCaBands(
                rawBands: wire.string("Lte_s_cell_bands"),
                caStatus: lteCaStatus,
                prefix: "B"
            )
            if lteScells.isEmpty && !isMU3356FastPath && lteCaStatus.lowercased() == "ca_activated" {
                lteScells = parseMultiCaScellInfoBands(wire.string("lte_multi_ca_scell_info"), prefix: "B")
            }
            let bwRaw: Double? = [
                wire.scalar("Lte_bands_widths")?.doubleValue,
                wire.scalar("Lte_band_widths")?.doubleValue
            ].compactMap { $0 }.first(where: { $0.isFinite && $0 > 0 })
                ?? (isMU3356FastPath ? nil : parseBandwidthKhz(wire.string("bandwidth")))
            let bandLabel: String
            if !primaryLteBand.isEmpty {
                let combo = ([primaryLteBand] + lteScells).joined(separator: "+")
                bandLabel = formatBandAndBw(band: combo, bwKhz: bwRaw)
            } else {
                bandLabel = "—"
            }

            let rsrp = parseRsrp(wire.string("lte_rsrp")) ?? (isMU3356FastPath ? nil : parseRsrp(wire.string("network_lte_rsrp")))
            let rsrq = parseRsrq(wire.string("lte_rsrq"))
            let snrPrimary = !wire.string("Lte_snr").isEmpty ? wire.string("Lte_snr") : wire.string("lte_snr")
            let snrStr = (!snrPrimary.isEmpty || isMU3356FastPath) ? snrPrimary : wire.string("network_sinr")
            let sinr = parseSinr(snrStr, hasValidCarrier: rsrp != nil || !primaryLteBand.isEmpty)

            let pciRaw = !wire.string("Lte_pci").isEmpty ? wire.string("Lte_pci") : wire.string("lte_pci")
            let pci: String = {
                let direct = cleanMetricToken(pciRaw)
                if !direct.isEmpty || isMU3356FastPath { return direct }
                let hexPci = cleanMetricToken(wire.string("network_Z_PCI"))
                if !hexPci.isEmpty, let parsedHex = Int(hexPci, radix: 16) {
                    return String(parsedHex)
                }
                return ""
            }()
            let dlQam: String = {
                let primary = cleanQamToken(wire.string("dl_qam_4g"))
                if !primary.isEmpty || isMU3356FastPath { return primary }
                return cleanQamToken(wire.string("ppp_4g_dl_qam"))
            }()
            let ulQam: String = {
                let primary = cleanQamToken(wire.string("ul_qam_4g"))
                if !primary.isEmpty || isMU3356FastPath { return primary }
                return cleanQamToken(wire.string("ppp_4g_ul_qam"))
            }()
            let qci: String = {
                let primary = cleanMetricToken(wire.string("qci_4g"))
                if (!primary.isEmpty && primary != "0") || isMU3356FastPath { return primary }
                return cleanMetricToken(wire.string("ppp_qci"))
            }()

            let cellIdKey: String? = (!lteCellId.isEmpty || !lteFcn.isEmpty) ? "\(lteCellId)|\(lteFcn)" : nil

            return RadioMetrics(
                badge: "4G LTE",
                primaryBand: primaryLteBand.isEmpty ? nil : primaryLteBand,
                cellIdentity: cellIdKey,
                isNoService: false,
                bandSummary: bandLabel,
                qciLabel: formatQciLabel(qci),
                compactModulationText: formatCompactModulation(dl: dlQam, ul: ulQam),
                rsrp: rsrp, rsrpGrade: rsrp.map(gradeRsrp),
                sinr: sinr, sinrGrade: sinr.map(gradeSinr),
                rsrq: rsrq, rsrqGrade: rsrq.map(gradeRsrq),
                modulationSummary: formatModulation(dl: dlQam, ul: ulQam),
                pciText: pci.isEmpty ? "PCI —" : "PCI \(pci)",
                qciSummary: formatQciAndAmbr(qci: qci, dlKbps: dlAmbrKbps, ulKbps: ulAmbrKbps)
            )
        }

        // 3G / 2G fallback
        return RadioMetrics(
            badge: "3G",
            primaryBand: nil,
            cellIdentity: nil,
            isNoService: false,
            bandSummary: "—",
            qciLabel: nil,
            compactModulationText: nil,
            rsrp: nil, rsrpGrade: nil,
            sinr: nil, sinrGrade: nil,
            rsrq: nil, rsrqGrade: nil,
            modulationSummary: "调制 —",
            pciText: "PCI —",
            qciSummary: formatQciAndAmbr(qci: "", dlKbps: dlAmbrKbps, ulKbps: ulAmbrKbps)
        )
    }

    /// Maps Downlink / TDD 5G NR-ARFCN (`Nr_fcn`) to 3GPP NR band (`N1`, `N78`, etc.) when F50 Pro blanks `Nr_bands` during RRC Idle.
    /// Matches strictly DL/TDD ranges (never FDD UL) and prioritizes F50 Pro / mainland carrier bands (`N41` over `N38`, `N78` before `N77` upper slice).
    public static func inferNrBandFromArfcn(_ arfcn: Int) -> String? {
        guard arfcn > 0 else { return nil }
        switch arfcn {
        case 151_600...160_600: return "N28"
        case 173_800...178_800: return "N5"
        case 185_000...192_000: return "N8"
        case 361_000...376_000: return "N3"
        case 376_001...384_000: return "N39"
        case 402_000...405_000: return "N34"
        case 422_000...434_000: return "N1"
        case 460_000...480_000: return "N40"
        case 499_200...538_000: return "N41"
        case 620_000...653_333: return "N78"
        case 653_334...680_000: return "N77"
        case 693_334...733_333: return "N79"
        default: return nil
        }
    }

    /// Maps Downlink 4G EARFCN (`Lte_fcn`) to LTE band (`B1`, `B3`, etc.). Rejects `<= 0` (`"0"` is ZTE's uninitialized sentinel).
    public static func inferLteBandFromEarfcn(_ earfcn: Int) -> String? {
        guard earfcn > 0 else { return nil }
        switch earfcn {
        case 1...599: return "B1"
        case 1200...1949: return "B3"
        case 2400...2649: return "B5"
        case 2750...3449: return "B7"
        case 3450...3799: return "B8"
        case 9210...9659: return "B28"
        case 36200...36349: return "B34"
        case 37750...38249: return "B38"
        case 38250...38649: return "B39"
        case 38650...39649: return "B40"
        case 39650...41589: return "B41"
        default: return nil
        }
    }

    private static func normalizeBandToken(_ raw: String, prefix: String) -> String? {
        guard let firstSub = raw
            .split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "+" })
            .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { !$0.isEmpty }) else {
            return nil
        }
        var s = cleanMetricToken(firstSub).uppercased()
        guard !s.isEmpty else { return nil }

        let upperPrefix = prefix.uppercased()
        let prefixesToStrip = [
            "FDD-LTE", "TDD-LTE", "FDD_LTE", "TDD_LTE",
            "NR5G-NSA", "NR5G-SA", "NR5G_NSA", "NR5G_SA", "NR5G",
            "LTE-NSA", "LTE_CA", "LTE_A", "LTE",
            "5G-NSA", "5G-SA", "5G_NSA", "5G_SA", "5G", "4G",
            "NR", "BAND", upperPrefix
        ]
        var madeProgress = true
        while madeProgress {
            madeProgress = false
            s = s.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "_:")))
            for p in prefixesToStrip where !p.isEmpty && s.hasPrefix(p) {
                s = String(s.dropFirst(p.count))
                madeProgress = true
                break
            }
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.hasPrefix("-") else { return nil }

        if let firstWord = s.split(whereSeparator: { $0.isWhitespace || $0 == "(" || $0 == "/" }).first {
            s = String(firstWord)
        }
        guard !s.isEmpty,
              s.allSatisfy({ $0.isASCII && $0.isNumber }),
              let bandNum = Int(s),
              (1...299).contains(bandNum),
              bandNum != 255 else {
            return nil
        }
        return "\(upperPrefix)\(bandNum)"
    }

    private static func parseSecondaryCaBands(rawBands: String, caStatus: String, prefix: String) -> [String] {
        let status = cleanMetricToken(caStatus).lowercased()
        let isCaActive = (status == "on" || status == "1" || status == "ca_activated" || status == "activated")
        guard isCaActive else { return [] }
        let parts = rawBands.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "+" })
        return parts.compactMap { normalizeBandToken(String($0), prefix: prefix) }
    }

    /// Parses ZTE `nr_multi_ca_scell_info` / `lte_multi_ca_scell_info` (`index,pci,state,band,dl_arfcn,dl_bw,...;`).
    private static func parseMultiCaScellInfoBands(_ raw: String, prefix: String) -> [String] {
        let cleaned = cleanMetricToken(raw)
        guard !cleaned.isEmpty else { return [] }
        var out: [String] = []
        for entry in cleaned.split(separator: ";") {
            let cols = entry.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 4 else { continue }
            let state = cols[2].trimmingCharacters(in: .whitespacesAndNewlines)
            if state == "0" { continue }
            if let norm = normalizeBandToken(cols[3], prefix: prefix) {
                out.append(norm)
            }
        }
        return out
    }

    private static func cleanCellIdToken(_ raw: String) -> String {
        let c = cleanMetricToken(raw)
        let lower = c.lowercased()
        if c.isEmpty || c == "0" || c == "-1" || lower == "ffffffff" || lower == "0xffffffff" {
            return ""
        }
        return c
    }

    private static func cleanArfcnToken(_ raw: String) -> String {
        let c = cleanMetricToken(raw)
        if c.isEmpty || c == "0" || c == "-1" {
            return ""
        }
        return c
    }

    public static func parseRsrp(_ raw: String) -> Double? {
        guard let v = Double(cleanMetricToken(raw)), v >= -150.0, v < 0.0 else { return nil }
        return v
    }

    public static func parseRsrq(_ raw: String) -> Double? {
        guard let v = Double(cleanMetricToken(raw)), v >= -40.0, v < 0.0 else { return nil }
        return v
    }

    /// Note: `0 dB` is a completely valid SINR value (rated `.fair` `一般`). Only reject when empty/non-numeric, out of `-30...60`, or `0` with no valid cell carrier.
    public static func parseSinr(_ raw: String, hasValidCarrier: Bool = true) -> Double? {
        let cleaned = cleanMetricToken(raw)
        guard let v = Double(cleaned), v >= -30.0, v <= 60.0 else { return nil }
        if v == 0.0 && !hasValidCarrier {
            return nil
        }
        return v
    }

    public static func gradeRsrp(_ v: Double) -> SignalGrade {
        if v >= -85.0 { return .excellent }
        if v >= -95.0 { return .good }
        if v >= -105.0 { return .fair }
        return .poor
    }

    public static func gradeSinr(_ v: Double) -> SignalGrade {
        if v >= 20.0 { return .excellent }
        if v >= 10.0 { return .good }
        if v >= 0.0 { return .fair }
        return .poor
    }

    public static func gradeRsrq(_ v: Double) -> SignalGrade {
        if v >= -10.0 { return .excellent }
        if v >= -14.0 { return .good }
        if v >= -18.0 { return .fair }
        return .poor
    }

    public static func mapSignalBarsTo4(_ bars0To5: Int) -> Int {
        switch bars0To5 {
        case ..<1: return 0
        case 1: return 1
        case 2: return 2
        case 3, 4: return 3
        default: return 4
        }
    }

    public static func classifyThermal(_ tempC: Int?) -> ThermalLevel {
        guard let t = tempC else { return .unknown }
        if t < 60 { return .normal }
        if t < 75 { return .warm }
        return .hot
    }

    private static func extractNrBandFromWanActiveBand(_ raw: String) -> String? {
        guard !raw.isEmpty else { return nil }
        let segments = raw.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "+" }).map(String.init)
        for seg in segments {
            let upper = seg.uppercased()
            if upper.contains("NR") || upper.contains("5G") || upper.trimmingCharacters(in: .whitespaces).hasPrefix("N") {
                if let norm = normalizeBandToken(seg, prefix: "N") {
                    return norm
                }
            }
        }
        let upperRaw = raw.uppercased()
        let trimmedRaw = upperRaw.trimmingCharacters(in: .whitespaces)
        if upperRaw.contains("LTE") || upperRaw.contains("4G") || upperRaw.contains("FDD") || upperRaw.contains("TDD") {
            return nil
        }
        if trimmedRaw.hasPrefix("B") && !trimmedRaw.hasPrefix("BAND") {
            return nil
        }
        return normalizeBandToken(raw, prefix: "N")
    }

    private static func extractLteBandFromWanActiveBand(_ raw: String) -> String? {
        guard !raw.isEmpty else { return nil }
        let segments = raw.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "+" }).map(String.init)
        for seg in segments {
            let upper = seg.uppercased()
            if upper.contains("NR") || upper.contains("5G") { continue }
            let trimmed = upper.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("N"), !trimmed.hasPrefix("NONE") { continue }
            if let norm = normalizeBandToken(seg, prefix: "B") {
                return norm
            }
        }
        return nil
    }

    private static func parseValidTemperature(_ raw: String) -> Int? {
        let cleaned = cleanMetricToken(raw)
        guard let t = Int(cleaned), t > -30, t < 130 else { return nil }
        return t
    }

    /// Supports both direct Celsius (`38`) and Linux thermal-zone millidegree Celsius (`42000` -> `42`).
    private static func parseMultiModelTemperature(_ raw: String) -> Int? {
        let cleaned = cleanMetricToken(raw)
        guard !cleaned.isEmpty else { return nil }
        if let t = Int(cleaned) {
            if t > -30 && t < 130 { return t }
            if t >= 1_000 && t < 130_000 { return t / 1_000 }
            return nil
        }
        if let d = Double(cleaned), d.isFinite {
            if d > -30.0 && d < 130.0 { return Int(d.rounded()) }
            if d >= 1_000.0 && d < 130_000.0 { return Int(d / 1_000.0) }
        }
        return nil
    }

    /// Resolves the carrier display name from `network_provider_fullname` and `Operator`.
    /// Maps known Chinese mainland carrier codes/names (including trailing radio-tech suffixes like `5G` / `4G LTE` / `5G-A`)
    /// to standard Chinese names, falling back to `Operator` (matching `MU3353` `/js/util.js`) while leaving other/overseas carriers untouched.
    private static func resolveCarrierName(provider: String, operatorName: String) -> String {
        let providerClean = cleanMetricToken(provider)
        let operatorClean = cleanMetricToken(operatorName)
        if let mapped = mapKnownChineseCarrier(providerClean) {
            return mapped
        }
        if let mapped = mapKnownChineseCarrier(operatorClean) {
            return mapped
        }
        if !providerClean.isEmpty {
            return providerClean
        }
        if !operatorClean.isEmpty {
            return operatorClean
        }
        return "未注册运营商"
    }

    /// Maps ZTE firmware carrier codes/names (`CT` / `CTCC` / `TELECOM` / `CMCC` / `MOBILE` / `CUCC` / `UNICOM` / `CBN` / `BROADNET` / PLMNs)
    /// to standard Chinese carrier display names while leaving other carriers untouched.
    private static func normalizeCarrierName(_ raw: String) -> String {
        let cleaned = cleanMetricToken(raw)
        guard !cleaned.isEmpty else { return "未注册运营商" }
        return mapKnownChineseCarrier(cleaned) ?? cleaned
    }

    private static func mapKnownChineseCarrier(_ raw: String) -> String? {
        let cleaned = cleanMetricToken(raw)
        guard !cleaned.isEmpty else { return nil }

        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-_/·"))
        var tokens = cleaned
            .uppercased()
            .components(separatedBy: separators)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return nil }

        let radioSuffixTokens: Set<String> = [
            "5G", "5G+", "5GA", "4G", "4G+", "3G", "2G",
            "LTE", "LTE+", "NR", "SA", "NSA", "GSM", "WCDMA", "CDMA", "VOLTE"
        ]
        while !tokens.isEmpty {
            if tokens.count >= 2 && tokens[tokens.count - 1] == "A" && tokens[tokens.count - 2].hasSuffix("5G") {
                if tokens[tokens.count - 2] == "5G" {
                    tokens.removeLast(2)
                } else {
                    tokens.removeLast()
                }
            } else if let last = tokens.last, radioSuffixTokens.contains(last) {
                tokens.removeLast()
            } else {
                break
            }
        }
        guard !tokens.isEmpty else { return nil }

        var compact = tokens.joined()
        let attachedRadioSuffixes = ["5GA", "5G+", "5G", "4G+", "4G", "3G", "2G"]
        var strippedAttached = true
        while strippedAttached && !compact.isEmpty {
            strippedAttached = false
            for suffix in attachedRadioSuffixes {
                if compact.count > suffix.count && compact.hasSuffix(suffix) {
                    compact.removeLast(suffix.count)
                    strippedAttached = true
                    break
                }
            }
        }

        switch compact {
        case "CT", "CTCC", "CHNCT", "CHNCTCC", "CHNTELECOM", "CHINATELECOM", "TELECOM",
             "中国电信", "中國電信", "46003", "46005", "46011", "46012", "46059":
            return "中国电信"
        case "CM", "CMCC", "CHNCM", "CHNCMCC", "CHNMOBILE", "CHINAMOBILE", "MOBILE",
             "中国移动", "中國移動", "46000", "46002", "46004", "46007", "46008", "46013":
            return "中国移动"
        case "CU", "CUCC", "CHNCU", "CHNCUCC", "CHNUNICOM", "CHINAUNICOM", "UNICOM",
             "中国联通", "中國聯通", "46001", "46006", "46009":
            return "中国联通"
        case "CBN", "CHNCBN", "CHNBROADNET", "CHINABROADNET", "BROADNET",
             "中国广电", "中國廣電", "46015":
            return "中国广电"
        default:
            return nil
        }
    }

    private static func cleanMetricToken(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty || t == "--" || t == "—" || t == "— —" || t == "- -" || t.lowercased() == "none" || t.lowercased() == "null" {
            return ""
        }
        return t
    }

    private static func cleanQamToken(_ raw: String) -> String {
        let t = cleanMetricToken(raw)
        guard !t.isEmpty else { return "" }
        let lower = t.lowercased()
        if t == "0" || t == "-1" || t == "255"
            || lower == "0qam" || lower == "qam0"
            || lower == "invalid" || lower == "unknown" || lower == "n/a" || lower == "na" {
            return ""
        }
        return t
    }

    /// Parses cellular channel bandwidth strings such as `"40"`, `"40MHz"`, `"100 MHz"`, `"1.4MHz"`, or `"40000"` (kHz) into kHz.
    private static func parseBandwidthKhz(_ raw: String) -> Double? {
        let cleaned = cleanMetricToken(raw)
        guard !cleaned.isEmpty else { return nil }
        let lower = cleaned.lowercased().replacingOccurrences(of: " ", with: "")
        if lower.hasSuffix("mhz") {
            let num = String(lower.dropLast(3))
            guard let mhz = Double(num), mhz.isFinite, mhz > 0, mhz <= 400.0 else { return nil }
            return mhz * 1000.0
        }
        if lower.hasSuffix("khz") {
            let num = String(lower.dropLast(3))
            guard let khz = Double(num), khz.isFinite, khz >= 1000.0, khz <= 400_000.0 else { return nil }
            return khz
        }
        guard let val = Double(lower), val.isFinite, val > 0 else { return nil }
        if val <= 400.0 {
            return val * 1000.0
        }
        if val >= 1000.0 && val <= 400_000.0 {
            return val
        }
        return nil
    }

    private static func formatBandAndBw(band: String, bwKhz: Double?) -> String {
        guard let khz = bwKhz, khz > 0 else { return band }
        let mhz = khz / 1000.0
        let mhzStr: String
        if mhz.rounded() == mhz {
            mhzStr = "\(Int(mhz))MHz"
        } else {
            mhzStr = String(format: "%.1fMHz", mhz)
        }
        return "\(band) · \(mhzStr)"
    }

    public static func formatModulationSummary(dl: String, ul: String) -> String {
        formatModulation(dl: dl, ul: ul)
    }

    public static func formatCompactModulationSummary(dl: String, ul: String) -> String? {
        formatCompactModulation(dl: dl, ul: ul)
    }

    private static func formatModulation(dl: String, ul: String) -> String {
        let dlClean = cleanQamToken(dl)
        let ulClean = cleanQamToken(ul)
        if dlClean.isEmpty && ulClean.isEmpty {
            return "调制 —"
        }
        let dlPart = dlClean.isEmpty ? "—" : normalizeQamToken(dlClean)
        let ulPart = ulClean.isEmpty ? "—" : normalizeQamToken(ulClean)
        return "调制 DL \(dlPart) · UL \(ulPart)"
    }

    private static func formatCompactModulation(dl: String, ul: String) -> String? {
        let dlClean = cleanQamToken(dl)
        let ulClean = cleanQamToken(ul)
        if dlClean.isEmpty && ulClean.isEmpty {
            return nil
        }
        let dlShort = dlClean.isEmpty ? "—" : compactModulationOrder(dlClean)
        let ulShort = ulClean.isEmpty ? "—" : compactModulationOrder(ulClean)
        return "\(dlShort) / \(ulShort)"
    }

    private static func compactModulationOrder(_ token: String) -> String {
        var cleaned = token.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("QAM") {
            let suffix = String(cleaned.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            if !suffix.isEmpty, suffix.allSatisfy(\.isNumber) {
                return suffix
            }
        }
        if cleaned.hasSuffix("QAM") {
            let prefix = String(cleaned.dropLast(3)).trimmingCharacters(in: .whitespaces)
            if !prefix.isEmpty, prefix.allSatisfy(\.isNumber) {
                return prefix
            }
        }
        if cleaned == "64" || cleaned == "16" || cleaned == "256" || cleaned == "1024" {
            return cleaned
        }
        cleaned = cleaned.replacingOccurrences(of: " ", with: "")
        return cleaned
    }

    private static func formatQciLabel(_ qci: String) -> String? {
        guard !qci.isEmpty, qci != "0" else { return nil }
        return "QCI \(qci)"
    }

    private static func normalizeQamToken(_ token: String) -> String {
        let upper = token.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if let n = Int(upper), n > 0 {
            return "QAM\(n)"
        }
        if upper.hasSuffix("QAM") {
            let num = String(upper.dropLast(3)).trimmingCharacters(in: .whitespaces)
            if !num.isEmpty, num.allSatisfy(\.isNumber) {
                return "QAM\(num)"
            }
        }
        return upper
    }

    public static func formatAmbrKbps(_ kbps: UInt64) -> String? {
        guard kbps > 0 else { return nil }
        if kbps >= 1_000_000 {
            let g = Double(kbps) / 1_000_000.0
            return g.rounded() == g ? "\(Int(g))G" : String(format: "%.1fG", g)
        }
        if kbps >= 1_000 {
            let m = Double(kbps) / 1_000.0
            return m.rounded() == m ? "\(Int(m))M" : String(format: "%.1fM", m)
        }
        return "\(kbps)K"
    }

    private static func formatQciAndAmbr(qci: String, dlKbps: UInt64, ulKbps: UInt64) -> String {
        var parts: [String] = []
        if !qci.isEmpty && qci != "0" {
            parts.append("QCI \(qci)")
        }
        let dlStr = formatAmbrKbps(dlKbps)
        let ulStr = formatAmbrKbps(ulKbps)
        if dlStr != nil || ulStr != nil {
            let rate = "↓\(dlStr ?? "—") ↑\(ulStr ?? "—")"
            parts.append(rate)
        }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    private static func formatPppStatus(_ raw: String) -> (Bool, String) {
        switch raw {
        case "ipv4_ipv6_connected":
            return (true, "IPv4 / IPv6 已连接")
        case "ppp_connected", "ipv4_connected":
            return (true, "IPv4 已连接")
        case "ipv6_connected":
            return (true, "IPv6 已连接")
        case "ppp_connecting":
            return (false, "正在拨号…")
        default:
            return (false, "未连接")
        }
    }

    // MARK: - Devices & ACL Parsing

    public struct HostNameWireResponse: Decodable {
        public struct Entry: Decodable {
            var hostname: FlexibleScalar?
            var mac: FlexibleScalar?
        }
        var devices: [Entry]?
    }

    public struct AclWireResponse: Decodable, Equatable, Sendable {
        public var aclMode: String
        public var whiteMacList: String
        public var whiteNameList: String
        public var blackMacList: String
        public var blackNameList: String
        public var hasCompleteFields: Bool

        enum CodingKeys: String, CodingKey {
            case AclMode, WhiteMacList, WhiteNameList, BlackMacList, BlackNameList
        }

        public init(
            aclMode: String = "2",
            whiteMacList: String = "",
            whiteNameList: String = "",
            blackMacList: String = "",
            blackNameList: String = "",
            hasCompleteFields: Bool = true
        ) {
            self.aclMode = aclMode
            self.whiteMacList = whiteMacList
            self.whiteNameList = whiteNameList
            self.blackMacList = blackMacList
            self.blackNameList = blackNameList
            self.hasCompleteFields = hasCompleteFields
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let modeScalar = try? c.decode(FlexibleScalar.self, forKey: .AclMode)
            let whiteMacScalar = try? c.decode(FlexibleScalar.self, forKey: .WhiteMacList)
            let whiteNameScalar = try? c.decode(FlexibleScalar.self, forKey: .WhiteNameList)
            let blackMacScalar = try? c.decode(FlexibleScalar.self, forKey: .BlackMacList)
            let blackNameScalar = try? c.decode(FlexibleScalar.self, forKey: .BlackNameList)

            self.aclMode = modeScalar?.trimmed ?? ""
            self.whiteMacList = whiteMacScalar?.stringValue ?? ""
            self.whiteNameList = whiteNameScalar?.stringValue ?? ""
            self.blackMacList = blackMacScalar?.stringValue ?? ""
            self.blackNameList = blackNameScalar?.stringValue ?? ""
            self.hasCompleteFields = [modeScalar, whiteMacScalar, whiteNameScalar, blackMacScalar, blackNameScalar]
                .allSatisfy { $0 != nil && $0?.isNull == false }
        }
    }

    public static func parseHostNameMap(data: Data) -> [String: String] {
        parseHostNameMap(data: data, decoder: JSONDecoder())
    }

    internal static func parseHostNameMap(data: Data, decoder: JSONDecoder) -> [String: String] {
        parseHostNameLookup(data: data, decoder: decoder).lower
    }

    internal static func parseHostNameLookup(
        data: Data,
        decoder: JSONDecoder
    ) -> (exact: [String: String], lower: [String: String]) {
        guard let decoded = try? decoder.decode(HostNameWireResponse.self, from: data),
              let entries = decoded.devices else {
            return ([:], [:])
        }
        var exactMap: [String: String] = [:]
        var lowerMap: [String: String] = [:]
        exactMap.reserveCapacity(entries.count)
        lowerMap.reserveCapacity(entries.count)
        for entry in entries {
            guard let macRaw = entry.mac?.trimmed,
                  let norm = MacAddressHelper.normalize(macRaw) else { continue }
            let name = entry.hostname?.trimmed ?? ""
            if !name.isEmpty {
                let preserved = MacAddressHelper.normalizePreservingCase(macRaw) ?? macRaw
                exactMap[preserved] = name
                exactMap[macRaw] = name
                lowerMap[norm.wireLower] = name
            }
        }
        return (exactMap, lowerMap)
    }

    public static func parseConnectedDevices(
        stations: [RawStationEntry],
        hostNameOverrides: [String: String],
        exactHostNameOverrides: [String: String] = [:],
        userIpAddr: String,
        localIPv4s: Set<String>,
        localMacsLower: Set<String>
    ) -> [ConnectedDevice] {
        var result: [ConnectedDevice] = []
        var seen = Set<String>()

        for st in stations {
            let macRaw = st.mac_addr?.trimmed ?? ""
            guard let norm = MacAddressHelper.normalize(macRaw), !seen.contains(norm.wireLower) else {
                continue
            }
            seen.insert(norm.wireLower)

            let rawWireMac = MacAddressHelper.normalizePreservingCase(macRaw) ?? norm.wireLower
            let ip = st.ip_addr?.trimmed ?? ""
            // Prefer exact-case match from `hostNameList` (matching ZTE Web UI `e.mac == station.mac_addr`)
            // so stale opposite-case entries written by older versions never shadow fresh renames.
            let exactOverride = exactHostNameOverrides[macRaw] ?? exactHostNameOverrides[rawWireMac]
            let overrideName = (exactOverride?.isEmpty == false ? exactOverride : nil) ?? hostNameOverrides[norm.wireLower]
            let stationName = st.hostname?.trimmed ?? ""
            let resolvedName = (overrideName?.isEmpty == false ? overrideName! : (stationName.isEmpty ? norm.displayUpper : stationName))

            let isSelf = localMacsLower.contains(norm.wireLower)
                || (!ip.isEmpty && localIPv4s.contains(ip))
                || (!userIpAddr.isEmpty && ip == userIpAddr)

            result.append(ConnectedDevice(
                id: norm.wireLower,
                displayMac: norm.displayUpper,
                wireMac: norm.wireLower,
                rawWireMac: rawWireMac,
                name: resolvedName,
                ip: ip.isEmpty ? "—" : ip,
                isSelf: isSelf
            ))
        }

        // Put self device at top for instant clarity
        result.sort { a, b in
            if a.isSelf != b.isSelf { return a.isSelf }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        return result
    }

    public static func parseBlacklistEntries(
        acl: AclWireResponse,
        hostNameOverrides: [String: String]
    ) -> [BlockedDevice] {
        guard !acl.blackMacList.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }
        var macParts = acl.blackMacList.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        if macParts.last?.isEmpty == true {
            macParts.removeLast()
        }
        let nameParts = acl.blackNameList.split(separator: ";", omittingEmptySubsequences: false).map(String.init)

        var list: [BlockedDevice] = []
        var seen = Set<String>()
        for (idx, rawMac) in macParts.enumerated() {
            let trimmed = rawMac.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let norm = MacAddressHelper.normalize(trimmed), !seen.contains(norm.wireLower) else {
                continue
            }
            seen.insert(norm.wireLower)
            let rawName = idx < nameParts.count ? nameParts[idx].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            let finalName = hostNameOverrides[norm.wireLower] ?? (rawName.isEmpty ? norm.displayUpper : rawName)
            list.append(BlockedDevice(
                id: norm.wireLower,
                displayMac: norm.displayUpper,
                wireMac: norm.wireLower,
                name: finalName
            ))
        }
        return list
    }

    // MARK: - SMS Parsing

    private struct SmsListWireResponse: Decodable {
        struct WireMsg: Decodable {
            var id: FlexibleScalar?
            var number: FlexibleScalar?
            var content: FlexibleScalar?
            var date: FlexibleScalar?
            var tag: FlexibleScalar?
            var received_all_concat_sms: FlexibleScalar?
        }
        var messages: [WireMsg]?
    }

    private struct SmsCapacityWireResponse: Decodable {
        var sms_nv_total: FlexibleScalar?
        var sms_nv_rev_total: FlexibleScalar?
        var sms_nv_send_total: FlexibleScalar?
        var sms_nv_draftbox_total: FlexibleScalar?
        var sms_sim_total: FlexibleScalar?
        var sms_sim_rev_total: FlexibleScalar?
        var sms_sim_send_total: FlexibleScalar?
        var sms_sim_draftbox_total: FlexibleScalar?
    }

    public static func parseSmsCapacity(data: Data) -> (used: Int, total: Int)? {
        parseSmsCapacity(data: data, decoder: JSONDecoder())
    }

    internal static func parseSmsCapacityDetails(
        data: Data,
        decoder: JSONDecoder
    ) -> (nvUsed: Int, nvTotal: Int, simUsed: Int, simTotal: Int)? {
        guard let wire = try? decoder.decode(SmsCapacityWireResponse.self, from: data) else {
            return nil
        }
        let rawTotal = wire.sms_nv_total?.intValue
        let rawRev = wire.sms_nv_rev_total?.intValue
        let rawSent = wire.sms_nv_send_total?.intValue
        let rawDraft = wire.sms_nv_draftbox_total?.intValue
        guard rawTotal != nil || rawRev != nil || rawSent != nil else {
            return nil
        }
        let nvTotal = (rawTotal ?? 0) > 0 ? rawTotal! : 150
        let nvUsed = max(0, (rawRev ?? 0) + (rawSent ?? 0) + (rawDraft ?? 0))
        let simTotal = max(0, wire.sms_sim_total?.intValue ?? 0)
        let simUsed = max(
            0,
            (wire.sms_sim_rev_total?.intValue ?? 0)
                + (wire.sms_sim_send_total?.intValue ?? 0)
                + (wire.sms_sim_draftbox_total?.intValue ?? 0)
        )
        return (nvUsed, nvTotal, simUsed, simTotal)
    }

    internal static func parseSmsCapacity(data: Data, decoder: JSONDecoder) -> (used: Int, total: Int)? {
        guard let details = parseSmsCapacityDetails(data: data, decoder: decoder) else {
            return nil
        }
        return (details.nvUsed, details.nvTotal)
    }

    public static func parseSmsList(
        data: Data,
        now: Date = Date(),
        redEncryptKey: Data? = nil
    ) -> [SmsItem] {
        parseSmsListWithStatus(data: data, now: now, redEncryptKey: redEncryptKey, decoder: JSONDecoder()).items
    }

    internal static func parseSmsList(
        data: Data,
        now: Date = Date(),
        redEncryptKey: Data? = nil,
        decoder: JSONDecoder
    ) -> [SmsItem] {
        parseSmsListWithStatus(data: data, now: now, redEncryptKey: redEncryptKey, decoder: decoder).items
    }

    private static func decodeHexAsciiPhoneIfApplicable(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4,
              trimmed.count.isMultiple(of: 4),
              trimmed.allSatisfy(\.isHexDigit) else {
            return trimmed
        }
        var units: [UInt16] = []
        units.reserveCapacity(trimmed.count / 4)
        var hasDigit = false
        var idx = trimmed.startIndex
        while idx < trimmed.endIndex {
            let next = trimmed.index(idx, offsetBy: 4)
            guard let u = UInt16(trimmed[idx..<next], radix: 16),
                  (0x0020...0x007E).contains(u) else {
                return trimmed
            }
            if (0x0030...0x0039).contains(u) {
                hasDigit = true
            }
            units.append(u)
            idx = next
        }
        guard hasDigit else { return trimmed }
        return String(decoding: units, as: UTF16.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    internal static func parseSmsListWithStatus(
        data: Data,
        now: Date = Date(),
        redEncryptKey: Data? = nil,
        decoder: JSONDecoder
    ) -> (items: [SmsItem], hadDecryptionFailure: Bool) {
        guard let wire = try? decoder.decode(SmsListWireResponse.self, from: data),
              let rawMsgs = wire.messages else {
            return ([], false)
        }
        var items: [SmsItem] = []
        items.reserveCapacity(rawMsgs.count)
        var seenIds = Set<String>()
        seenIds.reserveCapacity(rawMsgs.count)
        let timeCtx = ZteDateFormatter.DisplayTimeContext(now: now, calendar: .current)
        var hadDecryptFail = false

        for m in rawMsgs {
            // Skip incomplete concatenated SMS fragments
            if m.received_all_concat_sms?.trimmed == "0" {
                continue
            }
            let id = m.id?.trimmed ?? ""
            guard !id.isEmpty, !seenIds.contains(id) else { continue }

            let tag: SmsTag
            if let tagInt = m.tag?.intValue {
                // Filter out router Web UI drafts (`tag == 4`) so they aren't confused with incoming/sent SMS
                if tagInt == SmsTag.draft.rawValue {
                    continue
                }
                tag = SmsTag(rawValue: tagInt) ?? .unknown
            } else {
                tag = .unknown
            }
            seenIds.insert(id)

            let rawContent = m.content?.stringValue ?? ""
            let cleanedContent = rawContent.trimmingCharacters(in: .whitespacesAndNewlines)
            let isPlainUtf16Hex = cleanedContent.count >= 4
                && cleanedContent.count.isMultiple(of: 4)
                && cleanedContent.allSatisfy(\.isHexDigit)

            let body: String
            if isPlainUtf16Hex {
                body = decodeRedDecryptedSmsContent(cleanedContent)
            } else if let key = redEncryptKey, !cleanedContent.isEmpty {
                if let decryptedHex = ZteCrypto.aes256GcmRedDecrypt(cleanedContent, key: key) {
                    body = decodeRedDecryptedSmsContent(decryptedHex)
                } else {
                    hadDecryptFail = true
                    body = decodeSmsContent(rawContent)
                }
            } else {
                body = decodeSmsContent(rawContent)
            }

            let rawDate = m.date?.trimmed ?? ""
            let displayTime = ZteDateFormatter.formatDisplayTime(rawDate, context: timeCtx)

            let rawNumber = m.number?.trimmed ?? ""
            let number: String
            if let key = redEncryptKey, !rawNumber.isEmpty {
                if let decryptedNum = ZteCrypto.aes256GcmRedDecrypt(rawNumber, key: key) {
                    number = decodeHexAsciiPhoneIfApplicable(decryptedNum)
                } else {
                    // 28-byte AES-256-GCM envelope (`12B IV + 16B tag`) encodes to >= 38 Base64 chars (unpadded) / >= 40 (padded);
                    // shorter alphanumeric sender IDs like `"CMCC"` / `"Apple"` are plaintext, not failed ciphertexts.
                    let isLikelyEncryptedB64 = rawNumber.count >= 38
                        && !rawNumber.allSatisfy({ $0.isASCII && ($0.isNumber || "+*#- ".contains($0)) })
                    if isLikelyEncryptedB64 {
                        hadDecryptFail = true
                        number = "未知号码"
                    } else {
                        number = decodeHexAsciiPhoneIfApplicable(rawNumber)
                    }
                }
            } else {
                number = decodeHexAsciiPhoneIfApplicable(rawNumber)
            }

            let otp = OtpExtractor.extractCode(from: body, tag: tag)

            items.append(SmsItem(
                id: id,
                number: number.isEmpty ? "未知号码" : number,
                body: body,
                displayTime: displayTime,
                rawDate: rawDate,
                tag: tag,
                otpCode: otp
            ))
        }

        // Sort newest ID descending
        items.sort { a, b in
            if let ia = Int(a.id), let ib = Int(b.id), ia != ib {
                return ia > ib
            }
            return a.id > b.id
        }
        return (items, hadDecryptFail)
    }

    /// Decodes `MU3353` `RED_ENCRYPT` AES-256-GCM decrypted SMS payload (`service.js` `Ie(d(content))` -> `util.js` `decodeMessage`).
    /// Must decode 4-digit UTF-16 hex code units FIRST because hex strings like `"0041"` ("A") are also valid Base64 of UTF-8 bytes!
    internal static func decodeRedDecryptedSmsContent(_ decrypted: String) -> String {
        let cleaned = decrypted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "" }
        if cleaned.count >= 4 && cleaned.count.isMultiple(of: 4) && cleaned.allSatisfy(\.isHexDigit) {
            var units: [UInt16] = []
            units.reserveCapacity(cleaned.count / 4)
            var idx = cleaned.startIndex
            var allValid = true
            while idx < cleaned.endIndex {
                let next = cleaned.index(idx, offsetBy: 4)
                guard let unit = UInt16(cleaned[idx..<next], radix: 16) else {
                    allValid = false
                    break
                }
                units.append(unit)
                idx = next
            }
            if allValid {
                return String(decoding: units, as: UTF16.self)
            }
        }
        return decodeSmsContent(cleaned)
    }

    public static func decodeSmsContent(_ rawBase64: String) -> String {
        let cleaned = rawBase64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "" }
        if let data = Data(base64Encoded: cleaned, options: [.ignoreUnknownCharacters]),
           let str = String(data: data, encoding: .utf8) {
            return str
        }
        // Padded base64 fallback
        let rem = cleaned.count % 4
        if rem != 0 {
            let padded = cleaned + String(repeating: "=", count: 4 - rem)
            if let data = Data(base64Encoded: padded, options: [.ignoreUnknownCharacters]),
               let str = String(data: data, encoding: .utf8) {
                return str
            }
        }
        if cleaned.count >= 4 && cleaned.count.isMultiple(of: 4) && cleaned.allSatisfy(\.isHexDigit) {
            var units: [UInt16] = []
            units.reserveCapacity(cleaned.count / 4)
            var idx = cleaned.startIndex
            while idx < cleaned.endIndex {
                let next = cleaned.index(idx, offsetBy: 4)
                guard let unit = UInt16(cleaned[idx..<next], radix: 16) else {
                    return rawBase64
                }
                units.append(unit)
                idx = next
            }
            return String(decoding: units, as: UTF16.self)
        }
        return rawBase64
    }

    // MARK: - Recursive Diagnostic Redaction (`§3.10`)

    private static let redactedSubstrings: [String] = [
        "iccid", "imei", "imsi", "msisdn",
        "wan_ip", "ipaddr", "ip_addr", "ipv6", "user_ip",
        "mac", "station_list", "lan_station_list",
        "ssid", "psk", "passphrase", "password", "passwd", "zsidn",
        "web_crt_get", "web_enstr"
    ]

    private static let redactedExactTokens: Set<String> = ["ld", "rd", "ad"]

    private static func shouldRedactDiagnosticKey(_ key: String) -> Bool {
        let lower = key.lowercased()
        if redactedSubstrings.contains(where: { lower.contains($0) }) {
            return true
        }
        if redactedExactTokens.contains(lower) {
            return true
        }
        let tokens = lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        return tokens.contains(where: { redactedExactTokens.contains($0) })
    }

    private static func emptyPlaceholderIfRedactedValueEmpty(_ value: Any) -> Any? {
        if value is NSNull {
            return NSNull()
        }
        if let str = value as? String {
            return str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : nil
        }
        if let arr = value as? [Any], arr.isEmpty {
            return arr
        }
        if let dict = value as? [String: Any], dict.isEmpty {
            return dict
        }
        return nil
    }

    private static func redactJSONNode(_ node: Any) -> Any {
        if let dict = node as? [String: Any] {
            var out: [String: Any] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict {
                if shouldRedactDiagnosticKey(k) {
                    out[k] = emptyPlaceholderIfRedactedValueEmpty(v) ?? "<redacted>"
                } else {
                    out[k] = redactJSONNode(v)
                }
            }
            return out
        }
        if let arr = node as? [Any] {
            return arr.map { redactJSONNode($0) }
        }
        return node
    }

    /// Recursively traverses the entire JSON tree (including `network_information` and nested arrays/objects)
    /// and case-insensitively replaces sensitive identifiers, IPs, MACs, Wi-Fi secrets, and auth nonces with `"<redacted>"`.
    public static func redactDiagnosticPayload(data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              root is [String: Any] || root is [Any] else {
            return nil
        }
        let sanitized = redactJSONNode(root)
        guard JSONSerialization.isValidJSONObject(sanitized),
              let encoded = try? JSONSerialization.data(withJSONObject: sanitized, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: encoded, encoding: .utf8) else {
            return nil
        }
        return text
    }
}
