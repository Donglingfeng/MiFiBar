import SwiftUI

// MARK: - APN Management

struct ApnSettingsView: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss

    @State private var snapshot: ApnSettingsSnapshot?
    @State private var loading = false
    @State private var errorText: String?
    @State private var manualMode = false
    @State private var editingProfile: ApnProfile?
    @State private var pendingDelete: ApnProfile?

    var body: some View {
        List {
            if !m.unlocked {
                Section {
                    ContentUnavailableView {
                        Label("需要管理权限", systemImage: "lock.shield")
                    } description: {
                        Text("查看和管理 APN 接入点需要在设置中登录。")
                    } actions: {
                        Button("前往设置登录") { m.page = .settings; dismiss() }.primaryAction()
                    }
                    .padding(.vertical, 24)
                }
                .listRowBackground(Color.clear)
            } else if loading && snapshot == nil {
                ProgressView("正在读取 APN 配置…").frame(maxWidth: .infinity).padding(.vertical, 40)
                    .listRowBackground(Color.clear)
            } else if let s = snapshot {
                if let errorText {
                    Section {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote).foregroundStyle(Color.critical)
                    }
                }

                Section {
                    Toggle("手动选择 APN", isOn: Binding(
                        get: { manualMode },
                        set: { next in
                            manualMode = next
                            if !next {
                                Task {
                                    let ok = await m.runRouterWrite(successNotice: "已切回自动 APN") { router, ip in
                                        try await router.setDefaultApn(ip: ip, manualMode: false, profile: nil)
                                    }
                                    if ok { await reload() } else { manualMode = s.isManualMode }
                                }
                            } else if let targetProfile = s.profiles.first(where: \.isDefault) ?? s.profiles.first {
                                Task {
                                    let ok = await m.runRouterWrite(successNotice: "已切换至手动 APN") { router, ip in
                                        try await router.setDefaultApn(ip: ip, manualMode: true, profile: targetProfile)
                                    }
                                    if ok { await reload() } else { manualMode = s.isManualMode }
                                }
                            }
                        }
                    ))
                    .disabled(!m.writable || m.busy)
                } footer: {
                    Text("自动模式由运营商 SIM 卡自动下发；仅在专用物联网卡或自定义接入点时开启手动 APN。")
                }

                Section("APN 列表 · \(s.profiles.count)") {
                    if s.profiles.isEmpty {
                        Text("暂无已保存的 APN 配置").foregroundStyle(.secondary)
                    } else {
                        ForEach(s.profiles) { profile in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(profile.profileName).font(.headline)
                                        if profile.isDefault {
                                            Text("默认")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(Color.downlink)
                                                .padding(.horizontal, 6).padding(.vertical, 2)
                                                .background(Color.downlink.opacity(0.12), in: Capsule())
                                        }
                                        if profile.isPreset {
                                            Text("预设").neutralTag()
                                        }
                                    }
                                    Text("\(profile.apn) · \(profile.pdpType) · \(profile.authMode)")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if m.writable && manualMode && (!profile.isDefault || !s.isManualMode) {
                                    Button("启用") {
                                        Task {
                                            let ok = await m.runRouterWrite(successNotice: "已切换默认 APN") { router, ip in
                                                try await router.setDefaultApn(ip: ip, manualMode: true, profile: profile)
                                            }
                                            if ok { await reload() }
                                        }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(m.busy)
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if m.writable && !profile.isPreset {
                                    editingProfile = profile
                                }
                            }
                            .swipeActions(allowsFullSwipe: false) {
                                if m.writable && !profile.isPreset {
                                    Button("删除", role: .destructive) { pendingDelete = profile }.disabled(m.busy)
                                }
                            }
                        }
                    }
                }
            }
        }
        .listSectionSpacing(16)
        .glassPage()
        .navigationTitle("APN 设置")
        .toolbar(.hidden, for: .tabBar)
        .refreshable { await reload() }
        .toolbar {
            if m.writable, let s = snapshot {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("新增", systemImage: "plus") {
                        let used = Set(s.profiles.map(\.index))
                        if let freeSlot = (1..<20).first(where: { !used.contains($0) }) {
                            editingProfile = ApnProfile(index: freeSlot, profileName: "", apn: "")
                        } else {
                            m.notice = "APN 槽位已满（最多 20 条）"
                        }
                    }
                    .primaryAction()
                    .disabled(m.busy)
                }
            }
        }
        .task { if m.unlocked { await reload() } }
        .sheet(item: $editingProfile) { item in
            ApnEditorSheet(initial: item) { saved in
                let ok = await m.runRouterWrite(successNotice: "APN 配置已保存") { router, ip in
                    try await router.saveApnProfile(ip: ip, profile: saved)
                }
                if ok { await reload() }
                return ok
            }
        }
        .alert("删除此 APN 配置？",
               isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
               presenting: pendingDelete) { item in
            Button("删除", role: .destructive) {
                Task {
                    let ok = await m.runRouterWrite(successNotice: "已删除 APN 配置") { router, ip in
                        try await router.deleteApnProfile(ip: ip, index: item.index)
                    }
                    if ok { await reload() }
                }
            }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text("将删除自定义 APN「\(item.profileName)」（\(item.apn)）。")
        }
    }

    private func reload() async {
        loading = true
        errorText = nil
        defer { loading = false }
        do {
            let loaded = try await m.runRouterRead { router, ip, allow in
                try await router.fetchApnSettings(ip: ip, allowUnverifiedWrites: allow)
            }
            snapshot = loaded
            manualMode = loaded.isManualMode
        } catch {
            errorText = error.localizedDescription
        }
    }
}

private struct ApnEditorSheet: View {
    let initial: ApnProfile
    let onSave: (ApnProfile) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var apn = ""
    @State private var pdpType = "IPv4v6"
    @State private var authMode = "none"
    @State private var username = ""
    @State private var password = ""
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                Section("基本参数") {
                    LabeledContent("配置名称") {
                        TextField("例如 cmnet", text: $name).multilineTextAlignment(.trailing)
                    }
                    LabeledContent("APN") {
                        TextField("例如 cmnet / 3gnet / ctnet", text: $apn)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    Picker("PDP 类型", selection: $pdpType) {
                        Text("IPv4 / IPv6").tag("IPv4v6")
                        Text("仅 IPv4").tag("IP")
                        Text("仅 IPv6").tag("IPv6")
                    }
                    Picker("认证方式", selection: $authMode) {
                        Text("无 (NONE)").tag("none")
                        Text("PAP").tag("pap")
                        Text("CHAP").tag("chap")
                    }
                }
                if authMode != "none" {
                    Section("认证凭据") {
                        LabeledContent("用户名") {
                            TextField("选填", text: $username)
                                .multilineTextAlignment(.trailing)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        LabeledContent("密码") {
                            SecureField("选填", text: $password).multilineTextAlignment(.trailing)
                        }
                    }
                }
            }
            .glassPage()
            .navigationTitle("编辑 APN")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        var copy = initial
                        copy.profileName = name
                        copy.apn = apn
                        copy.pdpType = pdpType
                        copy.authMode = authMode
                        copy.username = username
                        copy.password = password
                        Task {
                            saving = true
                            let ok = await onSave(copy)
                            saving = false
                            if ok { dismiss() }
                        }
                    }
                    .fontWeight(.semibold)
                    .primaryAction()
                    .disabled(saving || name.trimmingCharacters(in: .whitespaces).isEmpty || apn.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                name = initial.profileName
                apn = initial.apn
                pdpType = initial.pdpType
                authMode = initial.authMode
                username = initial.username
                password = initial.password
            }
        }
    }
}

// MARK: - Manual Network Scan

struct NetworkScanView: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss

    @State private var networks: [ScannedNetworkItem] = []
    @State private var scanning = false
    @State private var errorText: String?
    @State private var pendingRegister: ScannedNetworkItem?
    @State private var confirmingDisconnectAndScan = false

    private var isMobileDataConnected: Bool {
        m.info?.isConnected == true
    }

    var body: some View {
        List {
            if !m.unlocked {
                Section {
                    ContentUnavailableView {
                        Label("需要管理权限", systemImage: "lock.shield")
                    } description: {
                        Text("手动搜索并注册运营商网络需要在设置中登录。")
                    } actions: {
                        Button("前往设置登录") { m.page = .settings; dismiss() }.primaryAction()
                    }
                    .padding(.vertical, 24)
                }
                .listRowBackground(Color.clear)
            } else {
                Section {
                    LabeledContent("移动数据状态") {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(isMobileDataConnected ? Color.signalGood : Color.secondary)
                                .frame(width: 7, height: 7)
                            Text(isMobileDataConnected ? "已连接" : "已断开")
                                .foregroundStyle(isMobileDataConnected ? Color.signalGood : Color.secondary)
                        }
                        .font(.subheadline)
                    }

                    Button(isMobileDataConnected ? "断开移动数据（可选）" : "恢复移动数据连接") {
                        let connect = !isMobileDataConnected
                        Task {
                            await m.runRouterWrite(successNotice: connect ? "已重新连接移动数据" : "已断开移动数据") { router, ip in
                                try await router.setMobileDataConnected(ip: ip, connected: connect)
                            }
                        }
                    }
                    .disabled(scanning || m.busy || !m.writable)
                } footer: {
                    Text("已修正为原厂 SCAN_NETWORK 指令，可直接搜网；如个别卡槽提示拒绝，可先点上方断开移动数据后再试。")
                }

                Section {
                    Button {
                        Task { await runScan(disconnectFirst: false) }
                    } label: {
                        HStack {
                            Spacer()
                            if scanning { ProgressView().padding(.trailing, 6) }
                            Text(scanning ? "正在搜索周边运营商网络…" : "扫描周边运营商网络")
                                .fontWeight(.semibold)
                            Spacer()
                        }
                    }
                    .primaryAction()
                    .disabled(scanning || m.busy || !m.writable)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 2, trailing: 0))
                } footer: {
                    Text("手动搜网通常需要 10–30 秒，搜网期间网络可能短暂中断。")
                }

                if let errorText {
                    Section {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote).foregroundStyle(Color.critical)
                    }
                }

                if !networks.isEmpty {
                    Section("扫描结果 · \(networks.count)") {
                        ForEach(networks) { item in
                            Button {
                                pendingRegister = item
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.operatorName.isEmpty ? item.plmn : item.operatorName)
                                            .font(.headline)
                                            .foregroundStyle(.primary)
                                        Text("\(item.ratLabel) · PLMN \(item.plmn)")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(item.statusLabel)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(item.status == "2" ? Color.signalGood : item.status == "3" ? Color.critical : Color.downlink)
                                }
                            }
                            .disabled(item.status == "3" || m.busy || !m.writable)
                        }
                    }
                }
            }
        }
        .listSectionSpacing(16)
        .glassPage()
        .navigationTitle("手动搜网")
        .toolbar(.hidden, for: .tabBar)
        .alert("断开移动数据并开始搜网？", isPresented: $confirmingDisconnectAndScan) {
            Button("断开并搜网") {
                Task { await runScan(disconnectFirst: true) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("搜网期间外部互联网会暂时断开（Wi-Fi 连接与 App 管理不受影响），搜网结束后可一键恢复连接。")
        }
        .alert("注册到 \(pendingRegister?.operatorName ?? "")？",
               isPresented: Binding(get: { pendingRegister != nil }, set: { if !$0 { pendingRegister = nil } }),
               presenting: pendingRegister) { item in
            Button("确认注册") {
                Task {
                    await m.runRouterWrite(successNotice: "已发送手动注册请求") { router, ip in
                        try await router.registerManualNetwork(ip: ip, plmn: item.plmn, rat: item.rat)
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text("将尝试注册至 \(item.operatorName)（\(item.ratLabel) / \(item.plmn)）。")
        }
    }

    private func runScan(disconnectFirst: Bool) async {
        scanning = true
        errorText = nil
        defer { scanning = false }
        do {
            networks = try await m.runRouterRead { router, ip, allow in
                try await router.scanAvailableNetworks(
                    ip: ip,
                    disconnectMobileDataFirst: disconnectFirst,
                    allowUnverifiedWrites: allow
                )
            }
            await m.refresh()
            if networks.isEmpty {
                errorText = "未扫描到可用网络，请稍后重试。"
            }
        } catch {
            errorText = error.localizedDescription
            await m.refresh()
        }
    }
}

// MARK: - 5G / 4G Cell Lock (PCI + EARFCN)

struct CellLockView: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss

    @State private var ltePci = ""
    @State private var lteEarfcn = ""
    @State private var nrPci = ""
    @State private var nrEarfcn = ""
    @State private var nrBand = "78"
    @State private var nrScs = "30"
    @State private var loading = false
    @State private var loaded = false
    @State private var errorText: String?
    @State private var confirmingNr = false
    @State private var confirmingLte = false

    private let scsOptions = ["15", "30", "60"]

    var body: some View {
        Form {
            if !m.unlocked {
                Section {
                    ContentUnavailableView {
                        Label("需要管理权限", systemImage: "lock.shield")
                    } description: {
                        Text("锁小区（PCI / EARFCN）功能需要在设置中登录。")
                    } actions: {
                        Button("前往设置登录") { m.page = .settings; dismiss() }.primaryAction()
                    }
                    .padding(.vertical, 24)
                }
                .listRowBackground(Color.clear)
            } else if loading && !loaded {
                ProgressView("正在读取小区锁定状态…").frame(maxWidth: .infinity).padding(.vertical, 40)
                    .listRowBackground(Color.clear)
            } else {
                if let errorText {
                    Section {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote).foregroundStyle(Color.critical)
                    }
                }

                if let info = m.info {
                    Section("当前小区参考") {
                        LabeledContent("频段", value: info.bandSummary)
                        LabeledContent("当前 PCI", value: info.pciText.replacingOccurrences(of: "PCI ", with: "")).monospacedDigit()
                    }
                }

                Section {
                    LabeledContent("5G PCI") {
                        TextField("留空解锁", text: $nrPci).keyboardType(.numberPad).multilineTextAlignment(.trailing).monospacedDigit()
                    }
                    LabeledContent("5G 频点 (ARFCN)") {
                        TextField("留空解锁", text: $nrEarfcn).keyboardType(.numberPad).multilineTextAlignment(.trailing).monospacedDigit()
                    }
                    LabeledContent("5G 频段 (Band)") {
                        TextField("如 78 / 41 / 28", text: $nrBand).keyboardType(.numberPad).multilineTextAlignment(.trailing).monospacedDigit()
                    }
                    Picker("子载波间隔 (SCS)", selection: $nrScs) {
                        ForEach(scsOptions, id: \.self) { Text("\($0) kHz").tag($0) }
                    }
                    HStack {
                        Button("解锁 5G 小区") {
                            nrPci = ""; nrEarfcn = ""; nrBand = ""; nrScs = ""
                            confirmingNr = true
                        }
                        .buttonStyle(.bordered)
                        .disabled(!m.writable || m.busy)
                        Spacer()
                        Button("保存 5G 锁小区") { confirmingNr = true }
                            .primaryAction()
                            .disabled(!m.writable || m.busy)
                    }
                } header: {
                    Text("5G NR 锁小区")
                } footer: {
                    Text("高阶极客功能：锁错小区会导致完全无信号。点击「解锁 5G 小区」可清空恢复自动选区。")
                }

                Section {
                    LabeledContent("4G PCI") {
                        TextField("留空解锁", text: $ltePci).keyboardType(.numberPad).multilineTextAlignment(.trailing).monospacedDigit()
                    }
                    LabeledContent("4G 频点 (EARFCN)") {
                        TextField("留空解锁", text: $lteEarfcn).keyboardType(.numberPad).multilineTextAlignment(.trailing).monospacedDigit()
                    }
                    HStack {
                        Button("解锁 4G 小区") {
                            ltePci = ""; lteEarfcn = ""
                            confirmingLte = true
                        }
                        .buttonStyle(.bordered)
                        .disabled(!m.writable || m.busy)
                        Spacer()
                        Button("保存 4G 锁小区") { confirmingLte = true }
                            .primaryAction()
                            .disabled(!m.writable || m.busy)
                    }
                } header: {
                    Text("4G LTE 锁小区")
                }
            }
        }
        .listSectionSpacing(16)
        .glassPage()
        .navigationTitle("锁小区 (PCI)")
        .toolbar(.hidden, for: .tabBar)
        .task { if m.unlocked { await reload() } }
        .alert("应用 5G 锁小区设置？", isPresented: $confirmingNr) {
            Button("确认应用") {
                Task {
                    let ok = await m.runRouterWrite(successNotice: "5G 锁小区设置已应用") { router, ip in
                        try await router.saveNr5gCellLock(ip: ip, pci: nrPci, earfcn: nrEarfcn, band: nrBand, scs: nrScs)
                    }
                    if ok { await reload() }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("应用后基带将重新搜索网络，部分固件需要重启生效。")
        }
        .alert("应用 4G 锁小区设置？", isPresented: $confirmingLte) {
            Button("确认应用") {
                Task {
                    let ok = await m.runRouterWrite(successNotice: "4G 锁小区设置已应用") { router, ip in
                        try await router.saveLteCellLock(ip: ip, pci: ltePci, earfcn: lteEarfcn)
                    }
                    if ok { await reload() }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("应用后基带将重新搜索网络，部分固件需要重启生效。")
        }
    }

    private func reload() async {
        loading = true
        errorText = nil
        defer { loading = false }
        do {
            let s = try await m.runRouterRead { router, ip, allow in
                try await router.fetchCellLockSettings(ip: ip, allowUnverifiedWrites: allow)
            }
            ltePci = s.ltePci
            lteEarfcn = s.lteEarfcn
            nrPci = s.nrPci
            nrEarfcn = s.nrEarfcn
            nrBand = s.nrBand.isEmpty ? "78" : s.nrBand
            nrScs = scsOptions.contains(s.nrScs) ? s.nrScs : "30"
            loaded = true
        } catch {
            errorText = error.localizedDescription
        }
    }
}
