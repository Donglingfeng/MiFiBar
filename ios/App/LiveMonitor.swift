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
            let state = Pulse(info, at: time)
            live = try Activity<PulseAttributes>.request(
                attributes: PulseAttributes(device: info.deviceDisplayName),
                content: ActivityContent(state: state, staleDate: time.addingTimeInterval(15)),
                pushType: nil)
            running = true
        } catch { model.notice = error.localizedDescription }
    }

    func publish(_ model: Dashboard) {
        guard let info = model.info, let time = model.updated, model.failure == nil else { return }
        if time.timeIntervalSince(lastReload) > 900 {
            WidgetCenter.shared.reloadTimelines(ofKind: "MiFiBar.Status")
            lastReload = time
        }
        guard let live else { return }
        guard live.activityState == .active || live.activityState == .stale else { restore(); return }
        if live.attributes.device != info.deviceDisplayName { stop(); return }
        guard time.timeIntervalSince(lastUpdate) >= 5 else { return }
        lastUpdate = time
        send(Pulse(info, at: time), to: live)
    }

    func pause() {
        guard let live else { return }
        var state = live.content.state
        state.paused = true
        lastUpdate = .distantPast
        send(state, to: live)
    }

    private func send(_ state: Pulse, to activity: Activity<PulseAttributes>) {
        pending?.cancel()
        pending = Task {
            guard !Task.isCancelled else { return }
            await activity.update(ActivityContent(state: state, staleDate: state.sampled.addingTimeInterval(15)))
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
    var body: some View {
        Button {
            if live.running { live.stop() } else { live.start(model) }
        } label: {
            Label(live.running ? "结束实时活动" : "开启实时活动", systemImage: live.running ? "stop.circle.fill" : "waveform")
                .font(.subheadline.bold()).padding(.horizontal, 14).padding(.vertical, 10)
                .crystal(24, tinted: true)
        }
        .buttonStyle(.plain)
        .disabled(!live.running && (model.failure != nil || model.info == nil))
    }
}
