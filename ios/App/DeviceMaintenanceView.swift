import SwiftUI

struct DeviceMaintenanceView: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss

    @State private var maintenance: DeviceMaintenanceSnapshot?
    @State private var loading = false
    @State private var errorText: String?

    @State private var indicatorOn = true
    @State private var scheduleEnabled = false
    @State private var scheduleMode = "2" // "2" = daily, "1" = weekly
    @State private var dayOfWeek = "1"
    @State private var intervalDays = "1"
    @State private var restartSlotHour = 2

    @State private var checkingOta = false
    @State private var confirmingReboot = false
    @State private var confirmingShutdown = false
    @State private var confirmingFactoryReset = false
    @State private var confirmingFactoryResetFinal = false
    @State private var watchDog = WatchDogSettings()
    @State private var watchDogLoaded = false

    private let weekdays: [(label: String, value: String)] = [
        ("周日", "0"), ("周一", "1"), ("周二", "2"), ("周三", "3"),
        ("周四", "4"), ("周五", "5"), ("周六", "6")
    ]
    private let dayIntervals: [(label: String, value: String)] = [
        ("每天", "1"), ("每 2 天", "2"), ("每 3 天", "3"), ("每 7 天", "7")
    ]
    private let restartTimeSlots: [(label: String, hour: Int)] = [
        ("00:00 – 02:00", 0), ("02:00 – 04:00", 2), ("04:00 – 06:00", 4),
        ("06:00 – 08:00", 6), ("08:00 – 10:00", 8), ("10:00 – 12:00", 10),
        ("12:00 – 14:00", 12), ("14:00 – 16:00", 14), ("16:00 – 18:00", 16),
        ("18:00 – 20:00", 18), ("20:00 – 22:00", 20), ("22:00 – 24:00", 22)
    ]

    var body: some View {
        Form {
            if !m.unlocked {
                Section {
                    ContentUnavailableView {
                        Label("需要管理权限", systemImage: "lock.shield")
                    } description: {
                        Text("指示灯、定时重启、固件检查与重启设备需要在设置中输入管理密码登录。")
                    } actions: {
                        Button("前往设置登录") { m.page = .settings; dismiss() }.primaryAction()
                    }
                    .padding(.vertical, 24)
                }
                .listRowBackground(Color.clear)
            } else if loading && maintenance == nil {
                Section {
                    VStack(spacing: 12) {
                        ProgressView().controlSize(.large)
                        Text("正在读取设备维护状态…").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                }
                .listRowBackground(Color.clear)
            } else if let info = maintenance {
                if let errorText {
                    Section {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(Color.critical)
                    }
                }

                if info.supportsIndicatorLight {
                    Section {
                        Toggle(isOn: Binding(
                            get: { indicatorOn },
                            set: { next in
                                indicatorOn = next
                                Task {
                                    let ok = await m.runRouterWrite(
                                        successNotice: next ? "机身指示灯已开启" : "机身指示灯已关闭",
                                        refreshOverview: false
                                    ) { router, ip in
                                        try await router.setIndicatorLight(ip: ip, lightOn: next)
                                    }
                                    if ok { await reload() } else { indicatorOn = info.indicatorLightOn }
                                }
                            }
                        )) {
                            Label("机身指示灯", systemImage: indicatorOn ? "lightbulb.fill" : "lightbulb.slash")
                        }
                        .disabled(!m.writable || m.busy)
                    } header: {
                        Text("机身控制")
                    } footer: {
                        Text("夜间或车内使用时可关闭机身 LED 指示灯以减少光污染。")
                    }
                }

                Section {
                    Toggle("启用定时重启", isOn: $scheduleEnabled)
                        .disabled(!m.writable || m.busy)

                    if scheduleEnabled {
                        Picker("重启频率", selection: $scheduleMode) {
                            Text("按天").tag("2")
                            Text("按周").tag("1")
                        }
                        .pickerStyle(.segmented)
                        .disabled(!m.writable || m.busy)

                        if scheduleMode == "1" {
                            Picker("重启日", selection: $dayOfWeek) {
                                ForEach(weekdays, id: \.value) { day in
                                    Text(day.label).tag(day.value)
                                }
                            }
                            .disabled(!m.writable || m.busy)
                        } else {
                            Picker("间隔天数", selection: $intervalDays) {
                                ForEach(dayIntervals, id: \.value) { item in
                                    Text(item.label).tag(item.value)
                                }
                            }
                            .disabled(!m.writable || m.busy)
                        }

                        Picker("重启时段", selection: $restartSlotHour) {
                            ForEach(restartTimeSlots, id: \.hour) { slot in
                                Text(slot.label).tag(slot.hour)
                            }
                        }
                        .disabled(!m.writable || m.busy)
                    }

                    if m.writable && isScheduleDirty(info.timedReboot) {
                        Button("保存定时重启") {
                            saveSchedule(base: info.timedReboot)
                        }
                        .fontWeight(.semibold)
                        .disabled(m.busy)
                    }
                } header: {
                    Text("定时重启")
                } footer: {
                    Text("建议设置在凌晨低峰时段（如 03:00）自动重启，有助于长时间稳定运行。")
                }

                Section {
                    LabeledContent("当前固件", value: info.ota.currentVersion.isEmpty ? (m.info?.firmwareVersion ?? "—") : info.ota.currentVersion)
                        .monospacedDigit()
                    LabeledContent("更新状态") {
                        Text(info.ota.statusDescription)
                            .foregroundStyle(info.ota.hasNewVersion ? Color.downlink : .secondary)
                            .fontWeight(info.ota.hasNewVersion ? .semibold : .regular)
                    }
                    if !info.ota.lastCheckTime.isEmpty {
                        LabeledContent("上次检查", value: info.ota.lastCheckTime)
                            .monospacedDigit()
                    }
                    if !info.ota.releaseNotes.isEmpty {
                        Text(info.ota.releaseNotes)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    if m.writable {
                        Button {
                            Task { await runOtaCheck() }
                        } label: {
                            HStack {
                                if checkingOta {
                                    ProgressView().padding(.trailing, 6)
                                }
                                Text(checkingOta ? "正在检查固件更新…" : "检查固件更新")
                            }
                        }
                        .disabled(checkingOta || m.busy)
                    }
                } header: {
                    Text("固件版本与 OTA")
                } footer: {
                    Text("检测到新版本后，建议在电量充足时前往设备网页后台完成升级。")
                }

                if watchDogLoaded {
                    Section {
                        Toggle("启用网络看门狗", isOn: $watchDog.enabled)
                            .disabled(!m.writable || m.busy)
                        if watchDog.enabled {
                            LabeledContent("检测地址") {
                                TextField("www.baidu.com", text: $watchDog.detectUrl)
                                    .multilineTextAlignment(.trailing)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                            }
                            Stepper("检测间隔：\(watchDog.intervalMinutes) 分钟", value: $watchDog.intervalMinutes, in: 1...60)
                                .monospacedDigit()
                            Stepper("重试次数：\(watchDog.pingTimes) 次", value: $watchDog.pingTimes, in: 1...10)
                                .monospacedDigit()
                            Toggle("断网自动重启设备", isOn: $watchDog.rebootOnFail)
                        }
                        if m.writable {
                            Button("保存看门狗设置") {
                                let updated = watchDog
                                Task {
                                    let ok = await m.runRouterWrite(successNotice: "网络看门狗设置已保存", refreshOverview: false) { router, ip in
                                        try await router.saveWatchDogSettings(ip: ip, settings: updated)
                                    }
                                    if ok { await reload() }
                                }
                            }
                            .disabled(m.busy)
                        }
                    } header: {
                        Text("断网自恢复（看门狗）")
                    } footer: {
                        Text("定期检测外网连通性，持续异常时可自动重启恢复联网。")
                    }
                }

                if m.writable {
                    Section("电源与重置") {
                        Button(role: .destructive) {
                            confirmingReboot = true
                        } label: {
                            Label("重启随身 Wi-Fi", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .disabled(m.busy)

                        Button(role: .destructive) {
                            confirmingShutdown = true
                        } label: {
                            Label("关闭设备电源", systemImage: "power")
                        }
                        .disabled(m.busy)

                        Button(role: .destructive) {
                            confirmingFactoryReset = true
                        } label: {
                            Label("恢复出厂设置", systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                        }
                        .disabled(m.busy)
                    }
                }
            } else {
                Section {
                    ContentUnavailableView {
                        Label("读取失败", systemImage: "wrench.and.screwdriver")
                    } description: {
                        Text(errorText ?? "无法读取设备维护信息")
                    } actions: {
                        Button("重试") { Task { await reload() } }.primaryAction()
                    }
                    .padding(.vertical, 24)
                }
                .listRowBackground(Color.clear)
            }
        }
        .listSectionSpacing(16)
        .glassPage()
        .navigationTitle("电源与维护")
        .toolbar(.hidden, for: .tabBar)
        .refreshable { await reload() }
        .toolbar {
            if m.unlocked {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("刷新", systemImage: "arrow.clockwise") {
                        Task { await reload() }
                    }
                    .disabled(loading || m.busy)
                }
            }
        }
        .task {
            if m.unlocked { await reload() }
        }
        .alert("确认重启随身 Wi-Fi？", isPresented: $confirmingReboot) {
            Button("立即重启", role: .destructive) {
                Task {
                    let ok = await m.runRouterWrite(successNotice: "已发送重启指令，请等待约 1 分钟后重连", refreshOverview: false) { router, ip in
                        try await router.rebootDevice(ip: ip)
                    }
                    if ok {
                        m.disconnect()
                        dismiss()
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("设备将立即断网并重新启动，所有已连接设备需要等待约 1 分钟后自动重连。")
        }
        .alert("确认关闭设备电源？", isPresented: $confirmingShutdown) {
            Button("确认关机", role: .destructive) {
                Task {
                    let ok = await m.runRouterWrite(successNotice: "已发送关机指令", refreshOverview: false) { router, ip in
                        try await router.shutdownDevice(ip: ip)
                    }
                    if ok {
                        m.disconnect()
                        dismiss()
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("关机后无法通过 App 远程唤醒，需要按机身电源键或重新通电开机。")
        }
        .alert("恢复出厂设置？", isPresented: $confirmingFactoryReset) {
            Button("继续", role: .destructive) { confirmingFactoryResetFinal = true }
            Button("取消", role: .cancel) {}
        } message: {
            Text("高危操作：将清除所有 Wi-Fi 密码、管理密码、黑名单、端口规则与 APN 设置，并恢复为出厂默认配置。")
        }
        .alert("最后确认：立即恢复出厂设置？", isPresented: $confirmingFactoryResetFinal) {
            Button("确认清空并恢复出厂", role: .destructive) {
                Task {
                    let ok = await m.runRouterWrite(successNotice: "已发送恢复出厂指令，设备即将重置", refreshOverview: false) { router, ip in
                        try await router.restoreFactorySettings(ip: ip)
                    }
                    if ok {
                        try? Vault.remove(m.ip)
                        m.disconnect()
                        dismiss()
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("此操作不可撤销，设备重置后请使用机身标签上的默认 Wi-Fi 与密码重新连接。")
        }
    }

    private func isScheduleDirty(_ origin: TimedRebootSchedule) -> Bool {
        if scheduleEnabled != origin.enabled { return true }
        guard scheduleEnabled else { return false }
        if scheduleMode != origin.mode { return true }
        if restartSlotHour != (origin.hour / 2) * 2 { return true }
        if scheduleMode == "1" {
            return dayOfWeek != origin.dayOfWeek
        }
        return intervalDays != origin.intervalDays
    }

    private func saveSchedule(base: TimedRebootSchedule) {
        let updated = TimedRebootSchedule(
            enabled: scheduleEnabled,
            mode: scheduleMode,
            hour: restartSlotHour,
            minute: 0,
            dayOfWeek: dayOfWeek,
            intervalDays: intervalDays,
            timeframeHours: base.timeframeHours
        )
        Task {
            let ok = await m.runRouterWrite(successNotice: scheduleEnabled ? "定时重启已保存" : "已关闭定时重启", refreshOverview: false) { router, ip in
                try await router.saveTimedReboot(ip: ip, schedule: updated)
            }
            if ok { await reload() }
        }
    }

    private func runOtaCheck() async {
        checkingOta = true
        defer { checkingOta = false }
        do {
            let updatedOta = try await m.runRouterRead { router, ip, allow in
                try await router.checkOtaUpdate(ip: ip, allowUnverifiedWrites: allow)
            }
            maintenance?.ota = updatedOta
            m.notice = updatedOta.statusDescription
        } catch {
            m.notice = error.localizedDescription
        }
    }

    private func reload() async {
        loading = true
        errorText = nil
        defer { loading = false }
        do {
            let loaded = try await m.runRouterRead { router, ip, allow in
                try await router.fetchDeviceMaintenance(ip: ip, allowUnverifiedWrites: allow)
            }
            maintenance = loaded
            indicatorOn = loaded.indicatorLightOn
            scheduleEnabled = loaded.timedReboot.enabled
            scheduleMode = loaded.timedReboot.mode
            dayOfWeek = loaded.timedReboot.dayOfWeek
            intervalDays = loaded.timedReboot.intervalDays
            restartSlotHour = (loaded.timedReboot.hour / 2) * 2
            if let wd = try? await m.runRouterRead({ router, ip, allow in
                try await router.fetchWatchDogSettings(ip: ip, allowUnverifiedWrites: allow)
            }) {
                watchDog = wd
                watchDogLoaded = true
            }
        } catch {
            errorText = error.localizedDescription
        }
    }
}
