import AppIntents
import Foundation

struct RefreshMiFiShortcutIntent: AppIntent {
    static var title: LocalizedStringResource = "刷新随身 Wi-Fi 状态"
    static var description = IntentDescription("后台拉取随身 Wi-Fi 最新信号、温度、网速和流量，并同步刷新灵动岛与桌面小组件。")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let savedHost = UserDefaults.standard.string(forKey: "gateway")
        let allowAuto = UserDefaults.standard.object(forKey: "autoLoginSavedPassword") == nil
            ? true
            : UserDefaults.standard.bool(forKey: "autoLoginSavedPassword")

        let outcome = await SharedTelemetryRefresher.refresh(
            gateway: savedHost,
            allowSavedAuth: allowAuto,
            updateLiveActivities: true,
            reloadWidgets: true
        )

        if let p = outcome.pulse {
            var parts: [String] = [outcome.deviceName, p.title]
            if p.rsrp != nil { parts.append(p.level) }
            if let temp = p.temperature { parts.append("\(temp)°C") }
            if p.effectiveUsedGB != nil { parts.append("已用 \(p.usage)") }
            let summary = parts.joined(separator: " · ")
            return .result(value: summary, dialog: IntentDialog(stringLiteral: summary))
        }
        return .result(value: outcome.note, dialog: IntentDialog(stringLiteral: outcome.note))
    }
}

struct MiFiShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RefreshMiFiShortcutIntent(),
            phrases: [
                "用 \(.applicationName) 刷新随身 Wi-Fi",
                "刷新 \(.applicationName) 状态",
                "查看 \(.applicationName) 流量"
            ],
            shortTitle: "刷新随身 Wi-Fi",
            systemImageName: "antenna.radiowaves.left.and.right"
        )
    }
}
