import SwiftUI

struct DeviceSpeedLimitSheet: View {
    let device: ConnectedDevice
    let existingRule: DeviceSpeedLimitRule?

    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss

    @State private var downText = ""
    @State private var upText = ""
    @State private var saving = false
    @State private var errorText: String?

    private let presets: [(label: String, down: Int, up: Int)] = [
        ("1 MB/s", 1024, 512),
        ("2 MB/s", 2048, 1024),
        ("5 MB/s", 5120, 2048),
        ("500 KB/s", 500, 200)
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("设备", value: device.name.isEmpty ? device.displayMac : device.name)
                    LabeledContent("IP 地址", value: device.ip).monospacedDigit()
                    LabeledContent("MAC 地址") {
                        Text(device.displayMac).font(.footnote.monospaced())
                    }
                }

                Section {
                    LabeledContent("下载上限") {
                        HStack(spacing: 6) {
                            TextField("0 表示不限", text: $downText)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .monospacedDigit()
                            Text("KB/s").foregroundStyle(.secondary).fixedSize()
                        }
                    }
                    LabeledContent("上传上限") {
                        HStack(spacing: 6) {
                            TextField("0 表示不限", text: $upText)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .monospacedDigit()
                            Text("KB/s").foregroundStyle(.secondary).fixedSize()
                        }
                    }
                } header: {
                    Text("速率限制")
                } footer: {
                    Text("填 0 表示不限制该方向速率。1024 KB/s ≈ 8 Mbps。")
                }

                Section("快捷预设") {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        ForEach(presets, id: \.label) { preset in
                            Button {
                                downText = String(preset.down)
                                upText = String(preset.up)
                            } label: {
                                VStack(spacing: 2) {
                                    Text(preset.label).font(.subheadline.weight(.semibold))
                                    Text("↓\(preset.down) / ↑\(preset.up) KB/s")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                }

                if let existingRule, existingRule.isLimited {
                    Section {
                        Button("取消限速", role: .destructive) {
                            Task {
                                saving = true
                                let ok = await m.runRouterWrite(successNotice: "已取消该设备限速") { router, ip in
                                    try await router.deleteDeviceSpeedLimit(ip: ip, ruleIndex: existingRule.index)
                                }
                                saving = false
                                if ok { dismiss() }
                            }
                        }
                        .disabled(saving || m.busy)
                    }
                }

                if let errorText {
                    Section {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(Color.critical)
                    }
                }
            }
            .glassPage()
            .navigationTitle("设备限速")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                        .primaryAction()
                        .disabled(saving || m.busy)
                }
            }
            .onAppear {
                if let r = existingRule {
                    downText = r.downloadKBps > 0 ? String(r.downloadKBps) : ""
                    upText = r.uploadKBps > 0 ? String(r.uploadKBps) : ""
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        errorText = nil
        let down = Int(downText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let up = Int(upText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        guard down >= 0, up >= 0 else {
            errorText = "请输入有效的非负整数速率。"
            return
        }
        guard down > 0 || up > 0 else {
            errorText = "请至少填写下载或上传限速值；如需解除请点击「取消限速」。"
            return
        }
        Task {
            saving = true
            let ok = await m.runRouterWrite(successNotice: "限速规则已保存") { router, ip in
                try await router.setDeviceSpeedLimit(
                    ip: ip,
                    mac: device.wireMac.isEmpty ? device.displayMac : device.wireMac,
                    deviceIp: device.ip,
                    uploadKBps: up,
                    downloadKBps: down
                )
            }
            saving = false
            if ok { dismiss() }
        }
    }
}

struct StaticIpBindingView: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss

    @State private var bindings: [StaticIpBinding] = []
    @State private var loading = false
    @State private var loadError: String?
    @State private var showingAdd = false
    @State private var macInput = ""
    @State private var ipInput = ""
    @State private var pendingDelete: StaticIpBinding?

    var body: some View {
        List {
            if !m.unlocked {
                ContentUnavailableView {
                    Label("需要管理权限", systemImage: "lock.shield")
                } description: {
                    Text("管理静态 IP 绑定需要在设置中输入管理密码登录。")
                } actions: {
                    Button("前往设置登录") {
                        m.page = .settings
                        dismiss()
                    }
                    .primaryAction()
                }
                .padding(.vertical, 24)
                .listRowBackground(Color.clear)
            } else if loading && bindings.isEmpty {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large)
                    Text("正在读取静态 IP 绑定列表…").font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 48)
                .listRowBackground(Color.clear)
            } else {
                if let loadError {
                    Section {
                        Label(loadError, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(Color.critical)
                    }
                }

                Section {
                    if bindings.isEmpty {
                        ContentUnavailableView(
                            "暂无静态 IP 绑定",
                            systemImage: "network",
                            description: Text("为指定 MAC 地址分配固定局域网 IP，设备重连后 IP 保持不变。")
                        )
                        .padding(.vertical, 16)
                    } else {
                        ForEach(bindings) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(item.ip)
                                        .font(.headline.monospacedDigit())
                                    Spacer()
                                    if !item.hostName.isEmpty {
                                        Text(item.hostName)
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Text(item.mac.uppercased())
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                            .swipeActions(allowsFullSwipe: false) {
                                if m.writable {
                                    Button("删除", role: .destructive) {
                                        pendingDelete = item
                                    }
                                    .disabled(m.busy)
                                }
                            }
                        }
                    }
                } header: {
                    Text("已绑定规则 · \(bindings.count)")
                } footer: {
                    Text("左滑规则可删除绑定。新增或删除绑定后，设备重新连接 Wi-Fi 或重启路由器生效。")
                }

                if m.writable && !m.clients.isEmpty {
                    Section("从当前在线设备快速填充") {
                        ForEach(m.clients) { client in
                            let alreadyBound = bindings.contains {
                                $0.mac.lowercased() == client.displayMac.lowercased() || $0.ip == client.ip
                            }
                            Button {
                                macInput = client.displayMac
                                ipInput = client.ip
                                showingAdd = true
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(client.name.isEmpty ? client.displayMac : client.name)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.primary)
                                        Text("\(client.ip) · \(client.displayMac)")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if alreadyBound {
                                        Text("已绑定").neutralTag()
                                    } else {
                                        Text("绑定").font(.subheadline).foregroundStyle(Color.downlink)
                                    }
                                }
                            }
                            .disabled(alreadyBound || m.busy)
                        }
                    }
                }
            }
        }
        .listSectionSpacing(16)
        .glassPage()
        .navigationTitle("静态 IP 绑定")
        .toolbar(.hidden, for: .tabBar)
        .refreshable { await reload() }
        .toolbar {
            if m.writable {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("添加", systemImage: "plus") {
                        macInput = ""
                        ipInput = ""
                        showingAdd = true
                    }
                    .primaryAction()
                    .disabled(m.busy)
                }
            }
        }
        .task {
            if m.unlocked { await reload() }
        }
        .sheet(isPresented: $showingAdd) {
            NavigationStack {
                Form {
                    Section {
                        LabeledContent("MAC 地址") {
                            TextField("AA:BB:CC:DD:EE:FF", text: $macInput)
                                .multilineTextAlignment(.trailing)
                                .textInputAutocapitalization(.characters)
                                .autocorrectionDisabled()
                                .monospaced()
                        }
                        LabeledContent("固定 IP") {
                            TextField("例如 192.168.0.50", text: $ipInput)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .monospacedDigit()
                        }
                    } footer: {
                        Text("IP 地址需与设备局域网同一网段（如 192.168.0.x）。")
                    }
                }
                .glassPage()
                .navigationTitle("新增静态 IP 绑定")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showingAdd = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("添加") {
                            let mac = macInput
                            let ip = ipInput
                            Task {
                                let ok = await m.runRouterWrite(successNotice: "已添加静态 IP 绑定", refreshOverview: false) { router, gw in
                                    try await router.addStaticIpBinding(ip: gw, mac: mac, staticIp: ip)
                                }
                                if ok {
                                    showingAdd = false
                                    await reload()
                                }
                            }
                        }
                        .fontWeight(.semibold)
                        .primaryAction()
                        .disabled(m.busy || macInput.trimmingCharacters(in: .whitespaces).isEmpty || ipInput.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .presentationDetents([.medium])
        }
        .alert("删除静态 IP 绑定？",
               isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
               presenting: pendingDelete) { item in
            Button("删除", role: .destructive) {
                Task {
                    let ok = await m.runRouterWrite(successNotice: "已删除绑定规则", refreshOverview: false) { router, gw in
                        try await router.deleteStaticIpBinding(ip: gw, mac: item.mac)
                    }
                    if ok { await reload() }
                }
            }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text("将取消 \(item.mac.uppercased()) 与 \(item.ip) 的静态 IP 绑定。")
        }
    }

    private func reload() async {
        loading = true
        loadError = nil
        defer { loading = false }
        do {
            bindings = try await m.runRouterRead { router, ip, allow in
                try await router.fetchStaticIpBindings(ip: ip, allowUnverifiedWrites: allow)
            }
        } catch {
            loadError = error.localizedDescription
        }
    }
}
