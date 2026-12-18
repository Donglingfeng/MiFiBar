import AppKit
import MiFiBarCore
import SwiftUI

struct PopoverRootView: View {
    @ObservedObject var viewModel: MiFiViewModel
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var hoverResetToken: UInt64 = 0

    private var theme: MagpieTheme {
        MagpieTheme.resolve(
            appearance: viewModel.appearance,
            systemScheme: systemColorScheme,
            preset: viewModel.presetAccent,
            customHex: viewModel.customAccentHex
        )
    }

    var body: some View {
        ZStack {
            theme.canvas

            if viewModel.isSettingsOpen {
                SettingsView(viewModel: viewModel)
            } else {
                mainShell
            }
        }
        .frame(width: 380, height: 512)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(theme.border, lineWidth: 1)
        )
        .foregroundColor(theme.text)
        .environment(\.magpieTheme, theme)
        .environment(\.magpieHoverResetToken, hoverResetToken)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            hoverResetToken &+= 1
        }
        .onChange(of: viewModel.isPopoverOpen) { isOpen in
            if !isOpen {
                hoverResetToken &+= 1
            }
        }
        .onChange(of: viewModel.isSettingsOpen) { _ in
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
        .onChange(of: viewModel.selectedTab) { _ in
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
    }

    // MARK: - Main Shell

    private var isWarmTargetBootstrapping: Bool {
        viewModel.isInitialBootstrapPending && viewModel.snapshot != nil
    }

    private var mainShell: some View {
        let showOfflineGate = !viewModel.isOnline
            && viewModel.switchingTargetSim == nil
            && !isWarmTargetBootstrapping

        return VStack(spacing: 0) {
            topHeaderBar

            if showOfflineGate {
                offlineGateView
            } else if let snap = viewModel.snapshot, snap.isLockedAwaitingReadPassword {
                readAuthGateView(snap: snap)
            } else {
                authenticatedTabsShell
            }

            bottomStatusBar
        }
    }

    // MARK: - Header Bar

    private var topHeaderBar: some View {
        let snap = viewModel.snapshot
        let displayAsOnline = viewModel.isOnline || isWarmTargetBootstrapping

        return HStack(spacing: 8) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(theme.accentSoft)
                        .frame(width: 32, height: 32)

                    SteppedSignalBarsIcon(
                        activeBars: displayAsOnline ? (snap?.signalBars4 ?? 4) : 0,
                        isOffline: !displayAsOnline,
                        color: displayAsOnline ? theme.accent : theme.muted
                    )
                    .frame(width: 15, height: 13)
                }

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 6) {
                        Text("MiFiBar")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(theme.text)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)

                        networkStatusPill(snap: snap)
                    }

                    Text(headerSubtitle(snap: snap))
                        .font(.system(size: 11.5))
                        .foregroundColor(theme.muted)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 2) {
                MagpieRefreshButton(viewModel: viewModel)

                HeaderIconButton(
                    systemName: "arrow.up.right.square",
                    tooltip: "打开网页后台 (\(viewModel.gatewayIP))",
                    isPopoverOpen: viewModel.isPopoverOpen
                ) {
                    viewModel.openWebAdmin()
                }

                HeaderIconButton(
                    systemName: "gearshape",
                    tooltip: viewModel.hasAvailableUpdateBadge
                        ? "设置（发现新版本可更新）"
                        : "设置（外观 / 强调色 / 套餐 / 连接）",
                    isPopoverOpen: viewModel.isPopoverOpen,
                    showsBadgeDot: viewModel.hasAvailableUpdateBadge
                ) {
                    viewModel.isSettingsOpen = true
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private func networkStatusPill(snap: OverviewSnapshot?) -> some View {
        let displayAsOnline = viewModel.isOnline || isWarmTargetBootstrapping
        if !displayAsOnline {
            let label = viewModel.isConnecting ? "连接中…" : "未连接"
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(theme.muted)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    Capsule()
                        .fill(theme.track)
                )
        } else if let snap {
            let isLocked = snap.isLockedAwaitingReadPassword
            let hasSignal = !isLocked && snap.isConnected && snap.networkBadge != "无服务"
            let pillColor = hasSignal ? theme.green : theme.orange
            let badgeText = isLocked ? "待解锁" : snap.networkBadge
            HStack(spacing: 4) {
                Circle()
                    .fill(pillColor)
                    .frame(width: 6, height: 6)
                Text(badgeText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(pillColor)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(pillColor.opacity(0.14))
            )
        }
    }

    private func headerSubtitle(snap: OverviewSnapshot?) -> String {
        let displayAsOnline = viewModel.isOnline || isWarmTargetBootstrapping
        guard displayAsOnline, let snap else {
            return "网关 \(viewModel.gatewayIP)"
        }
        if snap.isLockedAwaitingReadPassword {
            return "\(snap.deviceDisplayName) · 网关 \(viewModel.gatewayIP)"
        }
        let carrier = snap.carrierName.trimmingCharacters(in: .whitespacesAndNewlines)
        let simName = snap.activeSim?.shortTitle(for: snap.simSlotScheme) ?? ""
        if !carrier.isEmpty && !simName.isEmpty {
            return "\(carrier) · \(simName)"
        } else if !carrier.isEmpty {
            return carrier
        } else if !simName.isEmpty {
            return simName
        }
        return viewModel.gatewayIP
    }

    // MARK: - Offline & Read-Auth Gate Views

    private var offlineGateView: some View {
        VStack(spacing: 12) {
            Spacer()

            ZStack {
                SteppedSignalBarsIcon(activeBars: 0, isOffline: true, color: theme.muted)
                    .frame(width: 20, height: 16)
            }
            .frame(width: 44, height: 44)
            .magpieCard(cornerRadius: 14)
            .opacity(0.75)

            VStack(spacing: 5) {
                Text("未检测到随身 Wi-Fi")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(theme.text)

                Text("未能从 \(viewModel.gatewayIP) 识别到受支持的中兴随身 Wi-Fi。离线时仍可进入设置调整外观或本地套餐。")
                    .font(.system(size: 12))
                    .foregroundColor(theme.muted)
                    .multilineTextAlignment(.center)
                    .lineSpacing(2.5)
                    .padding(.horizontal, 8)
            }

            HStack(spacing: 8) {
                MagpieHoverFillButton(kind: .primary(cornerRadius: 8)) {
                    Task { await viewModel.refreshNow() }
                } label: { _ in
                    Text(viewModel.isConnecting ? "连接中…" : "重试连接")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(theme.onAccent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                }
                .disabled(viewModel.isConnecting)
                .opacity(viewModel.isConnecting ? 0.6 : 1.0)

                MagpieHoverFillButton(kind: .card(cornerRadius: 8)) {
                    viewModel.isSettingsOpen = true
                } label: { _ in
                    Text("打开设置")
                        .font(.system(size: 12))
                        .foregroundColor(theme.text)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                }
            }

            if !viewModel.lastOfflineTrafficHint.isEmpty {
                Text(viewModel.lastOfflineTrafficHint)
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundColor(theme.muted)
                    .padding(.top, 4)
            }

            Spacer()
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func readAuthGateView(snap: OverviewSnapshot) -> some View {
        let activeToast: String? = {
            guard let toast = viewModel.toastText, !toast.isEmpty else { return nil }
            return toast
        }()

        return VStack(spacing: 12) {
            Spacer()

            ZStack {
                Image(systemName: "lock.shield")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(theme.orange)
            }
            .frame(width: 44, height: 44)
            .magpieCard(cornerRadius: 14)

            VStack(spacing: 5) {
                Text("需验证管理密码以读取状态")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(theme.text)

                Text("当前机型（\(snap.deviceDisplayName)）需登录后方可读取蜂窝信号与流量信息。密码仅保存在本机系统钥匙串中。")
                    .font(.system(size: 12))
                    .foregroundColor(theme.muted)
                    .multilineTextAlignment(.center)
                    .lineSpacing(2.5)
                    .padding(.horizontal, 6)
            }

            if let err = snap.readAuthErrorMessage, !err.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundColor(theme.red)
                        .padding(.top, 1)
                    Text(err)
                        .font(.system(size: 11.5))
                        .foregroundColor(theme.red)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6.5)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(theme.red.opacity(0.11))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(theme.red.opacity(0.32), lineWidth: 1)
                )
            }

            HStack(spacing: 8) {
                MagpieHoverFillButton(kind: .primary(cornerRadius: 8)) {
                    viewModel.isSettingsOpen = true
                } label: { _ in
                    Text("前往设置填写密码")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(theme.onAccent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                }

                MagpieHoverFillButton(kind: .card(cornerRadius: 8)) {
                    Task { await viewModel.refreshNow() }
                } label: { _ in
                    Text(viewModel.isConnecting ? "检测中…" : "重新检测")
                        .font(.system(size: 12))
                        .foregroundColor(theme.text)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                }
                .disabled(viewModel.isConnecting)
                .opacity(viewModel.isConnecting ? 0.6 : 1.0)
            }

            Spacer()
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            if let toast = activeToast {
                Text(toast)
                    .font(.system(size: 11.5))
                    .foregroundColor(theme.text)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(theme.card)
                            .overlay(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .fill(theme.accentSoft)
                            )
                            .shadow(color: theme.pillShadow, radius: 6, x: 0, y: 2)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(theme.accentBorder, lineWidth: 1)
                    )
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16), value: activeToast)
    }

    // MARK: - Tabs Shell

    private var authenticatedTabsShell: some View {
        let activeToast: String? = {
            guard let toast = viewModel.toastText, !toast.isEmpty else {
                return nil
            }
            return toast
        }()

        return VStack(spacing: 0) {
            segmentedTabBar
                .padding(.horizontal, 16)
                .padding(.bottom, 10)

            if let readAuthMsg = viewModel.snapshot?.readAuthErrorMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
               !readAuthMsg.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(theme.orange)

                    Text(readAuthMsg)
                        .font(.system(size: 11.5))
                        .foregroundColor(theme.text)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 4)

                    Button {
                        viewModel.isSettingsOpen = true
                    } label: {
                        Text("去设置 ›")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(theme.accent)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.vertical, 2)
                            .padding(.leading, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 7.5)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(theme.orange.opacity(0.11))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(theme.orange.opacity(0.32), lineWidth: 1)
                )
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }

            Group {
                switch viewModel.selectedTab {
                case .overview:
                    OverviewTabView(viewModel: viewModel)
                case .devices:
                    DevicesTabView(viewModel: viewModel)
                case .sms:
                    SmsTabView(viewModel: viewModel)
                case .sim:
                    SimSwitchTabView(viewModel: viewModel)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                if let toast = activeToast {
                    HStack(spacing: 8) {
                        Text(toast)
                            .font(.system(size: 11.5))
                            .foregroundColor(theme.text)
                            .lineLimit(2)

                        Spacer(minLength: 0)

                        if viewModel.toastShowsOpenSettings {
                            Button {
                                viewModel.isSettingsOpen = true
                            } label: {
                                Text("打开设置 ›")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundColor(theme.accent)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.vertical, 2)
                                    .padding(.leading, 4)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(theme.card)
                            .overlay(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .fill(theme.accentSoft)
                            )
                            .shadow(color: theme.pillShadow, radius: 6, x: 0, y: 2)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(theme.accentBorder, lineWidth: 1)
                    )
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                    .allowsHitTesting(viewModel.toastShowsOpenSettings)
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.16), value: activeToast)
        }
    }

    private var segmentedTabBar: some View {
        let unreadCount: Int = {
            if let snapUnread = viewModel.snapshot?.unreadSmsCount, snapUnread > 0 {
                return snapUnread
            }
            return viewModel.smsItems.reduce(into: 0) { count, item in
                if item.tag == .unread { count += 1 }
            }
        }()
        let isSmsFull = viewModel.smsTotalCapacity > 0 && viewModel.smsUsedCount >= viewModel.smsTotalCapacity
        let smsBadgeText: String? = {
            if isSmsFull && unreadCount == 0 {
                return "满"
            }
            if unreadCount > 0 {
                return unreadCount > 99 ? "99+" : "\(unreadCount)"
            }
            return nil
        }()

        return HStack(spacing: 2) {
            tabPill(tab: .overview, title: "概览")
            tabPill(
                tab: .devices,
                title: "设备",
                secondaryCount: viewModel.onlineDevices.isEmpty ? nil : "\(viewModel.onlineDevices.count)"
            )
            tabPill(
                tab: .sms,
                title: "短信",
                unreadBadge: smsBadgeText,
                isAlertBadge: isSmsFull
            )
            if viewModel.supportsSimSwitching {
                tabPill(tab: .sim, title: "切卡")
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(theme.track)
        )
    }

    private func tabPill(
        tab: MainTab,
        title: String,
        secondaryCount: String? = nil,
        unreadBadge: String? = nil,
        isAlertBadge: Bool = false
    ) -> some View {
        let isActive = viewModel.selectedTab == tab
        return Button {
            viewModel.selectedTab = tab
        } label: {
            TabPillLabel(
                title: title,
                isActive: isActive,
                secondaryCount: secondaryCount,
                unreadBadge: unreadBadge,
                isAlertBadge: isAlertBadge
            )
        }
        .buttonStyle(MagpieButtonStyle(pressScale: 1.0))
    }

    // MARK: - Bottom Bar

    private var bottomStatusBar: some View {
        HStack {
            Text(viewModel.footerStatusText)
                .font(.system(size: 11.5))
                .monospacedDigit()
                .foregroundColor(theme.muted)
                .lineLimit(1)

            Spacer()

            QuitFooterButton(isPopoverOpen: viewModel.isPopoverOpen)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(theme.border)
                .frame(height: 1)
        }
    }
}

private struct TabPillLabel: View {
    @Environment(\.magpieTheme) private var theme
    @Environment(\.isMagpieButtonHovered) private var isHovered
    let title: String
    let isActive: Bool
    let secondaryCount: String?
    let unreadBadge: String?
    var isAlertBadge: Bool = false

    var body: some View {
        let badgeFg = isAlertBadge ? theme.red : theme.accent
        let badgeBg = isAlertBadge ? theme.red.opacity(0.14) : theme.accentSoft

        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                .foregroundColor(isActive ? theme.text : (isHovered ? theme.text : theme.muted))

            if let secondaryCount {
                Text(secondaryCount)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundColor(theme.muted)
            }

            if let unreadBadge {
                Text(unreadBadge)
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundColor(badgeFg)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 0.5)
                    .background(
                        Capsule()
                            .fill(badgeBg)
                    )
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 5.5)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isActive ? theme.card : (isHovered ? theme.hover.opacity(0.65) : Color.clear))
                .shadow(color: isActive ? theme.pillShadow : .clear, radius: 1.5, x: 0, y: 1)
        )
        .contentShape(Rectangle())
    }
}

struct QuitFooterButton: View {
    @Environment(\.magpieTheme) private var theme
    let isPopoverOpen: Bool
    @State private var isHovered: Bool = false

    var body: some View {
        Button {
            NSApp.terminate(nil)
        } label: {
            Text("退出")
                .font(.system(size: 11.5))
                .foregroundColor(isHovered ? theme.text : theme.muted)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .onChange(of: isPopoverOpen) { isOpen in
            if !isOpen {
                isHovered = false
            }
        }
        .help("退出 MiFiBar (⌘Q)")
    }
}

/// Magpie-inspired refresh icon whose arc center sits strictly at `(0.5, 0.5)` of the `16×16` canvas
/// (`M13.5 8a5.5 5.5 0 1 1-1.6-3.9 M13.5 2.5v3h-3`), eliminating SF Symbol eccentric wobble during rotation.
private struct MagpieRefreshIconShape: Shape {
    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 16.0
        let ox = rect.midX - 8.0 * scale
        let oy = rect.midY - 8.0 * scale

        var p = Path()
        p.addArc(
            center: CGPoint(x: ox + 8.0 * scale, y: oy + 8.0 * scale),
            radius: 5.5 * scale,
            startAngle: .degrees(0),
            endAngle: .degrees(315),
            clockwise: false
        )
        p.move(to: CGPoint(x: ox + 13.5 * scale, y: oy + 2.5 * scale))
        p.addLine(to: CGPoint(x: ox + 13.5 * scale, y: oy + 5.5 * scale))
        p.addLine(to: CGPoint(x: ox + 10.5 * scale, y: oy + 5.5 * scale))
        return p
    }
}

/// Smooth `0.68s` linear refresh button that always completes its current full `360°` turn cleanly
/// and reads live `@ObservedObject` state (never freezing stale struct `Bool` snapshots inside `Task`).
private struct MagpieRefreshButton: View {
    @ObservedObject var viewModel: MiFiViewModel
    @Environment(\.magpieTheme) private var theme

    private let turnDuration: Double = 0.68

    @State private var isHovered: Bool = false
    @State private var spinTurns: Int = 0
    @State private var isSpinLoopActive: Bool = false
    @State private var activeManualRefreshes: Int = 0
    @State private var spinGeneration: UInt64 = 0
    @State private var spinTask: Task<Void, Never>?

    var body: some View {
        Button {
            triggerSpinAndRefresh(runAction: true)
        } label: {
            MagpieRefreshIconShape()
                .stroke(
                    isHovered ? theme.text : theme.muted,
                    style: StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round)
                )
                .frame(width: 14, height: 14)
                .rotationEffect(.degrees(Double(spinTurns) * 360.0))
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isHovered ? theme.hover : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .onAppear {
            if viewModel.isConnecting && viewModel.isPopoverOpen {
                triggerSpinAndRefresh(runAction: false)
            }
        }
        .onChange(of: viewModel.isConnecting) { connecting in
            if connecting && viewModel.isPopoverOpen {
                triggerSpinAndRefresh(runAction: false)
            }
        }
        .onChange(of: viewModel.isPopoverOpen) { isOpen in
            if !isOpen {
                isHovered = false
                spinGeneration &+= 1
                spinTask?.cancel()
                spinTask = nil
                isSpinLoopActive = false
                activeManualRefreshes = 0
            } else if viewModel.isConnecting {
                triggerSpinAndRefresh(runAction: false)
            }
        }
        .onDisappear {
            spinGeneration &+= 1
            spinTask?.cancel()
            spinTask = nil
            isSpinLoopActive = false
            activeManualRefreshes = 0
        }
        .help("立即刷新")
        .accessibilityLabel("立即刷新")
    }

    private func triggerSpinAndRefresh(runAction: Bool) {
        let vm = viewModel
        if !isSpinLoopActive {
            isSpinLoopActive = true
            spinGeneration &+= 1
            let loopGen = spinGeneration

            spinTask = Task { @MainActor in
                let stepNs = UInt64(turnDuration * 1_000_000_000)
                repeat {
                    withAnimation(.linear(duration: turnDuration)) {
                        spinTurns += 1
                    }
                    try? await Task.sleep(nanoseconds: stepNs)
                } while !Task.isCancelled
                    && spinGeneration == loopGen
                    && (activeManualRefreshes > 0 || vm.isConnecting)
                    && vm.isPopoverOpen

                if spinGeneration == loopGen {
                    isSpinLoopActive = false
                    spinTask = nil
                }
            }
        }
        if runAction {
            let refreshGen = spinGeneration
            activeManualRefreshes += 1
            Task { @MainActor in
                defer {
                    if spinGeneration == refreshGen {
                        activeManualRefreshes = max(0, activeManualRefreshes - 1)
                    }
                }
                await vm.refreshNow()
            }
        }
    }
}

private struct HeaderIconButton: View {
    @Environment(\.magpieTheme) private var theme
    let systemName: String
    let tooltip: String
    var isPopoverOpen: Bool = true
    var showsBadgeDot: Bool = false
    let action: () -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(isHovered ? theme.text : theme.muted)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isHovered ? theme.hover : Color.clear)
                )
                .overlay(alignment: .topTrailing) {
                    if showsBadgeDot {
                        Circle()
                            .fill(theme.accent)
                            .frame(width: 6.5, height: 6.5)
                            .overlay(
                                Circle()
                                    .stroke(isHovered ? theme.hover : theme.canvas, lineWidth: 1.5)
                            )
                            .offset(x: -4, y: 4)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .onChange(of: isPopoverOpen) { isOpen in
            if !isOpen {
                isHovered = false
            }
        }
        .help(tooltip)
        .accessibilityLabel(tooltip)
    }
}
