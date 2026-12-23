import ActivityKit
import CryptoKit
import Foundation
import WidgetKit

enum IslandLeadingOption: String, CaseIterable, Identifiable, Codable, Hashable {
    case network
    case band
    case signal
    case device
    case iconOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .network: return "网络制式 (5G SA)"
        case .band: return "当前频段 (n78)"
        case .signal: return "信号强度 (dBm)"
        case .device: return "设备名称"
        case .iconOnly: return "仅图标"
        }
    }
}

enum IslandTrailingOption: String, CaseIterable, Identifiable, Codable, Hashable {
    case auto
    case usage
    case downSpeed
    case signal
    case temperature
    case battery

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "智能（前台网速 / 后台流量）"
        case .usage: return "已用流量"
        case .downSpeed: return "下载速率"
        case .signal: return "信号强度 (dBm)"
        case .temperature: return "设备温度"
        case .battery: return "设备电量"
        }
    }
}

struct IslandDisplayPrefs: Codable, Hashable {
    var leading: IslandLeadingOption = .network
    var trailing: IslandTrailingOption = .auto
    var showSpeed: Bool = true
    var showSignal: Bool = true
    var showThermal: Bool = true
    var showUsage: Bool = true

    static func load(from defaults: UserDefaults = .standard) -> IslandDisplayPrefs {
        var p = IslandDisplayPrefs()
        if let raw = defaults.string(forKey: "island.leading"), let v = IslandLeadingOption(rawValue: raw) {
            p.leading = v
        }
        if let raw = defaults.string(forKey: "island.trailing"), let v = IslandTrailingOption(rawValue: raw) {
            p.trailing = v
        }
        if defaults.object(forKey: "island.showSpeed") != nil { p.showSpeed = defaults.bool(forKey: "island.showSpeed") }
        if defaults.object(forKey: "island.showSignal") != nil { p.showSignal = defaults.bool(forKey: "island.showSignal") }
        if defaults.object(forKey: "island.showThermal") != nil { p.showThermal = defaults.bool(forKey: "island.showThermal") }
        if defaults.object(forKey: "island.showUsage") != nil { p.showUsage = defaults.bool(forKey: "island.showUsage") }
        return p
    }
}

struct PulseAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var network: String
        var band: String
        var down: Double?
        var up: Double?
        var rsrp: Double?
        var sinr: Double?
        var temperature: Int?
        var bytes: UInt64?
        var usedGB: Double?
        var battery: Int?
        var sampled: Date
        var paused = false
        var prefs = IslandDisplayPrefs()

        init(exampleAt date: Date) {
            network = "5G SA"
            band = "n78"
            down = 56.3
            up = 8.5
            rsrp = -91
            sinr = 18
            temperature = 43
            bytes = 46892314624
            usedGB = 43.04
            sampled = date
            prefs = IslandDisplayPrefs()
        }

        init(_ s: OverviewSnapshot, usedGB: Double? = nil, prefs: IslandDisplayPrefs = IslandDisplayPrefs(), at date: Date) {
            network = s.networkBadge
            band = s.primaryBand ?? ""
            down = s.downloadMbps.flatMap { $0.isFinite ? $0 : nil }
            up = s.uploadMbps.flatMap { $0.isFinite ? $0 : nil }
            rsrp = s.rsrp.flatMap { $0.isFinite ? $0 : nil }
            sinr = s.sinr.flatMap { $0.isFinite ? $0 : nil }
            temperature = s.cpuTempC
            battery = s.batteryPercent
            bytes = s.hasValidDeviceRawBytes == true ? s.deviceRawUsedBytes : nil
            self.usedGB = usedGB.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
            self.prefs = prefs
            sampled = date
        }

        var title: String { [network, band].filter { !$0.isEmpty }.joined(separator: " · ") }
        var level: String { rsrp.map { String(format: "%.0f dBm", $0) } ?? "—" }
        var quality: String { sinr.map { String(format: "%.1f dB", $0) } ?? "—" }

        var effectiveUsedGB: Double? {
            if let usedGB { return usedGB }
            if let bytes { return Double(bytes) / SimTrafficSummary.bytesPerGiB }
            return nil
        }

        var usage: String {
            effectiveUsedGB.map { usageText($0) } ?? "—"
        }

        var compactUsageShort: String {
            guard let gb = effectiveUsedGB else { return "—" }
            return gb >= 1 ? String(format: "%.1fG", gb) : String(format: "%.0fM", gb * 1024)
        }

        func compactLeadingText(device: String) -> String? {
            switch prefs.leading {
            case .network: return network
            case .band: return band.isEmpty ? network : band
            case .signal: return rsrp.map { String(format: "%.0f", $0) } ?? network
            case .device: return device
            case .iconOnly: return nil
            }
        }

        func compactTrailingText(paused: Bool) -> String {
            switch prefs.trailing {
            case .auto:
                if !paused { return "↓\(rate(down))M" }
                if let gb = effectiveUsedGB, gb > 0 { return compactUsageShort }
                if let rsrp { return String(format: "%.0fdBm", rsrp) }
                if let battery { return "\(battery)%" }
                if let temp = temperature { return "\(temp)°C" }
                return "↓\(rate(down))M"
            case .usage:
                return compactUsageShort
            case .downSpeed:
                return "↓\(rate(down))M"
            case .signal:
                return rsrp.map { String(format: "%.0fdBm", $0) } ?? "—"
            case .temperature:
                return temperature.map { "\($0)°C" } ?? "—"
            case .battery:
                if let battery { return "\(battery)%" }
                if let temp = temperature { return "\(temp)°C" }
                return "—"
            }
        }
    }
    let device: String
}

typealias Pulse = PulseAttributes.ContentState

struct CachedWidgetSnapshot: Codable, Equatable {
    var gateway: String
    var device: String
    var carrier: String
    var pulse: Pulse
    var savedAt: Date
}

enum SharedAppGroup {
    static let id: String = {
        let bundleID = Bundle.main.bundleIdentifier ?? "xyz.rbxt.MiFiBar"
        let base: String
        if bundleID.hasSuffix(".widgets") {
            base = String(bundleID.dropLast(".widgets".count))
        } else if let range = bundleID.range(of: ".widgets.") {
            base = String(bundleID[..<range.lowerBound]) + "." + String(bundleID[range.upperBound...])
        } else {
            base = bundleID
        }

        var candidates: [String] = ["group.\(base)"]
        // AltStore rewrites bundle ID to com.<TEAMID>.xyz.rbxt.MiFiBar while group may be
        // group.com.<TEAMID>.xyz.rbxt.MiFiBar or group.xyz.rbxt.MiFiBar.<TEAMID>.
        let parts = base.split(separator: ".", maxSplits: 2)
        if parts.count == 3 && parts[0] == "com" {
            let team = parts[1]
            let rest = parts[2]
            candidates.append("group.\(rest).\(team)")
            candidates.append("group.\(rest)")
        }
        candidates.append("group.xyz.rbxt.MiFiBar")

        let fm = FileManager.default
        for candidate in candidates {
            if fm.containerURL(forSecurityApplicationGroupIdentifier: candidate) != nil {
                return candidate
            }
        }
        return candidates[0]
    }()

    private static let autoLoginKey = "mifibar.shared.autoLoginSavedPassword"

    static var autoLoginEnabled: Bool {
        get {
            guard let defaults = UserDefaults(suiteName: id) else { return true }
            if defaults.object(forKey: autoLoginKey) == nil { return true }
            return defaults.bool(forKey: autoLoginKey)
        }
        set {
            UserDefaults(suiteName: id)?.set(newValue, forKey: autoLoginKey)
        }
    }
}

enum SharedSnapshotStore {
    private static let storageKey = "mifibar.widget.snapshot.v1"

    private static var appGroupID: String { SharedAppGroup.id }

    static func save(gateway: String, device: String, carrier: String, pulse: Pulse) {
        let payload = CachedWidgetSnapshot(
            gateway: gateway,
            device: device,
            carrier: carrier,
            pulse: pulse,
            savedAt: Date()
        )
        guard let data = try? JSONEncoder().encode(payload) else { return }
        if let groupDefaults = UserDefaults(suiteName: appGroupID) {
            groupDefaults.set(data, forKey: storageKey)
        }
    }

    static func load(matchingGateway gateway: String) -> CachedWidgetSnapshot? {
        guard let groupDefaults = UserDefaults(suiteName: appGroupID),
              let data = groupDefaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(CachedWidgetSnapshot.self, from: data) else {
            return nil
        }
        if !gateway.isEmpty && !decoded.gateway.isEmpty && decoded.gateway != gateway {
            return nil
        }
        return decoded
    }

    static func loadLatest() -> CachedWidgetSnapshot? {
        load(matchingGateway: "")
    }
}

// MARK: - Shared App Group Encrypted Credential Vault (App <-> Widget Extension)

enum SharedCredentialVault {
    private static var appGroupID: String { SharedAppGroup.id }

    private static func sharedDirectory() -> URL? {
        let fm = FileManager.default
        guard let base = fm.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) else { return nil }
        var dir = base.appendingPathComponent("MiFiSharedVault", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir
    }

    private static func key(in dir: URL, create: Bool) -> SymmetricKey? {
        let url = dir.appendingPathComponent(".shared.key")
        if let raw = try? Data(contentsOf: url), raw.count == 32 {
            return SymmetricKey(data: raw)
        }
        guard create else { return nil }
        let k = SymmetricKey(size: .bits256)
        let data = k.withUnsafeBytes { Data($0) }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return k
    }

    private static func fileURL(for ip: String, in dir: URL) -> URL {
        let digest = SHA256.hash(data: Data(ip.utf8)).map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent("\(digest).bin")
    }

    static func save(_ password: String, ip: String) {
        let host = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, !password.isEmpty,
              let dir = sharedDirectory(),
              let symKey = key(in: dir, create: true),
              let sealed = try? AES.GCM.seal(Data(password.utf8), using: symKey),
              let combined = sealed.combined else { return }
        let url = fileURL(for: host, in: dir)
        try? combined.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func read(_ ip: String) -> String? {
        let host = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty,
              let dir = sharedDirectory(),
              let symKey = key(in: dir, create: false) else { return nil }
        let url = fileURL(for: host, in: dir)
        guard let data = try? Data(contentsOf: url),
              let box = try? AES.GCM.SealedBox(combined: data),
              let plain = try? AES.GCM.open(box, using: symKey),
              let pwd = String(data: plain, encoding: .utf8),
              !pwd.isEmpty else { return nil }
        return pwd
    }

    static func remove(_ ip: String) {
        let host = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, let dir = sharedDirectory() else { return }
        try? FileManager.default.removeItem(at: fileURL(for: host, in: dir))
    }
}

// MARK: - Unified Background / Interactive Telemetry Refresher

enum SharedTelemetryRefresher {
    struct RefreshOutcome {
        let pulse: Pulse?
        let deviceName: String
        let fromCache: Bool
        let note: String
    }

    /// Fetches fresh router telemetry (using saved encrypted credentials when available and allowed),
    /// updates the shared App Group snapshot, Live Activities (Dynamic Island), and Widget timelines.
    static func refresh(
        gateway explicitGateway: String? = nil,
        allowSavedAuth: Bool = true,
        updateLiveActivities: Bool = true,
        reloadWidgets: Bool = true
    ) async -> RefreshOutcome {
        let cachedLatest = SharedSnapshotStore.loadLatest()
        let host = (explicitGateway?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? cachedLatest?.gateway
            ?? "192.168.0.1"

        guard GatewayIPValidator.isValidRFC1918(host) else {
            return RefreshOutcome(pulse: nil, deviceName: "MiFiBar", fromCache: false, note: "长按设置网关")
        }

        let cached = SharedSnapshotStore.load(matchingGateway: host)
        let savedPassword = allowSavedAuth ? SharedCredentialVault.read(host) : nil
        let credStore = InMemoryCredentialStore()
        if let savedPassword, !savedPassword.isEmpty {
            try? credStore.savePassword(savedPassword, for: host)
        }
        let reader = RouterClient(credentials: credStore)
        let now = Date()

        do {
            let result = try await reader.fetchOverview(ip: host, allowSessionAuth: savedPassword != nil)
            let s = result.snapshot
            let hasRichLive = s.rsrp != nil || s.sinr != nil || s.cpuTempC != nil || s.hasValidDeviceRawBytes == true

            if !s.isLockedAwaitingReadPassword && hasRichLive {
                var pulse = Pulse(
                    s,
                    usedGB: cached?.pulse.usedGB,
                    prefs: cached?.pulse.prefs ?? IslandDisplayPrefs(),
                    at: now
                )
                if pulse.temperature == nil { pulse.temperature = cached?.pulse.temperature }
                if pulse.rsrp == nil { pulse.rsrp = cached?.pulse.rsrp }
                if pulse.sinr == nil { pulse.sinr = cached?.pulse.sinr }
                if pulse.bytes == nil { pulse.bytes = cached?.pulse.bytes }
                if pulse.battery == nil { pulse.battery = cached?.pulse.battery }
                pulse.paused = false

                SharedSnapshotStore.save(gateway: host, device: s.deviceDisplayName, carrier: s.carrierName, pulse: pulse)
                if updateLiveActivities {
                    await pushToLiveActivities(pulse: pulse, now: now)
                }
                if reloadWidgets {
                    WidgetCenter.shared.reloadTimelines(ofKind: "MiFiBar.Status")
                }
                return RefreshOutcome(pulse: pulse, deviceName: s.deviceDisplayName, fromCache: false, note: s.deviceDisplayName)
            }

            if let cached {
                if updateLiveActivities {
                    await pushToLiveActivities(pulse: cached.pulse, now: now, keepPaused: true)
                }
                return RefreshOutcome(pulse: cached.pulse, deviceName: cached.device, fromCache: true, note: cached.device)
            }

            if !s.isLockedAwaitingReadPassword {
                let pulse = Pulse(s, at: now)
                return RefreshOutcome(pulse: pulse, deviceName: s.deviceDisplayName, fromCache: false, note: s.deviceDisplayName)
            }
            return RefreshOutcome(pulse: nil, deviceName: "MiFiBar", fromCache: false, note: "此机型需在 App 登录同步")
        } catch {
            if let cached {
                return RefreshOutcome(pulse: cached.pulse, deviceName: cached.device, fromCache: true, note: cached.device)
            }
            return RefreshOutcome(pulse: nil, deviceName: "MiFiBar", fromCache: false, note: "未连接，轻点检查")
        }
    }

    private static func pushToLiveActivities(pulse: Pulse, now: Date, keepPaused: Bool = false) async {
        for activity in Activity<PulseAttributes>.activities {
            var next = pulse
            next.prefs = activity.content.state.prefs
            next.paused = keepPaused
            await activity.update(ActivityContent(state: next, staleDate: now.addingTimeInterval(30)))
        }
    }
}
