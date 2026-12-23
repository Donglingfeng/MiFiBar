import SwiftUI

struct WifiAdvancedView: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss

    @State private var adv: WifiAdvancedSnapshot?
    @State private var loading = false
    @State private var errorText: String?

    @State private var bandSteering = false
    @State private var apMultiIsolation = false
    @State private var chipMode = "chip1"
    @State private var coverage: WifiCoverageLevel = .long
    @State private var sleepDuration: WifiSleepDuration = .never

    @State private var selectedChip = 0
    @State private var channel = "0"
    @State private var bandWidth = "0"
    @State private var wifi5Compat = false

    @State private var nfcEnabled = false
    @State private var nfcTarget: NfcTargetAp = .main24g

    @State private var confirmingDualBand = false
    @State private var confirmingChipSave = false
    @State private var confirmingWps = false

    private let channels24g: [(label: String, value: String)] = [
        ("自动", "0"), ("1", "1"), ("2", "2"), ("3", "3"), ("4", "4"),
        ("5", "5"), ("6", "6"), ("7", "7"), ("8", "8"), ("9", "9"),
        ("10", "10"), ("11", "11"), ("12", "12"), ("13", "13")
    ]
    private let channels5g: [(label: String, value: String)] = [
        ("自动", "0"), ("36", "36"), ("40", "40"), ("44", "44"), ("48", "48"),
        ("149", "149"), ("153", "153"), ("157", "157"), ("161", "161"), ("165", "165")
    ]
    private let bandwidths24g: [(label: String, value: String)] = [
        ("20 MHz", "0"), ("20/40 MHz", "1"), ("40 MHz", "2")
    ]
    private let bandwidths5g: [(label: String, value: String)] = [
        ("20 MHz", "0"), ("20/40 MHz", "1"), ("20/40/80 MHz", "4")
    ]

    private var supportsConcurrentDualBand: Bool {
        adv?.activeChipMode == "chip1_2"
    }

    private var activeChipConfig: WifiChipAdvancedConfig? {
        guard let adv else { return nil }
        if adv.activeChipMode == "chip2" {
            return adv.chip5g ?? adv.chip24g
        }
        if adv.activeChipMode == "chip1" {
            return adv.chip24g ?? adv.chip5g
        }
        return selectedChip == 1 ? (adv.chip5g ?? adv.chip24g) : (adv.chip24g ?? adv.chip5g)
    }

    private var availableNfcTargets: [NfcTargetAp] {
        guard let adv else { return [.main24g, .guest24g] }
        if adv.bandSteeringEnabled {
            return [.main24g, .guest24g]
        }
        if adv.activeChipMode == "chip1" {
            return [.main24g, .guest24g]
        }
        if adv.activeChipMode == "chip2" {
            return [.main5g, .guest5g]
        }
        return NfcTargetAp.allCases
    }

    var body: some View {
        Form {
            if !m.unlocked {
                Section {
                    ContentUnavailableView {
                        Label("需要管理权限", systemImage: "lock.shield")
                    } description: {
                        Text("管理 Wi-Fi 高级参数、WPS 与 NFC 需要在设置中输入管理密码登录。")
                    } actions: {
                        Button("前往设置登录") { m.page = .settings; dismiss() }.primaryAction()
                    }
                    .padding(.vertical, 24)
                }
                .listRowBackground(Color.clear)
            } else if loading && adv == nil {
                Section {
                    VStack(spacing: 12) {
                        ProgressView().controlSize(.large)
                        Text("正在读取 Wi-Fi 高级配置…").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                }
                .listRowBackground(Color.clear)
            } else if let adv {
                if let errorText {
                    Section {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(Color.critical)
                    }
                }

                Section {
                    Picker("当前工作频段", selection: $chipMode) {
                        if supportsConcurrentDualBand {
                            Text("双频并发 (2.4G + 5G)").tag("chip1_2")
                        }
                        Text("2.4 GHz").tag("chip1")
                        Text("5 GHz").tag("chip2")
                    }
                    .disabled(!m.writable || m.busy)

                    Toggle("多 SSID 之间隔离", isOn: $apMultiIsolation)
                        .disabled(!m.writable || m.busy)

                    if m.writable && (apMultiIsolation != adv.apMultiIsolation || chipModeChanged(adv)) {
                        Button("应用频段设置") {
                            confirmingDualBand = true
                        }
                        .fontWeight(.semibold)
                        .disabled(m.busy)
                    }
                } header: {
                    Text("Wi-Fi 频段切换")
                } footer: {
                    Text(supportsConcurrentDualBand
                         ? "支持同时开启 2.4 GHz 与 5 GHz，或仅开启单个频段以省电。"
                         : "当前设备固件支持在 2.4 GHz 与 5 GHz 之间二选一工作（单频切换）；若后续固件开启双频并发，App 将自动适配显示。")
                }

                Section {
                    Picker("信号覆盖强度", selection: $coverage) {
                        ForEach(WifiCoverageLevel.allCases) { level in
                            Text(level.title).tag(level)
                        }
                    }
                    .disabled(!m.writable || m.busy)
                    .onChange(of: coverage) { _, next in
                        guard m.writable, next != adv.coverage else { return }
                        Task {
                            let ok = await m.runRouterWrite(successNotice: "发射强度已调整为\(next.title)", refreshOverview: false) { router, ip in
                                try await router.setWifiCoverage(ip: ip, level: next)
                            }
                            if ok { await reload() } else { coverage = adv.coverage }
                        }
                    }

                    Picker("Wi-Fi 无连接休眠", selection: $sleepDuration) {
                        ForEach(WifiSleepDuration.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .disabled(!m.writable || m.busy)
                    .onChange(of: sleepDuration) { _, next in
                        guard m.writable, next != adv.sleepDuration else { return }
                        Task {
                            let ok = await m.runRouterWrite(successNotice: "Wi-Fi 休眠时长已保存", refreshOverview: false) { router, ip in
                                try await router.setWifiSleepDuration(ip: ip, duration: next)
                            }
                            if ok { await reload() } else { sleepDuration = adv.sleepDuration }
                        }
                    }
                } header: {
                    Text("功耗与信号覆盖")
                } footer: {
                    Text("无设备连接达到设定时间后，随身 Wi-Fi 将自动休眠以节省电量。")
                }

                if let chip = activeChipConfig {
                    Section {
                        if adv.activeChipMode == "chip1_2" && adv.chip24g != nil && adv.chip5g != nil {
                            Picker("频段", selection: $selectedChip) {
                                Text("2.4 GHz").tag(0)
                                Text("5 GHz").tag(1)
                            }
                            .pickerStyle(.segmented)
                            .listRowSeparator(.hidden)
                        }

                        let chOptions = chip.chipIndex == 1 ? channels5g : channels24g
                        let bwOptions = chip.chipIndex == 1 ? bandwidths5g : bandwidths24g

                        Picker("信道", selection: $channel) {
                            ForEach(chOptions, id: \.value) { opt in
                                Text(opt.label).tag(opt.value)
                            }
                        }
                        .disabled(!m.writable || m.busy)

                        Picker("频宽", selection: $bandWidth) {
                            ForEach(bwOptions, id: \.value) { opt in
                                Text(opt.label).tag(opt.value)
                            }
                        }
                        .disabled(!m.writable || m.busy)

                        Toggle("Wi-Fi 6 模式", isOn: Binding(
                            get: { !wifi5Compat },
                            set: { wifi5Compat = !$0 }
                        ))
                        .disabled(!m.writable || m.busy)

                        if m.writable && (channel != chip.channel || bandWidth != chip.bandWidth || wifi5Compat != chip.wifi5Compatible) {
                            Button("保存 \(chip.bandTitle) 射频参数") {
                                confirmingChipSave = true
                            }
                            .fontWeight(.semibold)
                            .disabled(m.busy)
                        }
                    } header: {
                        Text("信道与频宽 · \(chip.bandTitle)")
                    } footer: {
                        Text("若部分老旧设备搜不到 Wi-Fi 6 热点，可关闭「Wi-Fi 6 模式」切回 Wi-Fi 5 兼容模式。")
                    }
                }

                Section {
                    HStack {
                        Label("WPS 一键配对 (PBC)", systemImage: "wave.3.right.circle")
                        Spacer()
                        if adv.wpsActive24g || adv.wpsActive5g {
                            Text("配对中…")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(Color.downlink)
                        } else if m.writable {
                            Button("开启 WPS") {
                                confirmingWps = true
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(m.busy || !adv.wifiModuleEnabled)
                        }
                    }

                    Toggle("NFC 碰一碰配网", isOn: $nfcEnabled)
                        .disabled(!m.writable || m.busy)

                    if nfcEnabled {
                        Picker("NFC 共享网络", selection: $nfcTarget) {
                            ForEach(availableNfcTargets) { item in
                                Text(item.title(bandSteering: adv.bandSteeringEnabled)).tag(item)
                            }
                        }
                        .disabled(!m.writable || m.busy)
                    }

                    if m.writable && (nfcEnabled != adv.nfcEnabled || (nfcEnabled && nfcTarget != adv.nfcTarget)) {
                        Button("保存 NFC 设置") {
                            let en = nfcEnabled
                            let target = nfcTarget
                            Task {
                                let ok = await m.runRouterWrite(successNotice: "NFC 配网设置已保存", refreshOverview: false) { router, ip in
                                    try await router.updateNfcSettings(ip: ip, enabled: en, target: target)
                                }
                                if ok { await reload() }
                            }
                        }
                        .fontWeight(.semibold)
                        .disabled(m.busy)
                    }
                } header: {
                    Text("便捷配网（WPS / NFC）")
                } footer: {
                    Text("开启 NFC 后，支持 NFC 的手机轻碰设备感应区即可自动连接指定 Wi-Fi。")
                }
            } else {
                Section {
                    ContentUnavailableView {
                        Label("读取失败", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(errorText ?? "无法读取 Wi-Fi 高级配置")
                    } actions: {
                        Button("重试") { Task { await reload() } }.primaryAction()
                    }
                    .padding(.vertical, 24)
                }
                .listRowBackground(Color.clear)
            }
        }
        .listSectionSpacing(16)
        .glassPage()
        .navigationTitle("Wi-Fi 高级设置")
        .toolbar(.hidden, for: .tabBar)
        .refreshable { await reload() }
        .toolbar {
            if m.unlocked {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("刷新", systemImage: "arrow.clockwise") {
                        Task { await reload() }
                    }
                    .disabled(loading || m.busy)
                }
            }
        }
        .task {
            if m.unlocked { await reload() }
        }
        .onChange(of: selectedChip) { _, _ in syncChipDraft() }
        .alert("应用 Wi-Fi 频段设置？", isPresented: $confirmingDualBand) {
            Button("确认应用") {
                let nextIsolate = apMultiIsolation
                let nextChip = chipMode
                let guestOn = m.wifi?.guestEnabled ?? false
                Task {
                    let ok = await m.runRouterWrite(successNotice: "Wi-Fi 频段设置已应用", refreshOverview: false) { router, ip in
                        try await router.setWifiChipMode(
                            ip: ip,
                            chipEnum: nextChip,
                            guestEnabled: guestOn,
                            apMultiIsolation: nextIsolate
                        )
                    }
                    if ok {
                        await reload()
                        await m.loadWifiSettings()
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("修改频段开关时，Wi-Fi 会短暂重启，所有已连接设备需要重新连接。")
        }
        .alert("保存射频参数？", isPresented: $confirmingChipSave) {
            Button("确认保存") {
                guard var cfg = activeChipConfig else { return }
                cfg.channel = channel
                cfg.bandWidth = bandWidth
                cfg.wifi5Compatible = wifi5Compat
                let updated = cfg
                Task {
                    let ok = await m.runRouterWrite(successNotice: "\(updated.bandTitle) 射频参数已保存", refreshOverview: false) { router, ip in
                        try await router.updateWifiChipAdvanced(ip: ip, config: updated)
                    }
                    if ok { await reload() }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("修改信道或频宽会导致 Wi-Fi 短暂断开重连。")
        }
        .alert("启动 WPS 配对？", isPresented: $confirmingWps) {
            Button("立即启动") {
                let isSteering = adv?.bandSteeringEnabled == true
                let chip = selectedChip
                Task {
                    let ok = await m.runRouterWrite(successNotice: "已启动 WPS 配对（有效期约 2 分钟）", refreshOverview: false) { router, ip in
                        try await router.triggerWps(ip: ip, chipIndex: chip, accessPointIndex: 0, bandSteering: isSteering)
                    }
                    if ok { await reload() }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("启动后 2 分钟内，支持 WPS 的设备可免密接入主 Wi-Fi。")
        }
    }

    private func chipModeChanged(_ current: WifiAdvancedSnapshot) -> Bool {
        let currentEnum = current.activeChipMode == "chip1" ? "chip1" : (current.activeChipMode == "chip2" ? "chip2" : "chip1_2")
        return chipMode != currentEnum
    }

    private func reload() async {
        loading = true
        errorText = nil
        defer { loading = false }
        do {
            let loaded = try await m.runRouterRead { router, ip, allow in
                try await router.fetchWifiAdvanced(ip: ip, allowUnverifiedWrites: allow)
            }
            adv = loaded
            bandSteering = loaded.bandSteeringEnabled
            apMultiIsolation = loaded.apMultiIsolation
            chipMode = loaded.activeChipMode == "chip1" ? "chip1" : (loaded.activeChipMode == "chip2" ? "chip2" : "chip1_2")
            selectedChip = loaded.activeChipMode == "chip2" ? 1 : 0
            coverage = loaded.coverage
            sleepDuration = loaded.sleepDuration
            nfcEnabled = loaded.nfcEnabled
            let allowedNfc = loaded.activeChipMode == "chip2"
                ? [NfcTargetAp.main5g, .guest5g]
                : (loaded.activeChipMode == "chip1" ? [NfcTargetAp.main24g, .guest24g] : NfcTargetAp.allCases)
            nfcTarget = allowedNfc.contains(loaded.nfcTarget) ? loaded.nfcTarget : (allowedNfc.first ?? .main24g)
            syncChipDraft()
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func syncChipDraft() {
        guard let chip = activeChipConfig else { return }
        channel = chip.channel
        bandWidth = chip.bandWidth
        wifi5Compat = chip.wifi5Compatible
    }
}
