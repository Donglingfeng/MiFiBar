import SwiftUI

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
    @Published private(set) var capacity = (used: 0, total: 0)
    @Published private(set) var updated: Date?
    @Published private(set) var busy = false
    @Published private(set) var unlocked = false
    @Published var failure: String?
    @Published var notice: String?
    private let ledger = TrafficLedgerStore()
    private var credentials: InMemoryCredentialStore
    private var router: RouterClient
    private var generation = 0

    init() {
        let store = InMemoryCredentialStore()
        credentials = store
        router = RouterClient(credentials: store)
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
        info = nil
        traffic = nil
        samples = []
        messages = []
        clients = []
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
                if remember { try Vault.save(password, ip: host) }
                else { try Vault.remove(host) }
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
        if let down = s.downloadMbps, let up = s.uploadMbps {
            samples.append(Sample(down: down, up: up))
            samples = Array(samples.suffix(40))
        }
        ledger.setActiveDeviceScope(ip + "-" + s.modelName)
        ledger.ingestReading(sim: s.activeSim, iccid: result.simIccid,
            modemMainState: result.modemMainState, isSwitchingSim: false,
            rxBytes: result.rxBytes, txBytes: result.txBytes,
            monthlyTimeSeconds: result.monthlyTimeSeconds, scheme: s.simSlotScheme)
        traffic = ledger.summary(for: s.activeSim, scheme: s.simSlotScheme)
    }

    func refresh() async {
        guard !busy, page != .settings else { return }
        let token = generation
        let selected = page
        busy = true
        defer { if token == generation { busy = false } }
        do {
            let result = try await router.fetchOverview(ip: ip, allowSessionAuth: unlocked)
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
                    userIpAddr: result.userIpAddr, localIdentity: LocalNetworkIdentity())
                guard token == generation else { return }
                clients = devices.online
            default: break
            }
        } catch {
            if token == generation && !Task.isCancelled {
                failure = error.localizedDescription
                messages = []
                clients = []
            }
        }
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
}
