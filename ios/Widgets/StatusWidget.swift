import AppIntents
import SwiftUI
import UIKit
import WidgetKit

enum WidgetPalette {
    static let downlink = Color(uiColor: .systemBlue)

    static let uplink = Color(uiColor: UIColor { traits in
        let highContrast = traits.accessibilityContrast == .high
        if traits.userInterfaceStyle == .dark {
            return highContrast
                ? UIColor(red: 0.84, green: 0.60, blue: 1.0, alpha: 1)
                : UIColor(red: 0.75, green: 0.45, blue: 1.0, alpha: 1)
        }
        return highContrast
            ? UIColor(red: 0.44, green: 0.15, blue: 0.72, alpha: 1)
            : UIColor(red: 0.56, green: 0.24, blue: 0.85, alpha: 1)
    })

    static let signalGood = Color(uiColor: UIColor { traits in
        let highContrast = traits.accessibilityContrast == .high
        if traits.userInterfaceStyle == .dark {
            return highContrast
                ? UIColor(red: 0.25, green: 0.88, blue: 0.42, alpha: 1)
                : .systemGreen
        }
        return highContrast
            ? UIColor(red: 0.08, green: 0.42, blue: 0.17, alpha: 1)
            : UIColor(red: 0.12, green: 0.54, blue: 0.24, alpha: 1)
    })

    static let caution = Color(uiColor: UIColor { traits in
        let highContrast = traits.accessibilityContrast == .high
        if traits.userInterfaceStyle == .dark {
            return highContrast
                ? UIColor(red: 1.0, green: 0.70, blue: 0.25, alpha: 1)
                : .systemOrange
        }
        return highContrast
            ? UIColor(red: 0.60, green: 0.26, blue: 0.0, alpha: 1)
            : UIColor(red: 0.76, green: 0.35, blue: 0.0, alpha: 1)
    })

    static let critical = Color(uiColor: UIColor { traits in
        let highContrast = traits.accessibilityContrast == .high
        if traits.userInterfaceStyle == .dark {
            return highContrast
                ? UIColor(red: 1.0, green: 0.41, blue: 0.38, alpha: 1)
                : .systemRed
        }
        return highContrast
            ? UIColor(red: 0.67, green: 0.07, blue: 0.09, alpha: 1)
            : UIColor(red: 0.82, green: 0.14, blue: 0.14, alpha: 1)
    })

    static func signalColor(for rsrp: Double?) -> Color {
        guard let rsrp else { return .secondary }
        switch TelemetryParser.gradeRsrp(rsrp) {
        case .excellent, .good: return signalGood
        case .fair: return caution
        case .poor: return critical
        }
    }
}

@main
struct MiFiWidgets: WidgetBundle {
    var body: some Widget {
        StatusWidget()
        IslandWidget()
    }
}

struct GatewayIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "随身 Wi-Fi"
    static var description = IntentDescription("填写随身 Wi-Fi 的局域网地址。支持免登录读取或同步 App 最近快照。")
    @Parameter(title: "网关 IPv4", default: "192.168.0.1")
    var gateway: String
}

struct RefreshStatusIntent: AppIntent {
    static var title: LocalizedStringResource = "刷新网络快照"
    static var description = IntentDescription("立即重新读取随身 Wi-Fi 最新状态并刷新小组件与灵动岛。")

    func perform() async throws -> some IntentResult {
        _ = await SharedTelemetryRefresher.refresh(
            allowSavedAuth: SharedAppGroup.autoLoginEnabled,
            updateLiveActivities: true,
            reloadWidgets: true
        )
        return .result()
    }
}

struct StatusEntry: TimelineEntry {
    let date: Date
    let pulse: Pulse?
    let note: String
    let fromCache: Bool
}

struct StatusProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> StatusEntry {
        StatusEntry.example
    }

    func snapshot(for configuration: GatewayIntent, in context: Context) async -> StatusEntry {
        if context.isPreview { return StatusEntry.example }
        return await read(configuration)
    }

    func timeline(for configuration: GatewayIntent, in context: Context) async -> Timeline<StatusEntry> {
        let entry = await read(configuration)
        let next = entry.date.addingTimeInterval(900)
        var entries = [entry]
        if entry.pulse != nil {
            entries.append(StatusEntry(date: entry.date.addingTimeInterval(3600), pulse: nil, note: "快照已过期，轻点刷新", fromCache: false))
        }
        return Timeline(entries: entries, policy: .after(next))
    }

    private func read(_ config: GatewayIntent) async -> StatusEntry {
        let outcome = await SharedTelemetryRefresher.refresh(
            gateway: config.gateway,
            allowSavedAuth: SharedAppGroup.autoLoginEnabled,
            updateLiveActivities: false,
            reloadWidgets: false
        )
        return StatusEntry(date: Date(), pulse: outcome.pulse, note: outcome.note, fromCache: outcome.fromCache)
    }
}

struct StatusWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "MiFiBar.Status", intent: GatewayIntent.self, provider: StatusProvider()) { entry in
            StatusView(entry: entry)
                .containerBackground(Color(uiColor: .systemBackground), for: .widget)
                .widgetURL(URL(string: "mifibar://home"))
        }
        .configurationDisplayName("MiFiBar · 网络快照")
        .description("查看下载、上传、信号与流量。需登录机型会自动同步 App 快照。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

extension StatusEntry {
    // Only used for the widget gallery and redacted placeholder.
    static var example: Self {
        let now = Date()
        return StatusEntry(date: now, pulse: Pulse(exampleAt: now), note: "F50 Pro", fromCache: false)
    }
}

struct StatusView: View {
    let entry: StatusEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var rendering

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: "antenna.radiowaves.left.and.right").widgetAccentable()
                Text(entry.pulse?.title ?? "MiFiBar").font(.subheadline.bold()).layoutPriority(1)
                Spacer(minLength: 2)
                if family != .systemSmall, entry.pulse != nil {
                    Text(entry.note).font(.caption).foregroundStyle(.secondary)
                }
                Button(intent: RefreshStatusIntent()) {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(WidgetPalette.downlink)
                        .frame(width: 22, height: 22)
                        .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("刷新")
            }.lineLimit(1).minimumScaleFactor(0.75)
            Spacer(minLength: 2)
            if let s = entry.pulse {
                if family == .systemSmall {
                    speedRow("arrow.down", rate(s.down), WidgetPalette.downlink)
                    speedRow("arrow.up", rate(s.up), WidgetPalette.uplink)
                    if s.rsrp != nil || s.effectiveUsedGB != nil {
                        HStack(spacing: 6) {
                            if s.rsrp != nil {
                                Text(s.level).foregroundStyle(WidgetPalette.signalColor(for: s.rsrp))
                            }
                            Spacer(minLength: 2)
                            if s.effectiveUsedGB != nil {
                                Text(s.usage).foregroundStyle(.secondary)
                            }
                        }
                        .font(.caption2.monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    }
                } else {
                    HStack(spacing: 6) {
                        gauge("下载", "arrow.down", rate(s.down), "Mbps", WidgetPalette.downlink)
                        gauge("上传", "arrow.up", rate(s.up), "Mbps", WidgetPalette.uplink)
                        gauge("信号", "cellularbars", s.rsrp.map { String(format: "%.0f", $0) } ?? "—", "dBm",
                              WidgetPalette.signalColor(for: s.rsrp))
                    }
                }
                if family == .systemLarge {
                    Spacer(minLength: 6)
                    Divider()
                    VStack(spacing: 10) {
                        LabeledContent("信噪比", value: s.quality)
                        LabeledContent("已用流量", value: s.usage)
                        LabeledContent("设备温度", value: s.temperature.map { "\($0) °C" } ?? "—")
                        if let battery = s.battery { LabeledContent("电池", value: "\(battery)%") }
                    }.font(.subheadline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 2)
                HStack(spacing: 3) {
                    Text(entry.fromCache ? "App 快照" : "采样")
                    Text(s.sampled, style: .time)
                    if family == .systemMedium, s.effectiveUsedGB != nil {
                        Spacer(minLength: 4)
                        Text("已用 \(s.usage)")
                    }
                }.font(.caption2).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            } else {
                if family != .systemSmall {
                    Image(systemName: "wifi.slash").font(.title2).foregroundStyle(.secondary)
                }
                Text(entry.note).font(.subheadline).lineLimit(3).minimumScaleFactor(0.8)
                    .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
                Spacer(minLength: 2)
                Text(entry.date, style: .time).font(.caption2).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func speedRow(_ icon: String, _ number: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.subheadline.bold())
                .foregroundStyle(rendering == .fullColor ? color : Color.primary)
            Text(number).font(.system(.title3, design: .rounded, weight: .bold)).monospacedDigit()
            Spacer(minLength: 0)
            Text("Mbps").font(.caption2).foregroundStyle(.secondary).fixedSize()
        }.lineLimit(1).minimumScaleFactor(0.65)
    }

    private func gauge(_ title: String, _ icon: String, _ number: String, _ unit: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 3) {
                Image(systemName: icon).foregroundStyle(rendering == .fullColor ? color : Color.primary)
                Text(title).foregroundStyle(.secondary)
            }.font(.caption.weight(.medium))
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(number).font(.system(.title3, design: .rounded, weight: .bold))
                    Text(unit).font(.caption2).foregroundStyle(.secondary)
                }.fixedSize()
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(number).font(.headline)
                    Text(unit).font(.caption2).foregroundStyle(.secondary)
                }.minimumScaleFactor(0.7)
            }.monospacedDigit()
        }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
    }
}
