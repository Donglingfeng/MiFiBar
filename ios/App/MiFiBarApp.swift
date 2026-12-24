import BackgroundTasks
import SwiftUI
import UIKit

@main
struct MiFiBarApp: App {
    @StateObject private var live = LiveMonitor()
    @StateObject private var model = Dashboard()
    @Environment(\.scenePhase) private var phase
    @AppStorage("bgRefreshEnabled") private var bgRefreshEnabled = true

    static var bgRefreshTaskID: String {
        if let list = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String],
           let first = list.first, !first.isEmpty {
            return first
        }
        return "xyz.rbxt.MiFiBar.refresh"
    }

    static func scheduleBackgroundRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: bgRefreshTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    static func cancelBackgroundRefresh() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: bgRefreshTaskID)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(live)
                .onOpenURL { url in
                    if url.scheme == "mifibar", url.host == "home" {
                        model.page = .home
                        Task { await model.refresh() }
                    }
                }
                .onChange(of: model.updated) { _, time in
                    if time != nil && phase == .active { live.publish(model) }
                }
                .onChange(of: model.failure) { _, error in
                    if error != nil { live.pause() }
                }
                .onChange(of: model.ip) { _, _ in live.stop() }
                .overlay {
                    if phase != .active {
                        Color(uiColor: .systemBackground).ignoresSafeArea()
                            .overlay(Label("MiFiBar", systemImage: "wifi").font(.title.bold()))
                    }
                }
                .onChange(of: phase) { _, next in
                    if next == .background {
                        model.flushWidgetSnapshot()
                        live.pause()
                        model.disconnect()
                        if bgRefreshEnabled {
                            Self.scheduleBackgroundRefresh()
                        } else {
                            Self.cancelBackgroundRefresh()
                        }
                    }
                    if next == .active { live.restore() }
                }
        }
        .backgroundTask(.appRefresh(Self.bgRefreshTaskID)) {
            let enabled = UserDefaults.standard.object(forKey: "bgRefreshEnabled") == nil
                ? true
                : UserDefaults.standard.bool(forKey: "bgRefreshEnabled")
            if enabled {
                await Self.scheduleBackgroundRefresh()
            }
            let gateway = UserDefaults.standard.string(forKey: "gateway")
            let allowAuto = UserDefaults.standard.object(forKey: "autoLoginSavedPassword") == nil
                ? true
                : UserDefaults.standard.bool(forKey: "autoLoginSavedPassword")
            _ = await SharedTelemetryRefresher.refresh(
                gateway: gateway,
                allowSavedAuth: allowAuto,
                updateLiveActivities: true,
                reloadWidgets: true
            )
        }
    }
}

private struct RootView: View {
    @State private var retry = 0
    @State private var composing = false
    @EnvironmentObject private var m: Dashboard
    @Environment(\.scenePhase) private var phase

    var body: some View {
        TabView(selection: $m.page) {
            panel("概览") { Overview() }
                .tabItem { Label("概览", systemImage: "gauge.with.dots.needle.50percent") }.tag(Page.home)
            panel("蜂窝网络") { Radio() }
                .tabItem { Label("网络", systemImage: "antenna.radiowaves.left.and.right") }.tag(Page.radio)
            panel("短信", messaging: true) { Inbox() }
                .tabItem { Label("短信", systemImage: "message") }.badge(m.info?.unreadSmsCount ?? 0).tag(Page.inbox)
            panel("在线设备") { Clients() }
                .tabItem { Label("设备", systemImage: "laptopcomputer.and.iphone") }.tag(Page.clients)
            NavigationStack { SettingsPane() }
                .tabItem { Label("设置", systemImage: "gearshape") }.tag(Page.settings)
        }
        .sheet(isPresented: $composing) {
            SmsComposerView(initialRecipient: "", isReply: false)
        }
        .onChange(of: phase) { _, next in
            if next == .background { composing = false }
        }
        .task(id: "\(phase == .active)-\(m.page)-\(retry)") {
            guard phase == .active, m.page != .settings else { return }
            while !Task.isCancelled {
                if m.busy {
                    try? await Task.sleep(for: .milliseconds(250))
                    continue
                }
                await m.refresh()
                if m.failure != nil || m.page == .inbox || m.page == .clients { break }
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .alert("MiFiBar", isPresented: Binding(get: { m.notice != nil }, set: { if !$0 { m.notice = nil } })) {
            Button("好") { m.notice = nil }
        } message: { Text(m.notice ?? "") }
    }

    private func manualRefresh() async {
        let failed = m.failure != nil
        await m.refresh()
        if failed && m.failure == nil && (m.page == .home || m.page == .radio) {
            retry += 1
        }
    }

    private func panel<Content: View>(_ title: String, messaging: Bool = false, @ViewBuilder content: () -> Content) -> some View {
        NavigationStack {
            List {
                if let failure = m.failure {
                    ContentUnavailableView {
                        Label(m.info?.isLockedAwaitingReadPassword == true ? "需要登录" : "读取失败",
                              systemImage: m.info?.isLockedAwaitingReadPassword == true ? "lock" : "wifi.exclamationmark")
                    } description: {
                        Text(failure)
                        Text("请确认已连接随身 Wi-Fi，允许本地网络访问，并核对网关 \(m.ip)。")
                    } actions: {
                        Button {
                            Task { await manualRefresh() }
                        } label: {
                            if m.busy { ProgressView() } else { Text("重新连接") }
                        }
                        .primaryAction().controlSize(.large).disabled(m.busy)
                        Button("检查设置") { m.page = .settings }.buttonStyle(.borderless)
                    }
                    .padding(.vertical, 35).listRowBackground(Color.clear)
                } else if m.info != nil {
                    content()
                } else {
                    VStack(spacing: 14) {
                        ProgressView().controlSize(.large)
                        Text("正在连接随身 Wi-Fi").font(.headline)
                        Text(m.ip).font(.subheadline).foregroundStyle(.secondary)
                        Button("检查设置") { m.page = .settings }.buttonStyle(.borderless)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 64).listRowBackground(Color.clear)
                }
            }
            .listSectionSpacing(16)
            .glassPage()
            .contentMargins(.top, 14, for: .scrollContent)
            .navigationTitle(title)
            .refreshable { await manualRefresh() }
            .toolbar {
                if let time = m.updated, m.failure == nil {
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 0) {
                            Text(title).font(.headline)
                            Text("更新于 \(time.formatted(date: .omitted, time: .standard))")
                                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        }.lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    }
                }
                if messaging && m.info != nil && m.failure == nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("写短信", systemImage: "square.and.pencil") { composing = true }
                            .primaryAction()
                            .disabled(!InboxWriteState(dashboard: m).canCompose || m.busy)
                    }
                }
                ToolbarItem(placement: messaging ? .topBarLeading : .topBarTrailing) {
                    Button("刷新", systemImage: "arrow.clockwise") { Task { await manualRefresh() } }
                        .disabled(m.busy)
                }
            }
        }
    }
}

private struct SettingsPane: View {
    private enum Field: Hashable {
        case host, password, quota, usage
    }

    @EnvironmentObject private var m: Dashboard
    @Environment(\.scenePhase) private var phase
    @FocusState private var focusedField: Field?
    @State private var host = ""
    @State private var password = ""
    @State private var remember = true
    @State private var editingConnection = false
    @AppStorage("autoLoginSavedPassword") private var autoLoginSavedPassword = true
    @State private var quota = ""
    @State private var day = 1
    @State private var usage = ""
    @State private var confirmingUsage = false

    private var showingConnectionEditor: Bool {
        !m.unlocked || editingConnection
    }

    var body: some View {
        Form {
            Section {
                if showingConnectionEditor {
                    LabeledContent("网关地址") {
                        TextField("局域网 IPv4", text: $host)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .focused($focusedField, equals: .host)
                    }
                    LabeledContent("管理密码") {
                        SecureField(Vault.read(host) != nil ? "已保存（留空沿用）" : "选填", text: $password)
                            .textContentType(.password)
                            .submitLabel(.done)
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: .password)
                            .onSubmit { focusedField = nil }
                    }
                } else {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.title3)
                            .foregroundStyle(Color.signalGood)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.ip)
                                .font(.body.weight(.semibold))
                                .monospacedDigit()
                            Text(Vault.read(m.ip) != nil ? "已登录 · 密码已安全保存" : "已登录 · 本次会话有效")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("修改") {
                            withAnimation(.snappy(duration: 0.25)) {
                                editingConnection = true
                            }
                        }
                        .font(.subheadline.weight(.medium))
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 2)
                }

                Toggle("记住管理密码", isOn: $remember)
                    .onChange(of: remember) { _, next in
                        if host == m.ip && m.unlocked {
                            m.updateSavedPasswordPreference(remember: next)
                        }
                    }
                if remember || Vault.read(host) != nil {
                    Toggle("打开 App 自动登录", isOn: $autoLoginSavedPassword)
                        .onChange(of: autoLoginSavedPassword) { _, next in
                            SharedAppGroup.autoLoginEnabled = next
                        }
                }

                if showingConnectionEditor {
                    Button {
                        focusedField = nil
                        let secret = password.isEmpty ? (Vault.read(host) ?? "") : password
                        connect(secret)
                    } label: {
                        Text(password.isEmpty && Vault.read(host) == nil ? "只读连接" : "验证密码并连接")
                    }.disabled(m.busy)

                    if m.unlocked {
                        Button("取消修改") {
                            focusedField = nil
                            password = ""
                            host = m.ip
                            withAnimation(.snappy(duration: 0.25)) {
                                editingConnection = false
                            }
                        }
                        .foregroundStyle(.secondary)
                    }
                }

                if host == m.ip && Vault.read(m.ip) != nil {
                    if !m.unlocked {
                        Button("使用已存密码登录") {
                            focusedField = nil
                            if let saved = Vault.read(m.ip) { remember = true; connect(saved) }
                        }.disabled(m.busy)
                    }
                    Button("忘记密码并断开", role: .destructive) {
                        focusedField = nil
                        do {
                            try Vault.remove(m.ip)
                            m.disconnect()
                            password = ""
                            remember = false
                            editingConnection = false
                        } catch {
                            m.notice = error.localizedDescription
                        }
                    }.disabled(m.busy)
                }
                if m.busy { ProgressView() }
                if let error = m.failure { Text(error).foregroundStyle(Color.critical) }
            } header: { Text(m.unlocked ? "已登录 · \(m.ip)" : "设备连接") } footer: { Text("仅在可信 Wi-Fi 下登录。保存密码并开启「打开 App 自动登录」后，启动或回到前台将自动恢复管理权限（可能会使原厂网页退出登录）。") }

            Section {
                NavigationLink {
                    MainWifiSettingsView()
                } label: {
                    LabeledContent {
                        mainWifiStatusLabel
                    } label: {
                        Label("主 Wi-Fi", systemImage: "wifi")
                    }
                }
                NavigationLink {
                    GuestWifiSettingsView()
                } label: {
                    LabeledContent {
                        guestWifiStatusLabel
                    } label: {
                        Label("客人 Wi-Fi", systemImage: "person.2.wave.2")
                    }
                }
                NavigationLink {
                    WifiAdvancedView()
                } label: {
                    Label("Wi-Fi 高级与 WPS / NFC", systemImage: "slider.horizontal.below.rectangle")
                }
            } header: {
                Text("Wi-Fi 设置")
            } footer: {
                Text(m.unlocked ? "管理主 Wi-Fi、客人 Wi-Fi、2.4G/5G 频段开关、信道、休眠及 NFC 配网。" : "登录后可查看和配置主 Wi-Fi、客人 Wi-Fi 及高级参数。")
            }

            Section {
                NavigationLink {
                    LanDhcpSettingsView()
                } label: {
                    Label("路由与 DHCP 设置", systemImage: "server.rack")
                }
                NavigationLink {
                    FirewallHubView()
                } label: {
                    Label("防火墙、VPN、DDNS 与诊断", systemImage: "shield.lefthalf.filled")
                }
                NavigationLink {
                    RouterTrafficAlertView()
                } label: {
                    Label("设备内置流量管控", systemImage: "chart.bar.xaxis")
                }
                NavigationLink {
                    SmsSettingsView()
                } label: {
                    Label("短信中心与参数", systemImage: "envelope.badge")
                }
            } header: {
                Text("路由与进阶功能")
            } footer: {
                Text("涵盖网页后台全部路由、防火墙、端口规则、VPN、DDNS、Ping 诊断与系统日志。")
            }

            Section {
                NavigationLink {
                    DeviceDetailInfoView()
                } label: {
                    Label("详细设备与网络信息", systemImage: "info.circle")
                }
                NavigationLink {
                    AdminPasswordView()
                } label: {
                    Label("修改管理密码", systemImage: "key.fill")
                }
                NavigationLink {
                    DeviceMaintenanceView()
                } label: {
                    Label("电源、指示灯与固件维护", systemImage: "wrench.and.screwdriver")
                }
            } header: {
                Text("设备维护")
            } footer: {
                Text("支持指示灯开关、定时重启、看门狗、固件检查、重启、关机及恢复出厂设置。")
            }

            Section {
                LiveSwitch()
            } header: { Text("锁屏、灵动岛与后台刷新") } footer: {
                Text("前台持续采样；退到后台后，系统会按约 15–30 分钟频率自动静默拉取完整数据，也可直接点小组件/灵动岛上的刷新按钮或使用 iOS「快捷指令」自动化触发「刷新随身 Wi-Fi 状态」。")
            }
            if let t = m.traffic, m.info?.activeSim != nil, host == m.ip, m.failure == nil, !m.busy {
                Section("流量套餐 · \(t.cardLabel)") {
                    amount("套餐额度", value: $quota, field: .quota)
                    Stepper("每月 \(day) 日重置", value: $day, in: 1...28)
                    Button("保存到本机") {
                        focusedField = nil
                        guard let value = Double(quota), value.isFinite, value >= 0 else {
                            m.notice = "请填写有效的套餐额度"
                            return
                        }
                        m.saveQuota(value, day: day)
                        m.notice = "套餐已保存"
                    }
                }
                Section("校准本账期用量") {
                    LabeledContent("当前用量", value: usageText(t.usedGB))
                    amount("运营商已用", value: $usage, field: .usage)
                    Button("校准用量") {
                        focusedField = nil
                        guard let gb = Double(usage), gb.isFinite, gb >= 0 else {
                            m.notice = "请填写有效的已用流量"
                            return
                        }
                        confirmingUsage = true
                    }
                    .alert("将本卡用量调整为 \(usage) GB？", isPresented: $confirmingUsage) {
                        Button("确认校准") {
                            if let gb = Double(usage) { m.calibrate(gb) }
                            usage = ""
                        }
                        Button("取消", role: .cancel) {}
                    } message: { Text("仅修改本机流量账本，不更改设备配置。") }
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") {
                    focusedField = nil
                }
                .fontWeight(.semibold)
            }
        }
        .listSectionSpacing(18)
        .glassPage()
        .navigationTitle("设置")
        .onAppear {
            focusedField = nil
            usage = ""
            host = m.ip
            remember = Vault.read(m.ip) != nil || !m.unlocked
            SharedAppGroup.autoLoginEnabled = autoLoginSavedPassword
            editingConnection = false
            quota = String(m.traffic?.quotaGB ?? 0)
            day = m.traffic?.resetDay ?? 1
            if m.unlocked && m.wifi == nil && !m.wifiLoading {
                Task { await m.loadWifiSettings() }
            }
        }
        .onChange(of: m.unlocked) { _, unlocked in
            if unlocked {
                focusedField = nil
                editingConnection = false
            }
        }
        .onChange(of: host) { _, _ in password = ""; remember = Vault.read(host) != nil || true }
        .onChange(of: phase) { _, next in if next == .background { focusedField = nil; password = "" } }
    }

    @ViewBuilder
    private var guestWifiStatusLabel: some View {
        if !m.unlocked {
            Text("需登录").foregroundStyle(.secondary)
        } else if m.wifiLoading && m.wifi == nil {
            ProgressView().controlSize(.small)
        } else if let w = m.wifi {
            if !w.wifiModuleEnabled {
                Text("Wi-Fi 已关闭").foregroundStyle(.secondary)
            } else if w.guestEnabled {
                Text("已开启").foregroundStyle(Color.signalGood).fontWeight(.medium)
            } else {
                Text("已关闭").foregroundStyle(.secondary)
            }
        } else {
            Text("点击配置").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var mainWifiStatusLabel: some View {
        if !m.unlocked {
            Text("需登录").foregroundStyle(.secondary)
        } else if m.wifiLoading && m.wifi == nil {
            ProgressView().controlSize(.small)
        } else if let ssid = m.wifi?.primaryMainBand?.ssid, !ssid.isEmpty {
            Text(ssid).foregroundStyle(.secondary).lineLimit(1)
        } else {
            Text("点击配置").foregroundStyle(.secondary)
        }
    }

    private func amount(_ title: String, value: Binding<String>, field: Field) -> some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField("0", text: value)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .focused($focusedField, equals: field)
                Text("GB").foregroundStyle(.secondary).fixedSize()
            }
        }
    }

    private func connect(_ secret: String) {
        focusedField = nil
        password = ""
        Task { await m.connect(host, password: secret, remember: remember) }
    }
}
