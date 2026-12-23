import SwiftUI
import UIKit

// MARK: - Device Detail Info (#network_info)

struct DeviceDetailInfoView: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss

    @State private var detail: DeviceDetailInfo?
    @State private var loading = false
    @State private var errorText: String?

    var body: some View {
        List {
            if !m.unlocked {
                Section {
                    ContentUnavailableView {
                        Label("需要管理权限", systemImage: "lock.shield")
                    } description: {
                        Text("查看 IMEI、ICCID、WAN IP 与基站小区详情需要在设置中登录。")
                    } actions: {
                        Button("前往设置登录") { m.page = .settings; dismiss() }.primaryAction()
                    }
                    .padding(.vertical, 24)
                }
                .listRowBackground(Color.clear)
            } else if loading && detail == nil {
                Section {
                    VStack(spacing: 12) {
                        ProgressView().controlSize(.large)
                        Text("正在读取设备详细信息…").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                }
                .listRowBackground(Color.clear)
            } else if let d = detail {
                Section("设备标识") {
                    copyRow("型号", d.modelName.isEmpty ? (m.info?.modelName ?? "—") : d.modelName)
                    if !d.marketName.isEmpty { copyRow("设备名称", d.marketName) }
                    copyRow("IMEI", d.imei)
                    copyRow("软件版本", d.softwareVersion)
                    if !d.hardwareVersion.isEmpty { copyRow("硬件版本", d.hardwareVersion) }
                    if !d.webVersion.isEmpty { copyRow("Web 版本", d.webVersion) }
                }
                Section("SIM 与基站") {
                    copyRow("ICCID", d.iccid)
                    copyRow("IMSI", d.imsi)
                    copyRow("网络类型", d.networkType == "NO_SERVICE" ? "无服务 (NO_SERVICE)" : (d.networkType.isEmpty ? (m.info?.networkBadge ?? "") : d.networkType))
                    copyRow("小区 ID (Cell ID)", d.cellId)
                    copyRow("位置区 (LAC / TAC)", d.lac)
                    copyRow("物理小区 (PCI)", d.pci.isEmpty ? (m.info?.pciText == "—" ? "" : (m.info?.pciText ?? "")) : d.pci)
                }
                Section("网络地址") {
                    copyRow("WAN IPv4", d.wanIpv4)
                    if !d.wanIpv6.isEmpty { copyRow("WAN IPv6", d.wanIpv6) }
                    copyRow("主 DNS", d.dnsPrimary)
                    if !d.dnsSecondary.isEmpty { copyRow("备 DNS", d.dnsSecondary) }
                    copyRow("LAN 网关", d.lanIp)
                    copyRow("LAN MAC", d.lanMac)
                }
            } else {
                Section {
                    ContentUnavailableView {
                        Label("读取失败", systemImage: "info.circle")
                    } description: {
                        Text(errorText ?? "无法读取设备详细信息")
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
        .navigationTitle("详细设备信息")
        .toolbar(.hidden, for: .tabBar)
        .refreshable { await reload() }
        .task { if m.unlocked { await reload() } }
    }

    @ViewBuilder
    private func copyRow(_ label: String, _ value: String) -> some View {
        let shown = value.isEmpty ? "—" : value
        Group {
            if shown.count > 22 {
                VStack(alignment: .leading, spacing: 5) {
                    Text(label)
                        .font(.body)
                        .foregroundStyle(.primary)
                    Text(shown)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .padding(.vertical, 2)
            } else {
                LabeledContent(label) {
                    Text(shown)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .textSelection(.enabled)
                }
            }
        }
        .contextMenu {
            if !value.isEmpty {
                Button("复制", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = value
                    m.notice = "已复制 \(label)"
                }
            }
        }
    }

    private func reload() async {
        loading = true
        errorText = nil
        defer { loading = false }
        do {
            detail = try await m.runRouterRead { router, ip, allow in
                try await router.fetchDeviceDetailInfo(ip: ip, allowUnverifiedWrites: allow)
            }
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - Offline Devices (#offline_info)

struct OfflineDevicesView: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss

    @State private var devices: [OfflineDevice] = []
    @State private var loading = false
    @State private var errorText: String?

    var body: some View {
        List {
            if !m.unlocked {
                Section {
                    ContentUnavailableView {
                        Label("需要管理权限", systemImage: "lock.shield")
                    } description: {
                        Text("查看历史离线设备需要在设置中登录。")
                    } actions: {
                        Button("前往设置登录") { m.page = .settings; dismiss() }.primaryAction()
                    }
                    .padding(.vertical, 24)
                }
                .listRowBackground(Color.clear)
            } else if loading && devices.isEmpty {
                ProgressView("正在读取离线设备…").frame(maxWidth: .infinity).padding(.vertical, 40)
                    .listRowBackground(Color.clear)
            } else if devices.isEmpty {
                ContentUnavailableView("暂无离线设备记录", systemImage: "clock.arrow.circlepath")
                    .padding(.vertical, 32)
                    .listRowBackground(Color.clear)
            } else {
                Section("历史离线设备 · \(devices.count)") {
                    ForEach(devices) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.name.isEmpty ? item.mac.uppercased() : item.name)
                                .font(.headline)
                            HStack(spacing: 8) {
                                Text(item.mac.uppercased()).font(.caption.monospaced())
                                if !item.ip.isEmpty {
                                    Text("·")
                                    Text(item.ip).font(.caption.monospacedDigit())
                                }
                            }
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            if let errorText {
                Section {
                    Label(errorText, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(Color.critical)
                }
            }
        }
        .listSectionSpacing(16)
        .glassPage()
        .navigationTitle("离线设备")
        .toolbar(.hidden, for: .tabBar)
        .refreshable { await reload() }
        .task { if m.unlocked { await reload() } }
    }

    private func reload() async {
        loading = true
        errorText = nil
        defer { loading = false }
        do {
            devices = try await m.runRouterRead { router, ip, allow in
                try await router.fetchOfflineDevices(ip: ip, allowUnverifiedWrites: allow)
            }
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - Network Diagnostics (#diagnosis / #ping_log)

struct NetworkDiagnosticsView: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss

    @State private var mode: DiagToolMode = .ping
    @State private var targetHost = "223.5.5.5"
    @State private var pingCount = 4
    @State private var running = false
    @State private var output = ""
    @State private var errorText: String?

    var body: some View {
        Form {
            if !m.unlocked {
                Section {
                    ContentUnavailableView {
                        Label("需要管理权限", systemImage: "lock.shield")
                    } description: {
                        Text("使用路由器 Ping / 路由追踪 / DNS 诊断需要在设置中登录。")
                    } actions: {
                        Button("前往设置登录") { m.page = .settings; dismiss() }.primaryAction()
                    }
                    .padding(.vertical, 24)
                }
                .listRowBackground(Color.clear)
            } else {
                Section("诊断参数") {
                    Picker("诊断类型", selection: $mode) {
                        ForEach(DiagToolMode.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)

                    LabeledContent("目标主机") {
                        TextField("域名或 IP（如 223.5.5.5）", text: $targetHost)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    if mode == .ping {
                        Stepper("Ping 次数：\(pingCount) 次", value: $pingCount, in: 1...10)
                            .monospacedDigit()
                    }

                    Button {
                        Task { await runDiag() }
                    } label: {
                        HStack {
                            Spacer()
                            if running { ProgressView().padding(.trailing, 6) }
                            Text(running ? "正在诊断…" : "开始 \(mode.title)")
                                .fontWeight(.semibold)
                            Spacer()
                        }
                    }
                    .primaryAction()
                    .disabled(running || m.busy || !m.writable || targetHost.trimmingCharacters(in: .whitespaces).isEmpty)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 2, trailing: 0))
                }

                if let errorText {
                    Section {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote).foregroundStyle(Color.critical)
                    }
                }

                if !output.isEmpty {
                    Section("诊断输出") {
                        Text(output)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .listSectionSpacing(16)
        .glassPage()
        .navigationTitle("网络诊断")
        .toolbar(.hidden, for: .tabBar)
    }

    private func runDiag() async {
        running = true
        errorText = nil
        defer { running = false }
        do {
            output = try await m.runRouterRead { router, ip, allow in
                try await router.runNetworkDiagnostic(ip: ip, host: targetHost, mode: mode, pingCount: pingCount, allowUnverifiedWrites: allow)
            }
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - Router Built-in Traffic Alert (#traffic_alert)

struct RouterTrafficAlertView: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss

    @State private var settings = RouterTrafficAlertSettings()
    @State private var limitText = "100"
    @State private var loading = false
    @State private var loaded = false
    @State private var errorText: String?

    var body: some View {
        Form {
            if !m.unlocked {
                Section {
                    ContentUnavailableView {
                        Label("需要管理权限", systemImage: "lock.shield")
                    } description: {
                        Text("配置设备内置流量套餐限额与超额断网需要在设置中登录。")
                    } actions: {
                        Button("前往设置登录") { m.page = .settings; dismiss() }.primaryAction()
                    }
                    .padding(.vertical, 24)
                }
                .listRowBackground(Color.clear)
            } else if loading && !loaded {
                ProgressView("正在读取路由器流量提醒配置…").frame(maxWidth: .infinity).padding(.vertical, 40)
                    .listRowBackground(Color.clear)
            } else {
                if let errorText {
                    Section {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote).foregroundStyle(Color.critical)
                    }
                }
                Section {
                    Toggle("启用设备流量限额", isOn: $settings.enabled)
                        .disabled(!m.writable || m.busy)
                    if settings.enabled {
                        LabeledContent("月度限额") {
                            HStack(spacing: 6) {
                                TextField("100", text: $limitText)
                                    .keyboardType(.decimalPad)
                                    .multilineTextAlignment(.trailing)
                                    .monospacedDigit()
                                Text("GB").foregroundStyle(.secondary)
                            }
                        }
                        Stepper("提醒阈值：\(settings.alertPercent)%", value: $settings.alertPercent, in: 10...100, step: 5)
                            .monospacedDigit()
                        Toggle("超额后自动断开移动数据", isOn: $settings.disconnectWhenOverLimit)
                    }
                    Toggle("每月自动清零设备统计", isOn: $settings.autoClearEnabled)
                    if settings.autoClearEnabled {
                        Stepper("每月 \(settings.clearDay) 日清零", value: $settings.clearDay, in: 1...28)
                    }
                } header: {
                    Text("设备内置流量管控")
                } footer: {
                    Text("此项修改写入路由器本身，与 iPhone 本机流量账本相互独立。开启超额断网可防止流量超支。")
                }

                if m.writable {
                    Section {
                        Button {
                            var updated = settings
                            updated.limitGB = Double(limitText) ?? settings.limitGB
                            Task {
                                let ok = await m.runRouterWrite(successNotice: "路由器流量管控已保存", refreshOverview: false) { router, ip in
                                    try await router.saveTrafficAlertSettings(ip: ip, settings: updated)
                                }
                                if ok { await reload() }
                            }
                        } label: {
                            HStack { Spacer(); Text("保存设置").fontWeight(.semibold); Spacer() }
                        }
                        .primaryAction()
                        .disabled(m.busy)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 2, trailing: 0))
                    }
                }
            }
        }
        .listSectionSpacing(16)
        .glassPage()
        .navigationTitle("设备流量管控")
        .toolbar(.hidden, for: .tabBar)
        .task { if m.unlocked { await reload() } }
    }

    private func reload() async {
        loading = true
        errorText = nil
        defer { loading = false }
        do {
            let s = try await m.runRouterRead { router, ip, allow in
                try await router.fetchTrafficAlertSettings(ip: ip, allowUnverifiedWrites: allow)
            }
            settings = s
            limitText = String(format: "%.0f", s.limitGB)
            loaded = true
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - SMS Center Settings (#sms_setting)

struct SmsSettingsView: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss

    @State private var settings = SmsCenterSettings()
    @State private var loading = false
    @State private var loaded = false
    @State private var errorText: String?

    var body: some View {
        Form {
            if !m.unlocked {
                Section {
                    ContentUnavailableView {
                        Label("需要管理权限", systemImage: "lock.shield")
                    } description: {
                        Text("查看或修改短信中心号码需要在设置中登录。")
                    } actions: {
                        Button("前往设置登录") { m.page = .settings; dismiss() }.primaryAction()
                    }
                    .padding(.vertical, 24)
                }
                .listRowBackground(Color.clear)
            } else if loading && !loaded {
                ProgressView("正在读取短信参数…").frame(maxWidth: .infinity).padding(.vertical, 40)
                    .listRowBackground(Color.clear)
            } else {
                if let errorText {
                    Section {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote).foregroundStyle(Color.critical)
                    }
                }
                Section {
                    LabeledContent("短信中心号码") {
                        TextField("+8613800...", text: $settings.centerNumber)
                            .keyboardType(.phonePad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .disabled(!m.writable || m.busy)
                    }
                    Picker("短信有效期", selection: $settings.validity) {
                        ForEach(SmsValidityPeriod.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .disabled(!m.writable || m.busy)
                    Toggle("请求送达报告", isOn: $settings.deliveryReport)
                        .disabled(!m.writable || m.busy)
                } footer: {
                    Text("通常无需更改短信中心号码，错误修改可能导致无法发送短信。")
                }
                if m.writable {
                    Section {
                        Button {
                            let updated = settings
                            Task {
                                let ok = await m.runRouterWrite(successNotice: "短信参数已保存", refreshOverview: false) { router, ip in
                                    try await router.saveSmsCenterSettings(ip: ip, settings: updated)
                                }
                                if ok { await reload() }
                            }
                        } label: {
                            HStack { Spacer(); Text("保存短信设置").fontWeight(.semibold); Spacer() }
                        }
                        .primaryAction()
                        .disabled(m.busy)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 2, trailing: 0))
                    }
                }
            }
        }
        .listSectionSpacing(16)
        .glassPage()
        .navigationTitle("短信设置")
        .toolbar(.hidden, for: .tabBar)
        .task { if m.unlocked { await reload() } }
    }

    private func reload() async {
        loading = true
        errorText = nil
        defer { loading = false }
        do {
            settings = try await m.runRouterRead { router, ip, allow in
                try await router.fetchSmsCenterSettings(ip: ip, allowUnverifiedWrites: allow)
            }
            loaded = true
        } catch {
            errorText = error.localizedDescription
        }
    }
}
