import SwiftUI

struct Radio: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var target: SimCardOption?
    @State private var showingLoginPrompt = false

    var body: some View {
        if let s = m.info {
            let scheme = s.simSlotScheme
            let supportedSet = Set(s.supportedCards)
            let physicalCards = [SimCardOption.sim1, .sim2].filter { supportedSet.contains($0) }
            let esimCards: [SimCardOption] = (scheme == .dualSlot01 || scheme == .singlePhysical)
                ? []
                : [SimCardOption.esimCM, .esimCT, .esimCU].filter { supportedSet.contains($0) }
            let primaryGroupTitle: String = {
                switch scheme {
                case .dualSlot01: return "可用卡槽"
                case .v50SinglePhysicalAndEsim: return "外置 SIM 卡槽"
                case .f50ProDualPhysicalAndEsim, .singlePhysical: return "实体 SIM 卡槽"
                }
            }()
            let canSwitch = m.writable && s.supportedCards.count > 1 && m.switchingSim == nil
            let signalColor: Color = !s.isConnected ? .critical : (s.rsrpGrade?.tintColor ?? .secondary)
            let signalAlert = !s.isConnected || s.rsrpGrade == .poor

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 8) {
                        Text(s.carrierName)
                            .font(.title3.bold())
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        HStack(spacing: 5) {
                            Image(systemName: "cellularbars")
                                .foregroundStyle(signalColor)
                            Text(s.topPillText)
                                .foregroundStyle(signalAlert ? signalColor : Color.primary)
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            signalAlert ? Color.critical.opacity(0.12) : Color(uiColor: .tertiarySystemFill),
                            in: Capsule()
                        )
                        .accessibilityElement(children: .combine)
                    }

                    HStack(spacing: 6) {
                        Circle()
                            .fill(s.isConnected ? Color.signalGood : Color.critical)
                            .frame(width: 7, height: 7)
                            .accessibilityHidden(true)
                        Text(s.pppStatusText)
                            .font(.subheadline)
                            .foregroundStyle(s.isConnected ? Color.primary : Color.critical)
                        if let active = s.activeSim {
                            Text("·")
                                .foregroundStyle(.tertiary)
                            Text(active.shortTitle(for: scheme))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            Section {
                VStack(alignment: .leading, spacing: 14) {
                    if let switching = m.switchingSim {
                        switchingBanner(target: switching, scheme: scheme)
                    }

                    if !physicalCards.isEmpty {
                        simGroup(
                            title: primaryGroupTitle,
                            cards: physicalCards,
                            snapshot: s,
                            canSwitch: canSwitch
                        )
                    }

                    if !esimCards.isEmpty {
                        simGroup(
                            title: esimCards.count >= 3 ? "内置官方三网 eSIM" : "内置官方流量 eSIM",
                            cards: esimCards,
                            snapshot: s,
                            canSwitch: canSwitch
                        )
                    }

                    if s.isDualSimSmartSwitchOn {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Color.downlink)
                                .padding(.top, 1)
                            Text("设备后台已开启「智能切卡」，无信号或未激活时可能自动切回另一张卡。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    if !m.writable && s.supportedCards.count > 1 {
                        HStack {
                            AccessHint()
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
                .padding(.top, 4)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                .listRowBackground(Color.clear)
            } header: {
                Text(s.supportedCards.count > 1 ? "SIM 卡切换" : "SIM 卡")
            }
            .alert("切换至 \(target?.fullTitle(for: scheme) ?? "")？",
                   isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } }),
                   presenting: target) { sim in
                Button("确认切换") {
                    Task { await m.switchSim(to: sim) }
                }
                Button("取消", role: .cancel) {}
            } message: { sim in
                if sim.isBuiltInESIM(for: scheme) {
                    Text("将切换至\(sim.fullTitle(for: scheme))。网络连接会中断约 15–30 秒，请保持 App 在前台运行。内置 eSIM 仅支持流量，无法收发短信。")
                } else {
                    Text("将切换至\(sim.fullTitle(for: scheme))。网络连接会中断约 15–30 秒，完成后将自动重连，请保持 App 在前台运行。")
                }
            }
            .alert("需要管理权限", isPresented: $showingLoginPrompt) {
                Button("前往设置登录") { m.page = .settings }
                Button("取消", role: .cancel) {}
            } message: {
                Text("当前为只读模式，在设置中输入管理密码登录后即可切换 SIM 卡。")
            }

            Section("无线信号") {
                signal("信号强度 · RSRP", s.rsrp, "dBm", s.rsrpGrade)
                signal("信噪比 · SINR", s.sinr, "dB", s.sinrGrade)
                signal("信号质量 · RSRQ", s.rsrq, "dB", s.rsrqGrade)
                DisclosureGroup("更多参数") {
                    LabeledContent("频段", value: s.bandSummary)
                    LabeledContent("PCI", value: s.pciText)
                    LabeledContent("调制方式", value: s.modulationSummary)
                }
            }

            Section("高级蜂窝控制") {
                NavigationLink {
                    MobileNetworkSettingsView()
                } label: {
                    LabeledContent {
                        Text(s.isDualSimSmartSwitchOn ? "智能切卡已开" : s.networkBadge)
                            .foregroundStyle(.secondary)
                    } label: {
                        Label("移动网络与智能切卡", systemImage: "antenna.radiowaves.left.and.right")
                    }
                }
                NavigationLink {
                    BandLockSettingsView()
                } label: {
                    LabeledContent {
                        Text(s.primaryBand ?? "自动").foregroundStyle(.secondary)
                    } label: {
                        Label("5G / 4G 锁频段", systemImage: "slider.horizontal.3")
                    }
                }
                NavigationLink {
                    CellLockView()
                } label: {
                    LabeledContent {
                        Text(s.pciText).foregroundStyle(.secondary)
                    } label: {
                        Label("锁小区 (PCI / 频点)", systemImage: "scope")
                    }
                }
                NavigationLink {
                    ApnSettingsView()
                } label: {
                    Label("APN 接入点管理", systemImage: "point.3.connected.trianglepath.dotted")
                }
                NavigationLink {
                    NetworkScanView()
                } label: {
                    Label("手动搜网与选网", systemImage: "magnifyingglass.circle")
                }
                if s.activeSim?.isBuiltInESIM(for: scheme) != true {
                    NavigationLink {
                        PinManagementView()
                    } label: {
                        Label("SIM PIN 码管理", systemImage: "key.radiowaves.forward")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func simGroup(
        title: String,
        cards: [SimCardOption],
        snapshot s: OverviewSnapshot,
        canSwitch: Bool
    ) -> some View {
        let singleColumn = typeSize.isAccessibilitySize || cards.count == 1
        let columns = singleColumn
            ? [GridItem(.flexible(), spacing: 10)]
            : [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(cards) { sim in
                    SimSlotCard(
                        sim: sim,
                        snapshot: s,
                        traffic: m.trafficSummary(for: sim),
                        isActive: sim == s.activeSim,
                        isSwitchingTarget: m.switchingSim == sim,
                        isSwitchable: canSwitch && sim != s.activeSim,
                        isReadOnlyBlocked: !m.writable && s.writeSupportTier == .verified && sim != s.activeSim,
                        isDisabled: m.busy
                    ) {
                        handleTap(sim: sim, snapshot: s)
                    }
                }
            }
        }
    }

    private func handleTap(sim: SimCardOption, snapshot s: OverviewSnapshot) {
        guard !m.busy, m.switchingSim == nil, sim != s.activeSim else { return }
        guard s.supportedCards.count > 1 else { return }
        if m.writable {
            target = sim
        } else if s.writeSupportTier == .verified {
            showingLoginPrompt = true
        }
    }

    private func switchingBanner(target: SimCardOption, scheme: SimSlotScheme) -> some View {
        HStack(spacing: 12) {
            ProgressView()
                .tint(Color.downlink)
            VStack(alignment: .leading, spacing: 3) {
                Text("正在切换至 \(target.shortTitle(for: scheme))…")
                    .font(.subheadline.weight(.semibold))
                Text("预计 15–30 秒，网络会短暂中断，请保持 App 在前台运行。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.downlink.opacity(0.08))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.downlink.opacity(0.35), lineWidth: 1)
        )
    }

    private func signal(_ label: String, _ value: Double?, _ unit: String, _ grade: SignalGrade?) -> some View {
        LabeledContent {
            HStack(spacing: 10) {
                Text(value.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) \(unit)" } ?? "—")
                    .monospacedDigit().foregroundStyle(.primary)
                if let grade {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(grade.tintColor)
                            .frame(width: 7, height: 7)
                            .accessibilityHidden(true)
                        Text(grade.rawValue)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(grade.tintColor)
                    }
                    .frame(minWidth: 42, alignment: .trailing)
                }
            }
        } label: { Text(label).font(.subheadline) }
    }
}

private struct SimSlotCard: View {
    let sim: SimCardOption
    let snapshot: OverviewSnapshot
    let traffic: SimTrafficSummary?
    let isActive: Bool
    let isSwitchingTarget: Bool
    let isSwitchable: Bool
    let isReadOnlyBlocked: Bool
    let isDisabled: Bool
    let action: () -> Void

    private var isEsim: Bool {
        sim.isBuiltInESIM(for: snapshot.simSlotScheme)
    }

    private var subtitle: String {
        if isSwitchingTarget {
            return "正在切换…"
        }
        if isActive {
            let carrier = snapshot.carrierName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !carrier.isEmpty && carrier != "未知运营商" {
                return "\(carrier) · \(snapshot.networkBadge)"
            }
            return snapshot.networkBadge
        }
        return isEsim ? "纯流量通道" : "支持收发短信"
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: isEsim ? (isActive ? "esim.fill" : "esim") : (isActive ? "simcard.fill" : "simcard"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isActive || isSwitchingTarget ? Color.downlink : .secondary)
                        .accessibilityHidden(true)

                    Spacer(minLength: 4)

                    if isSwitchingTarget {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(Color.downlink)
                    } else if isActive {
                        HStack(spacing: 3) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption)
                            Text("使用中")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(Color.downlink)
                    } else if isSwitchable {
                        Text("切换")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Color.downlink)
                    } else if isReadOnlyBlocked {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(sim.shortTitle(for: snapshot.simSlotScheme))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }

                if let t = traffic {
                    VStack(alignment: .leading, spacing: 4) {
                        if t.quotaGB > 0 {
                            Text("已用 \(usageText(t.usedGB)) / \(usageText(t.quotaGB))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(t.isOverQuota ? Color.critical : .secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            ProgressView(value: min(1, max(0, t.progressFraction)))
                                .tint(t.isOverQuota ? .critical : (isActive ? .downlink : .secondary))
                                .scaleEffect(y: 0.75, anchor: .center)
                        } else {
                            Text("\(t.cycleUsedLabel) \(usageText(t.usedGB))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 102, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(isActive || isSwitchingTarget ? Color.downlink.opacity(0.08) : Color.clear)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isActive || isSwitchingTarget
                            ? Color.downlink.opacity(0.75)
                            : Color(uiColor: .separator).opacity(0.35),
                        lineWidth: isActive || isSwitchingTarget ? 1.5 : 0.75
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled && !isActive)
        .opacity(isDisabled && !isActive && !isSwitchingTarget ? 0.55 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}
