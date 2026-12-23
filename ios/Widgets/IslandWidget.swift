import ActivityKit
import SwiftUI
import WidgetKit

struct IslandWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PulseAttributes.self) { context in
            let s = context.state
            let paused = context.isStale || s.paused
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(context.attributes.device, systemImage: "wifi").font(.headline)
                    Spacer()
                    Text(s.title).font(.caption.bold())
                }
                Rates(state: s, paused: paused)
                HStack {
                    Text(paused ? "上次采样" : "更新于")
                    Text(s.sampled, style: .time)
                    Spacer()
                    Text("RSRP  \(s.level)")
                }.font(.caption).foregroundStyle(.secondary)
            }
            .padding(16).crystal(28, tinted: true)
            .activityBackgroundTint(.clear)
            .widgetURL(URL(string: "mifibar://home"))
        } dynamicIsland: { context in
            let s = context.state
            let paused = context.isStale || s.paused
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(s.network, systemImage: "wifi").foregroundStyle(.mint).font(.caption.bold())
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(s.level).font(.caption.monospacedDigit())
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        Rates(state: s, paused: paused).padding(10).crystal(18)
                        HStack {
                            Text("MiFiBar")
                            Spacer()
                            Text(s.band)
                            Text(s.sampled, style: .time)
                        }.foregroundStyle(.secondary).font(.caption2)
                    }
                }
            } compactLeading: {
                Image(systemName: paused ? "pause.circle" : "wifi").foregroundStyle(.mint)
            } compactTrailing: {
                if paused { Text("暂停").font(.caption2) }
                else { Text("↓" + rate(s.down)).font(.caption2.bold()).monospacedDigit().minimumScaleFactor(0.6) }
            } minimal: {
                Image(systemName: paused ? "pause.circle" : "wifi").foregroundStyle(.mint)
            }
            .keylineTint(.mint)
            .widgetURL(URL(string: "mifibar://home"))
        }
    }
}

private struct Rates: View {
    let state: Pulse
    let paused: Bool
    var body: some View {
        if paused {
            Label("采样已暂停，轻点返回刷新", systemImage: "pause.circle")
                .font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack {
                Label(rate(state.down), systemImage: "arrow.down").foregroundStyle(.mint)
                Spacer()
                Label(rate(state.up), systemImage: "arrow.up").foregroundStyle(.orange)
                Spacer()
                Text("Mbps").font(.caption)
            }.font(.title3.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
        }
    }
}
