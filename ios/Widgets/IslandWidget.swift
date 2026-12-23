import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

struct RefreshLiveActivityIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "刷新实时活动"
    static var description = IntentDescription("重新读取随身 Wi-Fi 状态并刷新灵动岛与锁屏实时活动。")

    func perform() async throws -> some IntentResult {
        _ = await SharedTelemetryRefresher.refresh(
            allowSavedAuth: SharedAppGroup.autoLoginEnabled,
            updateLiveActivities: true,
            reloadWidgets: true
        )
        return .result()
    }
}

struct IslandWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PulseAttributes.self) { context in
            ActivitySummary(device: context.attributes.device, state: context.state,
                            stale: context.isStale)
                .padding(16)
                .widgetURL(URL(string: "mifibar://home"))
        } dynamicIsland: { context in
            let s = context.state
            let paused = context.isStale || s.paused
            let leadingText = s.compactLeadingText(device: context.attributes.device)
            let trailingText = s.compactTrailingText(paused: paused)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 5) {
                        Image(systemName: "wifi")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(paused ? Color.secondary : WidgetPalette.downlink)
                        Text(context.attributes.device)
                            .font(.subheadline.bold())
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.leading, 8)
                    .padding(.top, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(s.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(paused ? Color.secondary : WidgetPalette.downlink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.trailing, 8)
                        .padding(.top, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    ActivityDetails(state: s, paused: paused, inIsland: true)
                        .padding(.horizontal, 10)
                        .padding(.top, 4)
                        .padding(.bottom, 4)
                }
            } compactLeading: {
                HStack(spacing: 3) {
                    Image(systemName: s.prefs.leading == .iconOnly ? "wifi" : "cellularbars")
                        .font(.caption2)
                        .foregroundStyle(paused ? Color.secondary : WidgetPalette.downlink)
                    if let leadingText {
                        Text(leadingText)
                            .font(.caption2.bold())
                            .monospacedDigit()
                            .foregroundStyle(paused ? Color.primary : WidgetPalette.downlink)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            } compactTrailing: {
                Text(trailingText)
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(paused ? Color.secondary : WidgetPalette.downlink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            } minimal: {
                Image(systemName: "wifi")
                    .foregroundStyle(paused ? Color.secondary : WidgetPalette.downlink)
            }
            .keylineTint(paused ? Color.gray : WidgetPalette.downlink)
            .widgetURL(URL(string: "mifibar://home"))
        }
    }
}

struct ActivitySummary: View {
    let device: String
    let state: Pulse
    let stale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(device, systemImage: "wifi").font(.headline)
                Spacer()
                Text(state.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }.lineLimit(1).minimumScaleFactor(0.75)
            ActivityDetails(state: state, paused: state.paused || stale, inIsland: false)
        }
    }
}

private struct ActivityDetails: View {
    let state: Pulse
    let paused: Bool
    let inIsland: Bool

    var body: some View {
        let p = state.prefs
        VStack(spacing: 8) {
            if p.showSpeed {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    speedPair(
                        icon: "arrow.down",
                        value: rate(state.down),
                        color: paused ? Color.secondary : WidgetPalette.downlink
                    )
                    Spacer(minLength: 8)
                    speedPair(
                        icon: "arrow.up",
                        value: rate(state.up),
                        color: paused ? Color.secondary : WidgetPalette.uplink
                    )
                }
            }

            if p.showSignal || p.showThermal || p.showUsage {
                HStack(spacing: 0) {
                    if p.showSignal, state.rsrp != nil {
                        metricItem(icon: "cellularbars", text: state.level, color: WidgetPalette.signalColor(for: state.rsrp))
                    }
                    if p.showThermal, let temp = state.temperature {
                        if p.showSignal && state.rsrp != nil { Spacer(minLength: 6) }
                        metricItem(icon: "thermometer.medium", text: "\(temp)°C", color: .secondary)
                    }
                    if p.showThermal, let battery = state.battery {
                        Spacer(minLength: 6)
                        metricItem(icon: "battery.100", text: "\(battery)%", color: .secondary)
                    }
                    if p.showUsage, state.effectiveUsedGB != nil {
                        if (p.showSignal && state.rsrp != nil) || (p.showThermal && (state.temperature != nil || state.battery != nil)) {
                            Spacer(minLength: 6)
                        }
                        metricItem(icon: "chart.bar.fill", text: state.usage, color: .secondary)
                    }
                }
                .padding(.horizontal, inIsland ? 10 : 0)
                .padding(.vertical, inIsland ? 6 : 2)
                .background(
                    inIsland ? Color.white.opacity(0.08) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
            }

            HStack(spacing: 4) {
                Text(paused ? "快照于" : "更新于")
                Text(state.sampled, style: .time)
                Spacer(minLength: 4)
                Button(intent: RefreshLiveActivityIntent()) {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.clockwise")
                        Text("刷新")
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(WidgetPalette.downlink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        inIsland ? Color.white.opacity(0.12) : Color(uiColor: .tertiarySystemFill),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
            }
            .foregroundStyle(.secondary)
            .font(.caption2)
            .monospacedDigit()
            .padding(.horizontal, inIsland ? 4 : 0)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
    }

    private func speedPair(icon: String, value: String, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: icon)
                .font(.caption.bold())
                .foregroundStyle(color)
            Text(value)
                .font(.system(.title3, design: .rounded, weight: .bold))
                .foregroundStyle(paused ? Color.secondary : Color.primary)
                .monospacedDigit()
            Text("Mbps")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func metricItem(icon: String, text: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption2)
                .foregroundStyle(color)
            Text(text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.primary)
                .monospacedDigit()
        }
    }
}
