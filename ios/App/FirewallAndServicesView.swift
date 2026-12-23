import SwiftUI

// MARK: - Firewall & Advanced Services Hub

struct FirewallHubView: View {
    @EnvironmentObject private var m: Dashboard

    var body: some View {
        List {
            Section("防火墙与访问控制") {
                NavigationLink { FirewallSecurityView() } label: {
                    Label("系统安全 · DMZ · UPnP", systemImage: "shield.lefthalf.filled")
                }
                NavigationLink { PortFilterView() } label: {
                    Label("端口过滤", systemImage: "line.3.horizontal.decrease.circle")
                }
                NavigationLink { PortForwardView() } label: {
                    Label("端口转发", systemImage: "arrow.triangle.branch")
                }
                NavigationLink { PortMapView() } label: {
                    Label("端口映射", systemImage: "arrow.left.arrow.right.square")
                }
                NavigationLink { UrlFilterView() } label: {
                    Label("URL 网址过滤", systemImage: "globe.badge.chevron.backward")
                }
            }

            Section("远程与隧道服务") {
                NavigationLink { VpnClientView() } label: {
                    Label("VPN 客户端", systemImage: "lock.shield")
                }
                NavigationLink { DdnsSettingsView() } label: {
                    Label("DDNS 动态域名", systemImage: "network.badge.shield.half.filled")
                }
            }

            Section("开发者与诊断") {
                NavigationLink { NetworkDiagnosticsView() } label: {
                    Label("网络诊断 (Ping / 路由追踪)", systemImage: "stethoscope")
                }
                NavigationLink { SyslogSettingsView() } label: {
                    Label("系统日志级别 (Syslog)", systemImage: "doc.text.magnifyingglass")
                }
            }
        }
        .listSectionSpacing(16)
        .glassPage()
        .navigationTitle("防火墙与进阶服务")
        .toolbar(.hidden, for: .tabBar)
    }
}

// MARK: - System Security, DMZ, UPnP

struct FirewallSecurityView: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss

    @State private var sec = FirewallSecuritySettings()
    @State private var loading = false
    @State private var loaded = false
    @State private var errorText: String?

    var body: some View {
        Form {
            if !m.unlocked {
                loginPrompt("配置 DMZ、UPnP 与系统安全需要在设置中登录。")
            } else if loading && !loaded {
                ProgressView("正在读取安全设置…").frame(maxWidth: .infinity).padding(.vertical, 40).listRowBackground(Color.clear)
            } else {
                if let errorText {
                    Section { Label(errorText, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Color.critical) }
                }

                Section("DMZ 主机") {
                    Toggle("启用 DMZ", isOn: $sec.dmzEnabled).disabled(!m.writable || m.busy)
                    if sec.dmzEnabled {
                        LabeledContent("DMZ 主机 IP") {
                            TextField("例如 192.168.0.10", text: $sec.dmzIpAddress)
                                .keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit()
                        }
                    }
                    if m.writable {
                        Button("保存 DMZ 设置") {
                            let en = sec.dmzEnabled
                            let ipAddr = sec.dmzIpAddress
                            Task {
                                let ok = await m.runRouterWrite(successNotice: "DMZ 设置已保存", refreshOverview: false) { router, ip in
                                    try await router.saveDmz(ip: ip, enabled: en, dmzIp: ipAddr)
                                }
                                if ok { await reload() }
                            }
                        }.disabled(m.busy)
                    }
                }

                Section("UPnP 自动端口映射") {
                    Toggle("启用 UPnP", isOn: Binding(
                        get: { sec.upnpEnabled },
                        set: { next in
                            sec.upnpEnabled = next
                            Task {
                                let ok = await m.runRouterWrite(successNotice: next ? "UPnP 已开启" : "UPnP 已关闭", refreshOverview: false) { router, ip in
                                    try await router.saveUpnp(ip: ip, enabled: next)
                                }
                                if ok { await reload() } else { sec.upnpEnabled.toggle() }
                            }
                        }
                    )).disabled(!m.writable || m.busy)
                }

                Section("WAN 访问安全") {
                    Toggle("禁止来自 WAN 的 Ping", isOn: $sec.wanPingBlocked).disabled(!m.writable || m.busy)
                    Toggle("允许 WAN 远程管理", isOn: $sec.remoteManagementEnabled).disabled(!m.writable || m.busy)
                    if m.writable {
                        Button("保存安全策略") {
                            let rm = sec.remoteManagementEnabled
                            let ping = sec.wanPingBlocked
                            Task {
                                let ok = await m.runRouterWrite(successNotice: "系统安全策略已保存", refreshOverview: false) { router, ip in
                                    try await router.saveSystemSecurity(ip: ip, remoteManagement: rm, wanPingBlocked: ping)
                                }
                                if ok { await reload() }
                            }
                        }.disabled(m.busy)
                    }
                }
            }
        }
        .listSectionSpacing(16)
        .glassPage()
        .navigationTitle("系统安全 · DMZ · UPnP")
        .toolbar(.hidden, for: .tabBar)
        .task { if m.unlocked { await reload() } }
    }

    private func reload() async {
        loading = true; errorText = nil; defer { loading = false }
        do {
            sec = try await m.runRouterRead { r, ip, a in try await r.fetchFirewallSecurity(ip: ip, allowUnverifiedWrites: a) }
            loaded = true
        } catch { errorText = error.localizedDescription }
    }

    private func loginPrompt(_ msg: String) -> some View {
        Section {
            ContentUnavailableView { Label("需要管理权限", systemImage: "lock.shield") }
            description: { Text(msg) }
            actions: { Button("前往设置登录") { m.page = .settings; dismiss() }.primaryAction() }
            .padding(.vertical, 24)
        }.listRowBackground(Color.clear)
    }
}

// MARK: - Port Filter

struct PortFilterView: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss

    @State private var snap = PortFilterSnapshot()
    @State private var loading = false
    @State private var loaded = false
    @State private var showingAdd = false
    @State private var mac = ""
    @State private var sip = ""
    @State private var dip = ""
    @State private var dFrom = ""
    @State private var dTo = ""
    @State private var proto = "None"
    @State private var action = "Drop"
    @State private var comment = ""

    var body: some View {
        List {
            if !m.unlocked {
                Section {
                    ContentUnavailableView { Label("需要管理权限", systemImage: "lock.shield") }
                    description: { Text("配置端口过滤规则需要在设置中登录。") }
                    actions: { Button("前往设置登录") { m.page = .settings; dismiss() }.primaryAction() }
                    .padding(.vertical, 24)
                }.listRowBackground(Color.clear)
            } else if loading && !loaded {
                ProgressView("正在读取端口过滤…").frame(maxWidth: .infinity).padding(.vertical, 40).listRowBackground(Color.clear)
            } else {
                Section("基本策略") {
                    Toggle("启用端口过滤", isOn: $snap.enabled).disabled(!m.writable || m.busy)
                    Picker("默认策略", selection: $snap.defaultPolicyDrop) {
                        Text("默认允许 (Accepted)").tag(false)
                        Text("默认拒绝 (Dropped)").tag(true)
                    }
                    .disabled(!m.writable || m.busy)
                    if m.writable {
                        Button("保存基本策略") {
                            let en = snap.enabled; let drop = snap.defaultPolicyDrop
                            Task {
                                let ok = await m.runRouterWrite(successNotice: "端口过滤策略已保存", refreshOverview: false) { r, ip in
                                    try await r.savePortFilterBasic(ip: ip, enabled: en, defaultPolicyDrop: drop)
                                }
                                if ok { await reload() }
                            }
                        }.disabled(m.busy)
                    }
                }

                Section("过滤规则 · \(snap.rules.count)") {
                    if snap.rules.isEmpty {
                        Text("暂无端口过滤规则").foregroundStyle(.secondary)
                    } else {
                        ForEach(snap.rules) { rule in
                            Text(rule.summary).font(.footnote.monospacedDigit())
                                .swipeActions(allowsFullSwipe: false) {
                                    if m.writable {
                                        Button("删除", role: .destructive) {
                                            Task {
                                                let ok = await m.runRouterWrite(successNotice: "已删除规则", refreshOverview: false) { r, ip in
                                                    try await r.deletePortFilterRule(ip: ip, index: rule.index, isIpv6: rule.isIpv6)
                                                }
                                                if ok { await reload() }
                                            }
                                        }.disabled(m.busy)
                                    }
                                }
                        }
                    }
                }
            }
        }
        .listSectionSpacing(16)
        .glassPage()
        .navigationTitle("端口过滤")
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            if m.writable {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("添加", systemImage: "plus") { showingAdd = true }.primaryAction()
                }
            }
        }
        .task { if m.unlocked { await reload() } }
        .sheet(isPresented: $showingAdd) {
            NavigationStack {
                Form {
                    LabeledContent("MAC 地址") { TextField("选填", text: $mac).multilineTextAlignment(.trailing) }
                    LabeledContent("源 IP") { TextField("选填", text: $sip).keyboardType(.decimalPad).multilineTextAlignment(.trailing) }
                    LabeledContent("目标 IP") { TextField("选填", text: $dip).keyboardType(.decimalPad).multilineTextAlignment(.trailing) }
                    LabeledContent("目标起始端口") { TextField("如 80", text: $dFrom).keyboardType(.numberPad).multilineTextAlignment(.trailing) }
                    LabeledContent("目标结束端口") { TextField("如 80", text: $dTo).keyboardType(.numberPad).multilineTextAlignment(.trailing) }
                    Picker("协议", selection: $proto) {
                        Text("全部 (None)").tag("None"); Text("TCP").tag("TCP"); Text("UDP").tag("UDP"); Text("ICMP").tag("ICMP")
                    }
                    Picker("动作", selection: $action) {
                        Text("拒绝 (Drop)").tag("Drop"); Text("允许 (Accept)").tag("Accept")
                    }
                    LabeledContent("备注") { TextField("选填", text: $comment).multilineTextAlignment(.trailing) }
                }
                .glassPage()
                .navigationTitle("新增端口过滤")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { showingAdd = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("添加") {
                            Task {
                                let ok = await m.runRouterWrite(successNotice: "已添加端口过滤规则", refreshOverview: false) { r, ip in
                                    try await r.addPortFilterRule(ip: ip, mac: mac, sourceIp: sip, destIp: dip, sourcePortStart: "", sourcePortEnd: "", destPortStart: dFrom, destPortEnd: dTo.isEmpty ? dFrom : dTo, protocolType: proto, action: action, comment: comment)
                                }
                                if ok { showingAdd = false; await reload() }
                            }
                        }.primaryAction()
                    }
                }
            }
        }
    }

    private func reload() async {
        loading = true; defer { loading = false }
        if let s = try? await m.runRouterRead({ r, ip, a in try await r.fetchPortFilter(ip: ip, allowUnverifiedWrites: a) }) {
            snap = s; loaded = true
        }
    }
}

// MARK: - Port Forward

struct PortForwardView: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss

    @State private var snap = PortForwardSnapshot()
    @State private var loading = false
    @State private var loaded = false
    @State private var showingAdd = false
    @State private var targetIp = ""
    @State private var portStart = ""
    @State private var portEnd = ""
    @State private var proto = "TCP&UDP"
    @State private var comment = ""

    var body: some View {
        List {
            if !m.unlocked {
                Section {
                    ContentUnavailableView { Label("需要管理权限", systemImage: "lock.shield") }
                    description: { Text("配置端口转发需要在设置中登录。") }
                    actions: { Button("前往设置登录") { m.page = .settings; dismiss() }.primaryAction() }
                    .padding(.vertical, 24)
                }.listRowBackground(Color.clear)
            } else if loading && !loaded {
                ProgressView("正在读取端口转发…").frame(maxWidth: .infinity).padding(.vertical, 40).listRowBackground(Color.clear)
            } else {
                Section {
                    Toggle("启用端口转发", isOn: Binding(
                        get: { snap.enabled },
                        set: { next in
                            snap.enabled = next
                            Task {
                                let ok = await m.runRouterWrite(successNotice: next ? "端口转发已开启" : "端口转发已关闭", refreshOverview: false) { r, ip in
                                    try await r.setPortForwardEnabled(ip: ip, enabled: next)
                                }
                                if ok { await reload() } else { snap.enabled.toggle() }
                            }
                        }
                    )).disabled(!m.writable || m.busy || !loaded)
                }

                Section("转发规则 · \(snap.rules.count)") {
                    if snap.rules.isEmpty {
                        Text("暂无端口转发规则").foregroundStyle(.secondary)
                    } else {
                        ForEach(snap.rules) { rule in
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(rule.ipAddress):\(rule.portStart)-\(rule.portEnd)").font(.headline.monospacedDigit())
                                Text("\(rule.protocolType)\(rule.comment.isEmpty ? "" : " · \(rule.comment)")").font(.caption).foregroundStyle(.secondary)
                            }
                            .swipeActions(allowsFullSwipe: false) {
                                if m.writable {
                                    Button("删除", role: .destructive) {
                                        Task {
                                            let ok = await m.runRouterWrite(successNotice: "已删除转发规则", refreshOverview: false) { r, ip in
                                                try await r.deletePortForwardRule(ip: ip, index: rule.index)
                                            }
                                            if ok { await reload() }
                                        }
                                    }.disabled(m.busy)
                                }
                            }
                        }
                    }
                }
            }
        }
        .listSectionSpacing(16)
        .glassPage()
        .navigationTitle("端口转发")
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            if m.writable {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("添加", systemImage: "plus") { showingAdd = true }.primaryAction()
                }
            }
        }
        .task { if m.unlocked { await reload() } }
        .sheet(isPresented: $showingAdd) {
            NavigationStack {
                Form {
                    LabeledContent("局域网 IP") { TextField("192.168.0.10", text: $targetIp).keyboardType(.decimalPad).multilineTextAlignment(.trailing) }
                    LabeledContent("起始端口") { TextField("如 8080", text: $portStart).keyboardType(.numberPad).multilineTextAlignment(.trailing) }
                    LabeledContent("结束端口") { TextField("如 8080", text: $portEnd).keyboardType(.numberPad).multilineTextAlignment(.trailing) }
                    Picker("协议", selection: $proto) {
                        Text("TCP & UDP").tag("TCP&UDP"); Text("TCP").tag("TCP"); Text("UDP").tag("UDP")
                    }
                    LabeledContent("备注") { TextField("选填", text: $comment).multilineTextAlignment(.trailing) }
                }
                .glassPage()
                .navigationTitle("新增端口转发")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { showingAdd = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("添加") {
                            Task {
                                let ok = await m.runRouterWrite(successNotice: "已添加端口转发", refreshOverview: false) { r, ip in
                                    try await r.addPortForwardRule(ip: ip, targetIp: targetIp, portStart: portStart, portEnd: portEnd.isEmpty ? portStart : portEnd, protocolType: proto, comment: comment)
                                }
                                if ok { showingAdd = false; await reload() }
                            }
                        }.primaryAction()
                    }
                }
            }
        }
    }

    private func reload() async {
        loading = true; defer { loading = false }
        if let s = try? await m.runRouterRead({ r, ip, a in try await r.fetchPortForward(ip: ip, allowUnverifiedWrites: a) }) {
            snap = s; loaded = true
        }
    }
}

// MARK: - Port Map

struct PortMapView: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss

    @State private var snap = PortMapSnapshot()
    @State private var loading = false
    @State private var loaded = false
    @State private var showingAdd = false
    @State private var srcPort = ""
    @State private var dstIp = ""
    @State private var dstPort = ""
    @State private var proto = "TCP&UDP"
    @State private var comment = ""

    var body: some View {
        List {
            if !m.unlocked {
                Section {
                    ContentUnavailableView { Label("需要管理权限", systemImage: "lock.shield") }
                    description: { Text("配置端口映射需要在设置中登录。") }
                    actions: { Button("前往设置登录") { m.page = .settings; dismiss() }.primaryAction() }
                    .padding(.vertical, 24)
                }.listRowBackground(Color.clear)
            } else if loading && !loaded {
                ProgressView("正在读取端口映射…").frame(maxWidth: .infinity).padding(.vertical, 40).listRowBackground(Color.clear)
            } else {
                Section {
                    Toggle("启用端口映射", isOn: Binding(
                        get: { snap.enabled },
                        set: { next in
                            snap.enabled = next
                            Task {
                                let ok = await m.runRouterWrite(successNotice: next ? "端口映射已开启" : "端口映射已关闭", refreshOverview: false) { r, ip in
                                    try await r.setPortMapEnabled(ip: ip, enabled: next)
                                }
                                if ok { await reload() } else { snap.enabled.toggle() }
                            }
                        }
                    )).disabled(!m.writable || m.busy)
                }

                Section("映射规则 · \(snap.rules.count)") {
                    if snap.rules.isEmpty {
                        Text("暂无端口映射规则").foregroundStyle(.secondary)
                    } else {
                        ForEach(snap.rules) { rule in
                            VStack(alignment: .leading, spacing: 3) {
                                Text("外网 \(rule.sourcePort) → \(rule.destIp):\(rule.destPort)").font(.headline.monospacedDigit())
                                Text("\(rule.protocolType)\(rule.comment.isEmpty ? "" : " · \(rule.comment)")").font(.caption).foregroundStyle(.secondary)
                            }
                            .swipeActions(allowsFullSwipe: false) {
                                if m.writable {
                                    Button("删除", role: .destructive) {
                                        Task {
                                            let ok = await m.runRouterWrite(successNotice: "已删除映射规则", refreshOverview: false) { r, ip in
                                                try await r.deletePortMapRule(ip: ip, index: rule.index)
                                            }
                                            if ok { await reload() }
                                        }
                                    }.disabled(m.busy)
                                }
                            }
                        }
                    }
                }
            }
        }
        .listSectionSpacing(16)
        .glassPage()
        .navigationTitle("端口映射")
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            if m.writable {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("添加", systemImage: "plus") { showingAdd = true }.primaryAction()
                }
            }
        }
        .task { if m.unlocked { await reload() } }
        .sheet(isPresented: $showingAdd) {
            NavigationStack {
                Form {
                    LabeledContent("外部端口") { TextField("如 8443", text: $srcPort).keyboardType(.numberPad).multilineTextAlignment(.trailing) }
                    LabeledContent("内部 IP") { TextField("192.168.0.10", text: $dstIp).keyboardType(.decimalPad).multilineTextAlignment(.trailing) }
                    LabeledContent("内部端口") { TextField("如 443", text: $dstPort).keyboardType(.numberPad).multilineTextAlignment(.trailing) }
                    Picker("协议", selection: $proto) {
                        Text("TCP & UDP").tag("TCP&UDP"); Text("TCP").tag("TCP"); Text("UDP").tag("UDP")
                    }
                    LabeledContent("备注") { TextField("选填", text: $comment).multilineTextAlignment(.trailing) }
                }
                .glassPage()
                .navigationTitle("新增端口映射")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { showingAdd = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("添加") {
                            let currentEnabled = snap.enabled
                            Task {
                                let ok = await m.runRouterWrite(successNotice: "已添加端口映射", refreshOverview: false) { r, ip in
                                    try await r.addPortMapRule(ip: ip, sourcePort: srcPort, destIp: dstIp, destPort: dstPort, protocolType: proto, comment: comment, portMapEnabled: currentEnabled)
                                }
                                if ok { showingAdd = false; await reload() }
                            }
                        }.primaryAction()
                    }
                }
            }
        }
    }

    private func reload() async {
        loading = true; defer { loading = false }
        if let s = try? await m.runRouterRead({ r, ip, a in try await r.fetchPortMap(ip: ip, allowUnverifiedWrites: a) }) {
            snap = s; loaded = true
        }
    }
}

// MARK: - URL Filter

struct UrlFilterView: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss

    @State private var rules: [UrlFilterRule] = []
    @State private var loading = false
    @State private var loaded = false
    @State private var newDomain = ""

    var body: some View {
        List {
            if !m.unlocked {
                Section {
                    ContentUnavailableView { Label("需要管理权限", systemImage: "lock.shield") }
                    description: { Text("管理 URL 网址过滤需要在设置中登录。") }
                    actions: { Button("前往设置登录") { m.page = .settings; dismiss() }.primaryAction() }
                    .padding(.vertical, 24)
                }.listRowBackground(Color.clear)
            } else if loading && !loaded {
                ProgressView("正在读取 URL 过滤列表…").frame(maxWidth: .infinity).padding(.vertical, 40).listRowBackground(Color.clear)
            } else {
                if m.writable {
                    Section("添加拦截域名") {
                        HStack {
                            TextField("例如 example.com", text: $newDomain)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Button("添加") {
                                let domain = newDomain
                                Task {
                                    let ok = await m.runRouterWrite(successNotice: "已添加拦截域名", refreshOverview: false) { r, ip in
                                        try await r.addUrlFilterRule(ip: ip, domain: domain)
                                    }
                                    if ok { newDomain = ""; await reload() }
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(m.busy || newDomain.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                }

                Section("已拦截域名 · \(rules.count)") {
                    if rules.isEmpty {
                        Text("暂无 URL 过滤规则").foregroundStyle(.secondary)
                    } else {
                        ForEach(rules) { item in
                            Text(item.url)
                                .swipeActions(allowsFullSwipe: false) {
                                    if m.writable {
                                        Button("删除", role: .destructive) {
                                            Task {
                                                let ok = await m.runRouterWrite(successNotice: "已移除拦截域名", refreshOverview: false) { r, ip in
                                                    try await r.deleteUrlFilterRule(ip: ip, index: item.index)
                                                }
                                                if ok { await reload() }
                                            }
                                        }.disabled(m.busy)
                                    }
                                }
                        }
                    }
                }
            }
        }
        .listSectionSpacing(16)
        .glassPage()
        .navigationTitle("URL 网址过滤")
        .toolbar(.hidden, for: .tabBar)
        .task { if m.unlocked { await reload() } }
    }

    private func reload() async {
        loading = true; defer { loading = false }
        if let list = try? await m.runRouterRead({ r, ip, a in try await r.fetchUrlFilterRules(ip: ip, allowUnverifiedWrites: a) }) {
            rules = list; loaded = true
        }
    }
}

// MARK: - VPN Client

struct VpnClientView: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss

    @State private var vpn = VpnClientSettings()
    @State private var loading = false
    @State private var loaded = false
    @State private var errorText: String?

    var body: some View {
        Form {
            if !m.unlocked {
                Section {
                    ContentUnavailableView { Label("需要管理权限", systemImage: "lock.shield") }
                    description: { Text("配置路由器 VPN 客户端需要在设置中登录。") }
                    actions: { Button("前往设置登录") { m.page = .settings; dismiss() }.primaryAction() }
                    .padding(.vertical, 24)
                }.listRowBackground(Color.clear)
            } else if loading && !loaded {
                ProgressView("正在读取 VPN 配置…").frame(maxWidth: .infinity).padding(.vertical, 40).listRowBackground(Color.clear)
            } else if !loaded {
                Section {
                    ContentUnavailableView {
                        Label("读取失败", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(errorText ?? "未能安全读取 VPN 配置，为避免覆盖现有密码已禁用保存。")
                    } actions: {
                        Button("重新读取") { Task { await reload() } }.primaryAction()
                    }
                    .padding(.vertical, 24)
                }.listRowBackground(Color.clear)
            } else {
                if let errorText {
                    Section {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote).foregroundStyle(Color.critical)
                    }
                }
                Section("VPN 连接配置") {
                    if !vpn.connectionStatus.isEmpty {
                        LabeledContent("连接状态", value: vpn.connectionStatus)
                    }
                    Picker("协议类型", selection: $vpn.vpnType) {
                        ForEach(VpnProtocolType.allCases) { Text($0.title).tag($0) }
                    }
                    if !vpn.isSupportedForSave {
                        Label("当前版本仅支持保存 PPTP / L2TP 配置；GRE / IPsec 请在原厂网页后台编辑，以免覆盖协议专属参数。", systemImage: "info.circle")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Toggle("开机自动连接", isOn: $vpn.autoStart)
                    LabeledContent("服务器地址") {
                        TextField("域名或 IP", text: $vpn.serverIp)
                            .multilineTextAlignment(.trailing).textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    LabeledContent("账号") {
                        TextField("用户名", text: $vpn.account)
                            .multilineTextAlignment(.trailing).textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    LabeledContent("密码") {
                        SecureField("密码", text: $vpn.password).multilineTextAlignment(.trailing)
                    }
                    if vpn.vpnType == .l2tp {
                        LabeledContent("L2TP 密钥") {
                            SecureField("选填", text: $vpn.l2tpSecret).multilineTextAlignment(.trailing)
                        }
                        Toggle("启用 IPsec 加密", isOn: $vpn.ipsecEnabled)
                        if vpn.ipsecEnabled {
                            LabeledContent("IPsec 预共享密钥") {
                                SecureField("PSK", text: $vpn.ipsecPassword).multilineTextAlignment(.trailing)
                            }
                        }
                    }
                }
                if m.writable {
                    Section {
                        Button {
                            let updated = vpn
                            Task {
                                let ok = await m.runRouterWrite(successNotice: "VPN 客户端配置已保存", refreshOverview: false) { r, ip in
                                    try await r.saveVpnClientSettings(ip: ip, settings: updated)
                                }
                                if ok { await reload() }
                            }
                        } label: {
                            HStack { Spacer(); Text("保存 VPN 配置").fontWeight(.semibold); Spacer() }
                        }
                        .primaryAction()
                        .disabled(m.busy || !vpn.isSupportedForSave)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 2, trailing: 0))
                    }
                }
            }
        }
        .listSectionSpacing(16)
        .glassPage()
        .navigationTitle("VPN 客户端")
        .toolbar(.hidden, for: .tabBar)
        .task { if m.unlocked { await reload() } }
    }

    private func reload() async {
        loading = true
        errorText = nil
        defer { loading = false }
        do {
            vpn = try await m.runRouterRead { r, ip, a in
                try await r.fetchVpnClientSettings(ip: ip, allowUnverifiedWrites: a)
            }
            loaded = true
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - DDNS Settings

struct DdnsSettingsView: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss

    @State private var ddns = DdnsSettings()
    @State private var loading = false
    @State private var loaded = false

    var body: some View {
        Form {
            if !m.unlocked {
                Section {
                    ContentUnavailableView { Label("需要管理权限", systemImage: "lock.shield") }
                    description: { Text("配置 DDNS 动态域名需要在设置中登录。") }
                    actions: { Button("前往设置登录") { m.page = .settings; dismiss() }.primaryAction() }
                    .padding(.vertical, 24)
                }.listRowBackground(Color.clear)
            } else if loading && !loaded {
                ProgressView("正在读取 DDNS 配置…").frame(maxWidth: .infinity).padding(.vertical, 40).listRowBackground(Color.clear)
            } else {
                Section("DDNS 动态域名") {
                    Toggle("启用 DDNS", isOn: $ddns.enabled)
                    if !ddns.statusText.isEmpty {
                        LabeledContent("注册状态", value: ddns.statusText)
                    }
                    if ddns.enabled {
                        Picker("服务商", selection: $ddns.provider) {
                            ForEach(DdnsSettings.providers, id: \.self) { Text($0).tag($0) }
                        }
                        LabeledContent("域名") {
                            TextField("例如 myhome.dyndns.org", text: $ddns.domain)
                                .multilineTextAlignment(.trailing).textInputAutocapitalization(.never).autocorrectionDisabled()
                        }
                        LabeledContent("账号") {
                            TextField("用户名", text: $ddns.account)
                                .multilineTextAlignment(.trailing).textInputAutocapitalization(.never).autocorrectionDisabled()
                        }
                        LabeledContent("密码") {
                            SecureField("密码", text: $ddns.password).multilineTextAlignment(.trailing)
                        }
                        if ddns.provider == "freedns.afraid.org" {
                            LabeledContent("Hash 值") {
                                TextField("FreeDNS Hash", text: $ddns.hashValueText)
                                    .multilineTextAlignment(.trailing).textInputAutocapitalization(.never).autocorrectionDisabled()
                            }
                        }
                    }
                }
                if m.writable {
                    Section {
                        Button {
                            let updated = ddns
                            Task {
                                let ok = await m.runRouterWrite(successNotice: "DDNS 配置已保存", refreshOverview: false) { r, ip in
                                    try await r.saveDdnsSettings(ip: ip, settings: updated)
                                }
                                if ok { await reload() }
                            }
                        } label: {
                            HStack { Spacer(); Text("保存 DDNS 设置").fontWeight(.semibold); Spacer() }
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
        .navigationTitle("DDNS 动态域名")
        .toolbar(.hidden, for: .tabBar)
        .task { if m.unlocked { await reload() } }
    }

    private func reload() async {
        loading = true; defer { loading = false }
        if let d = try? await m.runRouterRead({ r, ip, a in try await r.fetchDdnsSettings(ip: ip, allowUnverifiedWrites: a) }) {
            ddns = d; loaded = true
        }
    }
}

// MARK: - Syslog Level

struct SyslogSettingsView: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss

    @State private var level: SyslogLevelOption = .other
    @State private var loading = false
    @State private var loaded = false

    var body: some View {
        Form {
            if !m.unlocked {
                Section {
                    ContentUnavailableView { Label("需要管理权限", systemImage: "lock.shield") }
                    description: { Text("配置系统日志级别需要在设置中登录。") }
                    actions: { Button("前往设置登录") { m.page = .settings; dismiss() }.primaryAction() }
                    .padding(.vertical, 24)
                }.listRowBackground(Color.clear)
            } else if loading && !loaded {
                ProgressView("正在读取日志级别…").frame(maxWidth: .infinity).padding(.vertical, 40).listRowBackground(Color.clear)
            } else {
                Section {
                    Picker("Syslog 级别", selection: $level) {
                        ForEach(SyslogLevelOption.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .disabled(!m.writable || m.busy)

                    if m.writable && level != .other {
                        Button("保存日志级别") {
                            let target = level
                            Task {
                                let ok = await m.runRouterWrite(successNotice: "系统日志级别已保存", refreshOverview: false) { r, ip in
                                    try await r.saveSyslogLevel(ip: ip, level: target)
                                }
                                if ok { await reload() }
                            }
                        }
                        .disabled(m.busy)
                    }
                } footer: {
                    Text("调整设备内部 Syslog 输出详细程度，供排障调试使用。")
                }
            }
        }
        .listSectionSpacing(16)
        .glassPage()
        .navigationTitle("系统日志级别")
        .toolbar(.hidden, for: .tabBar)
        .task { if m.unlocked { await reload() } }
    }

    private func reload() async {
        loading = true; defer { loading = false }
        if let l = try? await m.runRouterRead({ r, ip, a in try await r.fetchSyslogLevel(ip: ip, allowUnverifiedWrites: a) }) {
            level = l; loaded = true
        }
    }
}
