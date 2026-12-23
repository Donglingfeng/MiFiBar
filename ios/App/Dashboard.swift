import Darwin
import SwiftUI
import WidgetKit

enum Page: Hashable { case home, radio, inbox, clients, settings }

struct Sample: Identifiable {
    let id = UUID()
    let time = Date()
    let down: Double
    let up: Double
}

@MainActor
final class Dashboard: ObservableObject {
    @Published var page = Page.home
    @Published private(set) var ip = UserDefaults.standard.string(forKey: "gateway") ?? "192.168.0.1"
    @Published private(set) var info: OverviewSnapshot?
    @Published private(set) var traffic: SimTrafficSummary?
    @Published private(set) var samples: [Sample] = []
    @Published private(set) var messages: [SmsItem] = []
    @Published private(set) var clients: [ConnectedDevice] = []
    @Published private(set) var blockedClients: [BlockedDevice] = []
    @Published private(set) var speedLimits: [DeviceSpeedLimitRule] = []
    @Published private(set) var capacity = (used: 0, total: 0)
    @Published private(set) var updated: Date?
    @Published private(set) var busy = false
    @Published private(set) var unlocked = false
    @Published private(set) var switchingSim: SimCardOption?
    @Published private(set) var switchingStartedAt: Date?
    @Published private(set) var wifi: WifiSettingsSnapshot?
    @Published private(set) var wifiLoading = false
    @Published private(set) var wifiError: String?
    @Published var failure: String?
    @Published var notice: String?
    private let ledger = TrafficLedgerStore()
    private var credentials: InMemoryCredentialStore
    private var router: RouterClient
    private var generation = 0
    private var lastUserIpAddr = ""
    private var autoLoginTriedGeneration = -1
    private var lastWidgetReload = Date.distantPast

    init() {
        let store = InMemoryCredentialStore()
        credentials = store
        router = RouterClient(credentials: store)
    }

    var autoLoginEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: "autoLoginSavedPassword") == nil { return true }
            return UserDefaults.standard.bool(forKey: "autoLoginSavedPassword")
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "autoLoginSavedPassword")
            #if os(iOS)
            SharedAppGroup.autoLoginEnabled = newValue
            #endif
        }
    }

    private static func currentLocalNetworkIdentity() -> LocalNetworkIdentity {
        var ipv4s = Set<String>()
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddr) == 0, let first = ifaddr {
            defer { freeifaddrs(ifaddr) }
            var ptr: UnsafeMutablePointer<ifaddrs>? = first
            while let current = ptr {
                let flags = Int32(current.pointee.ifa_flags)
                let isUp = (flags & IFF_UP) != 0 && (flags & IFF_LOOPBACK) == 0
                if isUp, let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                    var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                        let ipStr = String(cString: host)
                        if GatewayIPValidator.isValidRFC1918(ipStr) {
                            ipv4s.insert(ipStr)
                        }
                    }
                }
                ptr = current.pointee.ifa_next
            }
        }
        return LocalNetworkIdentity(ipv4Addresses: ipv4s)
    }

    var writable: Bool { unlocked && info?.writeSupportTier == .verified && failure == nil }

    func disconnect() {
        generation += 1
        ledger.flushIfNeeded()
        credentials.deletePassword(for: ip)
        credentials = InMemoryCredentialStore()
        router = RouterClient(credentials: credentials)
        unlocked = false
        busy = false
        switchingSim = nil
        switchingStartedAt = nil
        wifi = nil
        wifiLoading = false
        wifiError = nil
        info = nil
        traffic = nil
        samples = []
        messages = []
        clients = []
        blockedClients = []
        speedLimits = []
        lastUserIpAddr = ""
        capacity = (0, 0)
        updated = nil
        failure = nil
    }

    func connect(_ address: String, password: String, remember: Bool) async {
        let host = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard GatewayIPValidator.isValidRFC1918(host) else {
            notice = "请输入私有局域网 IPv4 地址，例如 192.168.0.1。"
            return
        }
        guard !busy else { return }
        disconnect()
        ip = host
        UserDefaults.standard.set(ip, forKey: "gateway")
        let token = generation
        busy = true
        defer { if generation == token { busy = false } }
        do {
            let result = try await router.verifyGatewayAndOptionalAuth(
                ip: host, explicitPassword: password.isEmpty ? nil : password)
            guard generation == token else { return }
            if !password.isEmpty {
                try credentials.savePassword(password, for: host)
                unlocked = true
                if remember {
                    do {
                        try Vault.save(password, ip: host)
                    } catch {
                        notice = "已登录，但保存到钥匙串失败（未签名安装包可能缺少钥匙串权限）。"
                    }
                } else {
                    try? Vault.remove(host)
                }
            }
            accept(result)
            if !result.snapshot.isLockedAwaitingReadPassword { page = .home }
        } catch {
            guard generation == token else { return }
            disconnect()
            failure = error.localizedDescription
        }
    }

    private func accept(_ result: ParsedOverviewResult) {
        let s = result.snapshot
        if let previous = info, previous.activeSim != s.activeSim || previous.modelName != s.modelName {
            messages = []
            capacity = (0, 0)
            clients = []
            samples = []
        }
        info = s
        if s.isLockedAwaitingReadPassword {
            failure = s.readAuthErrorMessage ?? "此设备需要在设置中登录。"
            traffic = nil
            return
        }
        failure = nil
        updated = Date()
        if let down = s.downloadMbps, let up = s.uploadMbps, down.isFinite, up.isFinite {
            samples.append(Sample(down: down, up: up))
            samples = Array(samples.suffix(40))
        } else {
            samples.removeAll()
        }
        ledger.setActiveDeviceScope(ip + "-" + s.modelName)
        ledger.ingestReading(sim: s.activeSim, iccid: result.simIccid,
            modemMainState: result.modemMainState, isSwitchingSim: false,
            rxBytes: result.rxBytes, txBytes: result.txBytes,
            monthlyTimeSeconds: result.monthlyTimeSeconds, scheme: s.simSlotScheme)
        traffic = ledger.summary(for: s.activeSim, scheme: s.simSlotScheme)

        let now = updated ?? Date()
        let pulse = Pulse(s, usedGB: traffic?.usedGB, prefs: IslandDisplayPrefs.load(), at: now)
        SharedSnapshotStore.save(gateway: ip, device: s.deviceDisplayName, carrier: s.carrierName, pulse: pulse)
        if now.timeIntervalSince(lastWidgetReload) >= 30 {
            lastWidgetReload = now
            WidgetCenter.shared.reloadTimelines(ofKind: "MiFiBar.Status")
        }
    }

    func flushWidgetSnapshot() {
        guard let s = info, failure == nil else { return }
        let now = updated ?? Date()
        let pulse = Pulse(s, usedGB: traffic?.usedGB, prefs: IslandDisplayPrefs.load(), at: now)
        SharedSnapshotStore.save(gateway: ip, device: s.deviceDisplayName, carrier: s.carrierName, pulse: pulse)
        lastWidgetReload = now
        WidgetCenter.shared.reloadTimelines(ofKind: "MiFiBar.Status")
    }

    func refresh() async {
        guard !busy, page != .settings else { return }
        let token = generation
        let selected = page
        busy = true
        defer { if token == generation { busy = false } }
        do {
            var result: ParsedOverviewResult
            if !unlocked,
               autoLoginEnabled,
               autoLoginTriedGeneration != token,
               let saved = Vault.read(ip),
               !saved.isEmpty {
                autoLoginTriedGeneration = token
                do {
                    let authedResult = try await router.verifyGatewayAndOptionalAuth(ip: ip, explicitPassword: saved)
                    guard token == generation, !Task.isCancelled else { return }
                    try? credentials.savePassword(saved, for: ip)
                    #if os(iOS)
                    SharedCredentialVault.save(saved, ip: ip)
                    #endif
                    unlocked = true
                    result = authedResult
                } catch {
                    guard token == generation, !Task.isCancelled else { return }
                    // Saved password failed (e.g., router password changed); fall back to read-only without looping.
                    notice = "钥匙串已存密码自动登录失败：\(error.localizedDescription)"
                    result = try await router.fetchOverview(ip: ip, allowSessionAuth: false)
                }
            } else {
                result = try await router.fetchOverview(ip: ip, allowSessionAuth: unlocked)
            }
            guard token == generation, !Task.isCancelled else { return }
            if selected == .radio,
               result.snapshot.modelName.uppercased() == "MU3353" || result.snapshot.firmwareVersion.uppercased().contains("MU3353"),
               result.snapshot.pciText == "PCI —" || result.snapshot.modulationSummary == "调制 —" {
                if let extra = await router.fetchMU3353RadioSupplement(ip: ip, networkBadge: result.snapshot.networkBadge) {
                    if result.snapshot.pciText == "PCI —", extra.pciText != "PCI —" {
                        result.snapshot.pciText = extra.pciText
                    }
                    if result.snapshot.modulationSummary == "调制 —", extra.modulationSummary != "调制 —" {
                        result.snapshot.modulationSummary = extra.modulationSummary
                        result.snapshot.compactModulationText = extra.compactModulationText
                    }
                }
            }
            guard token == generation, !Task.isCancelled else { return }
            accept(result)
            guard failure == nil, selected == page else { return }
            switch selected {
            case .inbox:
                let sms = try await router.fetchSmsAndCapacity(ip: ip)
                guard token == generation else { return }
                messages = sms.items
                capacity = (sms.used, sms.total)
            case .clients:
                let devices = try await router.fetchDevicesAndAcl(ip: ip, rawStations: result.rawStations,
                    userIpAddr: result.userIpAddr, localIdentity: Self.currentLocalNetworkIdentity())
                guard token == generation else { return }
                clients = devices.online
                blockedClients = devices.blocked
                lastUserIpAddr = result.userIpAddr
                if unlocked {
                    if let limits = try? await router.fetchDeviceSpeedLimits(ip: ip, allowUnverifiedWrites: info?.writeSupportTier != .verified),
                       token == generation {
                        speedLimits = limits
                    }
                } else {
                    speedLimits = []
                }
            default: break
            }
        } catch {
            if token == generation && !Task.isCancelled {
                failure = error.localizedDescription
                messages = []
                clients = []
                blockedClients = []
                speedLimits = []
            }
        }
    }

    func sendMessage(recipient: String, body: String) async throws {
        guard !busy, writable, page == .inbox, let s = info else {
            throw RouterClientError.writeRejected("请先确认连接和登录状态。")
        }
        guard s.activeSim != nil || s.simSlotScheme == .singlePhysical else {
            throw RouterClientError.writeRejected("无法确认发送卡，请刷新后重试。")
        }
        let token = generation
        busy = true
        defer { if generation == token { busy = false } }
        try await router.sendSms(ip: ip, recipient: recipient, body: body,
                                 activeSim: s.activeSim, scheme: s.simSlotScheme,
                                 smsUsed: capacity.used, smsTotal: capacity.total)
        guard generation == token else { throw CancellationError() }
    }

    func write(_ action: (RouterClient, String, OverviewSnapshot) async throws -> Void) async {
        guard !busy, writable, let s = info else { return }
        let token = generation
        busy = true
        do {
            try await action(router, ip, s)
            guard generation == token else { return }
            notice = "操作已完成"
        } catch {
            guard generation == token else { return }
            notice = error.localizedDescription
        }
        busy = false
        await refresh()
    }

    func calibrate(_ gb: Double) {
        guard let s = info, let sim = s.activeSim, failure == nil, !busy,
              gb.isFinite, gb >= 0 else { return }
        ledger.calibrateUsage(for: sim, scheme: s.simSlotScheme, usedGB: gb,
            currentOnlineRawBytes: s.hasValidDeviceRawBytes == true ? s.deviceRawUsedBytes : nil,
            isCurrentlyActiveCard: true)
        traffic = ledger.summary(for: sim, scheme: s.simSlotScheme)
        notice = "已更新本机账本"
    }

    func saveQuota(_ gb: Double, day: Int) {
        guard let s = info, let sim = s.activeSim, gb.isFinite, gb >= 0 else { return }
        ledger.saveQuota(for: sim, scheme: s.simSlotScheme, quotaGB: gb, resetDay: day)
        traffic = ledger.summary(for: sim, scheme: s.simSlotScheme)
    }

    func updateSavedPasswordPreference(remember: Bool) {
        if remember {
            if let activePwd = credentials.readPassword(for: ip), !activePwd.isEmpty {
                do {
                    try Vault.save(activePwd, ip: ip)
                } catch {
                    notice = "保存密码失败：\(error.localizedDescription)"
                }
            }
        } else {
            try? Vault.remove(ip)
        }
    }

    func trafficSummary(for sim: SimCardOption) -> SimTrafficSummary? {
        guard let s = info else { return nil }
        return ledger.summary(for: sim, scheme: s.simSlotScheme)
    }

    func switchSim(to target: SimCardOption) async {
        guard !busy, writable, let s = info, s.activeSim != target else { return }
        let token = generation
        let scheme = s.simSlotScheme
        busy = true
        withAnimation(.snappy(duration: 0.3)) {
            switchingSim = target
            switchingStartedAt = Date()
        }
        do {
            try await router.switchSim(ip: ip, target: target, scheme: scheme)
            guard generation == token else { return }
            busy = false
            await refresh()
            guard generation == token else { return }
            withAnimation(.snappy(duration: 0.32)) {
                switchingSim = nil
                switchingStartedAt = nil
            }
            if info?.activeSim == target {
                #if os(iOS)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                #endif
                notice = "已切换至 \(target.shortTitle(for: info?.simSlotScheme ?? scheme))"
            } else {
                notice = "已发送切卡指令，请确认当前生效卡槽"
            }
        } catch {
            guard generation == token else { return }
            withAnimation(.snappy(duration: 0.3)) {
                switchingSim = nil
                switchingStartedAt = nil
            }
            busy = false
            #if os(iOS)
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            #endif
            notice = error.localizedDescription
            await refresh()
        }
    }

    func loadWifiSettings() async {
        guard unlocked else {
            wifi = nil
            wifiError = nil
            return
        }
        guard !wifiLoading else { return }
        let token = generation
        let allowUnverified = info?.writeSupportTier != .verified
        wifiLoading = true
        wifiError = nil
        defer { if generation == token { wifiLoading = false } }
        do {
            let loaded = try await router.fetchWifiSettings(ip: ip, allowUnverifiedWrites: allowUnverified)
            guard generation == token else { return }
            wifi = loaded
            wifiError = nil
        } catch {
            guard generation == token else { return }
            wifiError = error.localizedDescription
        }
    }

    @discardableResult
    func saveGuestWifiSwitch(
        enabled: Bool,
        allowAdminAccess: Bool,
        activeTime: GuestWifiActiveTime
    ) async -> Bool {
        guard !busy, writable, let current = wifi else { return false }
        let token = generation
        busy = true
        wifiError = nil
        do {
            try await router.updateGuestWifiSwitch(
                ip: ip,
                current: current,
                enabled: enabled,
                allowAdminAccess: allowAdminAccess,
                activeTime: activeTime
            )
            guard generation == token else { return false }
            busy = false
            await loadWifiSettings()
            if generation == token {
                notice = enabled ? "客人 Wi-Fi 设置已应用" : "已关闭客人 Wi-Fi"
            }
            return true
        } catch {
            guard generation == token else { return false }
            busy = false
            wifiError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func saveWifiBand(_ updated: WifiBandConfig) async -> Bool {
        guard !busy, writable, let current = wifi else { return false }
        let token = generation
        busy = true
        wifiError = nil
        do {
            try await router.updateWifiBand(
                ip: ip,
                current: current,
                updated: updated
            )
            guard generation == token else { return false }
            busy = false
            await loadWifiSettings()
            if generation == token {
                notice = updated.isGuest ? "客人 Wi-Fi 配置已保存" : "主 Wi-Fi 配置已保存"
            }
            return true
        } catch {
            guard generation == token else { return false }
            busy = false
            wifiError = error.localizedDescription
            return false
        }
    }

    func blockClient(_ device: ConnectedDevice) async {
        await write { router, ip, _ in
            try await router.blockDevice(
                ip: ip,
                device: device,
                userIpAddr: self.lastUserIpAddr,
                localIdentity: Self.currentLocalNetworkIdentity()
            )
        }
    }

    func unblockClient(_ device: BlockedDevice) async {
        await write { router, ip, _ in
            try await router.unblockDevice(ip: ip, wireMac: device.wireMac)
        }
    }

    func speedLimitRule(for device: ConnectedDevice) -> DeviceSpeedLimitRule? {
        let lower = device.wireMac.lowercased()
        let displayLower = device.displayMac.lowercased()
        return speedLimits.first {
            let m = $0.mac.lowercased()
            return (m == lower || m == displayLower || $0.ip == device.ip) && $0.isLimited
        }
    }

    func runRouterRead<T>(_ action: (RouterClient, String, Bool) async throws -> T) async throws -> T {
        let allowUnverified = info?.writeSupportTier != .verified
        return try await action(router, ip, allowUnverified)
    }

    @discardableResult
    func runRouterWrite(
        successNotice: String? = "操作已完成",
        refreshOverview: Bool = true,
        _ action: (RouterClient, String) async throws -> Void
    ) async -> Bool {
        guard !busy, writable else { return false }
        let token = generation
        busy = true
        do {
            try await action(router, ip)
            guard generation == token else { return false }
            busy = false
            if let successNotice { notice = successNotice }
            if refreshOverview { await refresh() }
            return true
        } catch {
            guard generation == token else { return false }
            busy = false
            notice = error.localizedDescription
            return false
        }
    }
}
