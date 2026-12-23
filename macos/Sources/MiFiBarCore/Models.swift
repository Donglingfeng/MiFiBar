import Foundation

// MARK: - Appearance & Accent

public enum AppAppearance: String, CaseIterable, Codable, Sendable {
    case system
    case light
    case dark

    public var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
}

public enum PresetAccent: String, CaseIterable, Codable, Sendable {
    case indigo
    case blue
    case teal
    case green
    case orange
    case pink
    case slate

    public var title: String {
        switch self {
        case .indigo: return "靛蓝紫"
        case .blue: return "科技蓝"
        case .teal: return "青绿"
        case .green: return "翡翠绿"
        case .orange: return "暖橙"
        case .pink: return "玫红"
        case .slate: return "石墨灰"
        }
    }

    public var lightHex: String {
        switch self {
        case .indigo: return "#4F46E5"
        case .blue: return "#2563EB"
        case .teal: return "#0D9488"
        case .green: return "#16A34A"
        case .orange: return "#EA580C"
        case .pink: return "#DB2777"
        case .slate: return "#4B5563"
        }
    }

    public var darkHex: String {
        switch self {
        case .indigo: return "#6366F1"
        case .blue: return "#3B82F6"
        case .teal: return "#14B8A6"
        case .green: return "#22C55E"
        case .orange: return "#F97316"
        case .pink: return "#EC4899"
        case .slate: return "#9CA3AF"
        }
    }
}

public enum MainTab: String, CaseIterable, Sendable {
    case overview
    case devices
    case sms
    case sim

    public var title: String {
        switch self {
        case .overview: return "概览"
        case .devices: return "设备"
        case .sms: return "短信"
        case .sim: return "切卡"
        }
    }
}

// MARK: - Domain Enums & Structs

public enum SignalGrade: String, Codable, Equatable, Sendable {
    case excellent = "优秀"
    case good = "良好"
    case fair = "一般"
    case poor = "较差"
}

public enum ThermalLevel: String, Codable, Equatable, Sendable {
    case normal
    case warm
    case hot
    case unknown
}

public enum ZteDeviceFamily: String, CaseIterable, Codable, Equatable, Sendable {
    case f50Pro
    case u30Pro
    case v50
    case u30
    case m3
    case f40RedCap
    case f50
    case genericZte
}

public enum SimSlotScheme: String, CaseIterable, Codable, Equatable, Sendable {
    case f50ProDualPhysicalAndEsim
    case v50SinglePhysicalAndEsim
    case dualSlot01
    case singlePhysical
}

public enum WriteSupportTier: String, CaseIterable, Codable, Equatable, Sendable {
    case verified
    case unverifiedReadOnly
}

public struct ZteDeviceProfile: Equatable, Sendable {
    public var family: ZteDeviceFamily
    public var displayName: String
    public var simSlotScheme: SimSlotScheme
    public var writeSupportTier: WriteSupportTier
    public var requiresAuthForRead: Bool
    public var defaultSupportedCards: [SimCardOption]?
    public var probedModelName: String?
    public var hardwareVersion: String?

    public init(
        family: ZteDeviceFamily,
        displayName: String,
        simSlotScheme: SimSlotScheme,
        writeSupportTier: WriteSupportTier,
        requiresAuthForRead: Bool = false,
        defaultSupportedCards: [SimCardOption]? = nil,
        probedModelName: String? = nil,
        hardwareVersion: String? = nil
    ) {
        self.family = family
        self.displayName = displayName
        self.simSlotScheme = simSlotScheme
        self.writeSupportTier = writeSupportTier
        self.requiresAuthForRead = requiresAuthForRead
        self.defaultSupportedCards = defaultSupportedCards
        self.probedModelName = probedModelName
        self.hardwareVersion = hardwareVersion
    }

    public static let f50ProDefault = ZteDeviceProfile(
        family: .f50Pro,
        displayName: "F50 Pro",
        simSlotScheme: .f50ProDualPhysicalAndEsim,
        writeSupportTier: .verified,
        requiresAuthForRead: false,
        defaultSupportedCards: nil,
        probedModelName: "MU3356",
        hardwareVersion: nil
    )
}

public enum SimCardOption: String, CaseIterable, Identifiable, Codable, Sendable {
    case sim1 = "11"
    case sim2 = "12"
    case esimCM = "0"
    case esimCT = "1"
    case esimCU = "2"

    /// Default 4-slot layout before the first live capability sync from an F50 Pro unit.
    public static let defaultSupportedCards: [SimCardOption] = [.sim1, .sim2, .esimCT, .esimCU]

    public var id: String { rawValue }

    public var shortTitle: String {
        shortTitle(for: .f50ProDualPhysicalAndEsim)
    }

    public var fullTitle: String {
        fullTitle(for: .f50ProDualPhysicalAndEsim)
    }

    public var isBuiltInESIM: Bool {
        isBuiltInESIM(for: .f50ProDualPhysicalAndEsim)
    }

    public func shortTitle(for scheme: SimSlotScheme) -> String {
        switch scheme {
        case .f50ProDualPhysicalAndEsim:
            switch self {
            case .sim1: return "实体 SIM1"
            case .sim2: return "实体 SIM2"
            case .esimCM: return "移动 eSIM"
            case .esimCT: return "电信 eSIM"
            case .esimCU: return "联通 eSIM"
            }
        case .v50SinglePhysicalAndEsim:
            switch self {
            case .sim1: return "外置 SIM"
            case .sim2: return "实体 SIM2"
            case .esimCM: return "移动 eSIM"
            case .esimCT: return "电信 eSIM"
            case .esimCU: return "联通 eSIM"
            }
        case .dualSlot01:
            switch self {
            case .sim1: return "卡槽 1"
            case .sim2: return "卡槽 2"
            case .esimCM: return "移动 eSIM"
            case .esimCT: return "电信 eSIM"
            case .esimCU: return "联通 eSIM"
            }
        case .singlePhysical:
            switch self {
            case .sim1: return "当前 SIM"
            case .sim2: return "实体 SIM2"
            case .esimCM: return "移动 eSIM"
            case .esimCT: return "电信 eSIM"
            case .esimCU: return "联通 eSIM"
            }
        }
    }

    public func fullTitle(for scheme: SimSlotScheme) -> String {
        switch scheme {
        case .f50ProDualPhysicalAndEsim:
            switch self {
            case .sim1: return "实体 SIM1"
            case .sim2: return "实体 SIM2"
            case .esimCM: return "内置移动 eSIM"
            case .esimCT: return "内置电信 eSIM"
            case .esimCU: return "内置联通 eSIM"
            }
        case .v50SinglePhysicalAndEsim:
            switch self {
            case .sim1: return "外置 SIM"
            case .sim2: return "实体 SIM2"
            case .esimCM: return "内置移动 eSIM"
            case .esimCT: return "内置电信 eSIM"
            case .esimCU: return "内置联通 eSIM"
            }
        case .dualSlot01:
            switch self {
            case .sim1: return "卡槽 1"
            case .sim2: return "卡槽 2"
            case .esimCM: return "内置移动 eSIM"
            case .esimCT: return "内置电信 eSIM"
            case .esimCU: return "内置联通 eSIM"
            }
        case .singlePhysical:
            switch self {
            case .sim1: return "当前 SIM"
            case .sim2: return "实体 SIM2"
            case .esimCM: return "内置移动 eSIM"
            case .esimCT: return "内置电信 eSIM"
            case .esimCU: return "内置联通 eSIM"
            }
        }
    }

    public func isBuiltInESIM(for scheme: SimSlotScheme) -> Bool {
        switch scheme {
        case .dualSlot01, .singlePhysical:
            return false
        case .f50ProDualPhysicalAndEsim, .v50SinglePhysicalAndEsim:
            switch self {
            case .sim1, .sim2: return false
            case .esimCM, .esimCT, .esimCU: return true
            }
        }
    }

    /// Maps logical `SimCardOption` to the router wire `sim_slot` value for `SEND_SMS` and `SET_SIM_SLOT`.
    /// Returns `nil` for `.singlePhysical` where `SEND_SMS` must omit `sim_slot` and SIM switching is unsupported.
    public func wireSlotValue(for scheme: SimSlotScheme) -> String? {
        switch scheme {
        case .f50ProDualPhysicalAndEsim, .v50SinglePhysicalAndEsim:
            return rawValue
        case .dualSlot01:
            switch self {
            case .sim1: return "0"
            case .sim2: return "1"
            case .esimCM, .esimCT, .esimCU: return rawValue
            }
        case .singlePhysical:
            return nil
        }
    }

    public static func fromWireSlot(_ raw: String, scheme: SimSlotScheme) -> SimCardOption? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch scheme {
        case .f50ProDualPhysicalAndEsim, .v50SinglePhysicalAndEsim:
            return SimCardOption(rawValue: trimmed)
        case .dualSlot01:
            switch trimmed {
            case "0", "11": return .sim1
            case "1", "12": return .sim2
            default: return nil
            }
        case .singlePhysical:
            return .sim1
        }
    }

    /// Maps `MU3353` (`USE_NEW_NV` / `simcard_active_slot_temp_web` & `SIM_SWITCH_SIMCARD` `card_index`) wire values:
    /// `"0"` = physical SIM1, `"4"` = physical SIM2, `"1"` = Telecom eSIM (CT), `"2"` = Mobile eSIM (CM), `"3"` = Unicom eSIM (CU).
    public static func fromActiveSlotTempWeb(_ raw: String) -> SimCardOption? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "0": return .sim1
        case "4": return .sim2
        case "1": return .esimCT
        case "2": return .esimCM
        case "3": return .esimCU
        default: return nil
        }
    }

    public var activeSlotTempWebCardIndex: String {
        switch self {
        case .sim1: return "0"
        case .sim2: return "4"
        case .esimCT: return "1"
        case .esimCM: return "2"
        case .esimCU: return "3"
        }
    }
}

public struct OverviewSnapshot: Codable, Equatable, Sendable {
    public var deviceTitle: String
    public var networkBadge: String
    public var primaryBand: String?
    public var isConnected: Bool
    public var pppStatusText: String
    public var carrierName: String
    public var activeSim: SimCardOption?
    public var signalBars4: Int
    public var downloadMbps: Double?
    public var uploadMbps: Double?
    public var qciSummary: String
    public var cpuTempC: Int?
    public var thermalLevel: ThermalLevel
    public var bandSummary: String
    public var qciLabel: String?
    public var compactModulationText: String?
    public var rsrp: Double?
    public var rsrpGrade: SignalGrade?
    public var sinr: Double?
    public var sinrGrade: SignalGrade?
    public var rsrq: Double?
    public var rsrqGrade: SignalGrade?
    public var modulationSummary: String
    public var pciText: String
    public var deviceRawUsedBytes: UInt64
    public var hasValidDeviceRawBytes: Bool?
    public var unreadSmsCount: Int
    public var firmwareVersion: String
    public var crVersion: String
    public var hardwareVersion: String
    public var modelName: String
    public var isDualSimSmartSwitchOn: Bool
    public var supportedCards: [SimCardOption]
    public var deviceFamily: ZteDeviceFamily
    public var deviceDisplayName: String
    public var simSlotScheme: SimSlotScheme
    public var writeSupportTier: WriteSupportTier
    public var requiresAuthForRead: Bool
    public var isLockedAwaitingReadPassword: Bool
    public var readAuthErrorMessage: String?
    public var batteryPercent: Int?
    public var isBatteryCharging: Bool

    public var topPillText: String {
        guard networkBadge != "无服务",
              let band = primaryBand?.trimmingCharacters(in: .whitespacesAndNewlines),
              !band.isEmpty else {
            return networkBadge
        }
        return "\(networkBadge) · \(band)"
    }

    enum CodingKeys: String, CodingKey {
        case deviceTitle
        case networkBadge
        case primaryBand
        case isConnected
        case pppStatusText
        case carrierName
        case activeSim
        case signalBars4
        case downloadMbps
        case uploadMbps
        case qciSummary
        case cpuTempC
        case thermalLevel
        case bandSummary
        case qciLabel
        case compactModulationText
        case rsrp
        case rsrpGrade
        case sinr
        case sinrGrade
        case rsrq
        case rsrqGrade
        case modulationSummary
        case pciText
        case deviceRawUsedBytes
        case hasValidDeviceRawBytes
        case unreadSmsCount
        case firmwareVersion
        case crVersion
        case hardwareVersion
        case modelName
        case isDualSimSmartSwitchOn
        case supportedCards
        case deviceFamily
        case deviceDisplayName
        case simSlotScheme
        case writeSupportTier
        case requiresAuthForRead
        case isLockedAwaitingReadPassword
        case readAuthErrorMessage
        case batteryPercent
        case isBatteryCharging
    }

    public init(
        deviceTitle: String = "MiFiBar",
        networkBadge: String = "无服务",
        primaryBand: String? = nil,
        isConnected: Bool = false,
        pppStatusText: String = "未连接",
        carrierName: String = "未知运营商",
        activeSim: SimCardOption? = nil,
        signalBars4: Int = 0,
        downloadMbps: Double? = nil,
        uploadMbps: Double? = nil,
        qciSummary: String = "—",
        cpuTempC: Int? = nil,
        thermalLevel: ThermalLevel = .unknown,
        bandSummary: String = "—",
        qciLabel: String? = nil,
        compactModulationText: String? = nil,
        rsrp: Double? = nil,
        rsrpGrade: SignalGrade? = nil,
        sinr: Double? = nil,
        sinrGrade: SignalGrade? = nil,
        rsrq: Double? = nil,
        rsrqGrade: SignalGrade? = nil,
        modulationSummary: String = "调制 —",
        pciText: String = "PCI —",
        deviceRawUsedBytes: UInt64 = 0,
        hasValidDeviceRawBytes: Bool? = nil,
        unreadSmsCount: Int = 0,
        firmwareVersion: String = "",
        crVersion: String = "",
        hardwareVersion: String = "",
        modelName: String = "",
        isDualSimSmartSwitchOn: Bool = false,
        supportedCards: [SimCardOption] = SimCardOption.defaultSupportedCards,
        deviceFamily: ZteDeviceFamily = .f50Pro,
        deviceDisplayName: String = "F50 Pro",
        simSlotScheme: SimSlotScheme = .f50ProDualPhysicalAndEsim,
        writeSupportTier: WriteSupportTier = .verified,
        requiresAuthForRead: Bool = false,
        isLockedAwaitingReadPassword: Bool = false,
        readAuthErrorMessage: String? = nil,
        batteryPercent: Int? = nil,
        isBatteryCharging: Bool = false
    ) {
        self.deviceTitle = deviceTitle
        self.networkBadge = networkBadge
        self.primaryBand = primaryBand
        self.isConnected = isConnected
        self.pppStatusText = pppStatusText
        self.carrierName = carrierName
        self.activeSim = activeSim
        self.signalBars4 = signalBars4
        self.downloadMbps = downloadMbps
        self.uploadMbps = uploadMbps
        self.qciSummary = qciSummary
        self.cpuTempC = cpuTempC
        self.thermalLevel = thermalLevel
        self.bandSummary = bandSummary
        self.qciLabel = qciLabel
        self.compactModulationText = compactModulationText
        self.rsrp = rsrp
        self.rsrpGrade = rsrpGrade
        self.sinr = sinr
        self.sinrGrade = sinrGrade
        self.rsrq = rsrq
        self.rsrqGrade = rsrqGrade
        self.modulationSummary = modulationSummary
        self.pciText = pciText
        self.deviceRawUsedBytes = deviceRawUsedBytes
        self.hasValidDeviceRawBytes = hasValidDeviceRawBytes
        self.unreadSmsCount = unreadSmsCount
        self.firmwareVersion = firmwareVersion
        self.crVersion = crVersion
        self.hardwareVersion = hardwareVersion
        self.modelName = modelName
        self.isDualSimSmartSwitchOn = isDualSimSmartSwitchOn
        self.supportedCards = supportedCards
        self.deviceFamily = deviceFamily
        self.deviceDisplayName = deviceDisplayName
        self.simSlotScheme = simSlotScheme
        self.writeSupportTier = writeSupportTier
        self.requiresAuthForRead = requiresAuthForRead
        self.isLockedAwaitingReadPassword = isLockedAwaitingReadPassword
        self.readAuthErrorMessage = readAuthErrorMessage
        self.batteryPercent = batteryPercent
        self.isBatteryCharging = isBatteryCharging
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.deviceTitle = try c.decodeIfPresent(String.self, forKey: .deviceTitle) ?? "MiFiBar"
        self.networkBadge = try c.decodeIfPresent(String.self, forKey: .networkBadge) ?? "无服务"
        self.primaryBand = try c.decodeIfPresent(String.self, forKey: .primaryBand)
        self.isConnected = try c.decodeIfPresent(Bool.self, forKey: .isConnected) ?? false
        self.pppStatusText = try c.decodeIfPresent(String.self, forKey: .pppStatusText) ?? "未连接"
        self.carrierName = try c.decodeIfPresent(String.self, forKey: .carrierName) ?? "未知运营商"
        self.activeSim = try c.decodeIfPresent(SimCardOption.self, forKey: .activeSim)
        self.signalBars4 = try c.decodeIfPresent(Int.self, forKey: .signalBars4) ?? 0
        self.downloadMbps = try c.decodeIfPresent(Double.self, forKey: .downloadMbps)
        self.uploadMbps = try c.decodeIfPresent(Double.self, forKey: .uploadMbps)
        self.qciSummary = try c.decodeIfPresent(String.self, forKey: .qciSummary) ?? "—"
        self.cpuTempC = try c.decodeIfPresent(Int.self, forKey: .cpuTempC)
        self.thermalLevel = try c.decodeIfPresent(ThermalLevel.self, forKey: .thermalLevel) ?? .unknown
        self.bandSummary = try c.decodeIfPresent(String.self, forKey: .bandSummary) ?? "—"
        self.qciLabel = try c.decodeIfPresent(String.self, forKey: .qciLabel)
        self.compactModulationText = try c.decodeIfPresent(String.self, forKey: .compactModulationText)
        self.rsrp = try c.decodeIfPresent(Double.self, forKey: .rsrp)
        self.rsrpGrade = try c.decodeIfPresent(SignalGrade.self, forKey: .rsrpGrade)
        self.sinr = try c.decodeIfPresent(Double.self, forKey: .sinr)
        self.sinrGrade = try c.decodeIfPresent(SignalGrade.self, forKey: .sinrGrade)
        self.rsrq = try c.decodeIfPresent(Double.self, forKey: .rsrq)
        self.rsrqGrade = try c.decodeIfPresent(SignalGrade.self, forKey: .rsrqGrade)
        self.modulationSummary = try c.decodeIfPresent(String.self, forKey: .modulationSummary) ?? "调制 —"
        self.pciText = try c.decodeIfPresent(String.self, forKey: .pciText) ?? "PCI —"
        self.deviceRawUsedBytes = try c.decodeIfPresent(UInt64.self, forKey: .deviceRawUsedBytes) ?? 0
        self.hasValidDeviceRawBytes = try c.decodeIfPresent(Bool.self, forKey: .hasValidDeviceRawBytes)
        self.unreadSmsCount = try c.decodeIfPresent(Int.self, forKey: .unreadSmsCount) ?? 0
        self.firmwareVersion = try c.decodeIfPresent(String.self, forKey: .firmwareVersion) ?? ""
        self.crVersion = try c.decodeIfPresent(String.self, forKey: .crVersion) ?? ""
        self.hardwareVersion = try c.decodeIfPresent(String.self, forKey: .hardwareVersion) ?? ""
        self.modelName = try c.decodeIfPresent(String.self, forKey: .modelName) ?? ""
        self.isDualSimSmartSwitchOn = try c.decodeIfPresent(Bool.self, forKey: .isDualSimSmartSwitchOn) ?? false
        self.supportedCards = try c.decodeIfPresent([SimCardOption].self, forKey: .supportedCards) ?? SimCardOption.defaultSupportedCards
        self.deviceFamily = try c.decodeIfPresent(ZteDeviceFamily.self, forKey: .deviceFamily) ?? .f50Pro
        self.deviceDisplayName = try c.decodeIfPresent(String.self, forKey: .deviceDisplayName) ?? "F50 Pro"
        self.simSlotScheme = try c.decodeIfPresent(SimSlotScheme.self, forKey: .simSlotScheme) ?? .f50ProDualPhysicalAndEsim
        self.writeSupportTier = try c.decodeIfPresent(WriteSupportTier.self, forKey: .writeSupportTier) ?? .verified
        self.requiresAuthForRead = try c.decodeIfPresent(Bool.self, forKey: .requiresAuthForRead) ?? false
        self.isLockedAwaitingReadPassword = try c.decodeIfPresent(Bool.self, forKey: .isLockedAwaitingReadPassword) ?? false
        self.readAuthErrorMessage = try c.decodeIfPresent(String.self, forKey: .readAuthErrorMessage)
        self.batteryPercent = try c.decodeIfPresent(Int.self, forKey: .batteryPercent)
        self.isBatteryCharging = try c.decodeIfPresent(Bool.self, forKey: .isBatteryCharging) ?? false
    }
}

public struct ConnectedDevice: Identifiable, Equatable, Sendable {
    public var id: String
    public var displayMac: String
    public var wireMac: String
    public var rawWireMac: String
    public var name: String
    public var ip: String
    public var isSelf: Bool

    public init(
        id: String,
        displayMac: String,
        wireMac: String,
        rawWireMac: String? = nil,
        name: String,
        ip: String,
        isSelf: Bool
    ) {
        self.id = id
        self.displayMac = displayMac
        self.wireMac = wireMac
        self.rawWireMac = rawWireMac ?? wireMac
        self.name = name
        self.ip = ip
        self.isSelf = isSelf
    }
}

public struct BlockedDevice: Identifiable, Equatable, Sendable {
    public var id: String
    public var displayMac: String
    public var wireMac: String
    public var name: String

    public init(id: String, displayMac: String, wireMac: String, name: String) {
        self.id = id
        self.displayMac = displayMac
        self.wireMac = wireMac
        self.name = name
    }
}

public enum SmsTag: Int, Codable, Equatable, Sendable {
    case unknown = -1
    case read = 0
    case unread = 1
    case sent = 2
    case failed = 3
    case draft = 4

    /// Strictly limits bulk cleanup (`清空已读` / `删最早 20 条`) to explicitly recognized non-unread states.
    public var isBatchDeletable: Bool {
        self == .read || self == .sent || self == .failed
    }
}

public struct SmsItem: Identifiable, Equatable, Sendable {
    public var id: String
    public var number: String
    public var body: String
    public var displayTime: String
    public var rawDate: String
    public var tag: SmsTag
    public var otpCode: String?

    public init(
        id: String,
        number: String,
        body: String,
        displayTime: String,
        rawDate: String,
        tag: SmsTag,
        otpCode: String?
    ) {
        self.id = id
        self.number = number
        self.body = body
        self.displayTime = displayTime
        self.rawDate = rawDate
        self.tag = tag
        self.otpCode = otpCode
    }
}

public struct SimTrafficSummary: Equatable, Sendable {
    public var cardLabel: String
    public var usedBytes: UInt64
    public var dailyUsedBytes: UInt64
    public var deviceCounterBytes: UInt64
    public var quotaGB: Double
    public var resetDay: Int
    public var usedGB: Double
    public var dailyUsedGB: Double
    public var deviceCounterGB: Double
    public var remainingGB: Double
    public var progressFraction: Double
    public var isOverQuota: Bool
    public var hasPossibleGap: Bool
    public var lastGapAt: Date?

    public static let bytesPerGiB: Double = 1_073_741_824.0 // 1024^3 bytes

    /// Returns `"本月已用"` when billing cycle aligns with the 1st of the month (`resetDay == 1`),
    /// or `"本账期已用"` for custom billing cycles (`resetDay` `2...28`).
    public var cycleUsedLabel: String {
        resetDay == 1 ? "本月已用" : "本账期已用"
    }

    public func gapNoticeText(now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> String {
        guard let gapAt = lastGapAt else {
            return "检测到随身 Wi-Fi 曾重启，离线期间流量可能漏记"
        }
        let gapComps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: gapAt)
        let nowComps = calendar.dateComponents([.year, .month, .day], from: now)
        let h = gapComps.hour ?? 0
        let m = gapComps.minute ?? 0
        if gapComps.year == nowComps.year,
           gapComps.month == nowComps.month,
           gapComps.day == nowComps.day {
            return String(format: "今日 %02d:%02d 检测到随身 Wi-Fi 重启，离线期间流量可能漏记", h, m)
        }
        let mon = gapComps.month ?? 1
        let d = gapComps.day ?? 1
        return String(format: "%02d-%02d %02d:%02d 检测到随身 Wi-Fi 重启，离线期间流量可能漏记", mon, d, h, m)
    }

    public func gapTooltipText(now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> String {
        "\(gapNoticeText(now: now, calendar: calendar))，点击前往校准"
    }

    public init(
        cardLabel: String,
        usedBytes: UInt64,
        dailyUsedBytes: UInt64 = 0,
        deviceCounterBytes: UInt64,
        quotaGB: Double,
        resetDay: Int,
        hasPossibleGap: Bool = false,
        lastGapAt: Date? = nil
    ) {
        self.cardLabel = cardLabel
        self.usedBytes = usedBytes
        self.dailyUsedBytes = dailyUsedBytes
        self.deviceCounterBytes = deviceCounterBytes
        self.quotaGB = quotaGB.isFinite ? min(1_048_576.0, max(0, quotaGB)) : 0
        self.resetDay = min(28, max(1, resetDay))
        self.hasPossibleGap = hasPossibleGap
        self.lastGapAt = hasPossibleGap ? lastGapAt : nil

        let used = Double(usedBytes) / Self.bytesPerGiB
        let dailyUsed = Double(dailyUsedBytes) / Self.bytesPerGiB
        let devUsed = Double(deviceCounterBytes) / Self.bytesPerGiB
        self.usedGB = used
        self.dailyUsedGB = dailyUsed
        self.deviceCounterGB = devUsed

        if self.quotaGB > 0 {
            self.remainingGB = max(0, self.quotaGB - used)
            self.progressFraction = min(1.0, max(0.0, used / self.quotaGB))
            self.isOverQuota = used > self.quotaGB
        } else {
            self.remainingGB = 0
            self.progressFraction = 0
            self.isOverQuota = false
        }
    }
}

public struct SmsCounterInfo: Equatable, Sendable {
    public var codeUnits: Int
    public var currentCap: Int
    public var parts: Int
    public var maxParts: Int
    public var isOverLimit: Bool

    public init(codeUnits: Int, currentCap: Int, parts: Int, maxParts: Int, isOverLimit: Bool) {
        self.codeUnits = codeUnits
        self.currentCap = currentCap
        self.parts = parts
        self.maxParts = maxParts
        self.isOverLimit = isOverLimit
    }
}

// MARK: - FlexibleScalar & MAC Normalization

public struct FlexibleScalar: Decodable, Equatable, Sendable {
    public let stringValue: String
    public let isNull: Bool

    public init(_ stringValue: String = "", isNull: Bool = false) {
        self.stringValue = stringValue
        self.isNull = isNull
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self.stringValue = ""
            self.isNull = true
        } else if let str = try? container.decode(String.self) {
            self.stringValue = str
            self.isNull = false
        } else if let i64 = try? container.decode(Int64.self) {
            self.stringValue = String(i64)
            self.isNull = false
        } else if let u64 = try? container.decode(UInt64.self) {
            self.stringValue = String(u64)
            self.isNull = false
        } else if let dbl = try? container.decode(Double.self) {
            if let exactI64 = Int64(exactly: dbl) {
                self.stringValue = String(exactI64)
            } else if let exactU64 = UInt64(exactly: dbl) {
                self.stringValue = String(exactU64)
            } else {
                self.stringValue = String(dbl)
            }
            self.isNull = false
        } else if let flag = try? container.decode(Bool.self) {
            self.stringValue = flag ? "1" : "0"
            self.isNull = false
        } else {
            self.stringValue = ""
            self.isNull = true
        }
    }

    public var trimmed: String {
        stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var intValue: Int? {
        Int(trimmed)
    }

    public var uint64Value: UInt64? {
        let t = trimmed
        guard !t.isEmpty else { return nil }
        if let u = UInt64(t) { return u }
        if let d = Double(t), d >= 0, d.isFinite, d < 18_446_744_073_709_551_616.0 {
            return UInt64(d)
        }
        return nil
    }

    public var doubleValue: Double? {
        let t = trimmed
        guard !t.isEmpty else { return nil }
        return Double(t)
    }
}

public enum MacAddressHelper {
    /// Normalizes a colon- or hyphen-separated MAC into zero-padded lowercase ("02:00:5e:10:00:01") and uppercase ("02:00:5E:10:00:01").
    public static func normalize(_ raw: String) -> (wireLower: String, displayUpper: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let sep: Character = trimmed.contains("-") ? "-" : ":"
        let parts = trimmed.split(separator: sep, omittingEmptySubsequences: false)
        guard parts.count == 6 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(6)
        for part in parts {
            guard (1...2).contains(part.count), let b = UInt8(part, radix: 16) else {
                return nil
            }
            bytes.append(b)
        }
        guard !bytes.allSatisfy({ $0 == 0 }) else { return nil }
        let lower = bytes.map { String(format: "%02x", $0) }.joined(separator: ":")
        let upper = bytes.map { String(format: "%02X", $0) }.joined(separator: ":")
        return (lower, upper)
    }

    /// Validates a MAC address and returns colon-separated 2-digit octets while preserving original hex letter casing
    /// (needed for ZTE `EDIT_HOSTNAME`, because Web UI `/js/wifi/station_info.js` compares `hostNameList.mac == station.mac_addr` case-sensitively).
    public static func normalizePreservingCase(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalize(trimmed) != nil else { return nil }
        let sep: Character = trimmed.contains("-") ? "-" : ":"
        let parts = trimmed.split(separator: sep, omittingEmptySubsequences: false)
        guard parts.count == 6 else { return nil }
        return parts.map { part -> String in
            part.count == 1 ? "0\(part)" : String(part)
        }.joined(separator: ":")
    }
}

// MARK: - Wi-Fi & Guest Wi-Fi Models

public enum WifiSecurityMode: String, CaseIterable, Identifiable, Codable, Equatable, Sendable {
    case open = "OPEN"
    case wpa2Psk = "WPA2PSK"
    case wpaWpa2Psk = "WPAPSKWPA2PSK"
    case wpa3Sae = "WPA3PSK"
    case wpa2Wpa3 = "WPA2PSKWPA3PSK"
    case unknown = "UNKNOWN"

    public static var selectableCases: [WifiSecurityMode] {
        [.open, .wpa2Psk, .wpaWpa2Psk, .wpa3Sae, .wpa2Wpa3]
    }

    public var id: String { rawValue }

    public var isSupportedForWrite: Bool {
        self != .unknown
    }

    public var title: String {
        switch self {
        case .open: return "无加密 (OPEN)"
        case .wpa2Psk: return "WPA2-PSK"
        case .wpaWpa2Psk: return "WPA/WPA2-PSK"
        case .wpa3Sae: return "WPA3-SAE"
        case .wpa2Wpa3: return "WPA2/WPA3-SAE"
        case .unknown: return "未知加密模式"
        }
    }

    public var requiresPassword: Bool {
        self != .open && self != .unknown
    }

    public var cipherWireValue: String {
        switch self {
        case .open: return "NONE"
        case .wpaWpa2Psk: return "TKIPCCMP"
        case .wpa2Psk, .wpa3Sae, .wpa2Wpa3, .unknown: return "CCMP"
        }
    }

    public var forcesPmfOn: Bool {
        self == .wpa3Sae || self == .wpa2Wpa3
    }

    public var qrTypeToken: String {
        self == .open ? "nopass" : "WPA"
    }

    public static func fromWire(_ raw: String) -> WifiSecurityMode {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if normalized.isEmpty { return .unknown }
        if let exact = WifiSecurityMode(rawValue: normalized), exact != .unknown {
            return exact
        }
        if normalized == "NONE" { return .open }
        if normalized.contains("WPA3") && normalized.contains("WPA2") { return .wpa2Wpa3 }
        if normalized.contains("WPA3") || normalized.contains("SAE") { return .wpa3Sae }
        if normalized.contains("WPAPSK") && normalized.contains("WPA2") { return .wpaWpa2Psk }
        if normalized.contains("WPA2") || normalized.contains("PSK") { return .wpa2Psk }
        return .unknown
    }
}

public enum GuestWifiActiveTime: String, CaseIterable, Identifiable, Codable, Equatable, Sendable {
    case unlimited = "0"
    case hours2 = "2"
    case hours4 = "4"
    case hours8 = "8"
    case hours12 = "12"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .unlimited: return "永久"
        case .hours2: return "2 小时"
        case .hours4: return "4 小时"
        case .hours8: return "8 小时"
        case .hours12: return "12 小时"
        }
    }

    public static func fromWire(_ raw: String) -> GuestWifiActiveTime {
        GuestWifiActiveTime(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines)) ?? .unlimited
    }
}

public struct WifiBandConfig: Codable, Equatable, Sendable, Identifiable {
    public var chipIndex: Int
    public var accessPointIndex: Int
    public var enabled: Bool
    public var ssid: String
    public var securityMode: WifiSecurityMode
    public var password: String
    public var broadcastEnabled: Bool
    public var apIsolate: Bool
    public var pmfEnabled: Bool
    public var maxStations: Int
    public var mainMaxStations: Int
    public var connectedCount: Int
    public var qrImageShow: Bool

    public var id: String { "\(chipIndex)-\(accessPointIndex)" }
    public var isGuest: Bool { accessPointIndex == 1 }
    public var bandTitle: String { chipIndex == 1 ? "5 GHz" : "2.4 GHz" }

    public init(
        chipIndex: Int,
        accessPointIndex: Int,
        enabled: Bool,
        ssid: String,
        securityMode: WifiSecurityMode,
        password: String,
        broadcastEnabled: Bool = true,
        apIsolate: Bool = false,
        pmfEnabled: Bool = false,
        maxStations: Int = 8,
        mainMaxStations: Int = 8,
        connectedCount: Int = 0,
        qrImageShow: Bool = true
    ) {
        self.chipIndex = chipIndex
        self.accessPointIndex = accessPointIndex
        self.enabled = enabled
        self.ssid = ssid
        self.securityMode = securityMode
        self.password = password
        self.broadcastEnabled = broadcastEnabled
        self.apIsolate = apIsolate
        self.pmfEnabled = pmfEnabled
        self.maxStations = max(1, maxStations)
        self.mainMaxStations = max(0, mainMaxStations)
        self.connectedCount = max(0, connectedCount)
        self.qrImageShow = qrImageShow
    }
}

public struct WifiSettingsSnapshot: Codable, Equatable, Sendable {
    public var wifiModuleEnabled: Bool
    public var bandSteeringEnabled: Bool
    public var activeChipMode: String
    public var guestEnabled: Bool
    public var allowGuestAdminAccess: Bool
    public var guestActiveTime: GuestWifiActiveTime
    public var guestRemainingSeconds: Int
    public var maxTotalStations: Int
    public var main24g: WifiBandConfig?
    public var main5g: WifiBandConfig?
    public var guest24g: WifiBandConfig?
    public var guest5g: WifiBandConfig?
    public var usesLegacyApi: Bool

    public init(
        wifiModuleEnabled: Bool,
        bandSteeringEnabled: Bool,
        activeChipMode: String,
        guestEnabled: Bool,
        allowGuestAdminAccess: Bool,
        guestActiveTime: GuestWifiActiveTime,
        guestRemainingSeconds: Int,
        maxTotalStations: Int = 16,
        main24g: WifiBandConfig? = nil,
        main5g: WifiBandConfig? = nil,
        guest24g: WifiBandConfig? = nil,
        guest5g: WifiBandConfig? = nil,
        usesLegacyApi: Bool = false
    ) {
        self.wifiModuleEnabled = wifiModuleEnabled
        self.bandSteeringEnabled = bandSteeringEnabled
        self.activeChipMode = activeChipMode
        self.guestEnabled = guestEnabled
        self.allowGuestAdminAccess = allowGuestAdminAccess
        self.guestActiveTime = guestActiveTime
        self.guestRemainingSeconds = max(0, guestRemainingSeconds)
        self.maxTotalStations = max(1, maxTotalStations)
        self.main24g = main24g
        self.main5g = main5g
        self.guest24g = guest24g
        self.guest5g = guest5g
        self.usesLegacyApi = usesLegacyApi
    }

    public var supports5g: Bool {
        main5g != nil || guest5g != nil
    }

    public var hasGuest24g: Bool {
        guard let g = guest24g else { return false }
        if activeChipMode == "chip2" { return false }
        return g.enabled || guestEnabled
    }

    public var hasGuest5g: Bool {
        guard !bandSteeringEnabled, let g = guest5g else { return false }
        if activeChipMode == "chip1" { return false }
        return g.enabled || guestEnabled
    }

    public var guestConnectedTotal: Int {
        if bandSteeringEnabled {
            return (guest24g?.connectedCount ?? 0) + (guest5g?.connectedCount ?? 0)
        }
        var total = 0
        if activeChipMode != "chip2", let g24 = guest24g { total += g24.connectedCount }
        if activeChipMode != "chip1", let g5 = guest5g { total += g5.connectedCount }
        return total
    }

    public var primaryGuestBand: WifiBandConfig? {
        if activeChipMode == "chip2" {
            return guest5g ?? guest24g
        }
        return guest24g ?? guest5g
    }

    public var primaryMainBand: WifiBandConfig? {
        if activeChipMode == "chip2" {
            return main5g ?? main24g
        }
        return main24g ?? main5g
    }
}

// MARK: - Mobile Network, Band Lock & SIM PIN Models

public enum NetworkBearerMode: String, CaseIterable, Identifiable, Codable, Equatable, Sendable {
    case auto4G5G = "4G_AND_5G"
    case nsa5G = "LTE_AND_5G"
    case only5G = "Only_5G"
    case only4G = "Only_LTE"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto4G5G: return "5G / 4G 自动"
        case .nsa5G: return "5G NSA 优先"
        case .only5G: return "仅 5G SA"
        case .only4G: return "仅 4G LTE"
        }
    }

    public static func fromWire(_ raw: String) -> NetworkBearerMode {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = NetworkBearerMode(rawValue: trimmed) { return exact }
        let lower = trimmed.lowercased()
        if lower == "only_5g" || lower == "nr_5g" { return .only5G }
        if lower == "only_lte" || lower == "4g_only" { return .only4G }
        if lower == "lte_and_5g" || lower == "nsa" { return .nsa5G }
        return .auto4G5G
    }
}

public struct MobileNetworkSettings: Codable, Equatable, Sendable {
    public var isDataConnected: Bool
    public var pppStatus: String
    public var autoDial: Bool
    public var allowRoaming: Bool
    public var bearerMode: NetworkBearerMode
    public var dualSimSmartSwitchEnabled: Bool

    public init(
        isDataConnected: Bool,
        pppStatus: String,
        autoDial: Bool,
        allowRoaming: Bool,
        bearerMode: NetworkBearerMode,
        dualSimSmartSwitchEnabled: Bool
    ) {
        self.isDataConnected = isDataConnected
        self.pppStatus = pppStatus
        self.autoDial = autoDial
        self.allowRoaming = allowRoaming
        self.bearerMode = bearerMode
        self.dualSimSmartSwitchEnabled = dualSimSmartSwitchEnabled
    }
}

public struct BandLockSettings: Codable, Equatable, Sendable {
    public static let default5GBands: [Int] = [1, 3, 5, 8, 28, 41, 78]
    public static let default4GBands: [Int] = [1, 3, 5, 8, 34, 39, 40, 41]

    public var supported5GBands: [Int]
    public var locked5GBands: Set<Int>
    public var supported4GBands: [Int]
    public var locked4GBands: Set<Int>

    public init(
        supported5GBands: [Int] = BandLockSettings.default5GBands,
        locked5GBands: Set<Int> = [],
        supported4GBands: [Int] = BandLockSettings.default4GBands,
        locked4GBands: Set<Int> = []
    ) {
        self.supported5GBands = supported5GBands.isEmpty ? Self.default5GBands : supported5GBands
        self.locked5GBands = locked5GBands
        self.supported4GBands = supported4GBands.isEmpty ? Self.default4GBands : supported4GBands
        self.locked4GBands = locked4GBands
    }

    /// Encodes selected 4G LTE band numbers (1...64) into ZTE `lte_band_ext_1_64` hex bitmask (`"0x..."`).
    public static func encodeLteBandMask1To64(_ bands: Set<Int>) -> String {
        var mask: UInt64 = 0
        for b in bands where (1...64).contains(b) {
            mask |= (UInt64(1) << UInt64(b - 1))
        }
        return String(format: "0x%016llx", mask)
    }

    public static func encodeNr5gBandList(_ bands: Set<Int>) -> String {
        let sorted = bands.filter { $0 > 0 }.sorted()
        return sorted.isEmpty ? "0" : sorted.map(String.init).joined(separator: ",")
    }
}

public struct SimPinStatus: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var remainingPinAttempts: Int
    public var remainingPukAttempts: Int

    public init(isEnabled: Bool, remainingPinAttempts: Int, remainingPukAttempts: Int) {
        self.isEnabled = isEnabled
        self.remainingPinAttempts = max(0, remainingPinAttempts)
        self.remainingPukAttempts = max(0, remainingPukAttempts)
    }
}

// MARK: - Wi-Fi Advanced, WPS, NFC Models

public struct WifiChipAdvancedConfig: Codable, Equatable, Sendable, Identifiable {
    public var chipIndex: Int
    public var wirelessMode: String
    public var countryCode: String
    public var channel: String
    public var bandWidth: String
    public var wifi5Compatible: Bool

    public var id: Int { chipIndex }
    public var bandTitle: String { chipIndex == 1 ? "5 GHz" : "2.4 GHz" }

    public init(
        chipIndex: Int,
        wirelessMode: String = "0",
        countryCode: String = "CN",
        channel: String = "0",
        bandWidth: String = "0",
        wifi5Compatible: Bool = false
    ) {
        self.chipIndex = chipIndex
        self.wirelessMode = wirelessMode
        self.countryCode = countryCode
        self.channel = channel
        self.bandWidth = bandWidth
        self.wifi5Compatible = wifi5Compatible
    }
}

public enum WifiSleepDuration: String, CaseIterable, Identifiable, Codable, Equatable, Sendable {
    case never = "-1"
    case min5 = "5"
    case min10 = "10"
    case min20 = "20"
    case min30 = "30"
    case min60 = "60"
    case min120 = "120"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .never: return "永不休眠"
        case .min5: return "5 分钟"
        case .min10: return "10 分钟"
        case .min20: return "20 分钟"
        case .min30: return "30 分钟"
        case .min60: return "60 分钟"
        case .min120: return "120 分钟"
        }
    }

    public static func fromWire(_ raw: String) -> WifiSleepDuration {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "0" || trimmed == "-1" || trimmed.isEmpty { return .never }
        return WifiSleepDuration(rawValue: trimmed) ?? .never
    }
}

public enum WifiCoverageLevel: String, CaseIterable, Identifiable, Codable, Equatable, Sendable {
    case short = "short_mode"
    case medium = "medium_mode"
    case long = "long_mode"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .short: return "省电（近距离）"
        case .medium: return "标准（平衡）"
        case .long: return "穿墙（远距离）"
        }
    }

    public static func fromWire(_ raw: String) -> WifiCoverageLevel {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.contains("short") || lower == "0" { return .short }
        if lower.contains("medium") || lower == "1" { return .medium }
        return .long
    }
}

public enum NfcTargetAp: String, CaseIterable, Identifiable, Codable, Equatable, Sendable {
    case main24g = "1"
    case main5g = "2"
    case guest24g = "3"
    case guest5g = "4"

    public var id: String { rawValue }

    public func title(bandSteering: Bool) -> String {
        if bandSteering {
            return (self == .guest24g || self == .guest5g) ? "客人 Wi-Fi" : "主 Wi-Fi"
        }
        switch self {
        case .main24g: return "主 Wi-Fi (2.4 GHz)"
        case .main5g: return "主 Wi-Fi (5 GHz)"
        case .guest24g: return "客人 Wi-Fi (2.4 GHz)"
        case .guest5g: return "客人 Wi-Fi (5 GHz)"
        }
    }

    public static func fromWire(_ raw: String) -> NfcTargetAp {
        NfcTargetAp(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines)) ?? .main24g
    }
}

public struct WifiAdvancedSnapshot: Codable, Equatable, Sendable {
    public var wifiModuleEnabled: Bool
    public var bandSteeringEnabled: Bool
    public var activeChipMode: String
    public var apMultiIsolation: Bool
    public var chip24g: WifiChipAdvancedConfig?
    public var chip5g: WifiChipAdvancedConfig?
    public var sleepDuration: WifiSleepDuration
    public var coverageRaw: String
    public var coverage: WifiCoverageLevel
    public var wpsActive24g: Bool
    public var wpsActive5g: Bool
    public var nfcEnabled: Bool
    public var nfcTarget: NfcTargetAp

    public init(
        wifiModuleEnabled: Bool = true,
        bandSteeringEnabled: Bool = false,
        activeChipMode: String = "chip1_2",
        apMultiIsolation: Bool = false,
        chip24g: WifiChipAdvancedConfig? = nil,
        chip5g: WifiChipAdvancedConfig? = nil,
        sleepDuration: WifiSleepDuration = .never,
        coverageRaw: String = "long_mode",
        coverage: WifiCoverageLevel = .long,
        wpsActive24g: Bool = false,
        wpsActive5g: Bool = false,
        nfcEnabled: Bool = false,
        nfcTarget: NfcTargetAp = .main24g
    ) {
        self.wifiModuleEnabled = wifiModuleEnabled
        self.bandSteeringEnabled = bandSteeringEnabled
        self.activeChipMode = activeChipMode
        self.apMultiIsolation = apMultiIsolation
        self.chip24g = chip24g
        self.chip5g = chip5g
        self.sleepDuration = sleepDuration
        self.coverageRaw = coverageRaw
        self.coverage = coverage
        self.wpsActive24g = wpsActive24g
        self.wpsActive5g = wpsActive5g
        self.nfcEnabled = nfcEnabled
        self.nfcTarget = nfcTarget
    }
}

// MARK: - Device Speed Limit & Static IP Models

public struct DeviceSpeedLimitRule: Codable, Equatable, Sendable, Identifiable {
    public var index: Int
    public var mac: String
    public var ip: String
    public var uploadKBps: Int
    public var downloadKBps: Int

    public var id: String { "\(index)-\(mac.lowercased())" }
    public var isLimited: Bool { uploadKBps > 0 || downloadKBps > 0 }

    public init(index: Int, mac: String, ip: String, uploadKBps: Int, downloadKBps: Int) {
        self.index = index
        self.mac = mac
        self.ip = ip
        self.uploadKBps = max(0, uploadKBps)
        self.downloadKBps = max(0, downloadKBps)
    }
}

public struct StaticIpBinding: Codable, Equatable, Sendable, Identifiable {
    public var hostName: String
    public var mac: String
    public var ip: String

    public var id: String { "\(mac.lowercased())|\(ip)" }

    public init(hostName: String, mac: String, ip: String) {
        self.hostName = hostName
        self.mac = mac
        self.ip = ip
    }
}

// MARK: - Device Maintenance, Timed Reboot & OTA Models

public struct TimedRebootSchedule: Codable, Equatable, Sendable {
    public var enabled: Bool
    /// `"1"` = weekly (`reboot_dow`), `"2"` = daily (`reboot_dod`)
    public var mode: String
    public var hour: Int
    public var minute: Int
    /// `"0"`...`"6"` (Sunday..Saturday)
    public var dayOfWeek: String
    public var intervalDays: String
    public var timeframeHours: String

    public var isWeekly: Bool { mode == "1" }

    public init(
        enabled: Bool = false,
        mode: String = "2",
        hour: Int = 3,
        minute: Int = 0,
        dayOfWeek: String = "1",
        intervalDays: String = "1",
        timeframeHours: String = "00-01"
    ) {
        self.enabled = enabled
        self.mode = mode == "1" ? "1" : "2"
        self.hour = min(23, max(0, hour))
        self.minute = min(59, max(0, minute))
        self.dayOfWeek = dayOfWeek.isEmpty ? "1" : dayOfWeek
        self.intervalDays = intervalDays.isEmpty ? "1" : intervalDays
        self.timeframeHours = timeframeHours.isEmpty ? "00-01" : timeframeHours
    }
}

public struct OtaUpdateStatus: Codable, Equatable, Sendable {
    public var currentVersion: String
    public var state: String
    public var hasNewVersion: Bool
    public var newVersion: String
    public var releaseNotes: String
    public var autoCheckEnabled: Bool
    public var allowRoamingUpdate: Bool
    public var lastCheckTime: String

    public init(
        currentVersion: String = "",
        state: String = "",
        hasNewVersion: Bool = false,
        newVersion: String = "",
        releaseNotes: String = "",
        autoCheckEnabled: Bool = false,
        allowRoamingUpdate: Bool = false,
        lastCheckTime: String = ""
    ) {
        self.currentVersion = currentVersion
        self.state = state
        self.hasNewVersion = hasNewVersion
        self.newVersion = newVersion
        self.releaseNotes = releaseNotes
        self.autoCheckEnabled = autoCheckEnabled
        self.allowRoamingUpdate = allowRoamingUpdate
        self.lastCheckTime = lastCheckTime
    }

    public var statusDescription: String {
        if hasNewVersion {
            return newVersion.isEmpty ? "发现新版本固件" : "发现新版本：\(newVersion)"
        }
        switch state.lowercased() {
        case "version_checking", "version_processing", "in_session":
            return "正在检查更新…"
        case "version_checking_failed", "network_unavailable":
            return "检查失败，请确认设备已联网"
        case "0", "version_no_new_software", "":
            return "当前已是最新版本"
        default:
            return state
        }
    }
}

public struct DeviceMaintenanceSnapshot: Codable, Equatable, Sendable {
    /// `true` means LED indicator is ON (`led_off_mode_switch != "1"`).
    public var indicatorLightOn: Bool
    public var supportsIndicatorLight: Bool
    public var timedReboot: TimedRebootSchedule
    public var ota: OtaUpdateStatus

    public init(
        indicatorLightOn: Bool = true,
        supportsIndicatorLight: Bool = true,
        timedReboot: TimedRebootSchedule = TimedRebootSchedule(),
        ota: OtaUpdateStatus = OtaUpdateStatus()
    ) {
        self.indicatorLightOn = indicatorLightOn
        self.supportsIndicatorLight = supportsIndicatorLight
        self.timedReboot = timedReboot
        self.ota = ota
    }
}

// MARK: - Full Web Admin Models (Info, Offline, Ping, Traffic Alert, SMS Settings)

public struct DeviceDetailInfo: Codable, Equatable, Sendable {
    public var modelName: String
    public var marketName: String
    public var imei: String
    public var imsi: String
    public var iccid: String
    public var softwareVersion: String
    public var hardwareVersion: String
    public var webVersion: String
    public var wanIpv4: String
    public var wanIpv6: String
    public var dnsPrimary: String
    public var dnsSecondary: String
    public var lanIp: String
    public var lanMac: String
    public var cellId: String
    public var lac: String
    public var pci: String
    public var networkType: String

    public init(
        modelName: String = "",
        marketName: String = "",
        imei: String = "",
        imsi: String = "",
        iccid: String = "",
        softwareVersion: String = "",
        hardwareVersion: String = "",
        webVersion: String = "",
        wanIpv4: String = "",
        wanIpv6: String = "",
        dnsPrimary: String = "",
        dnsSecondary: String = "",
        lanIp: String = "",
        lanMac: String = "",
        cellId: String = "",
        lac: String = "",
        pci: String = "",
        networkType: String = ""
    ) {
        self.modelName = modelName
        self.marketName = marketName
        self.imei = imei
        self.imsi = imsi
        self.iccid = iccid
        self.softwareVersion = softwareVersion
        self.hardwareVersion = hardwareVersion
        self.webVersion = webVersion
        self.wanIpv4 = wanIpv4
        self.wanIpv6 = wanIpv6
        self.dnsPrimary = dnsPrimary
        self.dnsSecondary = dnsSecondary
        self.lanIp = lanIp
        self.lanMac = lanMac
        self.cellId = cellId
        self.lac = lac
        self.pci = pci
        self.networkType = networkType
    }
}

public struct OfflineDevice: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    public var mac: String
    public var ip: String

    public var id: String { mac.lowercased() }

    public init(name: String, mac: String, ip: String) {
        self.name = name
        self.mac = mac
        self.ip = ip
    }
}

public enum DiagToolMode: String, CaseIterable, Identifiable, Codable, Equatable, Sendable {
    case ping = "0"
    case traceroute = "1"
    case nslookup = "2"

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .ping: return "Ping"
        case .traceroute: return "路由追踪"
        case .nslookup: return "DNS 解析"
        }
    }
}

public struct RouterTrafficAlertSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var limitGB: Double
    public var alertPercent: Int
    public var autoClearEnabled: Bool
    public var clearDay: Int
    public var disconnectWhenOverLimit: Bool
    /// `"data"` or `"time"` (preserved from router)
    public var limitUnit: String
    /// Original raw size token multiplier (`1` = MB, `1024` = GB, `1048576` = TB)
    public var sizeUnitMultiplier: Int

    public init(
        enabled: Bool = false,
        limitGB: Double = 100,
        alertPercent: Int = 80,
        autoClearEnabled: Bool = true,
        clearDay: Int = 1,
        disconnectWhenOverLimit: Bool = false,
        limitUnit: String = "data",
        sizeUnitMultiplier: Int = 1024
    ) {
        self.enabled = enabled
        self.limitGB = max(0, limitGB)
        self.alertPercent = min(100, max(1, alertPercent))
        self.autoClearEnabled = autoClearEnabled
        self.clearDay = min(28, max(1, clearDay))
        self.disconnectWhenOverLimit = disconnectWhenOverLimit
        self.limitUnit = limitUnit.isEmpty ? "data" : limitUnit
        self.sizeUnitMultiplier = sizeUnitMultiplier
    }
}

public enum SmsValidityPeriod: String, CaseIterable, Identifiable, Codable, Equatable, Sendable {
    case twelveHours = "twelve_hours"
    case oneDay = "one_day"
    case oneWeek = "one_week"
    case largest = "largest"

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .twelveHours: return "12 小时"
        case .oneDay: return "1 天"
        case .oneWeek: return "1 周"
        case .largest: return "最长"
        }
    }
}

public struct SmsCenterSettings: Codable, Equatable, Sendable {
    public var centerNumber: String
    public var validity: SmsValidityPeriod
    public var deliveryReport: Bool

    public init(centerNumber: String = "", validity: SmsValidityPeriod = .oneDay, deliveryReport: Bool = false) {
        self.centerNumber = centerNumber
        self.validity = validity
        self.deliveryReport = deliveryReport
    }
}

// MARK: - APN, Manual Network Scan & Cell Lock Models

public struct ApnProfile: Codable, Equatable, Sendable, Identifiable {
    public var index: Int
    public var profileName: String
    public var apn: String
    public var pdpType: String // "IP", "IPv6", "IPv4v6"
    public var authMode: String // "none", "pap", "chap"
    public var username: String
    public var password: String
    public var dnsMode: String
    public var preferDnsManual: String
    public var standbyDnsManual: String
    public var ipv6Apn: String
    public var ipv6AuthMode: String
    public var ipv6Username: String
    public var ipv6Password: String
    public var ipv6DnsMode: String
    public var ipv6PreferDnsManual: String
    public var ipv6StandbyDnsManual: String
    public var isDefault: Bool
    public var isPreset: Bool

    public var id: Int { index }

    public init(
        index: Int,
        profileName: String,
        apn: String,
        pdpType: String = "IPv4v6",
        authMode: String = "none",
        username: String = "",
        password: String = "",
        dnsMode: String = "auto",
        preferDnsManual: String = "",
        standbyDnsManual: String = "",
        ipv6Apn: String = "",
        ipv6AuthMode: String = "none",
        ipv6Username: String = "",
        ipv6Password: String = "",
        ipv6DnsMode: String = "auto",
        ipv6PreferDnsManual: String = "",
        ipv6StandbyDnsManual: String = "",
        isDefault: Bool = false,
        isPreset: Bool = false
    ) {
        self.index = index
        self.profileName = profileName
        self.apn = apn
        self.pdpType = pdpType
        self.authMode = authMode
        self.username = username
        self.password = password
        self.dnsMode = dnsMode.isEmpty ? "auto" : dnsMode
        self.preferDnsManual = preferDnsManual
        self.standbyDnsManual = standbyDnsManual
        self.ipv6Apn = ipv6Apn
        self.ipv6AuthMode = ipv6AuthMode.isEmpty ? "none" : ipv6AuthMode
        self.ipv6Username = ipv6Username
        self.ipv6Password = ipv6Password
        self.ipv6DnsMode = ipv6DnsMode.isEmpty ? "auto" : ipv6DnsMode
        self.ipv6PreferDnsManual = ipv6PreferDnsManual
        self.ipv6StandbyDnsManual = ipv6StandbyDnsManual
        self.isDefault = isDefault
        self.isPreset = isPreset
    }
}

public struct ApnSettingsSnapshot: Codable, Equatable, Sendable {
    public var isManualMode: Bool
    public var activeIndex: Int
    public var profiles: [ApnProfile]

    public init(isManualMode: Bool = false, activeIndex: Int = 0, profiles: [ApnProfile] = []) {
        self.isManualMode = isManualMode
        self.activeIndex = activeIndex
        self.profiles = profiles
    }
}

public struct ScannedNetworkItem: Codable, Equatable, Sendable, Identifiable {
    public var status: String // "1" available, "2" current, "3" forbidden
    public var operatorName: String
    public var plmn: String
    public var rat: Int // 0=2G, 2=3G, 7=4G LTE, 12=5G NR

    public var id: String { "\(plmn)-\(rat)" }

    public var ratLabel: String {
        switch rat {
        case 12: return "5G"
        case 7: return "4G LTE"
        case 2: return "3G"
        case 0: return "2G"
        default: return "RAT \(rat)"
        }
    }

    public var statusLabel: String {
        switch status {
        case "2": return "当前"
        case "3": return "禁止"
        default: return "可用"
        }
    }

    public init(status: String, operatorName: String, plmn: String, rat: Int) {
        self.status = status
        self.operatorName = operatorName
        self.plmn = plmn
        self.rat = rat
    }
}

public struct CellLockSettings: Codable, Equatable, Sendable {
    public var ltePci: String
    public var lteEarfcn: String
    public var nrPci: String
    public var nrEarfcn: String
    public var nrBand: String
    public var nrScs: String

    public init(
        ltePci: String = "",
        lteEarfcn: String = "",
        nrPci: String = "",
        nrEarfcn: String = "",
        nrBand: String = "",
        nrScs: String = ""
    ) {
        self.ltePci = ltePci
        self.lteEarfcn = lteEarfcn
        self.nrPci = nrPci
        self.nrEarfcn = nrEarfcn
        self.nrBand = nrBand
        self.nrScs = nrScs
    }
}

// MARK: - LAN/DHCP, WatchDog, Firewall, VPN, DDNS & Syslog Models

public struct LanDhcpSettings: Codable, Equatable, Sendable {
    public var ipAddress: String
    public var subnetMask: String
    public var macAddress: String
    public var dhcpEnabled: Bool
    public var dhcpStart: String
    public var dhcpEnd: String
    public var dhcpLeaseHours: Int
    public var mtu: Int
    public var mss: Int

    public init(
        ipAddress: String = "192.168.0.1",
        subnetMask: String = "255.255.255.0",
        macAddress: String = "",
        dhcpEnabled: Bool = true,
        dhcpStart: String = "192.168.0.100",
        dhcpEnd: String = "192.168.0.200",
        dhcpLeaseHours: Int = 24,
        mtu: Int = 1500,
        mss: Int = 1460
    ) {
        self.ipAddress = ipAddress
        self.subnetMask = subnetMask
        self.macAddress = macAddress
        self.dhcpEnabled = dhcpEnabled
        self.dhcpStart = dhcpStart
        self.dhcpEnd = dhcpEnd
        self.dhcpLeaseHours = max(1, dhcpLeaseHours)
        self.mtu = mtu
        self.mss = mss
    }
}

public struct WatchDogSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var detectUrl: String
    public var intervalMinutes: Int
    public var pingTimes: Int
    public var rebootOnFail: Bool

    public init(
        enabled: Bool = false,
        detectUrl: String = "www.baidu.com",
        intervalMinutes: Int = 5,
        pingTimes: Int = 3,
        rebootOnFail: Bool = false
    ) {
        self.enabled = enabled
        self.detectUrl = detectUrl
        self.intervalMinutes = max(1, intervalMinutes)
        self.pingTimes = max(1, pingTimes)
        self.rebootOnFail = rebootOnFail
    }
}

public struct FirewallSecuritySettings: Codable, Equatable, Sendable {
    public var dmzEnabled: Bool
    public var dmzIpAddress: String
    public var upnpEnabled: Bool
    public var remoteManagementEnabled: Bool
    public var wanPingBlocked: Bool

    public init(
        dmzEnabled: Bool = false,
        dmzIpAddress: String = "",
        upnpEnabled: Bool = false,
        remoteManagementEnabled: Bool = false,
        wanPingBlocked: Bool = true
    ) {
        self.dmzEnabled = dmzEnabled
        self.dmzIpAddress = dmzIpAddress
        self.upnpEnabled = upnpEnabled
        self.remoteManagementEnabled = remoteManagementEnabled
        self.wanPingBlocked = wanPingBlocked
    }
}

public struct PortFilterRule: Codable, Equatable, Sendable, Identifiable {
    public var index: Int
    public var isIpv6: Bool
    public var raw: String
    public var summary: String

    public var id: String { "\(isIpv6 ? "v6" : "v4")-\(index)" }

    public init(index: Int, isIpv6: Bool = false, raw: String, summary: String) {
        self.index = index
        self.isIpv6 = isIpv6
        self.raw = raw
        self.summary = summary
    }
}

public struct PortFilterSnapshot: Codable, Equatable, Sendable {
    public var enabled: Bool
    /// `"1"` = drop/reject unmatched, `"0"` = accept unmatched
    public var defaultPolicyDrop: Bool
    public var rules: [PortFilterRule]

    public init(enabled: Bool = false, defaultPolicyDrop: Bool = false, rules: [PortFilterRule] = []) {
        self.enabled = enabled
        self.defaultPolicyDrop = defaultPolicyDrop
        self.rules = rules
    }
}

public struct PortForwardRule: Codable, Equatable, Sendable, Identifiable {
    public var index: Int
    public var ipAddress: String
    public var portStart: String
    public var portEnd: String
    public var protocolType: String
    public var comment: String

    public var id: Int { index }

    public init(index: Int, ipAddress: String, portStart: String, portEnd: String, protocolType: String, comment: String) {
        self.index = index
        self.ipAddress = ipAddress
        self.portStart = portStart
        self.portEnd = portEnd
        self.protocolType = protocolType
        self.comment = comment
    }
}

public struct PortForwardSnapshot: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var rules: [PortForwardRule]

    public init(enabled: Bool = false, rules: [PortForwardRule] = []) {
        self.enabled = enabled
        self.rules = rules
    }
}

public struct PortMapRule: Codable, Equatable, Sendable, Identifiable {
    public var index: Int
    public var sourcePort: String
    public var destIp: String
    public var destPort: String
    public var protocolType: String
    public var comment: String

    public var id: Int { index }

    public init(index: Int, sourcePort: String, destIp: String, destPort: String, protocolType: String, comment: String) {
        self.index = index
        self.sourcePort = sourcePort
        self.destIp = destIp
        self.destPort = destPort
        self.protocolType = protocolType
        self.comment = comment
    }
}

public struct PortMapSnapshot: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var rules: [PortMapRule]

    public init(enabled: Bool = false, rules: [PortMapRule] = []) {
        self.enabled = enabled
        self.rules = rules
    }
}

public struct UrlFilterRule: Codable, Equatable, Sendable, Identifiable {
    public var index: Int
    public var url: String

    public var id: Int { index }

    public init(index: Int, url: String) {
        self.index = index
        self.url = url
    }
}

public enum VpnProtocolType: String, CaseIterable, Identifiable, Codable, Equatable, Sendable {
    case pptp = "PPTP"
    case l2tp = "L2TP"
    case gre = "GRE"
    case ipsec = "IPSEC"

    public var id: String { rawValue }
    public var title: String { rawValue }
}

public struct VpnClientSettings: Codable, Equatable, Sendable {
    public var vpnType: VpnProtocolType
    public var autoStart: Bool
    public var serverIp: String
    public var account: String
    public var password: String
    public var l2tpSecret: String
    public var ipsecEnabled: Bool
    public var ipsecPassword: String
    public var vpnIpsecPassword: String
    public var connectionStatus: String

    public var isSupportedForSave: Bool {
        vpnType == .pptp || vpnType == .l2tp
    }

    public init(
        vpnType: VpnProtocolType = .l2tp,
        autoStart: Bool = false,
        serverIp: String = "",
        account: String = "",
        password: String = "",
        l2tpSecret: String = "",
        ipsecEnabled: Bool = false,
        ipsecPassword: String = "",
        vpnIpsecPassword: String = "",
        connectionStatus: String = ""
    ) {
        self.vpnType = vpnType
        self.autoStart = autoStart
        self.serverIp = serverIp
        self.account = account
        self.password = password
        self.l2tpSecret = l2tpSecret
        self.ipsecEnabled = ipsecEnabled
        self.ipsecPassword = ipsecPassword
        self.vpnIpsecPassword = vpnIpsecPassword
        self.connectionStatus = connectionStatus
    }
}

public struct DdnsSettings: Codable, Equatable, Sendable {
    public static let providers: [String] = [
        "dyndns.org", "freedns.afraid.org", "zoneedit.com", "no-ip.com"
    ]

    public var enabled: Bool
    public var mode: String
    public var provider: String
    public var domain: String
    public var account: String
    public var password: String
    public var hashValueText: String
    public var statusText: String

    public init(
        enabled: Bool = false,
        mode: String = "manual",
        provider: String = "dyndns.org",
        domain: String = "",
        account: String = "",
        password: String = "",
        hashValueText: String = "",
        statusText: String = ""
    ) {
        self.enabled = enabled
        self.mode = mode
        self.provider = provider
        self.domain = domain
        self.account = account
        self.password = password
        self.hashValueText = hashValueText
        self.statusText = statusText
    }
}

public enum SyslogLevelOption: String, CaseIterable, Identifiable, Codable, Equatable, Sendable {
    case emerg = "LOG_EMERG"
    case err = "LOG_ERR"
    case warning = "LOG_WARNING"
    case notice = "LOG_NOTICE"
    case other = "OTHER"

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .emerg: return "紧急 (EMERG)"
        case .err: return "错误 (ERR)"
        case .warning: return "警告 (WARNING)"
        case .notice: return "通知 (NOTICE)"
        case .other: return "其他 / 详细"
        }
    }

    public static func fromWire(_ raw: String) -> SyslogLevelOption {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "1", "LOG_EMERG": return .emerg
        case "4", "LOG_ERR": return .err
        case "5", "LOG_WARNING": return .warning
        case "6", "LOG_NOTICE": return .notice
        default: return .other
        }
    }
}
