import SwiftUI
import UIKit

private enum OtpPasteboard {
    static let expirySeconds: TimeInterval = 120

    @MainActor static func copyLocal(_ code: String) {
        UIPasteboard.general.setItems(
            [["public.utf8-plain-text": code]],
            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(expirySeconds)]
        )
    }
}

struct InboxWriteState {
    let writable: Bool
    let isUnverifiedModel: Bool
    let isBuiltInESIM: Bool
    let missingSIM: Bool
    let isStorageFull: Bool
    let isNearFull: Bool
    let activeSimTitle: String

    var canCompose: Bool { sendBlockedReason == nil }

    var sendBlockedReason: String? {
        if isUnverifiedModel {
            return "当前机型仅支持查看和复制验证码。"
        }
        if !writable {
            return "当前为只读模式，请在设置中登录后发短信或管理短信。"
        }
        if missingSIM { return "无法确认当前 SIM 卡，请检查后刷新。" }
        if isBuiltInESIM {
            return "内置 eSIM 不支持发送短信。"
        }
        if isStorageFull {
            return "设备短信存储已满，请先进入会话删除旧短信后再发送。"
        }
        return nil
    }

    @MainActor init(dashboard m: Dashboard) {
        let s = m.info
        let scheme = s?.simSlotScheme ?? .f50ProDualPhysicalAndEsim
        let activeSim = s?.activeSim
        let total = m.capacity.total
        let used = m.capacity.used
        let remaining = max(0, total - used)

        writable = m.writable
        isUnverifiedModel = s != nil && s?.writeSupportTier != .verified
        missingSIM = activeSim == nil && scheme != .singlePhysical
        isBuiltInESIM = activeSim?.isBuiltInESIM(for: scheme) == true
        isStorageFull = total > 0 && used >= total
        isNearFull = total > 0 && !isStorageFull && remaining <= 10
        activeSimTitle = activeSim?.shortTitle(for: scheme)
            ?? (scheme == .singlePhysical ? "当前 SIM" : "未检测到 SIM")
    }
}

struct Inbox: View {
    @EnvironmentObject private var m: Dashboard
    @Environment(\.scenePhase) private var phase
    @State private var unreadOnly = false
    @State private var pendingDeletion: SmsItem?
    @State private var copiedThreadID: String?
    @State private var copyToken = 0

    private var scopeKey: String {
        "\(m.ip)|\(m.info?.modelName ?? "")|\(m.info?.activeSim?.rawValue ?? "")"
    }

    var body: some View {
        let state = InboxWriteState(dashboard: m)
        let visibleThreads = SmsThread.groups(m.messages, unreadOnly: unreadOnly)
        let totalUnread = m.messages.reduce(0) { $0 + ($1.tag == .unread ? 1 : 0) }

        Section {
            HStack {
                Text(state.activeSimTitle)
                Spacer()
                if m.capacity.total > 0 {
                    Text("已用 \(m.capacity.used) / \(m.capacity.total)")
                        .foregroundStyle(state.isStorageFull ? Color.critical : state.isNearFull ? Color.caution : Color.secondary)
                } else {
                    Text("共 \(m.messages.count) 条").foregroundStyle(.secondary)
                }
            }
            .font(.subheadline.weight(.medium)).monospacedDigit()
            .listRowSeparator(.hidden)
            Picker("短信筛选", selection: $unreadOnly) {
                Text("全部").tag(false)
                Text(totalUnread > 0 ? "未读 (\(totalUnread))" : "未读").tag(true)
            }
            .pickerStyle(.segmented)

            if !state.writable {
                AccessHint()
            }
            if state.isStorageFull {
                Label("设备短信存储已满（\(m.capacity.used) / \(m.capacity.total)），请先删除旧短信后再发送。",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(Color.critical)
            }
            if state.missingSIM {
                Text("无法确认当前 SIM 卡，请检查后刷新。").font(.footnote).foregroundStyle(Color.caution)
            }
            if state.isBuiltInESIM {
                Label("当前为内置 eSIM，无法发送短信。",
                      systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(Color.caution)
            }
        } footer: {
            if state.isUnverifiedModel {
                Text("可查看短信和复制验证码。")
            }
        }

        Section {
            if m.messages.isEmpty {
                HStack(spacing: 8) {
                    if m.busy { ProgressView() }
                    Text(m.busy ? "正在读取短信…" : "暂无短信记录")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 24)
            } else if visibleThreads.isEmpty {
                VStack(spacing: 8) {
                    Text("暂无未读短信")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button("查看全部短信") { unreadOnly = false }
                        .buttonStyle(.borderless)
                        .font(.subheadline)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            } else {
                ForEach(visibleThreads) { thread in
                    threadRow(thread, writable: state.writable)
                }
            }
        } header: {
            Text(unreadOnly ? "未读会话 · \(visibleThreads.count)" : "会话 · \(visibleThreads.count)")
        }
        .alert("从设备删除这条短信？",
               isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
               presenting: pendingDeletion) { item in
            Button("删除", role: .destructive) {
                Task {
                    await m.write { router, ip, _ in
                        try await router.deleteSms(ip: ip, id: item.id)
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text("将永久删除来自 \(item.number) 的这条短信（\(item.displayTime)），无法恢复。")
        }
        .onChange(of: scopeKey) { _, _ in
            pendingDeletion = nil
            copiedThreadID = nil
        }
        .onChange(of: phase) { _, next in
            if next == .background {
                pendingDeletion = nil
                copiedThreadID = nil
            }
        }
    }

    @ViewBuilder
    private func threadRow(_ thread: SmsThread, writable: Bool) -> some View {
        let singleItem = thread.items.count == 1 ? thread.items.first : nil

        VStack(alignment: .leading, spacing: 6) {
            NavigationLink {
                SmsThreadDetailView(threadID: thread.id, fallbackNumber: thread.number)
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        if thread.unreadCount > 0 {
                            Circle()
                                .fill(Color.downlink)
                                .frame(width: 8, height: 8)
                                .accessibilityHidden(true)
                        }
                        Text(thread.number)
                            .font(.headline)
                            .monospacedDigit()
                            .lineLimit(1)
                        if thread.unreadCount > 1 {
                            Text("\(thread.unreadCount) 条未读")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.downlink)
                                .monospacedDigit()
                        } else if thread.items.count > 1 {
                            Text("\(thread.items.count) 条")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        if let tag = thread.latest?.tag {
                            smsTagView(tag)
                        }
                        Spacer(minLength: 6)
                        if let time = thread.latest?.displayTime {
                            Text(time)
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    if let body = thread.latest?.body {
                        Text(body)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .padding(.vertical, 2)
            }

            if let code = thread.latestOtpCode {
                Button {
                    copyOtp(code, key: thread.id)
                } label: {
                    Label(
                        copiedThreadID == thread.id ? "已复制，2 分钟后清除" : "复制验证码 \(code)",
                        systemImage: copiedThreadID == thread.id ? "checkmark" : "doc.on.doc"
                    )
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .tint(copiedThreadID == thread.id ? .signalGood : .downlink)
            }
        }
        .swipeActions(allowsFullSwipe: false) {
            if writable, let item = singleItem {
                Button("删除", role: .destructive) {
                    pendingDeletion = item
                }
                .disabled(m.busy)

                if item.tag == .unread {
                    Button("已读") {
                        Task {
                            await m.write { router, ip, _ in
                                try await router.markSmsRead(ip: ip, id: item.id)
                            }
                        }
                    }
                    .tint(.downlink)
                    .disabled(m.busy)
                }
            }
        }
    }

    private func copyOtp(_ code: String, key: String) {
        OtpPasteboard.copyLocal(code)
        copyToken &+= 1
        let token = copyToken
        copiedThreadID = key
        Task {
            try? await Task.sleep(for: .seconds(2))
            if copyToken == token && copiedThreadID == key {
                copiedThreadID = nil
            }
        }
    }
}

private struct SmsThreadDetailView: View {
    let threadID: String
    let fallbackNumber: String

    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var initialScope: String?
    @State private var replying = false
    @State private var pendingDeletion: SmsItem?
    @State private var copiedItemID: String?
    @State private var copyToken = 0

    private var currentScope: String {
        "\(m.ip)|\(m.info?.modelName ?? "")|\(m.info?.activeSim?.rawValue ?? "")"
    }

    private var thread: SmsThread? {
        SmsThread.groups(m.messages, unreadOnly: false).first { $0.id == threadID }
    }

    private var displayNumber: String {
        thread?.number ?? fallbackNumber
    }

    private var canReplyToNumber: Bool {
        !SmsThread.isUnknown(displayNumber) && SmsComposerHelper.isValidRecipient(displayNumber)
    }

    var body: some View {
        let state = InboxWriteState(dashboard: m)
        let items = thread?.items ?? []

        List {
            if !canReplyToNumber {
                Section {
                    Label("未知或非标准号码，无法直接回复。", systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if !state.writable {
                Section {
                    AccessHint()
                } footer: {
                    if state.isUnverifiedModel {
                        Text("可查看短信和复制验证码。")
                    }
                }
            } else if let reason = state.sendBlockedReason {
                Section {
                    Label(reason, systemImage: "info.circle")
                        .font(.footnote).foregroundStyle(Color.caution)
                }
            }

            Section {
                if items.isEmpty {
                    Text("此会话已无短信记录")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 24)
                } else {
                    ForEach(items) { item in
                        messageRow(item, writable: state.writable)
                    }
                }
            } header: {
                if !items.isEmpty {
                    let unread = items.reduce(0) { $0 + ($1.tag == .unread ? 1 : 0) }
                    Text(unread > 0 ? "共 \(items.count) 条 · 未读 \(unread) 条" : "共 \(items.count) 条")
                }
            }
        }
        .listSectionSpacing(16)
        .glassPage()
        .navigationTitle(displayNumber)
        .toolbar(.hidden, for: .tabBar)
        .refreshable { await m.refresh() }
        .toolbar {
            if canReplyToNumber {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        replying = true
                    } label: {
                        Label("回复", systemImage: "arrowshape.turn.up.left")
                    }
                    .primaryAction().disabled(!state.canCompose || m.busy)
                }
            }
        }
        .sheet(isPresented: $replying) {
            SmsComposerView(initialRecipient: displayNumber, isReply: true)
        }
        .alert("从设备删除这条短信？",
               isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
               presenting: pendingDeletion) { item in
            Button("删除", role: .destructive) {
                Task {
                    await m.write { router, ip, _ in
                        try await router.deleteSms(ip: ip, id: item.id)
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text("仅删除 \(item.displayTime) 的这一条短信，删除后无法恢复。")
        }
        .onAppear {
            if initialScope == nil { initialScope = currentScope }
        }
        .onChange(of: currentScope) { _, next in
            if let origin = initialScope, origin != next {
                pendingDeletion = nil
                replying = false
                copiedItemID = nil
                dismiss()
            }
        }
        .onChange(of: phase) { _, next in
            if next == .background {
                pendingDeletion = nil
                replying = false
                copiedItemID = nil
                dismiss()
            }
        }
    }

    @ViewBuilder
    private func messageRow(_ item: SmsItem, writable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if item.tag == .unread {
                    Circle()
                        .fill(Color.downlink)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    Text("未读").font(.caption.weight(.semibold)).foregroundStyle(Color.downlink)
                } else if item.tag == .read {
                    Text("已接收").font(.caption).foregroundStyle(.secondary)
                } else {
                    smsTagView(item.tag)
                }
                Spacer(minLength: 6)
                Text(item.displayTime)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Text(item.body)
                .font(.body)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            if let code = item.otpCode {
                Button { copyOtp(code, itemID: item.id) } label: {
                    Label(copiedItemID == item.id ? "已复制" : "复制验证码 \(code)",
                          systemImage: copiedItemID == item.id ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .tint(copiedItemID == item.id ? .signalGood : .downlink)
            }
        }
        .padding(.vertical, 5)
        .contextMenu {
            if writable {
                if item.tag == .unread {
                    Button("标为已读", systemImage: "envelope.open") { markRead(item) }
                }
                Button("删除", systemImage: "trash", role: .destructive) { pendingDeletion = item }
            }
        }
        .swipeActions(allowsFullSwipe: false) {
            if writable {
                Button("删除", role: .destructive) { pendingDeletion = item }.disabled(m.busy)
                if item.tag == .unread {
                    Button("已读") { markRead(item) }.tint(.downlink).disabled(m.busy)
                }
            }
        }
    }

    private func markRead(_ item: SmsItem) {
        Task {
            await m.write { router, ip, _ in
                try await router.markSmsRead(ip: ip, id: item.id)
            }
        }
    }

    private func copyOtp(_ code: String, itemID: String) {
        OtpPasteboard.copyLocal(code)
        copyToken &+= 1
        let token = copyToken
        copiedItemID = itemID
        Task {
            try? await Task.sleep(for: .seconds(2))
            if copyToken == token && copiedItemID == itemID {
                copiedItemID = nil
            }
        }
    }
}

struct SmsComposerView: View {
    let isReply: Bool

    @EnvironmentObject private var m: Dashboard
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    @State private var recipient: String
    @State private var message = ""
    @State private var confirmingSend = false
    @State private var sending = false
    @State private var errorMessage: String?
    @State private var originIP: String?
    @State private var originModel: String?
    @State private var originSim: SimCardOption?

    init(initialRecipient: String, isReply: Bool) {
        self.isReply = isReply
        _recipient = State(initialValue: initialRecipient)
    }

    private var currentScope: String {
        "\(m.ip)|\(m.info?.modelName ?? "")|\(m.info?.activeSim?.rawValue ?? "")"
    }

    private var hasContextChanged: Bool {
        guard let originIP else { return false }
        return m.ip != originIP
            || m.info?.modelName != originModel
            || m.info?.activeSim != originSim
    }

    private var normalizedRecipient: String {
        recipient
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
    }

    private var recipientFormatWarning: String? {
        let clean = normalizedRecipient
        guard !clean.isEmpty else { return nil }
        return SmsComposerHelper.isValidRecipient(clean)
            ? nil
            : "号码仅支持 1–20 位数字及 +、*、#，且至少包含 1 位数字。"
    }

    var body: some View {
        let state = InboxWriteState(dashboard: m)
        let counter = SmsComposerHelper.counterInfo(for: message)
        let carrier = m.info?.carrierName ?? ""
        let simLabel = carrier.isEmpty || carrier == "未知运营商"
            ? state.activeSimTitle
            : "\(state.activeSimTitle) · \(carrier)"

        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("发送卡")
                        Spacer()
                        Text(simLabel)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(state.isBuiltInESIM ? Color.caution : .primary)
                    }
                    HStack {
                        Text("收件人").fixedSize()
                        TextField("号码（如 10010）", text: $recipient)
                            .keyboardType(.phonePad)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .disabled(sending)
                    }
                } header: {
                    Text("发送对象")
                } footer: {
                    if let warning = recipientFormatWarning {
                        Text(warning).foregroundStyle(Color.critical)
                    } else if let blocked = state.sendBlockedReason {
                        Text(blocked).foregroundStyle(state.isStorageFull ? Color.critical : Color.caution)
                    }
                }

                Section {
                    TextField("输入短信内容", text: $message, axis: .vertical)
                        .lineLimit(5...12)
                        .disabled(sending)
                } header: {
                    Text("短信正文")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("\(counter.codeUnits) / \(counter.currentCap) 字符")
                            Spacer()
                            Text("预计 \(counter.parts) / \(counter.maxParts) 条")
                        }
                        .monospacedDigit()
                        .foregroundStyle(counter.isOverLimit ? Color.critical : Color.secondary)

                        if counter.isOverLimit {
                            Text("已超出 \(counter.maxParts) 条长短信上限（最多 \(SmsComposerHelper.maxCodeUnits) 字符），请精简正文。")
                                .foregroundStyle(Color.critical)
                        } else if m.capacity.total > 0 {
                            Text("设备短信容量：\(m.capacity.used) / \(m.capacity.total)")
                                .monospacedDigit()
                                .foregroundStyle(state.isStorageFull ? Color.critical : Color.secondary)
                        }
                    }
                }

                if sending {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在通过 \(state.activeSimTitle) 发送，请保持前台…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                                .font(.subheadline)
                                .foregroundStyle(Color.critical)
                            Text("正文已保留。请先核对发送记录，避免重复发送。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .listSectionSpacing(16)
            .glassPage()
            .navigationTitle(isReply ? "回复短信" : "写短信")
            .interactiveDismissDisabled(sending || !message.isEmpty)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        clearSensitiveState()
                        dismiss()
                    }
                    .disabled(sending)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("发送") {
                        validateBeforeConfirm(state: state, counter: counter)
                    }
                    .fontWeight(.semibold)
                    .primaryAction()
                    .disabled(sending || m.busy || !state.canCompose || counter.isOverLimit
                              || !SmsComposerHelper.isValidRecipient(normalizedRecipient)
                              || message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .alert("确认发送短信？", isPresented: $confirmingSend) {
                Button("确认发送") {
                    let targetRecipient = normalizedRecipient
                    let bodyToSend = message
                    Task {
                        await executeSend(recipient: targetRecipient, body: bodyToSend)
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("""
                收件人：\(normalizedRecipient)
                当前 SIM：\(simLabel)
                预计条数：\(counter.parts) 条（\(counter.codeUnits) 字符）

                将通过随身 Wi-Fi 当前 SIM 卡发出，运营商可能按实际条数收取费用。
                """)
            }
            .onAppear {
                if originIP == nil {
                    originIP = m.ip
                    originModel = m.info?.modelName
                    originSim = m.info?.activeSim
                }
            }
            .onChange(of: currentScope) { _, _ in
                guard hasContextChanged else { return }
                if phase != .active || m.info == nil {
                    clearSensitiveState()
                    dismiss()
                } else {
                    abortForContextChange(notice: "设备或 SIM 卡已切换，已关闭短信编辑页以防跨卡发送。")
                }
            }
            .onChange(of: m.unlocked) { _, unlocked in
                if !unlocked && !sending {
                    if phase != .active {
                        clearSensitiveState()
                        dismiss()
                    } else {
                        confirmingSend = false
                        errorMessage = "登录状态已断开，请返回设置重新登录后再发送。"
                    }
                }
            }
            .onChange(of: phase) { _, next in
                if next == .background {
                    clearSensitiveState()
                    dismiss()
                }
            }
        }
    }

    private func validateBeforeConfirm(state: InboxWriteState, counter: SmsCounterInfo) {
        errorMessage = nil
        if hasContextChanged {
            abortForContextChange(notice: "设备或 SIM 卡已切换，已取消本次编辑以防跨卡发送。")
            return
        }
        if let blocked = state.sendBlockedReason {
            errorMessage = blocked
            return
        }
        let cleanTo = normalizedRecipient
        guard !cleanTo.isEmpty else {
            errorMessage = "请填写收件人号码。"
            return
        }
        guard SmsComposerHelper.isValidRecipient(cleanTo) else {
            errorMessage = "收件人号码格式无效（仅支持 1–20 位数字及 +、*、#）。"
            return
        }
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = "短信正文不能为空或仅包含空白字符。"
            return
        }
        guard !counter.isOverLimit else {
            errorMessage = "短信长度超出 \(counter.maxParts) 条上限（最多 \(SmsComposerHelper.maxCodeUnits) 字符）。"
            return
        }
        confirmingSend = true
    }

    private func executeSend(recipient cleanTo: String, body bodyToSend: String) async {
        guard !sending else { return }
        if hasContextChanged {
            abortForContextChange(notice: "设备或 SIM 卡已切换，已阻止发送以防跨卡操作。")
            return
        }
        let state = InboxWriteState(dashboard: m)
        if let blocked = state.sendBlockedReason {
            errorMessage = blocked
            return
        }
        let counter = SmsComposerHelper.counterInfo(for: bodyToSend)
        guard SmsComposerHelper.isValidRecipient(cleanTo),
              !bodyToSend.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !counter.isOverLimit else {
            errorMessage = "请检查收件人号码与短信正文。"
            return
        }

        sending = true
        errorMessage = nil
        do {
            try await m.sendMessage(recipient: cleanTo, body: bodyToSend)
            clearSensitiveState()
            sending = false
            dismiss()
            await m.refresh()
        } catch {
            sending = false
            if phase == .background || hasContextChanged {
                clearSensitiveState()
                dismiss()
                return
            }
            errorMessage = error.localizedDescription
        }
    }

    private func abortForContextChange(notice: String) {
        clearSensitiveState()
        m.notice = notice
        dismiss()
    }

    private func clearSensitiveState() {
        confirmingSend = false
        errorMessage = nil
        recipient = ""
        message = ""
    }
}

@ViewBuilder
private func smsTagView(_ tag: SmsTag) -> some View {
    switch tag {
    case .sent:
        Text("已发送").font(.caption).foregroundStyle(.secondary)
    case .failed:
        Text("发送失败").font(.caption.weight(.semibold)).foregroundStyle(Color.critical)
    case .draft:
        Text("草稿").font(.caption).foregroundStyle(.secondary)
    default:
        EmptyView()
    }
}
