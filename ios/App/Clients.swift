import SwiftUI

struct Clients: View {
    @EnvironmentObject private var m: Dashboard
    @State private var selectedRename: ConnectedDevice?
    @State private var renameInput = ""
    @State private var pendingBlock: ConnectedDevice?
    @State private var pendingUnblock: BlockedDevice?
    @State private var speedLimitTarget: ConnectedDevice?

    var body: some View {
        Section {
            if m.clients.isEmpty {
                if m.busy {
                    ProgressView("正在读取设备").frame(maxWidth: .infinity)
                } else {
                    ContentUnavailableView("暂无设备记录", systemImage: "laptopcomputer.and.iphone")
                }
            }
            ForEach(m.clients) { device in
                ClientRow(
                    device: device,
                    gateway: m.ip,
                    speedLimit: m.speedLimitRule(for: device),
                    onRename: {
                        renameInput = device.name
                        selectedRename = device
                    },
                    onSpeedLimit: {
                        speedLimitTarget = device
                    },
                    onBlock: {
                        pendingBlock = device
                    }
                )
            }
        } header: {
            Text("已连接 \(m.clients.count) 台")
        } footer: {
            Text("展开查看地址、图标、限速或拉黑。品牌按网卡厂商推测，私有地址不参与匹配。")
        }
        .alert("修改设备备注",
               isPresented: Binding(get: { selectedRename != nil }, set: { if !$0 { selectedRename = nil } }),
               presenting: selectedRename) { device in
            TextField("名称", text: $renameInput)
            Button("保存") {
                let newName = renameInput
                Task {
                    await m.write { router, ip, _ in
                        try await router.renameDevice(ip: ip, wireMac: device.wireMac,
                            rawWireMac: device.rawWireMac, newName: newName)
                    }
                }
            }
            Button("取消", role: .cancel) {}
        }
        .alert("拉黑并断开此设备？",
               isPresented: Binding(get: { pendingBlock != nil }, set: { if !$0 { pendingBlock = nil } }),
               presenting: pendingBlock) { device in
            Button("确认拉黑", role: .destructive) {
                Task { await m.blockClient(device) }
            }
            Button("取消", role: .cancel) {}
        } message: { device in
            let title = device.name.isEmpty ? device.displayMac : device.name
            Text("「\(title)」（\(device.displayMac)）将被加入设备黑名单并立即断开网络，随时可在下方黑名单中解封。")
        }
        .sheet(item: $speedLimitTarget) { device in
            DeviceSpeedLimitSheet(device: device, existingRule: m.speedLimitRule(for: device))
        }

        if !m.blockedClients.isEmpty {
            Section {
                ForEach(m.blockedClients) { blocked in
                    HStack(spacing: 12) {
                        Image(systemName: "hand.raised.fill")
                            .font(.subheadline)
                            .foregroundStyle(Color.critical)
                            .frame(width: 34, height: 34)
                            .background(Color.critical.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(blocked.name.isEmpty || blocked.name == "Unknown" ? blocked.displayMac : blocked.name)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text(blocked.displayMac)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if m.writable {
                            Button("解封") {
                                pendingUnblock = blocked
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(m.busy)
                        }
                    }
                    .padding(.vertical, 2)
                    .swipeActions(allowsFullSwipe: false) {
                        if m.writable {
                            Button("解封") { pendingUnblock = blocked }
                                .tint(.downlink)
                                .disabled(m.busy)
                        }
                    }
                }
            } header: {
                Text("黑名单 · \(m.blockedClients.count)")
            } footer: {
                Text("黑名单中的设备无法连接此随身 Wi-Fi，点击「解封」可立即恢复接入。")
            }
            .alert("解除拉黑？",
                   isPresented: Binding(get: { pendingUnblock != nil }, set: { if !$0 { pendingUnblock = nil } }),
                   presenting: pendingUnblock) { blocked in
                Button("解封") {
                    Task { await m.unblockClient(blocked) }
                }
                Button("取消", role: .cancel) {}
            } message: { blocked in
                Text("将把 \(blocked.displayMac) 移出黑名单，允许该设备重新连接 Wi-Fi。")
            }
        }

        if m.info != nil {
            Section("网络与设备工具") {
                NavigationLink {
                    GuestWifiSettingsView()
                } label: {
                    LabeledContent {
                        if !m.unlocked {
                            Text("需登录").foregroundStyle(.secondary)
                        } else if let w = m.wifi {
                            Text(w.guestEnabled ? "已开启" : "已关闭")
                                .foregroundStyle(w.guestEnabled ? Color.signalGood : .secondary)
                                .fontWeight(w.guestEnabled ? .medium : .regular)
                        } else {
                            Text("配置").foregroundStyle(.secondary)
                        }
                    } label: {
                        Label("客人 Wi-Fi", systemImage: "person.2.wave.2")
                    }
                }
                NavigationLink {
                    StaticIpBindingView()
                } label: {
                    Label("静态 IP 绑定", systemImage: "network")
                }
                NavigationLink {
                    OfflineDevicesView()
                } label: {
                    Label("历史离线设备", systemImage: "clock.arrow.circlepath")
                }
            }
        }
        if !m.writable { Section { AccessHint() } }
    }
}

private struct ClientRow: View {
    let device: ConnectedDevice
    let speedLimit: DeviceSpeedLimitRule?
    let onRename: () -> Void
    let onSpeedLimit: () -> Void
    let onBlock: () -> Void
    @EnvironmentObject private var m: Dashboard
    @AppStorage private var brandChoice: String
    @AppStorage private var typeChoice: String

    init(
        device: ConnectedDevice,
        gateway: String,
        speedLimit: DeviceSpeedLimitRule?,
        onRename: @escaping () -> Void,
        onSpeedLimit: @escaping () -> Void,
        onBlock: @escaping () -> Void
    ) {
        self.device = device
        self.speedLimit = speedLimit
        self.onRename = onRename
        self.onSpeedLimit = onSpeedLimit
        self.onBlock = onBlock
        let key = "client.\(gateway).\(device.id)"
        _brandChoice = AppStorage(wrappedValue: "", key + ".brand")
        _typeChoice = AppStorage(wrappedValue: "", key + ".kind")
    }

    private var brand: DeviceBrand? {
        brandChoice.isEmpty ? DeviceBrand.lookup(device.displayMac) : DeviceBrand(rawValue: brandChoice)
    }
    private var kind: DeviceKind { DeviceKind(rawValue: typeChoice) ?? .guess(device.name) }
    private var displayName: String {
        if device.name.isEmpty || device.name == device.displayMac { return kind == .unknown ? "未命名设备" : kind.rawValue }
        return device.name
    }

    var body: some View {
        DisclosureGroup {
            LabeledContent("MAC 地址") {
                Text(device.displayMac).font(.footnote.monospaced()).textSelection(.enabled)
            }
            if let limit = speedLimit, limit.isLimited {
                LabeledContent("当前限速") {
                    Text("↓\(limit.downloadKBps) / ↑\(limit.uploadKBps) KB/s")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(Color.caution)
                }
            }
            Picker("品牌", selection: $brandChoice) {
                Text("自动识别").tag("")
                Text("隐藏品牌").tag("none")
                ForEach(DeviceBrand.allCases, id: \.self) { item in Text(item.name).tag(item.rawValue) }
            }
            Picker("设备图标", selection: $typeChoice) {
                Text("自动").tag("")
                ForEach(DeviceKind.allCases, id: \.self) { item in
                    Label(item.rawValue, systemImage: item.icon).tag(item.rawValue)
                }
            }
            Text("品牌和图标仅保存在此 iPhone。手动指定的设备图标优先显示。")
                .font(.footnote).foregroundStyle(.secondary)
            if m.writable {
                Button("修改设备备注", action: onRename).disabled(m.busy)
                Button(speedLimit?.isLimited == true ? "调整限速" : "设置限速", action: onSpeedLimit).disabled(m.busy)
                if device.isSelf {
                    Label("本机设备不可拉黑", systemImage: "shield.checkmark")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Button("拉黑并断开设备", role: .destructive, action: onBlock).disabled(m.busy)
                }
            }
        } label: {
            HStack(spacing: 12) {
                Group {
                    if let brand, typeChoice.isEmpty {
                        Image("brand-" + brand.rawValue).resizable().scaledToFit().frame(width: 24, height: 24)
                    } else {
                        Image(systemName: kind.icon).font(.title3)
                    }
                }
                .foregroundStyle(brand == nil && kind == .unknown ? Color.secondary : Color.primary)
                .frame(width: 42, height: 42)
                .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(displayName).font(.headline).lineLimit(2)
                        if device.isSelf { Text("本机").neutralTag() }
                        if speedLimit?.isLimited == true {
                            Text("已限速")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.caution)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.caution.opacity(0.14), in: Capsule())
                        }
                    }
                    Text([brand?.name, kind == .unknown || displayName == kind.rawValue ? nil : kind.rawValue, device.ip]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                }
            }.padding(.vertical, 5)
        }
    }
}
