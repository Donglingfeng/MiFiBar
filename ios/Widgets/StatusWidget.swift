import AppIntents
import SwiftUI
import WidgetKit

@main
struct MiFiWidgets: WidgetBundle {
    var body: some Widget {
        StatusWidget()
        IslandWidget()
    }
}

struct GatewayIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "随身 Wi-Fi"
    static var description = IntentDescription("填写随身 Wi-Fi 的局域网地址。只读取免登录状态。")
    @Parameter(title: "网关 IPv4", default: "192.168.0.1")
    var gateway: String
}

struct StatusEntry: TimelineEntry {
    let date: Date
    let pulse: Pulse?
    let note: String
}

struct StatusProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> StatusEntry {
        StatusEntry(date: Date(), pulse: nil, note: "等待连接")
    }

    func snapshot(for configuration: GatewayIntent, in context: Context) async -> StatusEntry {
        if context.isPreview { return StatusEntry(date: Date(), pulse: nil, note: "速率、信号与流量") }
        return await read(configuration)
    }

    func timeline(for configuration: GatewayIntent, in context: Context) async -> Timeline<StatusEntry> {
        let entry = await read(configuration)
        let next = entry.date.addingTimeInterval(900)
        var entries = [entry]
        if entry.pulse != nil {
            entries.append(StatusEntry(date: entry.date.addingTimeInterval(3600), pulse: nil, note: "数据已过期，轻点打开"))
        }
        return Timeline(entries: entries, policy: .after(next))
    }

    private func read(_ config: GatewayIntent) async -> StatusEntry {
        let host = config.gateway.trimmingCharacters(in: .whitespacesAndNewlines)
        guard GatewayIPValidator.isValidRFC1918(host) else {
            return StatusEntry(date: Date(), pulse: nil, note: "长按编辑网关地址")
        }
        do {
            let reader = RouterClient(credentials: InMemoryCredentialStore())
            let result = try await reader.fetchOverview(ip: host, allowSessionAuth: false)
            let s = result.snapshot
            guard !s.isLockedAwaitingReadPassword else {
                return StatusEntry(date: Date(), pulse: nil, note: "请在 App 内登录查看")
            }
            let time = Date()
            return StatusEntry(date: time, pulse: Pulse(s, at: time), note: s.deviceDisplayName)
        } catch {
            return StatusEntry(date: Date(), pulse: nil, note: "未连接，轻点检查")
        }
    }
}

struct StatusWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "MiFiBar.Status", intent: GatewayIntent.self, provider: StatusProvider()) { entry in
            StatusView(entry: entry)
                .containerBackground(for: .widget) {
                    LinearGradient(colors: [.teal.opacity(0.32), .cyan.opacity(0.08), .indigo.opacity(0.22)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
                .widgetURL(URL(string: "mifibar://home"))
        }
        .configurationDisplayName("MiFiBar · 网络快照")
        .description("查看最近一次下载、上传和信号采样。长按编辑网关。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

private struct StatusView: View {
    let entry: StatusEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var rendering
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "antenna.radiowaves.left.and.right").widgetAccentable()
                Text(entry.pulse?.title ?? "MiFiBar").font(.subheadline.bold())
                Spacer(minLength: 0)
                if family != .systemSmall && entry.pulse != nil { Text(entry.note).font(.caption) }
            }
            Spacer(minLength: 0)
            if let s = entry.pulse {
                HStack(spacing: 8) {
                    gauge("arrow.down", rate(s.down), .teal)
                    gauge("arrow.up", rate(s.up), .orange)
                    if family != .systemSmall {
                        gauge("cellularbars", s.level, .indigo)
                    }
                }
                .modifier(GaugeSurface(enabled: rendering == .fullColor))
                if family == .systemLarge {
                    Spacer(minLength: 4)
                    VStack(spacing: 12) {
                        LabeledContent("信噪比", value: s.quality)
                        LabeledContent("设备流量计数", value: s.usage)
                        LabeledContent("设备温度", value: s.temperature.map { "\($0) °C" } ?? "—")
                    }.font(.subheadline).padding(14).crystal(18)
                }
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    Text("Mbps ·")
                    Text(entry.date, style: .time)
                    if family == .systemMedium {
                        Spacer()
                        Text("设备 \(s.usage)")
                    }
                }.font(.caption2).foregroundStyle(.secondary)
            } else {
                Image(systemName: "wifi.slash").font(.title2)
                Text(entry.note).font(.caption).lineLimit(2)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.68)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func gauge(_ icon: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: icon).font(.caption.bold())
                .foregroundStyle(rendering == .fullColor ? color : Color.primary).widgetAccentable()
            Text(value).font(.system(.title3, design: .rounded).bold()).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct GaugeSurface: ViewModifier {
    let enabled: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.padding(8).crystal(16, tinted: true) }
        else { content }
    }
}
