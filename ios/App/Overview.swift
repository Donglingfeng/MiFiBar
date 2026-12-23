import Charts
import SwiftUI

struct Overview: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if let s = m.info {
            let signalColor: Color = !s.isConnected ? .critical : (s.rsrpGrade?.tintColor ?? .secondary)
            let signalAlert = !s.isConnected || s.rsrpGrade == .poor
            let statusText = [s.networkBadge, s.rsrpGrade.map { "信号" + $0.rawValue }]
                .compactMap { $0 }.joined(separator: " · ")

            Section {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .center, spacing: 14) {
                        if let assetName = deviceImageName(for: s) {
                            Image(assetName)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 74, height: 59)
                                .shadow(color: Color.black.opacity(0.14), radius: 5, x: 0, y: 2)
                                .accessibilityHidden(true)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .center, spacing: 6) {
                                Text(s.deviceDisplayName)
                                    .font(.title3.bold())
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                Spacer(minLength: 4)
                                HStack(spacing: 4) {
                                    Image(systemName: "cellularbars")
                                        .foregroundStyle(signalColor)
                                    Text(statusText)
                                        .foregroundStyle(signalAlert ? signalColor : Color.primary)
                                }
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(
                                    signalAlert ? Color.critical.opacity(0.12) : Color(uiColor: .tertiarySystemFill),
                                    in: Capsule()
                                )
                                .accessibilityElement(children: .combine)
                            }
                            Text([s.carrierName, s.primaryBand ?? "", s.pppStatusText]
                                .filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                    }
                    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
                    layout {
                        speed("下载", "arrow.down", s.downloadMbps, .downlink)
                        speed("上传", "arrow.up", s.uploadMbps, .uplink)
                    }
                    SpeedPlot(points: m.samples)
                }
                .padding(.vertical, 8)
            }
            if let t = m.traffic {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(t.cycleUsedLabel).font(.headline)
                            Spacer()
                            Button {
                                m.page = .radio
                            } label: {
                                HStack(spacing: 4) {
                                    Text(t.cardLabel)
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.semibold))
                                }
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        HStack(alignment: .firstTextBaseline) {
                            Text(usageText(t.usedGB)).font(.title2.bold()).monospacedDigit()
                            if t.quotaGB > 0 {
                                Text("/ \(usageText(t.quotaGB))").font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        if t.quotaGB > 0 {
                            ProgressView(value: min(1, max(0, t.progressFraction)))
                                .tint(t.isOverQuota ? .critical : .downlink)
                        }
                        HStack {
                            Text("今日 \(usageText(t.dailyUsedGB))").foregroundStyle(.secondary).monospacedDigit()
                            Spacer()
                            if t.quotaGB > 0 {
                                Text(t.isOverQuota ? "超出 \(usageText(t.usedGB - t.quotaGB))" : "剩余 \(usageText(t.remainingGB))")
                                    .foregroundStyle(t.isOverQuota ? Color.critical : Color.primary)
                                    .fontWeight(.semibold)
                                    .monospacedDigit()
                            } else {
                                Button("设置套餐") { m.page = .settings }.buttonStyle(.borderless)
                            }
                        }.font(.subheadline)
                        if t.hasPossibleGap {
                            Text("离线期间可能漏记，请以运营商账单为准。").font(.footnote).foregroundStyle(Color.caution)
                        }
                    }.padding(.vertical, 6)
                }
            }
            Section {
                if let temperature = s.cpuTempC {
                    LabeledContent("CPU 温度", value: "\(temperature) °C").monospacedDigit()
                }
                if let battery = s.batteryPercent {
                    LabeledContent("电池", value: "\(battery)%" + (s.isBatteryCharging ? " · 充电中" : "")).monospacedDigit()
                }
                DisclosureGroup("设备信息") {
                    LabeledContent("网关", value: m.ip).monospacedDigit()
                    LabeledContent("固件", value: s.firmwareVersion)
                    LabeledContent("管理权限", value: m.writable ? "可管理" : "只读")
                    NavigationLink {
                        DeviceDetailInfoView()
                    } label: {
                        Label("更多硬件与基站详情 (IMEI / IP)", systemImage: "info.circle")
                    }
                }
            }
        }
    }

    private func speed(_ title: String, _ icon: String, _ value: Double?, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) { Image(systemName: icon); Text(title) }
                .font(.subheadline.weight(.semibold)).foregroundStyle(color)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(rate(value)).font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .monospacedDigit().minimumScaleFactor(0.6)
                Text("Mbps").font(.caption).foregroundStyle(.secondary)
            }.lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func deviceImageName(for s: OverviewSnapshot) -> String? {
        let joined = "\(s.modelName) \(s.deviceDisplayName)".lowercased()
        if joined.contains("mu3353") || joined.contains("f50") {
            return "device-f50pro"
        }
        return nil
    }
}

private struct SpeedPlot: View {
    let points: [Sample]

    var body: some View {
        if let first = points.first, let last = points.last, points.count > 1 {
            VStack(spacing: 5) {
                Chart(points) { point in
                    AreaMark(x: .value("时间", point.time), y: .value("下载", point.down))
                        .foregroundStyle(LinearGradient(colors: [Color.downlink.opacity(0.14), .clear],
                                                        startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("时间", point.time), y: .value("下载", point.down),
                             series: .value("方向", "下载"))
                        .foregroundStyle(Color.downlink)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    LineMark(x: .value("时间", point.time), y: .value("上传", point.up),
                             series: .value("方向", "上传"))
                        .foregroundStyle(Color.uplink)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: [5, 3.5]))
                }
                .chartXAxis(.hidden)
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) {
                        AxisGridLine(stroke: StrokeStyle(dash: [3, 3]))
                        AxisValueLabel()
                    }
                }
                .frame(height: 88)
                HStack {
                    Text(first.time, format: .dateTime.hour().minute().second())
                    Spacer()
                    Text(last.time, format: .dateTime.hour().minute().second())
                }.font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
        } else {
            Text(points.isEmpty ? "暂无速率数据" : "正在采样…")
                .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 106)
        }
    }
}
