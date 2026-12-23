import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

private enum WifiPasteboard {
    static let expirySeconds: TimeInterval = 120

    @MainActor static func copyLocal(_ text: String) {
        UIPasteboard.general.setItems(
            [["public.utf8-plain-text": text]],
            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(expirySeconds)]
        )
    }
}

private enum WifiQrImageBuilder {
    static func generate(payload: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let context = CIContext()
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

// MARK: - Guest Wi-Fi Settings

struct GuestWifiSettingsView: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss

    @State private var guestEnabled = false
    @State private var allowAdminAccess = false
    @State private var activeTime: GuestWifiActiveTime = .unlimited
    @State private var remainingSeconds = 0

    @State private var selectedBandIndex = 0
    @State private var draftSsid = ""
    @State private var draftSecurity: WifiSecurityMode = .wpa2Psk
    @State private var draftPassword = ""
    @State private var showPassword = false
    @State private var draftBroadcast = true
    @State private var draftApIsolate = false
    @State private var draftPmf = false
    @State private var draftMaxStations = 4

    @State private var confirmingSwitchSave = false
    @State private var confirmingBandSave = false
    @State private var showingQrSheet = false
    @State private var copiedPassword = false
    @State private var copyToken = 0

    private var activeBand: WifiBandConfig? {
        guard let w = m.wifi else { return nil }
        if w.bandSteeringEnabled {
            return w.primaryGuestBand
        }
        if w.activeChipMode == "chip2" {
            return w.guest5g ?? w.guest24g
        }
        if w.activeChipMode == "chip1" {
            return w.guest24g ?? w.guest5g
        }
        return selectedBandIndex == 1 ? (w.guest5g ?? w.guest24g) : (w.guest24g ?? w.guest5g)
    }

    private var hasDualSelectableBands: Bool {
        guard let w = m.wifi else { return false }
        return !w.bandSteeringEnabled && w.activeChipMode == "chip1_2" && w.guest24g != nil && w.guest5g != nil
    }

    private var isSwitchDirty: Bool {
        guard let w = m.wifi else { return false }
        if guestEnabled != w.guestEnabled { return true }
        if !w.usesLegacyApi && guestEnabled {
            return allowAdminAccess != w.allowGuestAdminAccess || activeTime != w.guestActiveTime
        }
        return false
    }

    private var isBandDirty: Bool {
        guard let band = activeBand else { return false }
        let cleanSsid = draftSsid.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanSsid != band.ssid { return true }
        if draftSecurity != band.securityMode { return true }
        if draftSecurity.requiresPassword && draftPassword != band.password { return true }
        if draftBroadcast != band.broadcastEnabled { return true }
        if draftApIsolate != band.apIsolate { return true }
        if draftPmf != band.pmfEnabled && draftSecurity.requiresPassword && !draftSecurity.forcesPmfOn { return true }
        if m.wifi?.bandSteeringEnabled != true && draftMaxStations != band.maxStations { return true }
        return false
    }

    private var bandValidationError: String? {
        if case .failure(let err) = WifiConfigValidator.validateSsid(draftSsid) {
            return err.localizedDescription
        }
        if case .failure(let err) = WifiConfigValidator.validatePassword(draftPassword, securityMode: draftSecurity) {
            return err.localizedDescription
        }
        if let w = m.wifi, !w.bandSteeringEnabled, let band = activeBand {
            if case .failure(let err) = WifiConfigValidator.validateMaxStations(
                draftMaxStations,
                connectedCount: band.connectedCount,
                siblingMaxStations: band.mainMaxStations,
                totalLimit: w.maxTotalStations,
                enforceSumLimit: true
            ) {
                return err.localizedDescription
            }
        }
        return nil
    }

    var body: some View {
        Form {
            if !m.unlocked {
                Section {
                    ContentUnavailableView {
                        Label("需要管理权限", systemImage: "lock.shield")
                    } description: {
                        Text("查看和配置客人 Wi-Fi 需要在设置中输入管理密码登录。")
                    } actions: {
                        Button("前往设置登录") {
                            m.page = .settings
                            dismiss()
                        }
                        .primaryAction()
                    }
                    .padding(.vertical, 24)
                }
                .listRowBackground(Color.clear)
            } else if m.wifiLoading && m.wifi == nil {
                Section {
                    VStack(spacing: 12) {
                        ProgressView().controlSize(.large)
                        Text("正在读取客人 Wi-Fi 配置…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                }
                .listRowBackground(Color.clear)
            } else if let w = m.wifi {
                if let err = m.wifiError {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(Color.critical)
                    }
                }

                if !w.wifiModuleEnabled {
                    Section {
                        ContentUnavailableView(
                            "设备 Wi-Fi 已关闭",
                            systemImage: "wifi.slash",
                            description: Text("请先在路由器后台开启 Wi-Fi 总开关后再配置客人 Wi-Fi。")
                        )
                        .padding(.vertical, 20)
                    }
                    .listRowBackground(Color.clear)
                } else {
                    switchSection(w)
                    if w.guestEnabled, let band = activeBand {
                        quickShareSection(band: band, bandSteering: w.bandSteeringEnabled)
                        bandConfigSection(w: w, band: band)
                    }
                }
            } else {
                Section {
                    ContentUnavailableView {
                        Label("读取失败", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(m.wifiError ?? "无法读取客人 Wi-Fi 配置，请确认网络连接后重试。")
                    } actions: {
                        Button("重试") {
                            Task { await m.loadWifiSettings() }
                        }
                        .primaryAction()
                    }
                    .padding(.vertical, 24)
                }
                .listRowBackground(Color.clear)
            }
        }
        .listSectionSpacing(16)
        .glassPage()
        .navigationTitle("客人 Wi-Fi")
        .toolbar(.hidden, for: .tabBar)
        .refreshable {
            await m.loadWifiSettings()
        }
        .toolbar {
            if m.unlocked {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("刷新", systemImage: "arrow.clockwise") {
                        Task { await m.loadWifiSettings() }
                    }
                    .disabled(m.wifiLoading || m.busy)
                }
            }
        }
        .task {
            if m.unlocked {
                if m.wifi == nil {
                    await m.loadWifiSettings()
                }
                syncFromSnapshot()
            }
        }
        .task(id: "\(m.wifi?.guestEnabled == true)-\(m.wifi?.guestActiveTime.rawValue ?? "")-\(m.wifi?.guestRemainingSeconds ?? 0)") {
            guard let w = m.wifi, w.guestEnabled, w.guestActiveTime != .unlimited, w.guestRemainingSeconds > 0 else {
                remainingSeconds = 0
                return
            }
            remainingSeconds = w.guestRemainingSeconds
            while !Task.isCancelled && remainingSeconds > 0 {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled && remainingSeconds > 0 {
                    remainingSeconds -= 1
                }
            }
        }
        .onChange(of: m.wifi) { _, _ in
            syncFromSnapshot()
        }
        .onChange(of: selectedBandIndex) { _, _ in
            syncBandDraft()
        }
        .onChange(of: phase) { _, next in
            if next == .background {
                showingQrSheet = false
                draftPassword = ""
            }
        }
        .sheet(isPresented: $showingQrSheet) {
            if let band = activeBand {
                WifiQrShareSheet(
                    title: "客人 Wi-Fi",
                    bandLabel: m.wifi?.bandSteeringEnabled == true ? "2.4G / 5G 合一" : band.bandTitle,
                    band: band
                )
            }
        }
        .alert("应用客人 Wi-Fi 设置？", isPresented: $confirmingSwitchSave) {
            Button("确认应用") {
                Task {
                    await m.saveGuestWifiSwitch(
                        enabled: guestEnabled,
                        allowAdminAccess: allowAdminAccess,
                        activeTime: activeTime
                    )
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(guestEnabled
                 ? "修改客人 Wi-Fi 开关或访问策略时，设备 Wi-Fi 会短暂重启，已连接设备可能需要重新连接。"
                 : "关闭客人 Wi-Fi 后，当前连接客人网络的设备将会断开，主 Wi-Fi 也可能短暂重连。")
        }
        .alert("保存客人 Wi-Fi 网络参数？", isPresented: $confirmingBandSave) {
            Button("确认保存") {
                guard let band = activeBand else { return }
                let updated = makeUpdatedBand(from: band)
                Task { await m.saveWifiBand(updated) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(draftSecurity == .wpa3Sae
                 ? "保存后已连接的 Wi-Fi 设备将需要重连。WPA3-SAE 模式可能与部分老旧设备不兼容。"
                 : "保存后已连接的 Wi-Fi 设备将会短暂断开并重新连接。")
        }
    }

    @ViewBuilder
    private func switchSection(_ w: WifiSettingsSnapshot) -> some View {
        Section {
            Toggle(isOn: $guestEnabled) {
                Label("启用客人 Wi-Fi", systemImage: "person.2.wave.2")
            }
            .disabled(!m.writable || m.busy)

            if guestEnabled && !w.usesLegacyApi {
                Picker("访问时长", selection: $activeTime) {
                    ForEach(GuestWifiActiveTime.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .disabled(!m.writable || m.busy)

                if w.guestEnabled && w.guestActiveTime != .unlimited && remainingSeconds > 0 {
                    LabeledContent("剩余时间") {
                        Text(WifiConfigValidator.formatRemainingTime(remainingSeconds))
                            .monospacedDigit()
                            .foregroundStyle(Color.downlink)
                            .fontWeight(.medium)
                    }
                }

                Toggle("允许访问管理页面", isOn: $allowAdminAccess)
                    .disabled(!m.writable || m.busy)
            }

            if w.guestEnabled {
                LabeledContent("当前客人设备", value: "\(w.guestConnectedTotal) 台")
                    .monospacedDigit()
            }

            if m.writable && isSwitchDirty {
                Button {
                    confirmingSwitchSave = true
                } label: {
                    HStack {
                        Spacer()
                        if m.busy {
                            ProgressView().padding(.trailing, 6)
                        }
                        Text(m.busy ? "正在应用…" : "应用开关设置")
                            .fontWeight(.semibold)
                        Spacer()
                    }
                }
                .primaryAction()
                .disabled(m.busy)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 2, trailing: 0))
            }
        } header: {
            Text("客人网络开关")
        } footer: {
            if !m.writable {
                Text("当前机型或权限仅支持查看。")
            } else if guestEnabled && !w.usesLegacyApi {
                Text("关闭「允许访问管理页面」可防止访客打开 \(m.ip) 管理后台。开启时长限制后，到期将自动关闭客人 Wi-Fi。")
            } else {
                Text("为访客提供独立的 Wi-Fi 名称与密码，保护主网络隐私。")
            }
        }
    }

    @ViewBuilder
    private func quickShareSection(band: WifiBandConfig, bandSteering: Bool) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "wifi")
                        .font(.headline)
                        .foregroundStyle(Color.downlink)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(band.ssid.isEmpty ? "未命名客人网络" : band.ssid)
                            .font(.headline)
                            .lineLimit(1)
                        Text([bandSteering ? "2.4G / 5G 合一" : band.bandTitle, band.securityMode.title]
                            .joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                HStack(spacing: 10) {
                    Button {
                        showingQrSheet = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "qrcode")
                            Text("扫码连接")
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                    }
                    .primaryAction()
                    .controlSize(.regular)

                    if band.securityMode.requiresPassword && !band.password.isEmpty {
                        Button {
                            copyPassword(band.password)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: copiedPassword ? "checkmark" : "doc.on.doc")
                                Text(copiedPassword ? "已复制" : "复制密码")
                            }
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .tint(copiedPassword ? .signalGood : .downlink)
                    }
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("快速分享")
        }
    }

    @ViewBuilder
    private func bandConfigSection(w: WifiSettingsSnapshot, band: WifiBandConfig) -> some View {
        Section {
            if hasDualSelectableBands {
                Picker("频段", selection: $selectedBandIndex) {
                    Text("2.4 GHz").tag(0)
                    Text("5 GHz").tag(1)
                }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)
            } else if w.bandSteeringEnabled {
                LabeledContent("频段模式", value: "2.4G / 5G 双频合一")
            } else {
                LabeledContent("当前工作频段", value: band.bandTitle)
            }

            LabeledContent("网络名称") {
                TextField("Wi-Fi 名称", text: $draftSsid)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(!m.writable || m.busy)
            }

            Picker("安全模式", selection: $draftSecurity) {
                if !draftSecurity.isSupportedForWrite {
                    Text(draftSecurity.title).tag(draftSecurity)
                }
                ForEach(WifiSecurityMode.selectableCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .disabled(!m.writable || m.busy)

            if draftSecurity.requiresPassword {
                HStack(spacing: 8) {
                    Text("密码").fixedSize()
                    Spacer(minLength: 8)
                    Group {
                        if showPassword {
                            TextField("8–63 位字符", text: $draftPassword)
                        } else {
                            SecureField("8–63 位字符", text: $draftPassword)
                        }
                    }
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .monospacedDigit()
                    .disabled(!m.writable || m.busy)

                    Button {
                        showPassword.toggle()
                    } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showPassword ? "隐藏密码" : "显示密码")
                }
            }

            Toggle("广播网络名称 (SSID)", isOn: $draftBroadcast)
                .disabled(!m.writable || m.busy)

            Toggle("客户端隔离", isOn: $draftApIsolate)
                .disabled(!m.writable || m.busy)

            if !w.usesLegacyApi && draftSecurity.requiresPassword && !draftSecurity.forcesPmfOn {
                Toggle("PMF 管理帧保护", isOn: $draftPmf)
                    .disabled(!m.writable || m.busy)
            }

            if !w.bandSteeringEnabled {
                let minAllowed = max(1, band.connectedCount)
                let maxAllowed = max(minAllowed, w.maxTotalStations - band.mainMaxStations)
                Stepper("最大接入数：\(draftMaxStations) 台", value: $draftMaxStations, in: minAllowed...maxAllowed)
                    .monospacedDigit()
                    .disabled(!m.writable || m.busy)
            }

            if let err = bandValidationError, isBandDirty {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(Color.critical)
            }

            if m.writable && isBandDirty {
                Button {
                    confirmingBandSave = true
                } label: {
                    HStack {
                        Spacer()
                        if m.busy {
                            ProgressView().padding(.trailing, 6)
                        }
                        Text(m.busy ? "正在保存…" : "保存网络配置")
                            .fontWeight(.semibold)
                        Spacer()
                    }
                }
                .primaryAction()
                .disabled(m.busy || bandValidationError != nil)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 2, trailing: 0))
            }
        } header: {
            Text(w.bandSteeringEnabled ? "客人网络参数" : "客人网络参数 · \(band.bandTitle)")
        } footer: {
            if !w.bandSteeringEnabled {
                Text("主 Wi-Fi 已分配 \(band.mainMaxStations) 台，主客最大接入数合计上限 \(w.maxTotalStations) 台。开启「客户端隔离」后访客设备之间无法互相访问。")
            } else {
                Text("设备已启用双频合一，修改将同步应用到 2.4 GHz 和 5 GHz 客人网络。")
            }
        }
    }

    private func syncFromSnapshot() {
        guard let w = m.wifi else { return }
        guestEnabled = w.guestEnabled
        allowAdminAccess = w.allowGuestAdminAccess
        activeTime = w.guestActiveTime
        remainingSeconds = w.guestRemainingSeconds
        syncBandDraft()
    }

    private func syncBandDraft() {
        guard let band = activeBand else { return }
        draftSsid = band.ssid
        draftSecurity = band.securityMode
        draftPassword = band.password
        draftBroadcast = band.broadcastEnabled
        draftApIsolate = band.apIsolate
        draftPmf = band.pmfEnabled
        draftMaxStations = band.maxStations
    }

    private func makeUpdatedBand(from band: WifiBandConfig) -> WifiBandConfig {
        var copy = band
        copy.ssid = draftSsid.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.securityMode = draftSecurity
        copy.password = draftSecurity.requiresPassword ? draftPassword : ""
        copy.broadcastEnabled = draftBroadcast
        copy.apIsolate = draftApIsolate
        copy.pmfEnabled = draftSecurity.forcesPmfOn ? true : draftPmf
        copy.maxStations = draftMaxStations
        return copy
    }

    private func copyPassword(_ pwd: String) {
        WifiPasteboard.copyLocal(pwd)
        copyToken &+= 1
        let token = copyToken
        copiedPassword = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            if copyToken == token {
                copiedPassword = false
            }
        }
    }
}

// MARK: - Main Wi-Fi Settings

struct MainWifiSettingsView: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss

    @State private var selectedBandIndex = 0
    @State private var draftSsid = ""
    @State private var draftSecurity: WifiSecurityMode = .wpa2Psk
    @State private var draftPassword = ""
    @State private var showPassword = false
    @State private var draftBroadcast = true
    @State private var draftApIsolate = false
    @State private var draftPmf = false
    @State private var draftMaxStations = 10

    @State private var confirmingSave = false
    @State private var confirmingChipSwitch = false
    @State private var targetChipMode = "chip1"
    @State private var showingQrSheet = false
    @State private var copiedPassword = false
    @State private var copyToken = 0

    private var activeBand: WifiBandConfig? {
        guard let w = m.wifi else { return nil }
        if w.bandSteeringEnabled {
            return w.primaryMainBand
        }
        if w.activeChipMode == "chip2" {
            return w.main5g ?? w.main24g
        }
        if w.activeChipMode == "chip1" {
            return w.main24g ?? w.main5g
        }
        return selectedBandIndex == 1 ? (w.main5g ?? w.main24g) : (w.main24g ?? w.main5g)
    }

    private var hasDualSelectableBands: Bool {
        guard let w = m.wifi else { return false }
        return !w.bandSteeringEnabled && w.activeChipMode == "chip1_2" && w.main24g != nil && w.main5g != nil
    }

    private var isDirty: Bool {
        guard let band = activeBand else { return false }
        let cleanSsid = draftSsid.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanSsid != band.ssid { return true }
        if draftSecurity != band.securityMode { return true }
        if draftSecurity.requiresPassword && draftPassword != band.password { return true }
        if draftBroadcast != band.broadcastEnabled { return true }
        if draftApIsolate != band.apIsolate { return true }
        if draftPmf != band.pmfEnabled && draftSecurity.requiresPassword && !draftSecurity.forcesPmfOn { return true }
        if m.wifi?.bandSteeringEnabled != true && draftMaxStations != band.maxStations { return true }
        return false
    }

    private var validationError: String? {
        if case .failure(let err) = WifiConfigValidator.validateSsid(draftSsid) {
            return err.localizedDescription
        }
        if case .failure(let err) = WifiConfigValidator.validatePassword(draftPassword, securityMode: draftSecurity) {
            return err.localizedDescription
        }
        return nil
    }

    var body: some View {
        Form {
            if !m.unlocked {
                Section {
                    ContentUnavailableView {
                        Label("需要管理权限", systemImage: "lock.shield")
                    } description: {
                        Text("查看和修改主 Wi-Fi 需要在设置中输入管理密码登录。")
                    } actions: {
                        Button("前往设置登录") {
                            m.page = .settings
                            dismiss()
                        }
                        .primaryAction()
                    }
                    .padding(.vertical, 24)
                }
                .listRowBackground(Color.clear)
            } else if m.wifiLoading && m.wifi == nil {
                Section {
                    VStack(spacing: 12) {
                        ProgressView().controlSize(.large)
                        Text("正在读取 Wi-Fi 配置…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                }
                .listRowBackground(Color.clear)
            } else if let w = m.wifi, let band = activeBand {
                if let err = m.wifiError {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(Color.critical)
                    }
                }

                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: "wifi")
                                .font(.headline)
                                .foregroundStyle(Color.downlink)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(band.ssid.isEmpty ? "未命名主网络" : band.ssid)
                                    .font(.headline)
                                    .lineLimit(1)
                                Text([w.bandSteeringEnabled ? "2.4G / 5G 合一" : band.bandTitle, band.securityMode.title]
                                    .joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }

                        HStack(spacing: 10) {
                            Button {
                                showingQrSheet = true
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "qrcode")
                                    Text("扫码连接")
                                }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                            }
                            .primaryAction()

                            if band.securityMode.requiresPassword && !band.password.isEmpty {
                                Button {
                                    copyPassword(band.password)
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: copiedPassword ? "checkmark" : "doc.on.doc")
                                        Text(copiedPassword ? "已复制" : "复制密码")
                                    }
                                    .font(.subheadline.weight(.medium))
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                                .tint(copiedPassword ? .signalGood : .downlink)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("主 Wi-Fi 分享")
                }

                Section {
                    if hasDualSelectableBands {
                        Picker("频段", selection: $selectedBandIndex) {
                            Text("2.4 GHz").tag(0)
                            Text("5 GHz").tag(1)
                        }
                        .pickerStyle(.segmented)
                        .listRowSeparator(.hidden)
                    } else if w.bandSteeringEnabled {
                        LabeledContent("频段模式", value: "2.4G / 5G 双频合一")
                    } else if !w.usesLegacyApi && w.supports5g {
                        Picker("工作频段", selection: Binding(
                            get: { w.activeChipMode == "chip2" ? "chip2" : "chip1" },
                            set: { next in
                                guard next != w.activeChipMode else { return }
                                targetChipMode = next
                                confirmingChipSwitch = true
                            }
                        )) {
                            Text("2.4 GHz").tag("chip1")
                            Text("5 GHz").tag("chip2")
                        }
                        .disabled(!m.writable || m.busy)
                    } else {
                        LabeledContent("当前工作频段", value: band.bandTitle)
                    }

                    LabeledContent("网络名称") {
                        TextField("Wi-Fi 名称", text: $draftSsid)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .disabled(!m.writable || m.busy)
                    }

                    Picker("安全模式", selection: $draftSecurity) {
                        if !draftSecurity.isSupportedForWrite {
                            Text(draftSecurity.title).tag(draftSecurity)
                        }
                        ForEach(WifiSecurityMode.selectableCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .disabled(!m.writable || m.busy)

                    if draftSecurity.requiresPassword {
                        HStack(spacing: 8) {
                            Text("密码").fixedSize()
                            Spacer(minLength: 8)
                            Group {
                                if showPassword {
                                    TextField("8–63 位字符", text: $draftPassword)
                                } else {
                                    SecureField("8–63 位字符", text: $draftPassword)
                                }
                            }
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .monospacedDigit()
                            .disabled(!m.writable || m.busy)

                            Button {
                                showPassword.toggle()
                            } label: {
                                Image(systemName: showPassword ? "eye.slash" : "eye")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(showPassword ? "隐藏密码" : "显示密码")
                        }
                    }

                    Toggle("广播网络名称 (SSID)", isOn: $draftBroadcast)
                        .disabled(!m.writable || m.busy)

                    Toggle("客户端隔离", isOn: $draftApIsolate)
                        .disabled(!m.writable || m.busy)

                    if !w.usesLegacyApi && draftSecurity.requiresPassword && !draftSecurity.forcesPmfOn {
                        Toggle("PMF 管理帧保护", isOn: $draftPmf)
                            .disabled(!m.writable || m.busy)
                    }

                    if !w.bandSteeringEnabled {
                        Stepper("最大接入数：\(draftMaxStations) 台", value: $draftMaxStations, in: 1...w.maxTotalStations)
                            .monospacedDigit()
                            .disabled(!m.writable || m.busy)
                    }

                    if let err = validationError, isDirty {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(Color.critical)
                    }

                    if m.writable && isDirty {
                        Button {
                            confirmingSave = true
                        } label: {
                            HStack {
                                Spacer()
                                if m.busy {
                                    ProgressView().padding(.trailing, 6)
                                }
                                Text(m.busy ? "正在保存…" : "保存主 Wi-Fi 配置")
                                    .fontWeight(.semibold)
                                Spacer()
                            }
                        }
                        .primaryAction()
                        .disabled(m.busy || validationError != nil)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 2, trailing: 0))
                    }
                } header: {
                    Text(w.bandSteeringEnabled ? "主网络参数" : "主网络参数 · \(band.bandTitle)")
                } footer: {
                    Text("修改主 Wi-Fi 名称或密码后，此 iPhone 及所有已连接设备均需使用新凭据重新连接。")
                }
            } else {
                Section {
                    ContentUnavailableView {
                        Label("读取失败", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(m.wifiError ?? "无法读取主 Wi-Fi 配置。")
                    } actions: {
                        Button("重试") {
                            Task { await m.loadWifiSettings() }
                        }
                        .primaryAction()
                    }
                    .padding(.vertical, 24)
                }
                .listRowBackground(Color.clear)
            }
        }
        .listSectionSpacing(16)
        .glassPage()
        .navigationTitle("主 Wi-Fi")
        .toolbar(.hidden, for: .tabBar)
        .refreshable {
            await m.loadWifiSettings()
        }
        .toolbar {
            if m.unlocked {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("刷新", systemImage: "arrow.clockwise") {
                        Task { await m.loadWifiSettings() }
                    }
                    .disabled(m.wifiLoading || m.busy)
                }
            }
        }
        .task {
            if m.unlocked {
                if m.wifi == nil {
                    await m.loadWifiSettings()
                }
                syncDraft()
            }
        }
        .onChange(of: m.wifi) { _, _ in syncDraft() }
        .onChange(of: selectedBandIndex) { _, _ in syncDraft() }
        .onChange(of: phase) { _, next in
            if next == .background {
                showingQrSheet = false
                draftPassword = ""
            }
        }
        .sheet(isPresented: $showingQrSheet) {
            if let band = activeBand {
                WifiQrShareSheet(
                    title: "主 Wi-Fi",
                    bandLabel: m.wifi?.bandSteeringEnabled == true ? "2.4G / 5G 合一" : band.bandTitle,
                    band: band
                )
            }
        }
        .alert("切换主 Wi-Fi 工作频段？", isPresented: $confirmingChipSwitch) {
            Button("确认切换") {
                let next = targetChipMode
                let guestOn = m.wifi?.guestEnabled
                Task {
                    let ok = await m.runRouterWrite(
                        successNotice: next == "chip2" ? "已切换至 5 GHz 频段" : "已切换至 2.4 GHz 频段",
                        refreshOverview: false
                    ) { router, ip in
                        try await router.setWifiChipMode(ip: ip, chipEnum: next, guestEnabled: guestOn, apMultiIsolation: nil)
                    }
                    if ok { await m.loadWifiSettings() }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将切换为 \(targetChipMode == "chip2" ? "5 GHz" : "2.4 GHz")，Wi-Fi 会短暂重启，设备可能需要重新连接。")
        }
        .alert("保存主 Wi-Fi 配置？", isPresented: $confirmingSave) {
            Button("确认保存") {
                guard let band = activeBand else { return }
                var updated = band
                updated.ssid = draftSsid.trimmingCharacters(in: .whitespacesAndNewlines)
                updated.securityMode = draftSecurity
                updated.password = draftSecurity.requiresPassword ? draftPassword : ""
                updated.broadcastEnabled = draftBroadcast
                updated.apIsolate = draftApIsolate
                updated.pmfEnabled = draftSecurity.forcesPmfOn ? true : draftPmf
                updated.maxStations = draftMaxStations
                Task { await m.saveWifiBand(updated) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("修改主 Wi-Fi 后，当前连接会立即断开。若修改了名称或密码，请在系统设置中重新连接。")
        }
    }

    private func syncDraft() {
        guard let band = activeBand else { return }
        draftSsid = band.ssid
        draftSecurity = band.securityMode
        draftPassword = band.password
        draftBroadcast = band.broadcastEnabled
        draftApIsolate = band.apIsolate
        draftPmf = band.pmfEnabled
        draftMaxStations = band.maxStations
    }

    private func copyPassword(_ pwd: String) {
        WifiPasteboard.copyLocal(pwd)
        copyToken &+= 1
        let token = copyToken
        copiedPassword = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            if copyToken == token {
                copiedPassword = false
            }
        }
    }
}

// MARK: - QR Share Sheet

private struct WifiQrShareSheet: View {
    let title: String
    let bandLabel: String
    let band: WifiBandConfig

    @Environment(\.dismiss) private var dismiss
    @State private var revealPassword = false
    @State private var copied = false

    private var payload: String {
        WifiConfigValidator.wifiQrPayload(
            ssid: band.ssid,
            password: band.password,
            securityMode: band.securityMode,
            hidden: !band.broadcastEnabled
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    VStack(spacing: 4) {
                        Text(band.ssid.isEmpty ? title : band.ssid)
                            .font(.title3.bold())
                            .multilineTextAlignment(.center)
                        Text("\(title) · \(bandLabel) · \(band.securityMode.title)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    if let qr = WifiQrImageBuilder.generate(payload: payload) {
                        Image(uiImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 184, height: 184)
                            .padding(14)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
                    }

                    Text("使用相机扫描此二维码即可自动加入网络")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    if band.securityMode.requiresPassword && !band.password.isEmpty {
                        HStack(spacing: 10) {
                            Text(revealPassword ? band.password : String(repeating: "•", count: min(band.password.count, 12)))
                                .font(.subheadline.monospaced())
                                .lineLimit(1)
                            Button {
                                revealPassword.toggle()
                            } label: {
                                Image(systemName: revealPassword ? "eye.slash" : "eye")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())

                        Button {
                            WifiPasteboard.copyLocal(band.password)
                            copied = true
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                Text(copied ? "密码已复制（2 分钟后清除）" : "复制 Wi-Fi 密码")
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                        }
                        .primaryAction()
                        .tint(copied ? .signalGood : .downlink)
                        .padding(.horizontal, 16)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("扫码加入 Wi-Fi")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.fraction(0.72), .large])
        .presentationDragIndicator(.visible)
    }
}
