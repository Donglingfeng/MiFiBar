import SwiftUI

// MARK: - Mobile Network & Smart Switch

struct MobileNetworkSettingsView: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss

    @State private var settings: MobileNetworkSettings?
    @State private var loading = false
    @State private var errorText: String?

    @State private var dataConnected = true
    @State private var autoDial = true
    @State private var allowRoaming = false
    @State private var bearerMode: NetworkBearerMode = .auto4G5G
    @State private var smartSwitchOn = false

    @State private var confirmingDataToggle = false
    @State private var confirmingBearer = false

    var body: some View {
        Form {
            if !m.unlocked {
                loginRequiredSection
            } else if loading && settings == nil {
                loadingSection("正在读取移动网络设置…")
            } else if let s = settings {
                if let errorText {
                    Section {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(Color.critical)
                    }
                }

                Section {
                    Toggle(isOn: Binding(
                        get: { dataConnected },
                        set: { newVal in
                            if newVal != s.isDataConnected {
                                dataConnected = newVal
                                confirmingDataToggle = true
                            }
                        }
                    )) {
                        Label("移动数据", systemImage: "antenna.radiowaves.left.and.right")
                    }
                    .disabled(!m.writable || m.busy)

                    Toggle("自动拨号联网", isOn: $autoDial)
                        .disabled(!m.writable || m.busy)
                    Toggle("允许漫游时自动联网", isOn: $allowRoaming)
                        .disabled(!m.writable || m.busy)

                    if m.writable && (autoDial != s.autoDial || allowRoaming != s.allowRoaming) {
                        Button("保存连接策略") {
                            Task {
                                let ok = await m.runRouterWrite(successNotice: "连接策略已更新") { router, ip in
                                    try await router.updateConnectionMode(ip: ip, autoDial: autoDial, allowRoaming: allowRoaming)
                                }
                                if ok { await reload() }
                            }
                        }
                        .fontWeight(.semibold)
                        .disabled(m.busy)
                    }
                } header: {
                    Text("数据连接")
                } footer: {
                    Text("关闭移动数据会立即断开外网连接，局域网 Wi-Fi 和管理页面仍可正常访问。")
                }

                Section {
                    Picker("首选网络制式", selection: $bearerMode) {
                        ForEach(NetworkBearerMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .disabled(!m.writable || m.busy)

                    if m.writable && bearerMode != s.bearerMode {
                        Button("应用网络制式") {
                            confirmingBearer = true
                        }
                        .fontWeight(.semibold)
                        .disabled(m.busy)
                    }
                } header: {
                    Text("网络制式")
                } footer: {
                    Text("若 5G 信号弱或耗电偏高，可切换为「仅 4G LTE」；测速或独立组网环境可尝试「仅 5G SA」。")
                }

                Section {
                    Toggle("双卡智能切卡", isOn: Binding(
                        get: { smartSwitchOn },
                        set: { next in
                            smartSwitchOn = next
                            Task {
                                let ok = await m.runRouterWrite(successNotice: next ? "已开启双卡智能切卡" : "已关闭双卡智能切卡") { router, ip in
                                    try await router.setDualSimSmartSwitch(ip: ip, enabled: next)
                                }
                                if ok { await reload() } else { smartSwitchOn = s.dualSimSmartSwitchEnabled }
                            }
                        }
                    ))
                    .disabled(!m.writable || m.busy)
                } header: {
                    Text("智能切卡")
                } footer: {
                    Text("开启后，当当前 SIM 卡无信号或未激活时，设备可能自动切换至另一张可用卡。")
                }
            } else {
                retrySection(errorText ?? "无法读取移动网络设置") { await reload() }
            }
        }
        .listSectionSpacing(16)
        .glassPage()
        .navigationTitle("移动网络")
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
        .alert(dataConnected ? "开启移动数据？" : "断开移动数据？", isPresented: $confirmingDataToggle) {
            Button(dataConnected ? "确认连接" : "确认断开", role: dataConnected ? nil : .destructive) {
                let target = dataConnected
                Task {
                    let ok = await m.runRouterWrite(successNotice: target ? "已请求连接移动数据" : "已断开移动数据") { router, ip in
                        try await router.setMobileDataConnected(ip: ip, connected: target)
                    }
                    if ok { await reload() } else if let s = settings { dataConnected = s.isDataConnected }
                }
            }
            Button("取消", role: .cancel) {
                if let s = settings { dataConnected = s.isDataConnected }
            }
        } message: {
            Text(dataConnected ? "将重新拨号连接蜂窝数据网络。" : "断开后所有已连接 Wi-Fi 的设备将暂时无法访问互联网。")
        }
        .alert("切换网络制式为「\(bearerMode.title)」？", isPresented: $confirmingBearer) {
            Button("确认应用") {
                let selected = bearerMode
                Task {
                    let ok = await m.runRouterWrite(successNotice: "网络制式已切换为 \(selected.title)") { router, ip in
                        try await router.setBearerPreference(ip: ip, mode: selected)
                    }
                    if ok { await reload() }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("更改网络制式后，基带会重新搜网，网络将短暂中断数秒。")
        }
    }

    private func reload() async {
        loading = true
        errorText = nil
        defer { loading = false }
        do {
            let loaded = try await m.runRouterRead { router, ip, allow in
                try await router.fetchMobileNetworkSettings(ip: ip, allowUnverifiedWrites: allow)
            }
            settings = loaded
            dataConnected = loaded.isDataConnected
            autoDial = loaded.autoDial
            allowRoaming = loaded.allowRoaming
            bearerMode = loaded.bearerMode
            smartSwitchOn = loaded.dualSimSmartSwitchEnabled
        } catch {
            errorText = error.localizedDescription
        }
    }

    private var loginRequiredSection: some View {
        Section {
            ContentUnavailableView {
                Label("需要管理权限", systemImage: "lock.shield")
            } description: {
                Text("管理移动网络与智能切卡需要在设置中输入管理密码登录。")
            } actions: {
                Button("前往设置登录") { m.page = .settings; dismiss() }.primaryAction()
            }
            .padding(.vertical, 24)
        }
        .listRowBackground(Color.clear)
    }

    private func loadingSection(_ text: String) -> some View {
        Section {
            VStack(spacing: 12) {
                ProgressView().controlSize(.large)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
        }
        .listRowBackground(Color.clear)
    }

    private func retrySection(_ message: String, action: @escaping () async -> Void) -> some View {
        Section {
            ContentUnavailableView {
                Label("读取失败", systemImage: "wifi.exclamationmark")
            } description: {
                Text(message)
            } actions: {
                Button("重试") { Task { await action() } }.primaryAction()
            }
            .padding(.vertical, 24)
        }
        .listRowBackground(Color.clear)
    }
}

// MARK: - 5G / 4G Band Lock

struct BandLockSettingsView: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss

    @State private var settings: BandLockSettings?
    @State private var loading = false
    @State private var errorText: String?

    @State private var selected5G: Set<Int> = []
    @State private var selected4G: Set<Int> = []
    @State private var confirming5G = false
    @State private var confirming4G = false

    private let columns = [GridItem(.adaptive(minimum: 74), spacing: 8)]

    var body: some View {
        Form {
            if !m.unlocked {
                Section {
                    ContentUnavailableView {
                        Label("需要管理权限", systemImage: "lock.shield")
                    } description: {
                        Text("锁频段功能需要在设置中输入管理密码登录。")
                    } actions: {
                        Button("前往设置登录") { m.page = .settings; dismiss() }.primaryAction()
                    }
                    .padding(.vertical, 24)
                }
                .listRowBackground(Color.clear)
            } else if loading && settings == nil {
                Section {
                    VStack(spacing: 12) {
                        ProgressView().controlSize(.large)
                        Text("正在读取频段配置…").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                }
                .listRowBackground(Color.clear)
            } else if let s = settings {
                if let errorText {
                    Section {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(Color.critical)
                    }
                }

                if let currentBand = m.info?.bandSummary, !currentBand.isEmpty {
                    Section {
                        LabeledContent("当前驻留频段", value: currentBand)
                    }
                }

                Section {
                    bandGrid(bands: s.supported5GBands, prefix: "n", selection: $selected5G)
                        .padding(.vertical, 4)

                    HStack(spacing: 12) {
                        Button("全选 5G") {
                            selected5G = Set(s.supported5GBands)
                        }
                        .buttonStyle(.bordered)
                        .disabled(!m.writable || m.busy)

                        Spacer()

                        Button("保存 5G 锁频") {
                            confirming5G = true
                        }
                        .primaryAction()
                        .disabled(!m.writable || m.busy || selected5G.isEmpty)
                    }
                    .padding(.vertical, 2)
                } header: {
                    Text("5G SA 频段")
                } footer: {
                    Text("常见 5G 频段：联通/电信常用 n78、n1；移动常用 n41、n28。若锁频后无信号，点「全选 5G」并保存即可恢复。")
                }

                Section {
                    bandGrid(bands: s.supported4GBands, prefix: "B", selection: $selected4G)
                        .padding(.vertical, 4)

                    HStack(spacing: 12) {
                        Button("全选 4G") {
                            selected4G = Set(s.supported4GBands)
                        }
                        .buttonStyle(.bordered)
                        .disabled(!m.writable || m.busy)

                        Spacer()

                        Button("保存 4G 锁频") {
                            confirming4G = true
                        }
                        .primaryAction()
                        .disabled(!m.writable || m.busy || selected4G.isEmpty)
                    }
                    .padding(.vertical, 2)
                } header: {
                    Text("4G LTE 频段")
                } footer: {
                    Text("至少保留 1 个频段。应用锁频后基带会重新注册网络，持续约 5–15 秒。")
                }
            } else {
                Section {
                    ContentUnavailableView {
                        Label("读取失败", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(errorText ?? "无法读取频段信息")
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
        .navigationTitle("5G / 4G 锁频段")
        .toolbar(.hidden, for: .tabBar)
        .refreshable { await reload() }
        .task {
            if m.unlocked { await reload() }
        }
        .alert("应用 5G 锁频段设置？", isPresented: $confirming5G) {
            Button("确认应用") {
                let bands = selected5G
                Task {
                    let ok = await m.runRouterWrite(successNotice: "5G 锁频段已应用") { router, ip in
                        try await router.setNr5gBandLock(ip: ip, bands: bands)
                    }
                    if ok { await reload() }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将锁定 5G 频段：\(selected5G.sorted().map { "n\($0)" }.joined(separator: "、"))。网络会短暂中断并重新搜网。")
        }
        .alert("应用 4G 锁频段设置？", isPresented: $confirming4G) {
            Button("确认应用") {
                let bands = selected4G
                Task {
                    let ok = await m.runRouterWrite(successNotice: "4G 锁频段已应用") { router, ip in
                        try await router.setLteBandLock(ip: ip, bands: bands)
                    }
                    if ok { await reload() }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将锁定 4G 频段：\(selected4G.sorted().map { "B\($0)" }.joined(separator: "、"))。网络会短暂中断并重新搜网。")
        }
    }

    private func bandGrid(bands: [Int], prefix: String, selection: Binding<Set<Int>>) -> some View {
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(bands, id: \.self) { band in
                let isSelected = selection.wrappedValue.contains(band)
                Button {
                    if isSelected {
                        selection.wrappedValue.remove(band)
                    } else {
                        selection.wrappedValue.insert(band)
                    }
                } label: {
                    HStack(spacing: 4) {
                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.caption2.weight(.bold))
                        }
                        Text("\(prefix)\(band)")
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(isSelected ? Color.downlink : Color(uiColor: .tertiarySystemFill))
                    )
                }
                .buttonStyle(.plain)
                .disabled(!m.writable || m.busy)
            }
        }
    }

    private func reload() async {
        loading = true
        errorText = nil
        defer { loading = false }
        do {
            let loaded = try await m.runRouterRead { router, ip, allow in
                try await router.fetchBandLockSettings(ip: ip, allowUnverifiedWrites: allow)
            }
            settings = loaded
            selected5G = loaded.locked5GBands.isEmpty ? Set(loaded.supported5GBands) : loaded.locked5GBands
            selected4G = loaded.locked4GBands.isEmpty ? Set(loaded.supported4GBands) : loaded.locked4GBands
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - SIM PIN Management

struct PinManagementView: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss

    @State private var status: SimPinStatus?
    @State private var loading = false
    @State private var errorText: String?

    @State private var currentPin = ""
    @State private var newPin = ""
    @State private var confirmPin = ""
    @State private var actionMode = 0 // 0 = toggle enable/disable, 1 = change PIN
    @State private var confirming = false

    private var isValidPin: Bool {
        let p = currentPin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (4...8).contains(p.count), p.allSatisfy(\.isNumber) else { return false }
        if actionMode == 1 {
            let n = newPin.trimmingCharacters(in: .whitespacesAndNewlines)
            return (4...8).contains(n.count) && n.allSatisfy(\.isNumber) && n == confirmPin.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return true
    }

    var body: some View {
        Form {
            if !m.unlocked {
                Section {
                    ContentUnavailableView {
                        Label("需要管理权限", systemImage: "lock.shield")
                    } description: {
                        Text("SIM 卡 PIN 码管理需要在设置中输入管理密码登录。")
                    } actions: {
                        Button("前往设置登录") { m.page = .settings; dismiss() }.primaryAction()
                    }
                    .padding(.vertical, 24)
                }
                .listRowBackground(Color.clear)
            } else if loading && status == nil {
                Section {
                    VStack(spacing: 12) {
                        ProgressView().controlSize(.large)
                        Text("正在读取 SIM PIN 状态…").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                }
                .listRowBackground(Color.clear)
            } else if let st = status {
                if let errorText {
                    Section {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(Color.critical)
                    }
                }

                Section("当前 SIM 卡 PIN 状态") {
                    LabeledContent("PIN 码保护") {
                        Text(st.isEnabled ? "已开启" : "未开启")
                            .foregroundStyle(st.isEnabled ? Color.signalGood : .secondary)
                            .fontWeight(.medium)
                    }
                    LabeledContent("PIN 剩余尝试次数", value: "\(st.remainingPinAttempts) 次")
                        .monospacedDigit()
                        .foregroundStyle(st.remainingPinAttempts <= 1 ? Color.critical : .primary)
                    LabeledContent("PUK 剩余尝试次数", value: "\(st.remainingPukAttempts) 次")
                        .monospacedDigit()
                }

                if m.writable {
                    Section {
                        if st.isEnabled {
                            Picker("操作", selection: $actionMode) {
                                Text("关闭 PIN 保护").tag(0)
                                Text("修改 PIN 码").tag(1)
                            }
                            .pickerStyle(.segmented)
                        }

                        LabeledContent("当前 PIN 码") {
                            SecureField("4–8 位数字", text: $currentPin)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .monospacedDigit()
                        }

                        if st.isEnabled && actionMode == 1 {
                            LabeledContent("新 PIN 码") {
                                SecureField("4–8 位数字", text: $newPin)
                                    .keyboardType(.numberPad)
                                    .multilineTextAlignment(.trailing)
                                    .monospacedDigit()
                            }
                            LabeledContent("确认新 PIN") {
                                SecureField("再次输入新 PIN", text: $confirmPin)
                                    .keyboardType(.numberPad)
                                    .multilineTextAlignment(.trailing)
                                    .monospacedDigit()
                            }
                        }

                        Button {
                            confirming = true
                        } label: {
                            HStack {
                                Spacer()
                                Text(st.isEnabled ? (actionMode == 1 ? "修改 PIN 码" : "关闭 PIN 码保护") : "开启 PIN 码保护")
                                    .fontWeight(.semibold)
                                Spacer()
                            }
                        }
                        .primaryAction()
                        .disabled(m.busy || !isValidPin)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 2, trailing: 0))
                    } header: {
                        Text("PIN 码操作")
                    } footer: {
                        Text("请务必确认当前 PIN 码正确。连续输错 3 次将锁定 SIM 卡，需要运营商提供的 PUK 码解锁。")
                    }
                }
            } else {
                Section {
                    ContentUnavailableView {
                        Label("读取失败", systemImage: "simcard")
                    } description: {
                        Text(errorText ?? "无法读取 SIM PIN 状态，请确认当前为实体 SIM 卡。")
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
        .navigationTitle("SIM PIN 管理")
        .toolbar(.hidden, for: .tabBar)
        .task {
            if m.unlocked { await reload() }
        }
        .alert("确认执行 PIN 码操作？", isPresented: $confirming) {
            Button("确认") {
                guard let st = status else { return }
                let oldVal = currentPin
                let newVal = newPin
                let isChange = st.isEnabled && actionMode == 1
                let enableTarget = !st.isEnabled
                Task {
                    let ok = await m.runRouterWrite(
                        successNotice: isChange ? "PIN 码已修改" : (enableTarget ? "已开启 PIN 码保护" : "已关闭 PIN 码保护"),
                        refreshOverview: false
                    ) { router, ip in
                        if isChange {
                            try await router.changeSimPin(ip: ip, oldPin: oldVal, newPin: newVal)
                        } else {
                            try await router.setSimPinEnabled(ip: ip, enabled: enableTarget, currentPin: oldVal)
                        }
                    }
                    currentPin = ""
                    newPin = ""
                    confirmPin = ""
                    if ok { await reload() }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("输入错误的 PIN 码会扣减剩余尝试次数，确认继续吗？")
        }
    }

    private func reload() async {
        loading = true
        errorText = nil
        defer { loading = false }
        do {
            status = try await m.runRouterRead { router, ip, allow in
                try await router.fetchSimPinStatus(ip: ip, allowUnverifiedWrites: allow)
            }
            if status?.isEnabled == false { actionMode = 0 }
        } catch {
            errorText = error.localizedDescription
        }
    }
}
