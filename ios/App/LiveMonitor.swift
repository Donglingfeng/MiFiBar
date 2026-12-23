import ActivityKit
import SwiftUI
import WidgetKit

@MainActor
final class LiveMonitor: ObservableObject {
    @Published private(set) var running = false
    private var live: Activity<PulseAttributes>?
    private var pending: Task<Void, Never>?
    private var lastReload = Date.distantPast
    private var lastUpdate = Date.distantPast

    init() { restore() }

    func restore() {
        live = Activity<PulseAttributes>.activities.first {
            $0.activityState == .active || $0.activityState == .stale
        }
        running = live != nil
        lastUpdate = .distantPast
    }

    func start(_ model: Dashboard) {
        guard let info = model.info, let time = model.updated, model.failure == nil else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            model.notice = "请在 iPhone 设置中为 MiFiBar 开启实时活动。"
            return
        }
        restore()
        guard live == nil else { return }
        do {
            let state = Pulse(info, usedGB: model.traffic?.usedGB, prefs: IslandDisplayPrefs.load(), at: time)
            live = try Activity<PulseAttributes>.request(
                attributes: PulseAttributes(device: info.deviceDisplayName),
                content: ActivityContent(state: state, staleDate: time.addingTimeInterval(30)),
                pushType: nil)
            running = true
        } catch { model.notice = error.localizedDescription }
    }

    func publish(_ model: Dashboard, force: Bool = false) {
        guard let info = model.info, let time = model.updated, model.failure == nil else { return }
        if time.timeIntervalSince(lastReload) > 900 {
            WidgetCenter.shared.reloadTimelines(ofKind: "MiFiBar.Status")
            lastReload = time
        }
        guard let live else { return }
        guard live.activityState == .active || live.activityState == .stale else { restore(); return }
        if live.attributes.device != info.deviceDisplayName { stop(); return }
        if !force {
            guard time.timeIntervalSince(lastUpdate) >= 5 else { return }
        }
        lastUpdate = time
        send(Pulse(info, usedGB: model.traffic?.usedGB, prefs: IslandDisplayPrefs.load(), at: time), to: live)
    }

    func applyPreferences(_ model: Dashboard) {
        guard let live else { return }
        if model.info != nil && model.updated != nil && model.failure == nil {
            publish(model, force: true)
            return
        }
        var state = live.content.state
        state.prefs = IslandDisplayPrefs.load()
        send(state, to: live)
    }

    func pause() {
        guard let live else { return }
        var state = live.content.state
        state.paused = true
        state.prefs = IslandDisplayPrefs.load()
        lastUpdate = .distantPast
        send(state, to: live)
    }

    private func send(_ state: Pulse, to activity: Activity<PulseAttributes>) {
        pending?.cancel()
        pending = Task {
            guard !Task.isCancelled else { return }
            await activity.update(ActivityContent(state: state, staleDate: state.sampled.addingTimeInterval(30)))
        }
    }

    func stop() {
        pending?.cancel()
        let previous = live
        live = nil
        running = false
        Task { await previous?.end(nil, dismissalPolicy: .immediate) }
    }
}

struct LiveSwitch: View {
    @EnvironmentObject private var live: LiveMonitor
    @EnvironmentObject private var model: Dashboard
    @AppStorage("island.leading") private var leadingRaw = IslandLeadingOption.network.rawValue
    @AppStorage("island.trailing") private var trailingRaw = IslandTrailingOption.auto.rawValue
    @AppStorage("island.showSpeed") private var showSpeed = true
    @AppStorage("island.showSignal") private var showSignal = true
    @AppStorage("island.showThermal") private var showThermal = true
    @AppStorage("island.showUsage") private var showUsage = true
    @AppStorage("bgRefreshEnabled") private var bgRefreshEnabled = true

    var body: some View {
        Toggle(isOn: Binding(
            get: { live.running },
            set: { enabled in
                if enabled { live.start(model) } else { live.stop() }
            }
        )) {
            Label("实时活动", systemImage: "waveform")
        }
        .disabled(!live.running && (model.failure != nil || model.info == nil))

        Toggle(isOn: $bgRefreshEnabled) {
            Label("后台定时刷新", systemImage: "arrow.triangle.2.circlepath")
        }
        .onChange(of: bgRefreshEnabled) { _, enabled in
            if enabled {
                MiFiBarApp.scheduleBackgroundRefresh()
            } else {
                MiFiBarApp.cancelBackgroundRefresh()
            }
        }

        Picker("灵动岛左侧", selection: $leadingRaw) {
            ForEach(IslandLeadingOption.allCases) { item in
                Text(item.title).tag(item.rawValue)
            }
        }
        .onChange(of: leadingRaw) { _, _ in live.applyPreferences(model) }

        Picker("灵动岛右侧", selection: $trailingRaw) {
            ForEach(IslandTrailingOption.allCases) { item in
                Text(item.title).tag(item.rawValue)
            }
        }
        .onChange(of: trailingRaw) { _, _ in live.applyPreferences(model) }

        DisclosureGroup("展开与锁屏显示项") {
            Toggle("上下行速率", isOn: $showSpeed)
                .onChange(of: showSpeed) { _, _ in live.applyPreferences(model) }
            Toggle("信号强度 (RSRP)", isOn: $showSignal)
                .onChange(of: showSignal) { _, _ in live.applyPreferences(model) }
            Toggle("温度与电量", isOn: $showThermal)
                .onChange(of: showThermal) { _, _ in live.applyPreferences(model) }
            Toggle("已用流量", isOn: $showUsage)
                .onChange(of: showUsage) { _, _ in live.applyPreferences(model) }
        }
    }
}
