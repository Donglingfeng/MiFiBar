import SwiftUI

// MARK: - LAN / DHCP Settings (#router_setting)

struct LanDhcpSettingsView: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss

    @State private var settings = LanDhcpSettings()
    @State private var initialIpAddress = ""
    @State private var mtuText = "1500"
    @State private var mssText = "1460"
    @State private var loading = false
    @State private var loaded = false
    @State private var errorText: String?
    @State private var confirmingLan = false

    var body: some View {
        Form {
            if !m.unlocked {
                Section {
                    ContentUnavailableView {
                        Label("需要管理权限", systemImage: "lock.shield")
                    } description: {
                        Text("修改 LAN 网段与 DHCP 服务器设置需要在设置中登录。")
                    } actions: {
                        Button("前往设置登录") { m.page = .settings; dismiss() }.primaryAction()
                    }
                    .padding(.vertical, 24)
                }
                .listRowBackground(Color.clear)
            } else if loading && !loaded {
                ProgressView("正在读取 LAN / DHCP 设置…").frame(maxWidth: .infinity).padding(.vertical, 40)
                    .listRowBackground(Color.clear)
            } else if !loaded {
                Section {
                    ContentUnavailableView {
                        Label("读取失败", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(errorText ?? "未能读取路由器 LAN / DHCP 配置，为避免覆盖管理网段已禁用写入。")
                    } actions: {
                        Button("重新读取") { Task { await reload() } }.primaryAction()
                    }
                    .padding(.vertical, 24)
                }
                .listRowBackground(Color.clear)
            } else {
                if let errorText {
                    Section {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote).foregroundStyle(Color.critical)
                    }
                }

                Section {
                    LabeledContent("LAN 网关 IP") {
                        TextField("192.168.0.1", text: $settings.ipAddress)
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit()
                    }
                    LabeledContent("子网掩码") {
                        TextField("255.255.255.0", text: $settings.subnetMask)
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit()
                    }
                    if !settings.macAddress.isEmpty {
                        LabeledContent("LAN MAC") {
                            Text(settings.macAddress).font(.footnote.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                    Toggle("启用 DHCP 服务器", isOn: $settings.dhcpEnabled)
                    if settings.dhcpEnabled {
                        LabeledContent("起始 IP") {
                            TextField("192.168.0.100", text: $settings.dhcpStart)
                                .keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit()
                        }
                        LabeledContent("结束 IP") {
                            TextField("192.168.0.200", text: $settings.dhcpEnd)
                                .keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit()
                        }
                        Stepper("租期：\(settings.dhcpLeaseHours) 小时", value: $settings.dhcpLeaseHours, in: 1...168)
                            .monospacedDigit()
                    }

                    if m.writable {
                        Button {
                            confirmingLan = true
                        } label: {
                            HStack { Spacer(); Text("保存 LAN 与 DHCP 设置").fontWeight(.semibold); Spacer() }
                        }
                        .primaryAction()
                        .disabled(m.busy)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 2, trailing: 0))
                    }
                } header: {
                    Text("局域网与 DHCP")
                } footer: {
                    Text("高危操作：修改 LAN 网关 IP 后路由器将重启，请同步在 App「设置 → 网关地址」更新为新 IP。")
                }

                Section("MTU / TCP MSS") {
                    LabeledContent("MTU (1300–1500)") {
                        TextField("1500", text: $mtuText)
                            .keyboardType(.numberPad).multilineTextAlignment(.trailing).monospacedDigit()
                    }
                    LabeledContent("TCP MSS (1260–1460)") {
                        TextField("1460", text: $mssText)
                            .keyboardType(.numberPad).multilineTextAlignment(.trailing).monospacedDigit()
                    }
                    if m.writable {
                        Button("保存 MTU / MSS") {
                            let mtu = Int(mtuText) ?? 1500
                            let mss = Int(mssText) ?? 1460
                            Task {
                                let ok = await m.runRouterWrite(successNotice: "MTU / MSS 已保存", refreshOverview: false) { router, ip in
                                    try await router.saveMtuMss(ip: ip, mtu: mtu, mss: mss)
                                }
                                if ok { await reload() }
                            }
                        }
                        .disabled(m.busy || !loaded)
                    }
                }
            }
        }
        .listSectionSpacing(16)
        .glassPage()
        .navigationTitle("路由与 DHCP 设置")
        .toolbar(.hidden, for: .tabBar)
        .task { if m.unlocked { await reload() } }
        .alert("确认保存 LAN / DHCP 设置？", isPresented: $confirmingLan) {
            Button("确认并重启路由器", role: .destructive) {
                let updated = settings
                let prevIp = initialIpAddress
                Task {
                    let ok = await m.runRouterWrite(successNotice: "LAN 设置已保存，设备即将重启", refreshOverview: false) { router, ip in
                        try await router.saveLanDhcpSettings(ip: ip, settings: updated, previousSubnetIp: prevIp)
                    }
                    if ok {
                        m.disconnect()
                        dismiss()
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("保存后设备会自动重启。如果修改了网关 IP（\(settings.ipAddress)），重连后请在设置页修改网关地址。")
        }
    }

    private func reload() async {
        loading = true
        errorText = nil
        defer { loading = false }
        do {
            let s = try await m.runRouterRead { router, ip, allow in
                try await router.fetchLanDhcpSettings(ip: ip, allowUnverifiedWrites: allow)
            }
            settings = s
            initialIpAddress = s.ipAddress
            mtuText = String(s.mtu)
            mssText = String(s.mss)
            loaded = true
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - Admin Password Change (#password_management)

struct AdminPasswordView: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss

    @State private var oldPassword = ""
    @State private var newPassword = ""
    @State private var confirmPassword = ""
    @State private var confirming = false
    @State private var localError: String?

    var body: some View {
        Form {
            if !m.unlocked {
                Section {
                    ContentUnavailableView {
                        Label("需要管理权限", systemImage: "lock.shield")
                    } description: {
                        Text("修改路由器管理员密码需要先使用当前密码登录。")
                    } actions: {
                        Button("前往设置登录") { m.page = .settings; dismiss() }.primaryAction()
                    }
                    .padding(.vertical, 24)
                }
                .listRowBackground(Color.clear)
            } else {
                Section {
                    LabeledContent("当前密码") {
                        SecureField("输入原管理密码", text: $oldPassword).multilineTextAlignment(.trailing)
                    }
                    LabeledContent("新密码") {
                        SecureField("5–32 位字符", text: $newPassword).multilineTextAlignment(.trailing)
                    }
                    LabeledContent("确认新密码") {
                        SecureField("再次输入新密码", text: $confirmPassword).multilineTextAlignment(.trailing)
                    }
                } header: {
                    Text("修改路由器管理员密码")
                } footer: {
                    Text("修改成功后需要重新输入新密码登录。如在钥匙串保存了旧密码，将自动清除旧密码。")
                }

                if let localError {
                    Section {
                        Label(localError, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote).foregroundStyle(Color.critical)
                    }
                }

                if m.writable {
                    Section {
                        Button {
                            localError = nil
                            guard !oldPassword.isEmpty else { localError = "请输入当前管理密码"; return }
                            guard (5...32).contains(newPassword.count) else { localError = "新密码长度应在 5–32 位之间"; return }
                            guard newPassword == confirmPassword else { localError = "两次输入的新密码不一致"; return }
                            confirming = true
                        } label: {
                            HStack { Spacer(); Text("确认修改密码").fontWeight(.semibold); Spacer() }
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
        .navigationTitle("修改管理密码")
        .toolbar(.hidden, for: .tabBar)
        .alert("确认修改路由器管理密码？", isPresented: $confirming) {
            Button("确认修改") {
                let oldP = oldPassword
                let newP = newPassword
                Task {
                    let ok = await m.runRouterWrite(successNotice: "管理员密码已修改，请使用新密码重新登录", refreshOverview: false) { router, ip in
                        try await router.changeAdminPassword(ip: ip, oldPassword: oldP, newPassword: newP)
                    }
                    oldPassword = ""
                    newPassword = ""
                    confirmPassword = ""
                    if ok {
                        try? Vault.remove(m.ip)
                        m.disconnect()
                        dismiss()
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("修改后当前会话将退出，需要用新密码重新登录。")
        }
    }
}
