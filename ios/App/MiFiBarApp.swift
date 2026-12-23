import SwiftUI
import Charts
import UIKit

@main
struct MiFiBarApp: App {
    @StateObject private var live = LiveMonitor()
    @StateObject private var model = Dashboard()
    @Environment(\.scenePhase) private var phase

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
                    if next == .background { live.pause(); model.disconnect() }
                    if next == .active { live.restore() }
                }
        }
    }
}

private struct RootView: View {
    @State private var retry = 0
    @EnvironmentObject private var m: Dashboard
    @Environment(\.scenePhase) private var phase

    var body: some View {
        TabView(selection: $m.page) {
            panel("概览") { Overview() }
                .tabItem { Label("概览", systemImage: "gauge.with.dots.needle.50percent") }.tag(Page.home)
            panel("蜂窝网络") { Radio() }
                .tabItem { Label("网络", systemImage: "antenna.radiowaves.left.and.right") }.tag(Page.radio)
            panel("短信") { Inbox() }
                .tabItem { Label("短信", systemImage: "message") }.badge(m.info?.unreadSmsCount ?? 0).tag(Page.inbox)
            panel("在线设备") { Clients() }
                .tabItem { Label("设备", systemImage: "laptopcomputer.and.iphone") }.tag(Page.clients)
            NavigationStack { SettingsPane() }
                .tabItem { Label("设置", systemImage: "gearshape") }.tag(Page.settings)
        }
        .tint(.teal)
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

    private func panel<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        NavigationStack {
            List {
                if let failure = m.failure {
                    Section {
                        Label("读取失败", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        Text(failure).font(.subheadline)
                        Text("请连接随身 Wi-Fi，允许本地网络访问，并核对网关地址 \(m.ip)。").foregroundStyle(.secondary)
                        Button("检查设置") { m.page = .settings }
                    }.glassRows()
                } else if m.info != nil {
                    content()
                    if let time = m.updated {
                        Text("更新于 \(time.formatted(date: .omitted, time: .standard)) · \(m.ip)")
                            .font(.caption).foregroundStyle(.secondary).listRowBackground(Color.clear)
                    }
                } else {
                    ProgressView("正在连接 \(m.ip)").frame(maxWidth: .infinity).padding().glassRows()
                }
            }
            .glassPage()
            .navigationTitle(title)
            .refreshable { await manualRefresh() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("刷新", systemImage: "arrow.clockwise") { Task { await manualRefresh() } }
                        .disabled(m.busy)
                }
            }
        }
    }
}

private func metric(_ value: Double?, _ unit: String) -> String {
    guard let value, value.isFinite else { return "—" }
    return value.formatted(.number.precision(.fractionLength(1))) + " " + unit
}

private struct Overview: View {
    @EnvironmentObject private var m: Dashboard

    var body: some View {
        if let s = m.info {
            Section {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Label(s.deviceDisplayName, systemImage: "wifi").font(.headline)
                        Spacer()
                        Text(s.networkBadge).bold()
                    }
                    Text([s.carrierName, s.primaryBand ?? "", s.pppStatusText].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.subheadline)
                    HStack {
                        speed("下载", "arrow.down", s.downloadMbps)
                        speed("上传", "arrow.up", s.uploadMbps)
                    }
                }
                .padding(18).crystal(26, tinted: true)
                .listRowInsets(EdgeInsets())
            }.listRowBackground(Color.clear)
            Section {
                HStack {
                    LiveSwitch()
                    Spacer()
                    Text("锁屏 · 灵动岛").font(.caption).foregroundStyle(.secondary)
                }
            }.listRowBackground(Color.clear)

            Section("实时速率 · Mbps") {
                Chart(m.samples) { point in
                    LineMark(x: .value("时间", point.time), y: .value("速率", point.down))
                        .foregroundStyle(by: .value("方向", "下载"))
                    LineMark(x: .value("时间", point.time), y: .value("速率", point.up))
                        .foregroundStyle(by: .value("方向", "上传"))
                }
                .chartForegroundStyleScale(["下载": Color.teal, "上传": Color.orange])
                .chartXAxis(.hidden).frame(height: 144).padding(.vertical, 8)
                .overlay { if m.samples.count < 2 { Text("等待速率采样").foregroundStyle(.secondary) } }
            }.glassRows()
            if let t = m.traffic {
                Section("本卡流量 · \(t.cardLabel)") {
                    LabeledContent("今日", value: metric(t.dailyUsedGB, "GB"))
                    LabeledContent("本账期", value: metric(t.usedGB, "GB"))
                    if t.quotaGB > 0 {
                        ProgressView(value: min(1, max(0, t.progressFraction)))
                            .tint(t.isOverQuota ? .orange : .teal)
                        LabeledContent("套餐", value: metric(t.quotaGB, "GB"))
                    }
                    if t.hasPossibleGap { Text("离线时可能漏记流量，请以运营商账单为准。").foregroundStyle(.orange) }
                }.glassRows()
            }
            Section("设备状态") {
                LabeledContent("CPU 温度", value: s.cpuTempC.map { "\($0) °C" } ?? "—")
                if let battery = s.batteryPercent {
                    LabeledContent("电池", value: "\(battery)%" + (s.isBatteryCharging ? " · 充电中" : ""))
                }
                LabeledContent("固件", value: s.firmwareVersion)
            }.glassRows()
        }
    }

    private func speed(_ title: String, _ icon: String, _ speed: Double?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon).font(.caption)
            Text(metric(speed, "Mbps")).font(.title3.bold()).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.65)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct Radio: View {
    @EnvironmentObject private var m: Dashboard
    @State private var target: SimCardOption?

    var body: some View {
        if let s = m.info {
            Section("无线信号") {
                signal("RSRP", s.rsrp, "dBm", s.rsrpGrade)
                signal("SINR", s.sinr, "dB", s.sinrGrade)
                signal("RSRQ", s.rsrq, "dB", s.rsrqGrade)
                LabeledContent("频段", value: s.bandSummary)
                LabeledContent("PCI", value: s.pciText)
                LabeledContent("调制方式", value: s.modulationSummary)
            }.glassRows()
            Section("SIM 卡") {
                ForEach(s.supportedCards) { sim in
                    Button {
                        target = sim
                    } label: {
                        HStack {
                            Text(sim.fullTitle(for: s.simSlotScheme))
                            Spacer()
                            if sim == s.activeSim { Image(systemName: "checkmark.circle.fill").foregroundStyle(.teal) }
                        }
                    }.disabled(!m.writable || m.busy || sim == s.activeSim || s.supportedCards.count < 2 || s.isDualSimSmartSwitchOn)
                }
                if s.isDualSimSmartSwitchOn { Text("智能切卡已开启，请先在设备后台关闭。") }
                else if !m.writable && s.supportedCards.count > 1 { AccessHint() }
            }.glassRows()
            .alert("切换 SIM 卡？", isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } }), presenting: target) { sim in
                Button("切换") {
                    Task {
                        await m.write { router, ip, state in
                            try await router.switchSim(ip: ip, target: sim, scheme: state.simSlotScheme)
                        }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: { sim in Text("将使用\(sim.fullTitle(for: s.simSlotScheme))，网络会短暂中断。请保持前台运行。") }
        }
    }

    private func signal(_ label: String, _ value: Double?, _ unit: String, _ grade: SignalGrade?) -> some View {
        LabeledContent(label, value: [metric(value, unit), grade?.rawValue ?? ""].joined(separator: "  "))
    }
}

private struct AccessHint: View {
    @EnvironmentObject private var m: Dashboard
    var body: some View {
        if m.info?.writeSupportTier == .verified {
            Button("前往设置，登录后管理") { m.page = .settings }
        } else { Text("当前机型仅支持查看").foregroundStyle(.secondary) }
    }
}

private struct Inbox: View {
    @EnvironmentObject private var m: Dashboard
    @State private var deletion: SmsItem?
    @State private var composing = false

    var body: some View {
        Section {
            if !m.writable { AccessHint() }
            else if let s = m.info, s.activeSim?.isBuiltInESIM(for: s.simSlotScheme) != true {
                Button("写短信", systemImage: "square.and.pencil") { composing = true }
            }
            if m.capacity.total > 0 {
                LabeledContent("已用容量", value: "\(m.capacity.used) / \(m.capacity.total)")
            }
        }.glassRows()
        .sheet(isPresented: $composing) { Composer() }
        Section {
            if m.messages.isEmpty { Text(m.busy ? "读取中…" : "暂未读到短信").foregroundStyle(.secondary) }
            ForEach(m.messages) { item in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        if item.tag == .unread { Circle().fill(.teal).frame(width: 8, height: 8) }
                        Text(item.number).font(.headline)
                        Spacer()
                        Text(item.displayTime).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(item.body).textSelection(.enabled)
                    if let code = item.otpCode {
                        Button("复制验证码 \(code)", systemImage: "doc.on.doc") {
                            UIPasteboard.general.setItems([["public.utf8-plain-text": code]],
                                options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
                            m.notice = "验证码已复制"
                        }.buttonStyle(.borderless)
                    }
                }
                .padding(.vertical, 5)
                .swipeActions(allowsFullSwipe: false) {
                    if m.writable {
                        Button("删除", role: .destructive) { deletion = item }.disabled(m.busy)
                        if item.tag == .unread {
                            Button("已读") {
                                Task { await m.write { router, ip, _ in try await router.markSmsRead(ip: ip, id: item.id) } }
                            }.tint(.blue).disabled(m.busy)
                        }
                    }
                }
            }
        }.glassRows()
        .alert("从设备删除短信？", isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }), presenting: deletion) { item in
            Button("删除", role: .destructive) {
                Task { await m.write { router, ip, _ in try await router.deleteSms(ip: ip, id: item.id) } }
            }
            Button("取消", role: .cancel) {}
        } message: { item in Text("与 \(item.number) 的这条短信将无法恢复。") }
    }
}

private struct Composer: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss
    @State private var number = ""
    @State private var message = ""
    @State private var confirm = false

    var body: some View {
        NavigationStack {
            Form {
                TextField("收件人", text: $number).keyboardType(.phonePad).glassRows()
                TextField("短信内容", text: $message, axis: .vertical).lineLimit(4...10).glassRows()
                Button("发送") { confirm = true }
                    .actionGlass().disabled(number.isEmpty || message.isEmpty || m.busy || !m.writable).glassRows()
            }
            .glassPage()
            .navigationTitle("写短信")
            .toolbar { Button("取消") { dismiss() } }
            .alert("发送给 \(number)？", isPresented: $confirm) {
                Button("发送") {
                    let recipient = number, text = message
                    dismiss()
                    Task {
                        await m.write { router, ip, s in
                            try await router.sendSms(ip: ip, recipient: recipient, body: text,
                                activeSim: s.activeSim, scheme: s.simSlotScheme,
                                smsUsed: m.capacity.used, smsTotal: m.capacity.total)
                        }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: { Text("将通过随身 Wi-Fi 当前 SIM 卡发送，运营商可能收取费用。") }
        }
    }
}

private struct Clients: View {
    @EnvironmentObject private var m: Dashboard
    @State private var selected: ConnectedDevice?
    @State private var name = ""

    var body: some View {
        Section("已连接 · \(m.clients.count)") {
            if !m.writable { AccessHint() }
            if m.clients.isEmpty { Text(m.busy ? "读取中…" : "暂无设备记录") }
            ForEach(m.clients) { device in
                VStack(alignment: .leading, spacing: 5) {
                    Text(device.name.isEmpty ? "未命名设备" : device.name).font(.headline)
                    Text(device.ip + " · " + device.displayMac).font(.caption).foregroundStyle(.secondary)
                    if m.writable {
                        Button("修改备注") { name = device.name; selected = device }
                            .buttonStyle(.borderless).disabled(m.busy)
                    }
                }
            }
        }.glassRows()
        .alert("修改设备备注", isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }), presenting: selected) { device in
            TextField("名称", text: $name)
            Button("保存") {
                let newName = name
                Task {
                    await m.write { router, ip, _ in
                        try await router.renameDevice(ip: ip, wireMac: device.wireMac,
                            rawWireMac: device.rawWireMac, newName: newName)
                    }
                }
            }
            Button("取消", role: .cancel) {}
        }
    }
}

private struct SettingsPane: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.scenePhase) private var phase
    @State private var host = ""
    @State private var password = ""
    @State private var remember = false
    @State private var quota = ""
    @State private var day = 1
    @State private var usage = ""
    @State private var confirmingUsage = false

    var body: some View {
        Form {
            Section {
                TextField("局域网 IPv4", text: $host).keyboardType(.decimalPad)
                SecureField("管理密码（可选）", text: $password).textContentType(.password)
                Toggle("在此 iPhone 钥匙串保存", isOn: $remember)
                Button(password.isEmpty ? "只读连接" : "验证密码并连接") {
                    connect(password)
                }.disabled(m.busy)
                if host == m.ip && Vault.read(m.ip) != nil {
                    Button("使用已存密码登录") {
                        if let saved = Vault.read(m.ip) { remember = true; connect(saved) }
                    }.disabled(m.busy)
                    Button("忘记密码并断开", role: .destructive) {
                        do { try Vault.remove(m.ip); m.disconnect(); password = ""; remember = false }
                        catch { m.notice = error.localizedDescription }
                    }.disabled(m.busy)
                }
                if m.busy { ProgressView() }
                if let error = m.failure { Text(error).foregroundStyle(.orange) }
            } header: { Text(m.unlocked ? "已登录 · \(m.ip)" : "设备连接") } footer: { Text("仅在可信 Wi-Fi 下登录。设备使用局域网 HTTP，登录可能使原厂网页退出。进入后台会断开登录。") }.glassRows()

            Section("锁屏和灵动岛") {
                LiveSwitch()
                Text("仅前台更新，离开后显示暂停。桌面小组件的网关请长按组件单独设置。")
                    .font(.footnote).foregroundStyle(.secondary)
            }.glassRows()
            if let t = m.traffic, m.info?.activeSim != nil, host == m.ip, m.failure == nil, !m.busy {
                Section("流量套餐 · \(t.cardLabel)") {
                    TextField("套餐额度（GB）", text: $quota).keyboardType(.decimalPad)
                    Stepper("每月 \(day) 日重置", value: $day, in: 1...28)
                    Button("保存到本机") {
                        guard let value = Double(quota), value.isFinite, value >= 0 else {
                            m.notice = "请填写有效的套餐额度"
                            return
                        }
                        m.saveQuota(value, day: day)
                        m.notice = "套餐已保存"
                    }
                }.glassRows()
                Section("校准本账期用量") {
                    LabeledContent("当前用量", value: metric(t.usedGB, "GB"))
                    TextField("运营商显示的已用流量（GB）", text: $usage).keyboardType(.decimalPad)
                    Button("校准用量") {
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
                }.glassRows()
            }
        }
        .glassPage()
        .navigationTitle("设置")
        .onAppear {
            usage = ""
            host = m.ip
            remember = Vault.read(m.ip) != nil
            quota = String(m.traffic?.quotaGB ?? 0)
            day = m.traffic?.resetDay ?? 1
        }
        .onChange(of: host) { _, _ in password = ""; remember = false }
        .onChange(of: phase) { _, next in if next == .background { password = "" } }
    }

    private func connect(_ secret: String) {
        password = ""
        Task { await m.connect(host, password: secret, remember: remember) }
    }
}
