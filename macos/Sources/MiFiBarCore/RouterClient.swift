import Foundation

// MARK: - HTTP Transport Protocol & Ephemeral No-Redirect Session

public protocol RouterHTTPTransport: Sendable {
    func send(_ request: URLRequest, isWrite: Bool) async throws -> (Data, HTTPURLResponse)
    func resetCookies()
}

private final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // Strictly block HTTP 30x redirects (captive portal / spoofed gateway defense)
        completionHandler(nil)
    }
}

public final class EphemeralRouterHTTPTransport: RouterHTTPTransport, @unchecked Sendable {
    private let cookieStorage: HTTPCookieStorage
    private let delegate = NoRedirectSessionDelegate()
    private let readSession: URLSession
    private let writeSession: URLSession

    public init() {
        let baseEphemeral = URLSessionConfiguration.ephemeral
        let sharedCookies = baseEphemeral.httpCookieStorage ?? HTTPCookieStorage()
        self.cookieStorage = sharedCookies

        let readCfg = URLSessionConfiguration.ephemeral
        readCfg.connectionProxyDictionary = [:]
        readCfg.httpShouldSetCookies = true
        readCfg.httpCookieAcceptPolicy = .always
        readCfg.httpCookieStorage = sharedCookies
        readCfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        readCfg.urlCache = nil
        readCfg.timeoutIntervalForRequest = 4.0
        readCfg.timeoutIntervalForResource = 6.0

        let writeCfg = URLSessionConfiguration.ephemeral
        writeCfg.connectionProxyDictionary = [:]
        writeCfg.httpShouldSetCookies = true
        writeCfg.httpCookieAcceptPolicy = .always
        writeCfg.httpCookieStorage = sharedCookies
        writeCfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        writeCfg.urlCache = nil
        writeCfg.timeoutIntervalForRequest = 15.0
        writeCfg.timeoutIntervalForResource = 25.0

        self.readSession = URLSession(configuration: readCfg, delegate: delegate, delegateQueue: nil)
        self.writeSession = URLSession(configuration: writeCfg, delegate: delegate, delegateQueue: nil)
    }

    public func send(_ request: URLRequest, isWrite: Bool) async throws -> (Data, HTTPURLResponse) {
        let session = isWrite ? writeSession : readSession
        let (data, resp) = try await session.data(for: request)
        guard let http = resp as? HTTPURLResponse else {
            throw RouterClientError.networkFailure("无效的 HTTP 响应")
        }
        if (300..<400).contains(http.statusCode) {
            throw RouterClientError.redirectBlocked
        }
        guard (200..<300).contains(http.statusCode) else {
            throw RouterClientError.httpStatus(http.statusCode)
        }
        return (data, http)
    }

    public func resetCookies() {
        if let cookies = cookieStorage.cookies {
            for cookie in cookies {
                cookieStorage.deleteCookie(cookie)
            }
        }
    }

    deinit {
        readSession.finishTasksAndInvalidate()
        writeSession.finishTasksAndInvalidate()
    }
}

// MARK: - Router Errors

public enum RouterClientError: LocalizedError, Equatable, Sendable {
    case invalidGatewayIP
    case redirectBlocked
    case httpStatus(Int)
    case networkFailure(String)
    case notF50Pro(found: String)
    case unverifiedModelWriteBlocked(String)
    case missingPassword
    case badPassword(remainingAttempts: Int?)
    case badPasswordRepeated
    case lockedOut(seconds: Int)
    case duplicateUser
    case lcdBusy
    case loginFailed
    case missingNonce
    case whitelistModeActive
    case blacklistFull
    case selfBlockForbidden
    case esimSmsDisabled
    case smsCapacityFull
    case invalidRecipient
    case smsBodyInvalid(String)
    case simSlotEmpty
    case simPinRequired
    case writeRejected(String)
    case operationTimedOut

    public var errorDescription: String? {
        switch self {
        case .invalidGatewayIP:
            return "网关地址必须是合法的局域网私有 IPv4 地址"
        case .redirectBlocked:
            return "检测到异常 HTTP 重定向，已安全拦截"
        case .httpStatus(let code):
            return "网关返回 HTTP \(code)"
        case .networkFailure(let msg):
            return msg
        case .notF50Pro(let found):
            return found.isEmpty ? "未能识别到受支持的中兴随身 Wi-Fi" : "目标设备型号不受支持 (\(found))"
        case .unverifiedModelWriteBlocked(let model):
            return "当前机型 (\(model)) 未经写操作兼容认证，默认处于安全只读模式（可在设置页开启实验性写权限）"
        case .missingPassword:
            return "请先在设置页填写后台管理密码"
        case .badPassword(let rem):
            if let rem {
                return "后台管理密码错误（剩余 \(rem) 次尝试机会）"
            }
            return "后台管理密码错误，请核对后重试"
        case .badPasswordRepeated:
            return "该密码刚才验证未通过，请修改后再试（已自动拦截以防锁定后台）"
        case .lockedOut(let sec):
            return "后台登录已进入保护冷却（约 \(max(1, sec)) 秒后再试）"
        case .duplicateUser:
            return "网页后台正在登录占用中，请先退出网页后台或稍后再试"
        case .lcdBusy:
            return "设备忙，请稍后再试"
        case .loginFailed:
            return "后台登录失败，请稍后重试"
        case .missingNonce:
            return "未能获取安全签名参数"
        case .whitelistModeActive:
            return "路由器当前处于白名单模式，已拦截修改以防误断网"
        case .blacklistFull:
            return "黑名单已达 32 台设备上限"
        case .selfBlockForbidden:
            return "禁止拉黑当前本机，防止断开管理连接"
        case .esimSmsDisabled:
            return "当前内置 eSIM 为纯流量通道，不支持发送短信"
        case .smsCapacityFull:
            return "设备短信存储已满，请先清理旧短信"
        case .invalidRecipient:
            return "请输入合法的收件人号码"
        case .smsBodyInvalid(let msg):
            return msg
        case .simSlotEmpty:
            return "目标卡槽未检测到 SIM 卡，可点选其他卡切回"
        case .simPinRequired:
            return "目标 SIM 卡需解锁 PIN/PUK，请在网页后台处理或切回原卡"
        case .writeRejected(let msg):
            return msg
        case .operationTimedOut:
            return "等待设备响应超时，请刷新确认状态"
        }
    }
}

// MARK: - RFC 3986 Form Encoding

public enum RFC3986FormEncoder {
    private static let unreserved: CharacterSet = {
        var cs = CharacterSet.alphanumerics
        cs.insert(charactersIn: "-._~")
        return cs
    }()

    public static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }

    public static func encodePairs(_ pairs: [(String, String)]) -> Data {
        let body = pairs
            .map { "\(encode($0.0))=\(encode($0.1))" }
            .joined(separator: "&")
        return Data(body.utf8)
    }
}

// MARK: - Single-Flight Router Client & Write Coordinator
//
// Verified ZTE F50 Pro (`MU3356` / `F50ProV1.0.0B28`) write protocol invariants:
// - Unauthenticated GETs when idle; lazy single-flight `LOGIN` (`result`: "0"/"4" ok, "3" wrong password -> latch digest,
//   "2" web UI occupied, "5" LCD busy) + `RD -> AD -> POST` (`AD = SHA256_UPPER(SHA256_UPPER(wa_inner_version + cr_version) + RD)`).
// - Never auto-retry non-idempotent POSTs; send lowercase MACs on wire; block `AclMode == "1"` whitelist; keep `AclMode = "2"`
//   with `""` when removing the last blocked device so `hostapd` does not reload and drop Wi-Fi.
// - SMS writes: `SET_MSG_READ` / `DELETE_SMS` require trailing `;` on `msg_id`; `SEND_SMS` uses UTF-16 4-digit uppercase hex
//   (`encode_type=UNICODE`, `ID=-1`, `sim_slot`, `;`-delimited `YY;MM;DD;HH;mm;ss;+8`) + `sms_cmd_status_info` polling (`4` send / `6` delete).

public actor RouterClient {
    private let transport: RouterHTTPTransport
    private let credentials: CredentialStoring
    private let jsonDecoder = JSONDecoder()
    private var rejectedPasswordDigestByIP: [String: String] = [:]
    private var latchedReadAuthErrorByIP: [String: String] = [:]
    private var lockedOutUntilByIP: [String: Date] = [:]
    private var cachedProfileByIP: [String: ZteDeviceProfile] = [:]
    private var sessionCookieHeaderByIP: [String: String] = [:]
    private var redEncryptKeyByIP: [String: Data] = [:]
    private var lastKnownWaVersionByIP: [String: String] = [:]
    private var lastKnownCrVersionByIP: [String: String] = [:]
    private var hasActiveReadSessionByIP: [String: Bool] = [:]
    private var mu3353PostAuthTelemetryEmptyByIP: [String: Bool] = [:]
    private var redEncryptNegotiationFailedByIP: [String: Bool] = [:]
    private var redEncryptLockedIPs: Set<String> = []
    private var redEncryptWaitersByIP: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var inFlightAuthTaskByIP: [String: Task<(waVersion: String, crVersion: String, isMU3353: Bool), Error>] = [:]
    private var activeAuthBarrierByIP: [String: Task<Void, Never>] = [:]
    private var sessionGeneration: UInt64 = 0
    private let pollSleepNs: UInt64
    private let nowProvider: @Sendable () -> Date

    private struct CachedSmsResult {
        var ip: String
        var listData: Data
        var simListData: Data?
        var capData: Data?
        var redEncryptKey: Data?
        var dayKey: Int
        var tzOffsetSeconds: Int
        var items: [SmsItem]
        var used: Int
        var total: Int
    }
    private var cachedSmsResult: CachedSmsResult?

    public init(
        transport: RouterHTTPTransport = EphemeralRouterHTTPTransport(),
        credentials: CredentialStoring = ClassicKeychainStore(),
        pollSleepNs: UInt64 = 1_000_000_000,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.transport = transport
        self.credentials = credentials
        self.pollSleepNs = pollSleepNs
        self.nowProvider = nowProvider
    }

    public func clearRejectedLatch(for ip: String) {
        rejectedPasswordDigestByIP.removeValue(forKey: ip)
        clearReadAuthLatch(for: ip)
    }

    public func clearReadAuthLatch(for ip: String, resetKeychainDenial: Bool = true) {
        latchedReadAuthErrorByIP.removeValue(forKey: ip)
        lockedOutUntilByIP.removeValue(forKey: ip)
        redEncryptNegotiationFailedByIP.removeValue(forKey: ip)
        if resetKeychainDenial {
            credentials.resetAccessDenial(for: ip)
        }
    }

    private func withRedEncryptLock<T>(ip: String, _ body: () async throws -> T) async rethrows -> T {
        while redEncryptLockedIPs.contains(ip) {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                redEncryptWaitersByIP[ip, default: []].append(continuation)
            }
        }
        redEncryptLockedIPs.insert(ip)
        defer {
            redEncryptLockedIPs.remove(ip)
            if var queue = redEncryptWaitersByIP[ip], !queue.isEmpty {
                let next = queue.removeFirst()
                if queue.isEmpty {
                    redEncryptWaitersByIP.removeValue(forKey: ip)
                } else {
                    redEncryptWaitersByIP[ip] = queue
                }
                next.resume()
            }
        }
        return try await body()
    }

    private func recordReadAuthLatch(for ip: String, error: RouterClientError?, message: String) {
        latchedReadAuthErrorByIP[ip] = message
        if case .lockedOut(let sec) = error {
            lockedOutUntilByIP[ip] = nowProvider().addingTimeInterval(TimeInterval(max(1, sec)))
        } else {
            lockedOutUntilByIP.removeValue(forKey: ip)
        }
    }

    /// Returns the active latched read-auth error message, automatically expiring `.lockedOut` once its cooldown finishes
    /// and dynamically updating the remaining countdown seconds while active.
    private func activeLatchedReadAuthMessage(for ip: String) -> String? {
        if let until = lockedOutUntilByIP[ip] {
            let rem = until.timeIntervalSince(nowProvider())
            if rem <= 0 {
                lockedOutUntilByIP.removeValue(forKey: ip)
                latchedReadAuthErrorByIP.removeValue(forKey: ip)
                return nil
            }
            let remSec = max(1, Int(ceil(rem)))
            return RouterClientError.lockedOut(seconds: remSec).errorDescription
        }
        return latchedReadAuthErrorByIP[ip]
    }

    public func resetSession(preservingIP: String? = nil) {
        if let keepIP = preservingIP {
            if cachedSmsResult?.ip != keepIP {
                cachedSmsResult = nil
            }
            for key in Array(cachedProfileByIP.keys) where key != keepIP {
                cachedProfileByIP.removeValue(forKey: key)
            }
            for key in Array(sessionCookieHeaderByIP.keys) where key != keepIP {
                sessionCookieHeaderByIP.removeValue(forKey: key)
            }
            for key in Array(redEncryptKeyByIP.keys) where key != keepIP {
                redEncryptKeyByIP.removeValue(forKey: key)
            }
            for key in Array(lastKnownWaVersionByIP.keys) where key != keepIP {
                lastKnownWaVersionByIP.removeValue(forKey: key)
            }
            for key in Array(lastKnownCrVersionByIP.keys) where key != keepIP {
                lastKnownCrVersionByIP.removeValue(forKey: key)
            }
            for key in Array(hasActiveReadSessionByIP.keys) where key != keepIP {
                hasActiveReadSessionByIP.removeValue(forKey: key)
            }
            for key in Array(mu3353PostAuthTelemetryEmptyByIP.keys) where key != keepIP {
                mu3353PostAuthTelemetryEmptyByIP.removeValue(forKey: key)
            }
            for key in Array(redEncryptNegotiationFailedByIP.keys) where key != keepIP {
                redEncryptNegotiationFailedByIP.removeValue(forKey: key)
            }
            for key in Array(latchedReadAuthErrorByIP.keys) where key != keepIP {
                latchedReadAuthErrorByIP.removeValue(forKey: key)
            }
            for key in Array(lockedOutUntilByIP.keys) where key != keepIP {
                lockedOutUntilByIP.removeValue(forKey: key)
            }
            for (key, task) in inFlightAuthTaskByIP where key != keepIP {
                task.cancel()
                inFlightAuthTaskByIP.removeValue(forKey: key)
            }
            return
        }

        cachedSmsResult = nil
        sessionGeneration &+= 1
        transport.resetCookies()
        for task in inFlightAuthTaskByIP.values {
            task.cancel()
        }
        inFlightAuthTaskByIP.removeAll()
        cachedProfileByIP.removeAll()
        sessionCookieHeaderByIP.removeAll()
        redEncryptKeyByIP.removeAll()
        lastKnownWaVersionByIP.removeAll()
        lastKnownCrVersionByIP.removeAll()
        hasActiveReadSessionByIP.removeAll()
        mu3353PostAuthTelemetryEmptyByIP.removeAll()
        redEncryptNegotiationFailedByIP.removeAll()
        latchedReadAuthErrorByIP.removeAll()
        lockedOutUntilByIP.removeAll()
    }

    // MARK: - URL Construction

    private func applyMultiModelHeaders(to req: inout URLRequest, ip: String) {
        req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        if cachedProfileByIP[ip]?.family == .f40RedCap {
            req.setValue("close", forHTTPHeaderField: "Connection")
        }
        if let cookie = sessionCookieHeaderByIP[ip], !cookie.isEmpty {
            let existing = req.value(forHTTPHeaderField: "Cookie") ?? ""
            if existing.isEmpty {
                req.setValue(cookie, forHTTPHeaderField: "Cookie")
            }
        }
    }

    private static func extractZsidnCookie(from response: HTTPURLResponse) -> String? {
        for (key, value) in response.allHeaderFields {
            guard let keyStr = key as? String, keyStr.lowercased() == "set-cookie",
                  let valStr = value as? String else {
                continue
            }
            let segments = valStr.split(whereSeparator: { $0 == ";" || $0 == "," }).map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            for seg in segments where seg.lowercased().hasPrefix("zsidn=") {
                let rawVal = String(seg.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !rawVal.isEmpty {
                    return "zsidn=\(rawVal)"
                }
            }
        }
        return nil
    }

    private func makeGetRequest(ip: String, query: String) throws -> URLRequest {
        guard GatewayIPValidator.isValidRFC1918(ip) else {
            throw RouterClientError.invalidGatewayIP
        }
        guard let url = URL(string: "http://\(ip)/goform/goform_get_cmd_process?\(query)") else {
            throw RouterClientError.invalidGatewayIP
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("http://\(ip)/index.html", forHTTPHeaderField: "Referer")
        req.setValue("application/json, text/javascript, */*; q=0.01", forHTTPHeaderField: "Accept")
        applyMultiModelHeaders(to: &req, ip: ip)
        return req
    }

    private func makePostRequest(ip: String, pairs: [(String, String)]) throws -> URLRequest {
        guard GatewayIPValidator.isValidRFC1918(ip) else {
            throw RouterClientError.invalidGatewayIP
        }
        guard let url = URL(string: "http://\(ip)/goform/goform_set_cmd_process") else {
            throw RouterClientError.invalidGatewayIP
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("http://\(ip)/index.html", forHTTPHeaderField: "Referer")
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/javascript, */*; q=0.01", forHTTPHeaderField: "Accept")
        applyMultiModelHeaders(to: &req, ip: ip)
        req.httpBody = RFC3986FormEncoder.encodePairs(pairs)
        return req
    }

    private func sendGet(ip: String, query: String, isWriteContext: Bool = false) async throws -> Data {
        for attempt in 0..<2 {
            let req = try makeGetRequest(ip: ip, query: query)
            do {
                let (data, _) = try await transport.send(req, isWrite: isWriteContext)
                return data
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlErr as URLError where urlErr.code == .cancelled {
                throw CancellationError()
            } catch let e as RouterClientError {
                throw e
            } catch let urlErr as URLError where urlErr.code == .networkConnectionLost && attempt == 0 {
                // Retry idempotent GET once when embedded HTTP/1.0 server drops a reused keep-alive socket
                continue
            } catch let urlErr as URLError {
                if urlErr.code == .notConnectedToInternet || urlErr.code == .networkConnectionLost || urlErr.code == .cannotConnectToHost {
                    throw RouterClientError.networkFailure("无法连接 \(ip)（请检查网络连接或本地网络权限）")
                }
                throw RouterClientError.networkFailure(urlErr.localizedDescription)
            } catch {
                throw RouterClientError.networkFailure(error.localizedDescription)
            }
        }
        throw RouterClientError.networkFailure("无法连接 \(ip)（请检查网络连接或本地网络权限）")
    }

    private func sendPost(
        ip: String,
        pairs: [(String, String)],
        tolerateDisconnectReset: Bool = false
    ) async throws -> (Data, HTTPURLResponse)? {
        let postReq = try makePostRequest(ip: ip, pairs: pairs)
        do {
            // Never auto-retry non-idempotent POSTs
            return try await transport.send(postReq, isWrite: true)
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            throw CancellationError()
        } catch let urlErr as URLError where tolerateDisconnectReset && (urlErr.code == .networkConnectionLost || urlErr.code == .timedOut) {
            // First-time `AclMode: "0" -> "2"` reloads hostapd and briefly resets the Wi-Fi TCP socket
            return nil
        } catch let e as RouterClientError {
            throw e
        } catch let urlErr as URLError {
            if urlErr.code == .timedOut {
                throw RouterClientError.operationTimedOut
            }
            if urlErr.code == .notConnectedToInternet || urlErr.code == .networkConnectionLost || urlErr.code == .cannotConnectToHost {
                throw RouterClientError.networkFailure("无法连接 \(ip)（请检查网络连接或本地网络权限）")
            }
            throw RouterClientError.networkFailure(urlErr.localizedDescription)
        } catch {
            throw RouterClientError.networkFailure(error.localizedDescription)
        }
    }

    private func optionalGetPropagatingCancel(ip: String, query: String) async throws -> Data? {
        do {
            return try await sendGet(ip: ip, query: query)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    // MARK: - Read Queries (Unauthenticated on T760; Reactive Session on F40 RedCap)

    private func cmdList(for profile: ZteDeviceProfile) -> String {
        switch profile.family {
        case .f50Pro:
            // Keep `MU3356` strictly on the 1-RTT `overviewCmdList` fast path; route `MU3353`
            // (F50 Pro Refresh / `BD_CNMU3353*`) through `mu3353CmdList` so `simcard_active_slot_temp_web`,
            // `usim_esim_type`, `ThermSensorTemp_0`, `network_Z5g_CELLINFO_band`, and `Z5g_*` are queried.
            if profile.probedModelName?.uppercased() == "MU3353" {
                return TelemetryParser.mu3353CmdList
            }
            return TelemetryParser.overviewCmdList
        case .f40RedCap:
            return TelemetryParser.f40RedCapCmdList
        case .u30Pro, .v50, .u30, .m3, .f50, .genericZte:
            return TelemetryParser.t760GenericCmdList
        }
    }

    private static func isNonFatalReadAuthError(_ error: RouterClientError) -> Bool {
        switch error {
        case .missingPassword, .badPassword, .badPasswordRepeated, .lockedOut, .duplicateUser, .lcdBusy, .loginFailed:
            return true
        default:
            return false
        }
    }

    private func parseOverviewUsingDecoder(
        data: Data,
        expectedProfile: ZteDeviceProfile?
    ) throws -> ParsedOverviewResult {
        let wire = try TelemetryParser.decodeOverviewWire(data: data, decoder: jsonDecoder)
        return try TelemetryParser.parseOverview(wire: wire, expectedProfile: expectedProfile)
    }

    private static func makeUpdatedProfile(
        from parsed: ParsedOverviewResult,
        previous: ZteDeviceProfile
    ) -> ZteDeviceProfile {
        let hw = !parsed.snapshot.hardwareVersion.isEmpty
            ? parsed.snapshot.hardwareVersion
            : previous.hardwareVersion
        return ZteDeviceProfile(
            family: parsed.snapshot.deviceFamily,
            displayName: parsed.snapshot.deviceDisplayName,
            simSlotScheme: parsed.snapshot.simSlotScheme,
            writeSupportTier: parsed.snapshot.writeSupportTier,
            requiresAuthForRead: parsed.snapshot.requiresAuthForRead,
            defaultSupportedCards: parsed.snapshot.supportedCards,
            probedModelName: previous.probedModelName,
            hardwareVersion: hw
        )
    }

    private func fetchF40Overview(
        ip: String,
        profile: ZteDeviceProfile,
        allowSessionAuth: Bool,
        initialRawData: Data? = nil,
        initialWire: TelemetryParser.OverviewWirePayload? = nil
    ) async throws -> ParsedOverviewResult {
        // Background sampling (`allowSessionAuth == false`) MUST NEVER trigger `LOGIN`!
        if !allowSessionAuth {
            if let initialWire,
               let initialParsed = try? TelemetryParser.parseOverview(wire: initialWire, expectedProfile: profile) {
                if initialParsed.snapshot.isLockedAwaitingReadPassword {
                    hasActiveReadSessionByIP[ip] = false
                }
                return initialParsed
            }
            if let initialRawData,
               let initialParsed = try? parseOverviewUsingDecoder(data: initialRawData, expectedProfile: profile) {
                if initialParsed.snapshot.isLockedAwaitingReadPassword {
                    hasActiveReadSessionByIP[ip] = false
                }
                return initialParsed
            }
            let data = try await sendGet(ip: ip, query: "isTest=false&cmd=\(TelemetryParser.f40RedCapCmdList)&multi_data=1")
            do {
                let parsed = try parseOverviewUsingDecoder(data: data, expectedProfile: profile)
                if parsed.snapshot.isLockedAwaitingReadPassword {
                    hasActiveReadSessionByIP[ip] = false
                }
                return parsed
            } catch TelemetryParser.ParseError.modelMismatch(let found) {
                evictCachedDeviceState(for: ip)
                throw RouterClientError.notF50Pro(found: found)
            } catch {
                throw RouterClientError.networkFailure(error.localizedDescription)
            }
        }

        // Foreground polling (`allowSessionAuth == true`):
        // 1. If we already hold an active F40 read session, directly send `f40RedCapCmdList` (0 `loginfo`, 0 `LOGIN`!).
        if hasActiveReadSessionByIP[ip] == true {
            let data = try await sendGet(ip: ip, query: "isTest=false&cmd=\(TelemetryParser.f40RedCapCmdList)&multi_data=1")
            let parsed: ParsedOverviewResult
            do {
                parsed = try parseOverviewUsingDecoder(data: data, expectedProfile: profile)
            } catch TelemetryParser.ParseError.modelMismatch(let found) {
                evictCachedDeviceState(for: ip)
                throw RouterClientError.notF50Pro(found: found)
            } catch {
                throw RouterClientError.networkFailure(error.localizedDescription)
            }

            if !parsed.snapshot.isLockedAwaitingReadPassword {
                clearReadAuthLatch(for: ip, resetKeychainDenial: false)
                cachedProfileByIP[ip] = Self.makeUpdatedProfile(from: parsed, previous: profile)
                return parsed
            }

            // Session cookie expired (`wa_inner_version` present while `network_type` & `ppp_status` emptied):
            // Clear stale session & cookie jar and perform a single reactive re-login if a saved password exists.
            hasActiveReadSessionByIP[ip] = false
            sessionCookieHeaderByIP.removeValue(forKey: ip)
            transport.resetCookies()
            let genBeforeReauth = sessionGeneration
            guard let savedPwd = credentials.readPassword(for: ip), !savedPwd.isEmpty else {
                if credentials.wasReadDenied(for: ip) {
                    let msg = Self.keychainAccessDeniedPrompt
                    if genBeforeReauth == sessionGeneration {
                        recordReadAuthLatch(for: ip, error: nil, message: msg)
                    }
                    var lockedWithErr = parsed
                    lockedWithErr.snapshot.readAuthErrorMessage = msg
                    return lockedWithErr
                }
                return parsed
            }
            do {
                _ = try await ensureAuthenticated(ip: ip)
                if genBeforeReauth == sessionGeneration {
                    hasActiveReadSessionByIP[ip] = true
                }
            } catch let authErr as RouterClientError where Self.isNonFatalReadAuthError(authErr) {
                let errMsg = authErr.errorDescription ?? authErr.localizedDescription
                if genBeforeReauth == sessionGeneration {
                    recordReadAuthLatch(for: ip, error: authErr, message: errMsg)
                }
                var lockedWithErr = parsed
                lockedWithErr.snapshot.readAuthErrorMessage = errMsg
                return lockedWithErr
            }
            let retryData = try await sendGet(ip: ip, query: "isTest=false&cmd=\(TelemetryParser.f40RedCapCmdList)&multi_data=1")
            var retryParsed: ParsedOverviewResult
            do {
                retryParsed = try parseOverviewUsingDecoder(data: retryData, expectedProfile: profile)
            } catch TelemetryParser.ParseError.modelMismatch(let found) {
                evictCachedDeviceState(for: ip)
                throw RouterClientError.notF50Pro(found: found)
            } catch {
                throw RouterClientError.networkFailure(error.localizedDescription)
            }
            if retryParsed.snapshot.isLockedAwaitingReadPassword {
                // Login returned ok but device still rejected telemetry read: reset active flag, clear stale cookie header, and latch to prevent 2.5s LOGIN loops.
                if genBeforeReauth == sessionGeneration {
                    hasActiveReadSessionByIP[ip] = false
                    sessionCookieHeaderByIP.removeValue(forKey: ip)
                    let msg = "登录成功但设备仍拒绝读取状态，请手动刷新或检查网页后台"
                    recordReadAuthLatch(for: ip, error: nil, message: msg)
                    retryParsed.snapshot.readAuthErrorMessage = msg
                }
            } else if genBeforeReauth == sessionGeneration {
                clearReadAuthLatch(for: ip, resetKeychainDenial: false)
                cachedProfileByIP[ip] = Self.makeUpdatedProfile(from: retryParsed, previous: profile)
            }
            return retryParsed
        }

        // 2. If a previous foreground read-auth attempt already failed (e.g. duplicateUser / lcdBusy / wrong password),
        //    keep showing the original error message WITHOUT hammering `POST LOGIN` every 2.5s until the user refreshes or edits password.
        if let latchedMsg = activeLatchedReadAuthMessage(for: ip) {
            let genAtStart = sessionGeneration
            let data: Data
            if let initialRawData {
                data = (try? await sendGet(ip: ip, query: "isTest=false&cmd=\(TelemetryParser.f40RedCapCmdList)&multi_data=1")) ?? initialRawData
            } else {
                data = try await sendGet(ip: ip, query: "isTest=false&cmd=\(TelemetryParser.f40RedCapCmdList)&multi_data=1")
            }
            do {
                var parsed = try parseOverviewUsingDecoder(data: data, expectedProfile: profile)
                if !parsed.snapshot.isLockedAwaitingReadPassword, genAtStart == sessionGeneration {
                    clearReadAuthLatch(for: ip, resetKeychainDenial: false)
                    hasActiveReadSessionByIP[ip] = true
                    cachedProfileByIP[ip] = Self.makeUpdatedProfile(from: parsed, previous: profile)
                } else {
                    parsed.snapshot.readAuthErrorMessage = latchedMsg
                }
                return parsed
            } catch TelemetryParser.ParseError.modelMismatch(let found) {
                evictCachedDeviceState(for: ip)
                throw RouterClientError.notF50Pro(found: found)
            } catch {
                throw RouterClientError.networkFailure(error.localizedDescription)
            }
        }

        // 3. No active read session yet:
        //    - If no saved password exists: 0 `LOGIN` POSTs, return locked F40 snapshot immediately.
        guard let savedPwd = credentials.readPassword(for: ip), !savedPwd.isEmpty else {
            let denied = credentials.wasReadDenied(for: ip)
            let genAtStart = sessionGeneration
            let data: Data
            if let initialRawData {
                // Send one F40-header GET (`Connection: close` + `X-Requested-With`) or fall back to initialRawData
                data = (try? await sendGet(ip: ip, query: "isTest=false&cmd=\(TelemetryParser.f40RedCapCmdList)&multi_data=1")) ?? initialRawData
            } else {
                data = try await sendGet(ip: ip, query: "isTest=false&cmd=\(TelemetryParser.f40RedCapCmdList)&multi_data=1")
            }
            do {
                var parsed = try parseOverviewUsingDecoder(data: data, expectedProfile: profile)
                if !parsed.snapshot.isLockedAwaitingReadPassword, genAtStart == sessionGeneration {
                    hasActiveReadSessionByIP[ip] = true
                } else if denied {
                    let msg = Self.keychainAccessDeniedPrompt
                    if genAtStart == sessionGeneration {
                        recordReadAuthLatch(for: ip, error: nil, message: msg)
                    }
                    parsed.snapshot.readAuthErrorMessage = msg
                }
                return parsed
            } catch TelemetryParser.ParseError.modelMismatch(let found) {
                evictCachedDeviceState(for: ip)
                throw RouterClientError.notF50Pro(found: found)
            } catch {
                throw RouterClientError.networkFailure(error.localizedDescription)
            }
        }

        //    - Saved password exists: acquire `zsidn` session cookie via single-flight `ensureAuthenticated`, then fetch F40 overview.
        let genBeforeAuth = sessionGeneration
        do {
            _ = try await ensureAuthenticated(ip: ip)
            if genBeforeAuth == sessionGeneration {
                hasActiveReadSessionByIP[ip] = true
            }
        } catch let authErr as RouterClientError where Self.isNonFatalReadAuthError(authErr) {
            let errMsg = authErr.errorDescription ?? authErr.localizedDescription
            if genBeforeAuth == sessionGeneration {
                recordReadAuthLatch(for: ip, error: authErr, message: errMsg)
            }
            do {
                var locked: ParsedOverviewResult
                if let initialWire {
                    locked = try TelemetryParser.parseOverview(wire: initialWire, expectedProfile: profile)
                } else if let initialRawData {
                    locked = try parseOverviewUsingDecoder(data: initialRawData, expectedProfile: profile)
                } else {
                    let fallbackData = try await sendGet(ip: ip, query: "isTest=false&cmd=\(TelemetryParser.f40RedCapCmdList)&multi_data=1")
                    locked = try parseOverviewUsingDecoder(data: fallbackData, expectedProfile: profile)
                }
                locked.snapshot.isLockedAwaitingReadPassword = true
                locked.snapshot.readAuthErrorMessage = errMsg
                return locked
            } catch TelemetryParser.ParseError.modelMismatch(let found) {
                evictCachedDeviceState(for: ip)
                throw RouterClientError.notF50Pro(found: found)
            } catch {
                throw RouterClientError.networkFailure(error.localizedDescription)
            }
        }

        let unlockedData = try await sendGet(ip: ip, query: "isTest=false&cmd=\(TelemetryParser.f40RedCapCmdList)&multi_data=1")
        do {
            var parsed = try parseOverviewUsingDecoder(data: unlockedData, expectedProfile: profile)
            if parsed.snapshot.isLockedAwaitingReadPassword {
                if genBeforeAuth == sessionGeneration {
                    hasActiveReadSessionByIP[ip] = false
                    sessionCookieHeaderByIP.removeValue(forKey: ip)
                    let msg = "登录成功但设备仍拒绝读取状态，请手动刷新或检查网页后台"
                    recordReadAuthLatch(for: ip, error: nil, message: msg)
                    parsed.snapshot.readAuthErrorMessage = msg
                }
            } else if genBeforeAuth == sessionGeneration {
                clearReadAuthLatch(for: ip, resetKeychainDenial: false)
                cachedProfileByIP[ip] = Self.makeUpdatedProfile(from: parsed, previous: profile)
            }
            return parsed
        } catch TelemetryParser.ParseError.modelMismatch(let found) {
            evictCachedDeviceState(for: ip)
            throw RouterClientError.notF50Pro(found: found)
        } catch {
            throw RouterClientError.networkFailure(error.localizedDescription)
        }
    }

    private func cacheKnownVersions(ip: String, wa: String, cr: String) {
        let trimmedWa = wa.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCr = cr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedWa.isEmpty {
            lastKnownWaVersionByIP[ip] = trimmedWa
        }
        if !trimmedCr.isEmpty {
            lastKnownCrVersionByIP[ip] = trimmedCr
        }
    }

    private func evictCachedDeviceState(for ip: String) {
        cachedProfileByIP.removeValue(forKey: ip)
        sessionCookieHeaderByIP.removeValue(forKey: ip)
        redEncryptKeyByIP.removeValue(forKey: ip)
        lastKnownWaVersionByIP.removeValue(forKey: ip)
        lastKnownCrVersionByIP.removeValue(forKey: ip)
        hasActiveReadSessionByIP.removeValue(forKey: ip)
        mu3353PostAuthTelemetryEmptyByIP.removeValue(forKey: ip)
        redEncryptNegotiationFailedByIP.removeValue(forKey: ip)
        latchedReadAuthErrorByIP.removeValue(forKey: ip)
        lockedOutUntilByIP.removeValue(forKey: ip)
        rejectedPasswordDigestByIP.removeValue(forKey: ip)
        if cachedSmsResult?.ip == ip {
            cachedSmsResult = nil
        }
        transport.resetCookies()
    }

    private static let mu3353MissingPasswordPrompt = "焕新版 F50 Pro 需在设置页填写后台管理密码，方可读取流量、设备与短信"
    private static let keychainAccessDeniedPrompt = "钥匙串访问被拒绝，请点击刷新重新授权或在设置页重新保存密码"

    private static func isMU3353Profile(_ profile: ZteDeviceProfile?) -> Bool {
        guard let profile, profile.family == .f50Pro else { return false }
        return profile.probedModelName?.uppercased() == "MU3353"
    }

    private static func isMU3353Model(_ snapshot: OverviewSnapshot, profile: ZteDeviceProfile? = nil) -> Bool {
        guard (profile?.family ?? snapshot.deviceFamily) == .f50Pro else { return false }
        if snapshot.modelName.uppercased() == "MU3353" { return true }
        if profile?.probedModelName?.uppercased() == "MU3353" { return true }
        return snapshot.firmwareVersion.uppercased().contains("MU3353")
    }

    private static func isMU3353PartialReadLocked(
        _ parsed: ParsedOverviewResult,
        profile: ZteDeviceProfile? = nil
    ) -> Bool {
        guard isMU3353Model(parsed.snapshot, profile: profile) else { return false }
        if parsed.loginfo.lowercased() == "ok" {
            return false
        }
        return parsed.rxBytes == nil
            && parsed.txBytes == nil
            && parsed.snapshot.crVersion.isEmpty
    }

    private func fetchMU3353PostAuthOverview(
        ip: String,
        profile: ZteDeviceProfile,
        genBeforeAuth: UInt64
    ) async throws -> ParsedOverviewResult {
        let retryData = try await sendGet(ip: ip, query: "isTest=false&cmd=\(TelemetryParser.mu3353CmdList)&multi_data=1")
        let retryWire: TelemetryParser.OverviewWirePayload
        do {
            retryWire = try TelemetryParser.decodeOverviewWire(data: retryData, decoder: jsonDecoder)
        } catch {
            throw RouterClientError.networkFailure(error.localizedDescription)
        }
        var refinedProfile = profile
        var retryParsed: ParsedOverviewResult
        do {
            retryParsed = try TelemetryParser.parseOverview(wire: retryWire, expectedProfile: refinedProfile)
        } catch TelemetryParser.ParseError.modelMismatch(let found) {
            evictCachedDeviceState(for: ip)
            throw RouterClientError.notF50Pro(found: found)
        } catch {
            throw RouterClientError.networkFailure(error.localizedDescription)
        }

        let stillEmpty = Self.isMU3353PartialReadLocked(retryParsed, profile: refinedProfile)
        if !stillEmpty {
            // If pre-login responses hid SIM capability flags or hardware_version, do one post-auth probe to recover them.
            if (refinedProfile.hardwareVersion ?? "").isEmpty,
               let probeData = try await optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=\(TelemetryParser.probeCmdList)&multi_data=1"),
               let probeWire = try? TelemetryParser.decodeOverviewWire(data: probeData, decoder: jsonDecoder),
               let probed = try? TelemetryParser.identifyProfile(from: probeWire, fallbackProfile: refinedProfile) {
                refinedProfile = probed
                if let reparsed = try? TelemetryParser.parseOverview(wire: retryWire, expectedProfile: refinedProfile) {
                    retryParsed = reparsed
                }
            }
            if genBeforeAuth == sessionGeneration {
                hasActiveReadSessionByIP[ip] = true
                mu3353PostAuthTelemetryEmptyByIP.removeValue(forKey: ip)
                latchedReadAuthErrorByIP.removeValue(forKey: ip)
                lockedOutUntilByIP.removeValue(forKey: ip)
                cachedProfileByIP[ip] = Self.makeUpdatedProfile(from: retryParsed, previous: refinedProfile)
                cacheKnownVersions(ip: ip, wa: retryParsed.snapshot.firmwareVersion, cr: retryParsed.snapshot.crVersion)
            }
        } else if genBeforeAuth == sessionGeneration {
            // Even after LOGIN, MU3353 still returned empty slot/traffic/cr_version: latch for this session to avoid repeated LOGINs.
            hasActiveReadSessionByIP[ip] = false
            mu3353PostAuthTelemetryEmptyByIP[ip] = true
            cachedProfileByIP[ip] = Self.makeUpdatedProfile(from: retryParsed, previous: refinedProfile)
        }
        return retryParsed
    }

    /// Opportunistic single-shot session read strictly scoped to `MU3353` (F50 Pro Refresh).
    /// NEVER triggers on `MU3356`, closed-popover background polling (`allowSessionAuth == false`), or without a saved password.
    private func maybeUnlockMU3353Overview(
        ip: String,
        parsed: ParsedOverviewResult,
        profile: ZteDeviceProfile,
        allowSessionAuth: Bool,
        usedCookieHeader: String?
    ) async throws -> ParsedOverviewResult {
        guard Self.isMU3353PartialReadLocked(parsed, profile: profile) else {
            hasActiveReadSessionByIP[ip] = true
            clearReadAuthLatch(for: ip, resetKeychainDenial: false)
            return parsed
        }
        guard allowSessionAuth else {
            return parsed
        }
        if let latchedMsg = activeLatchedReadAuthMessage(for: ip) {
            var locked = parsed
            locked.snapshot.readAuthErrorMessage = latchedMsg
            return locked
        }
        if mu3353PostAuthTelemetryEmptyByIP[ip] == true {
            return parsed
        }
        guard let savedPwd = credentials.readPassword(for: ip), !savedPwd.isEmpty else {
            var locked = parsed
            if credentials.wasReadDenied(for: ip) {
                let msg = Self.keychainAccessDeniedPrompt
                recordReadAuthLatch(for: ip, error: nil, message: msg)
                locked.snapshot.readAuthErrorMessage = msg
            } else {
                locked.snapshot.readAuthErrorMessage = Self.mu3353MissingPasswordPrompt
            }
            return locked
        }

        let currentCookie = sessionCookieHeaderByIP[ip]
        let authInFlight = (inFlightAuthTaskByIP[ip] != nil || activeAuthBarrierByIP[ip] != nil)

        // If a concurrent task (e.g. a write action or overlapping refresh) already installed a fresh `zsidn`
        // cookie while our `GET` was in flight, reuse it directly without wiping the active write cookie.
        if !authInFlight, let currentCookie, !currentCookie.isEmpty, currentCookie != usedCookieHeader {
            return try await fetchMU3353PostAuthOverview(
                ip: ip,
                profile: profile,
                genBeforeAuth: sessionGeneration
            )
        }

        if !authInFlight, currentCookie == usedCookieHeader,
           (hasActiveReadSessionByIP[ip] == true || currentCookie != nil) {
            hasActiveReadSessionByIP[ip] = false
            sessionCookieHeaderByIP.removeValue(forKey: ip)
            redEncryptKeyByIP.removeValue(forKey: ip)
            transport.resetCookies()
        }

        let genBeforeAuth = sessionGeneration
        do {
            _ = try await ensureAuthenticated(ip: ip)
        } catch let authErr as RouterClientError where Self.isNonFatalReadAuthError(authErr) {
            let errMsg = authErr.errorDescription ?? authErr.localizedDescription
            if genBeforeAuth == sessionGeneration {
                recordReadAuthLatch(for: ip, error: authErr, message: errMsg)
            }
            var locked = parsed
            locked.snapshot.readAuthErrorMessage = errMsg
            return locked
        }

        return try await fetchMU3353PostAuthOverview(ip: ip, profile: profile, genBeforeAuth: genBeforeAuth)
    }

    public func fetchOverview(ip: String, allowSessionAuth: Bool = true) async throws -> ParsedOverviewResult {
        if let cached = cachedProfileByIP[ip] {
            if cached.family == .f40RedCap {
                return try await fetchF40Overview(ip: ip, profile: cached, allowSessionAuth: allowSessionAuth)
            }
            let usedCookieHeader = sessionCookieHeaderByIP[ip]
            let query = "isTest=false&cmd=\(cmdList(for: cached))&multi_data=1"
            let data = try await sendGet(ip: ip, query: query)
            do {
                let parsed = try parseOverviewUsingDecoder(data: data, expectedProfile: cached)
                let sameCmdRoute: Bool = {
                    guard parsed.snapshot.deviceFamily == cached.family else { return false }
                    if cached.family == .f50Pro {
                        let prevIs3353 = (cached.probedModelName?.uppercased() == "MU3353")
                        let curIs3353 = Self.isMU3353Model(parsed.snapshot)
                        if curIs3353 != prevIs3353 { return false }
                    }
                    return true
                }()
                if sameCmdRoute {
                    let updatedProfile = Self.makeUpdatedProfile(from: parsed, previous: cached)
                    cachedProfileByIP[ip] = updatedProfile
                    cacheKnownVersions(ip: ip, wa: parsed.snapshot.firmwareVersion, cr: parsed.snapshot.crVersion)
                    if Self.isMU3353Model(parsed.snapshot, profile: updatedProfile) {
                        return try await maybeUnlockMU3353Overview(
                            ip: ip,
                            parsed: parsed,
                            profile: updatedProfile,
                            allowSessionAuth: allowSessionAuth,
                            usedCookieHeader: usedCookieHeader
                        )
                    }
                    return parsed
                }
                // Device at `ip` changed to a different ZTE family or cmd-list variant: invalidate cache and fall through to re-identify
                evictCachedDeviceState(for: ip)
            } catch TelemetryParser.ParseError.modelMismatch(let found) {
                evictCachedDeviceState(for: ip)
                throw RouterClientError.notF50Pro(found: found)
            } catch {
                throw RouterClientError.networkFailure(error.localizedDescription)
            }
        }

        // Cold-start first GET: ALWAYS send the 37-field `overviewCmdList` (`MU3356` 1-RTT single-decode fast path!)
        let firstQuery = "isTest=false&cmd=\(TelemetryParser.overviewCmdList)&multi_data=1"
        let firstData = try await sendGet(ip: ip, query: firstQuery)

        let firstWire: TelemetryParser.OverviewWirePayload
        do {
            firstWire = try TelemetryParser.decodeOverviewWire(data: firstData, decoder: jsonDecoder)
        } catch {
            throw RouterClientError.networkFailure(error.localizedDescription)
        }
        let coldStartHardwareVersion = firstWire.string("hardware_version")

        let initialProfile: ZteDeviceProfile
        do {
            initialProfile = try TelemetryParser.identifyProfile(from: firstWire)
        } catch TelemetryParser.ParseError.modelMismatch(let found) {
            if found.isEmpty,
               TelemetryParser.hasUnauthenticatedZteHint(wire: firstWire),
               let probeData = try? await sendGet(ip: ip, query: "isTest=false&cmd=\(TelemetryParser.probeCmdList)&multi_data=1"),
               let probeWire = try? TelemetryParser.decodeOverviewWire(data: probeData, decoder: jsonDecoder),
               var probed = try? TelemetryParser.identifyProfile(from: probeWire) {
                if (probed.hardwareVersion ?? "").isEmpty && !coldStartHardwareVersion.isEmpty {
                    probed.hardwareVersion = coldStartHardwareVersion
                }
                initialProfile = probed
            } else {
                throw RouterClientError.notF50Pro(found: found)
            }
        } catch {
            throw RouterClientError.networkFailure(error.localizedDescription)
        }

        // Fast-path: `MU3356` (and `.f50Pro` profiles routed to `overviewCmdList`) completes in 1 single GET & 1 JSON decode!
        if cmdList(for: initialProfile) == TelemetryParser.overviewCmdList,
           let fastParsed = try? TelemetryParser.parseOverview(wire: firstWire, expectedProfile: initialProfile) {
            cachedProfileByIP[ip] = Self.makeUpdatedProfile(from: fastParsed, previous: initialProfile)
            return fastParsed
        }

        // Non-`MU3356` ZTE model: refine via `probeCmdList` if family fell back to `.genericZte` (in case `device_market_name` / `battery_exist` distinguishes it)
        var resolvedProfile = initialProfile
        if resolvedProfile.family == .genericZte,
           let probeData = try? await sendGet(ip: ip, query: "isTest=false&cmd=\(TelemetryParser.probeCmdList)&multi_data=1"),
           let probeWire = try? TelemetryParser.decodeOverviewWire(data: probeData, decoder: jsonDecoder),
           let refined = try? TelemetryParser.identifyProfile(from: probeWire, fallbackProfile: resolvedProfile) {
            resolvedProfile = refined
        }
        if (resolvedProfile.hardwareVersion ?? "").isEmpty && !coldStartHardwareVersion.isEmpty {
            resolvedProfile.hardwareVersion = coldStartHardwareVersion
        }
        cachedProfileByIP[ip] = resolvedProfile

        if resolvedProfile.family == .f40RedCap {
            return try await fetchF40Overview(
                ip: ip,
                profile: resolvedProfile,
                allowSessionAuth: allowSessionAuth,
                initialRawData: firstData,
                initialWire: firstWire
            )
        }

        let usedCookieHeader = sessionCookieHeaderByIP[ip]
        let secondQuery = "isTest=false&cmd=\(cmdList(for: resolvedProfile))&multi_data=1"
        let secondData = try await sendGet(ip: ip, query: secondQuery)
        let parsed: ParsedOverviewResult
        do {
            parsed = try parseOverviewUsingDecoder(data: secondData, expectedProfile: resolvedProfile)
        } catch TelemetryParser.ParseError.modelMismatch(let found) {
            evictCachedDeviceState(for: ip)
            throw RouterClientError.notF50Pro(found: found)
        } catch {
            throw RouterClientError.networkFailure(error.localizedDescription)
        }
        let updatedProfile = Self.makeUpdatedProfile(from: parsed, previous: resolvedProfile)
        cachedProfileByIP[ip] = updatedProfile
        cacheKnownVersions(ip: ip, wa: parsed.snapshot.firmwareVersion, cr: parsed.snapshot.crVersion)
        if Self.isMU3353Model(parsed.snapshot, profile: updatedProfile) {
            return try await maybeUnlockMU3353Overview(
                ip: ip,
                parsed: parsed,
                profile: updatedProfile,
                allowSessionAuth: allowSessionAuth,
                usedCookieHeader: usedCookieHeader
            )
        }
        return parsed
    }

    public func fetchDevicesAndAcl(
        ip: String,
        rawStations: [RawStationEntry],
        userIpAddr: String,
        localIdentity: LocalNetworkIdentity
    ) async throws -> (online: [ConnectedDevice], blocked: [BlockedDevice], acl: TelemetryParser.AclWireResponse) {
        let isF40 = (cachedProfileByIP[ip]?.family == .f40RedCap)
        let isMU3353 = Self.isMU3353Profile(cachedProfileByIP[ip])
        var effectiveStations = rawStations

        let hData: Data?
        let aData: Data?
        if isF40 {
            // Sequential sub-queries with independent graceful degradation for single-threaded HTTP/1.0 embedded server
            hData = try await optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=hostNameList")
            aData = try await optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=queryDeviceAccessControlList")
        } else if isMU3353 && rawStations.isEmpty {
            // `MU3353` (`USE_NEW_NV: true`) always returns `"station_list": ""` when `multi_data=1` is passed;
            // `/js/service.js` (`b()` / `A()`) queries standalone `cmd=station_list` & `cmd=lan_station_list` without `multi_data=1`.
            if hasActiveReadSessionByIP[ip] != true,
               mu3353PostAuthTelemetryEmptyByIP[ip] != true,
               activeLatchedReadAuthMessage(for: ip) == nil {
                if let savedPwd = credentials.readPassword(for: ip), !savedPwd.isEmpty {
                    let genBeforeAuth = sessionGeneration
                    do {
                        _ = try await ensureAuthenticated(ip: ip)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch let authErr as RouterClientError where Self.isNonFatalReadAuthError(authErr) {
                        if genBeforeAuth == sessionGeneration {
                            recordReadAuthLatch(
                                for: ip,
                                error: authErr,
                                message: authErr.errorDescription ?? authErr.localizedDescription
                            )
                        }
                    } catch {}
                } else if credentials.wasReadDenied(for: ip) {
                    recordReadAuthLatch(for: ip, error: nil, message: Self.keychainAccessDeniedPrompt)
                }
            }
            async let hostTask = optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=hostNameList")
            async let aclTask = optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=queryDeviceAccessControlList")
            async let staTask = optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=station_list")
            async let lanStaTask = optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=lan_station_list")
            let (h, a, sData, lsData) = try await (hostTask, aclTask, staTask, lanStaTask)
            hData = h
            aData = a
            var seenMacs = Set<String>()
            var combined: [RawStationEntry] = []
            for blob in [sData, lsData] {
                guard let blob,
                      let wire = try? TelemetryParser.decodeOverviewWire(data: blob, decoder: jsonDecoder) else {
                    continue
                }
                for entry in wire.mergedStations() {
                    if let rawMac = entry.mac_addr?.trimmed,
                       let norm = MacAddressHelper.normalize(rawMac) {
                        if !seenMacs.insert(norm.wireLower).inserted {
                            continue
                        }
                    }
                    combined.append(entry)
                }
            }
            effectiveStations = combined
        } else {
            async let hostTask = optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=hostNameList")
            async let aclTask = optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=queryDeviceAccessControlList")
            (hData, aData) = try await (hostTask, aclTask)
        }

        let hostLookup = hData.map { TelemetryParser.parseHostNameLookup(data: $0, decoder: jsonDecoder) } ?? (exact: [:], lower: [:])
        let acl = aData.flatMap { try? jsonDecoder.decode(TelemetryParser.AclWireResponse.self, from: $0) }
            ?? TelemetryParser.AclWireResponse(aclMode: "0", hasCompleteFields: false)
        let blocked = TelemetryParser.parseBlacklistEntries(acl: acl, hostNameOverrides: hostLookup.lower)
        let activeBlockedMacs = acl.aclMode == "2" ? Set(blocked.map(\.wireMac)) : Set<String>()
        let online = TelemetryParser.parseConnectedDevices(
            stations: effectiveStations,
            hostNameOverrides: hostLookup.lower,
            exactHostNameOverrides: hostLookup.exact,
            userIpAddr: userIpAddr,
            localIPv4s: localIdentity.ipv4Addresses,
            localMacsLower: localIdentity.macAddressesLower
        ).filter { $0.isSelf || !activeBlockedMacs.contains($0.wireMac) }
        return (online, blocked, acl)
    }

    public func fetchSmsAndCapacity(ip: String, now: Date = Date()) async throws -> (items: [SmsItem], used: Int, total: Int) {
        let isMU3353 = Self.isMU3353Profile(cachedProfileByIP[ip])
        if isMU3353, redEncryptKeyByIP[ip] == nil,
           mu3353PostAuthTelemetryEmptyByIP[ip] != true,
           redEncryptNegotiationFailedByIP[ip] != true,
           activeLatchedReadAuthMessage(for: ip) == nil {
            if let savedPwd = credentials.readPassword(for: ip), !savedPwd.isEmpty {
                let genBeforeAuth = sessionGeneration
                do {
                    _ = try await ensureAuthenticated(ip: ip)
                    if genBeforeAuth == sessionGeneration && redEncryptKeyByIP[ip] == nil {
                        redEncryptNegotiationFailedByIP[ip] = true
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch let authErr as RouterClientError where Self.isNonFatalReadAuthError(authErr) {
                    if genBeforeAuth == sessionGeneration {
                        recordReadAuthLatch(
                            for: ip,
                            error: authErr,
                            message: authErr.errorDescription ?? authErr.localizedDescription
                        )
                    }
                } catch {}
            } else if credentials.wasReadDenied(for: ip) {
                recordReadAuthLatch(for: ip, error: nil, message: Self.keychainAccessDeniedPrompt)
            }
        }

        let smsQuery = "isTest=false&cmd=sms_data_total&page=0&data_per_page=500&mem_store=1&tags=10&order_by=order%20by%20id%20desc"
        let simSmsQuery = "isTest=false&cmd=sms_data_total&page=0&data_per_page=200&mem_store=0&tags=10&order_by=order%20by%20id%20desc"
        let isF40 = (cachedProfileByIP[ip]?.family == .f40RedCap)
        var lData: Data
        let cData: Data?
        if isF40 {
            lData = try await sendGet(ip: ip, query: smsQuery)
            cData = try await optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=sms_capacity_info")
        } else {
            async let listTask = sendGet(ip: ip, query: smsQuery)
            async let capTask = optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=sms_capacity_info")
            lData = try await listTask
            cData = try await capTask
        }

        let capDetails = cData.flatMap { TelemetryParser.parseSmsCapacityDetails(data: $0, decoder: jsonDecoder) }
        var simListData: Data? = nil
        if isMU3353, (capDetails?.simUsed ?? 0) > 0 {
            simListData = try await optionalGetPropagatingCancel(ip: ip, query: simSmsQuery)
        }

        var activeRedKey = redEncryptKeyByIP[ip]
        let cal = Calendar.autoupdatingCurrent
        let comps = cal.dateComponents([.year, .month, .day], from: now)
        let curDayKey = (comps.year ?? 1970) * 10_000 + (comps.month ?? 1) * 100 + (comps.day ?? 1)
        let tzOffset = cal.timeZone.secondsFromGMT(for: now)
        if let cached = cachedSmsResult,
           cached.ip == ip,
           cached.dayKey == curDayKey,
           cached.tzOffsetSeconds == tzOffset,
           cached.redEncryptKey == activeRedKey,
           cached.listData == lData,
           cached.simListData == simListData,
           cached.capData == cData {
            return (cached.items, cached.used, cached.total)
        }

        var parsedSms = TelemetryParser.parseSmsListWithStatus(
            data: lData,
            now: now,
            redEncryptKey: activeRedKey,
            decoder: jsonDecoder
        )
        var parsedSimSms: (items: [SmsItem], hadDecryptionFailure: Bool) = ([], false)
        if let sData = simListData {
            parsedSimSms = TelemetryParser.parseSmsListWithStatus(
                data: sData,
                now: now,
                redEncryptKey: activeRedKey,
                decoder: jsonDecoder
            )
        }
        // If `MU3353` session key rotated or timed out between overview and SMS fetch, re-negotiate once and retry
        if isMU3353, (parsedSms.hadDecryptionFailure || parsedSimSms.hadDecryptionFailure),
           mu3353PostAuthTelemetryEmptyByIP[ip] != true,
           redEncryptNegotiationFailedByIP[ip] != true,
           activeLatchedReadAuthMessage(for: ip) == nil {
            // Wait for any in-flight `sendSms` RED_ENCRYPT write on this IP to finish before inspecting/clearing the key.
            await withRedEncryptLock(ip: ip) {}
            var refreshedKey: Data? = nil
            if let currentKey = redEncryptKeyByIP[ip], currentKey != activeRedKey {
                refreshedKey = currentKey
            } else if let savedPwd = credentials.readPassword(for: ip), !savedPwd.isEmpty {
                let genBeforeRetry = sessionGeneration
                redEncryptKeyByIP.removeValue(forKey: ip)
                do {
                    _ = try await ensureAuthenticated(ip: ip)
                    if genBeforeRetry == sessionGeneration {
                        refreshedKey = redEncryptKeyByIP[ip]
                        if refreshedKey == nil {
                            redEncryptNegotiationFailedByIP[ip] = true
                        }
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch let authErr as RouterClientError where Self.isNonFatalReadAuthError(authErr) {
                    if genBeforeRetry == sessionGeneration {
                        recordReadAuthLatch(
                            for: ip,
                            error: authErr,
                            message: authErr.errorDescription ?? authErr.localizedDescription
                        )
                    }
                } catch {}
            } else if credentials.wasReadDenied(for: ip) {
                recordReadAuthLatch(for: ip, error: nil, message: Self.keychainAccessDeniedPrompt)
            }

            if let refreshedKey {
                activeRedKey = refreshedKey
                if let retryList = try? await sendGet(ip: ip, query: smsQuery) {
                    lData = retryList
                }
                parsedSms = TelemetryParser.parseSmsListWithStatus(
                    data: lData,
                    now: now,
                    redEncryptKey: activeRedKey,
                    decoder: jsonDecoder
                )
                if simListData != nil {
                    simListData = try await optionalGetPropagatingCancel(ip: ip, query: simSmsQuery)
                    if let sData = simListData {
                        parsedSimSms = TelemetryParser.parseSmsListWithStatus(
                            data: sData,
                            now: now,
                            redEncryptKey: activeRedKey,
                            decoder: jsonDecoder
                        )
                    }
                }
                if parsedSms.hadDecryptionFailure || parsedSimSms.hadDecryptionFailure {
                    redEncryptNegotiationFailedByIP[ip] = true
                }
            }
        }

        var items = parsedSms.items
        if !parsedSimSms.items.isEmpty {
            var seenIds = Set(items.map(\.id))
            for simItem in parsedSimSms.items where seenIds.insert(simItem.id).inserted {
                items.append(simItem)
            }
            items.sort { a, b in
                if let ia = Int(a.id), let ib = Int(b.id), ia != ib {
                    return ia > ib
                }
                return a.id > b.id
            }
        }
        let totalCap = capDetails?.nvTotal ?? 150
        let reportedUsed = capDetails?.nvUsed ?? items.count
        let result = (items: items, used: max(reportedUsed, 0), total: totalCap)
        cachedSmsResult = CachedSmsResult(
            ip: ip,
            listData: lData,
            simListData: simListData,
            capData: cData,
            redEncryptKey: activeRedKey,
            dayKey: curDayKey,
            tzOffsetSeconds: tzOffset,
            items: result.items,
            used: result.used,
            total: result.total
        )
        return result
    }

    private static func isDiagnosticValueEmpty(_ value: Any) -> Bool {
        if value is NSNull {
            return true
        }
        if let str = value as? String {
            return str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if let arr = value as? [Any] {
            return arr.isEmpty
        }
        if let dict = value as? [String: Any] {
            return dict.isEmpty
        }
        return false
    }

    private static func mergeDiagnosticJSON(_ incoming: [String: Any], into target: inout [String: Any]) {
        for (k, v) in incoming {
            if let existing = target[k] {
                if isDiagnosticValueEmpty(existing) && !isDiagnosticValueEmpty(v) {
                    target[k] = v
                }
            } else {
                target[k] = v
            }
        }
    }

    public func fetchRedactedDiagnosticJSON(ip: String) async throws -> String {
        let targetCmd: String = {
            if let cached = cachedProfileByIP[ip] {
                return cmdList(for: cached)
            }
            return TelemetryParser.t760GenericCmdList
        }()
        let mainData = try await sendGet(ip: ip, query: "isTest=false&cmd=\(targetCmd)&multi_data=1")
        var mergedData = mainData
        if var combined = (try? JSONSerialization.jsonObject(with: mainData)) as? [String: Any] {
            let allCandidates: [String] = [
                TelemetryParser.overviewCmdList,
                TelemetryParser.probeCmdList,
                TelemetryParser.diagnosticRadioTrafficCmdList,
                TelemetryParser.diagnosticSimExtraCmdList,
                TelemetryParser.t760GenericCmdList
            ]
            let supplementaryLists = Array(allCandidates.filter { $0 != targetCmd }.prefix(4))

            for extraCmd in supplementaryLists {
                if let extraData = try await optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=\(extraCmd)&multi_data=1"),
                   let extraObj = (try? JSONSerialization.jsonObject(with: extraData)) as? [String: Any] {
                    Self.mergeDiagnosticJSON(extraObj, into: &combined)
                }
            }

            if let combinedData = try? JSONSerialization.data(withJSONObject: combined) {
                mergedData = combinedData
            }
        }
        guard let redacted = TelemetryParser.redactDiagnosticPayload(data: mergedData) else {
            throw RouterClientError.networkFailure("无法解析设备诊断数据")
        }
        return redacted
    }

    // MARK: - Single-Flight Pre-Write Auth & AD Signing

    private struct PreAuthCheckResponse: Decodable {
        var model_name: FlexibleScalar?
        var device_market_name: FlexibleScalar?
        var wa_inner_version: FlexibleScalar?
        var cr_version: FlexibleScalar?
        var loginfo: FlexibleScalar?
        var login_lock_time: FlexibleScalar?
        var psw_fail_num_str: FlexibleScalar?
    }

    private struct NonceResponse: Decodable {
        var LD: FlexibleScalar?
        var RD: FlexibleScalar?
        var result: FlexibleScalar?
        var web_crt_get: FlexibleScalar?
        var wa_inner_version: FlexibleScalar?
        var cr_version: FlexibleScalar?
    }

    /// Verifies supported ZTE gateway BEFORE touching credentials; optionally tests/authenticates when password is provided.
    /// On F40 (`isLockedAwaitingReadPassword == true`), immediately re-fetches `fetchOverview` after explicit password login to return the unlocked snapshot!
    public func verifyGatewayAndOptionalAuth(
        ip: String,
        explicitPassword: String?,
        allowUnverifiedWrites: Bool = false
    ) async throws -> ParsedOverviewResult {
        clearReadAuthLatch(for: ip)
        let hasExplicit = !(explicitPassword ?? "").isEmpty
        let overview = try await fetchOverview(ip: ip, allowSessionAuth: !hasExplicit)
        if let pwd = explicitPassword, !pwd.isEmpty {
            let genBeforeAuth = sessionGeneration
            _ = try await ensureAuthenticated(
                ip: ip,
                overridePassword: pwd,
                allowUnverifiedWrites: allowUnverifiedWrites
            )
            if genBeforeAuth == sessionGeneration {
                clearReadAuthLatch(for: ip)
                mu3353PostAuthTelemetryEmptyByIP.removeValue(forKey: ip)
            }
            if overview.snapshot.isLockedAwaitingReadPassword {
                return try await fetchOverview(ip: ip)
            }
            if Self.isMU3353PartialReadLocked(overview, profile: cachedProfileByIP[ip]),
               let profile = cachedProfileByIP[ip] {
                return try await fetchMU3353PostAuthOverview(
                    ip: ip,
                    profile: profile,
                    genBeforeAuth: genBeforeAuth
                )
            }
        }
        return overview
    }

    private func ensureAuthenticated(
        ip: String,
        overridePassword: String? = nil,
        allowUnverifiedWrites: Bool = false
    ) async throws -> (waVersion: String, crVersion: String, isMU3353: Bool) {
        if overridePassword == nil {
            if let inFlight = inFlightAuthTaskByIP[ip] {
                if let cached = cachedProfileByIP[ip],
                   cached.writeSupportTier == .unverifiedReadOnly,
                   !allowUnverifiedWrites {
                    throw RouterClientError.unverifiedModelWriteBlocked(cached.displayName)
                }
                return try await inFlight.value
            }
            while let barrier = activeAuthBarrierByIP[ip] {
                await barrier.value
                if let inFlight = inFlightAuthTaskByIP[ip] {
                    if let cached = cachedProfileByIP[ip],
                       cached.writeSupportTier == .unverifiedReadOnly,
                       !allowUnverifiedWrites {
                        throw RouterClientError.unverifiedModelWriteBlocked(cached.displayName)
                    }
                    return try await inFlight.value
                }
            }
        } else {
            // Explicit password verification (`overridePassword != nil`) strictly waits for any active `LD -> LOGIN`
            // on the same IP before acquiring its own single-use `LD` nonce!
            while let barrier = activeAuthBarrierByIP[ip] {
                await barrier.value
            }
        }

        let expectedGen = sessionGeneration
        let task = Task<(waVersion: String, crVersion: String, isMU3353: Bool), Error> {
            try await self.performEnsureAuthenticated(
                ip: ip,
                overridePassword: overridePassword,
                allowUnverifiedWrites: allowUnverifiedWrites,
                expectedGen: expectedGen
            )
        }
        let barrier = Task<Void, Never> {
            _ = try? await task.value
        }
        activeAuthBarrierByIP[ip] = barrier
        if overridePassword == nil {
            inFlightAuthTaskByIP[ip] = task
        }
        defer {
            if overridePassword == nil, inFlightAuthTaskByIP[ip] == task {
                inFlightAuthTaskByIP.removeValue(forKey: ip)
            }
            if activeAuthBarrierByIP[ip] == barrier {
                activeAuthBarrierByIP.removeValue(forKey: ip)
            }
        }
        return try await task.value
    }

    /// Escapes raw unescaped LF/CR/TAB control characters inside JSON string literals
    /// (defends against embedded C firmwares printing raw multi-line PEMs into `web_crt_get` JSON).
    private static func sanitizeUnescapedJsonControlChars(_ data: Data) -> Data {
        var out = Data()
        out.reserveCapacity(data.count + 32)
        var inString = false
        var escaped = false
        for byte in data {
            if inString {
                if escaped {
                    out.append(byte)
                    escaped = false
                } else if byte == 0x5C { // '\\'
                    out.append(byte)
                    escaped = true
                } else if byte == 0x22 { // '"'
                    out.append(byte)
                    inString = false
                } else if byte == 0x0A { // '\n'
                    out.append(0x5C)
                    out.append(0x6E)
                } else if byte == 0x0D { // '\r'
                    out.append(0x5C)
                    out.append(0x72)
                } else if byte == 0x09 { // '\t'
                    out.append(0x5C)
                    out.append(0x74)
                } else if byte < 0x20 {
                    continue
                } else {
                    out.append(byte)
                }
            } else {
                if byte == 0x22 {
                    inString = true
                }
                out.append(byte)
            }
        }
        return out
    }

    private func decodeWebCrtResponse(from data: Data) -> NonceResponse? {
        // Always escape raw control chars inside JSON string literals BEFORE decoding `NonceResponse`,
        // because `FlexibleScalar` swallows per-field `String` decode errors into `""` without throwing at the top level!
        let prepared: Data = data.contains(where: { $0 < 0x20 })
            ? Self.sanitizeUnescapedJsonControlChars(data)
            : data
        return try? jsonDecoder.decode(NonceResponse.self, from: prepared)
    }

    private func refreshPostAuthVersionsIfNeeded(ip: String, wa: inout String, cr: inout String) async {
        if (wa.isEmpty || cr.isEmpty),
           let postVerData = try? await sendGet(
               ip: ip,
               query: "isTest=false&cmd=wa_inner_version,cr_version&multi_data=1",
               isWriteContext: true
           ),
           let postVer = try? jsonDecoder.decode(PreAuthCheckResponse.self, from: postVerData) {
            let refreshedWa = postVer.wa_inner_version?.trimmed ?? ""
            let refreshedCr = postVer.cr_version?.trimmed ?? ""
            if !refreshedWa.isEmpty { wa = refreshedWa }
            if !refreshedCr.isEmpty { cr = refreshedCr }
        }
        if wa.isEmpty, let cachedWa = lastKnownWaVersionByIP[ip], !cachedWa.isEmpty {
            wa = cachedWa
        }
        if cr.isEmpty, let cachedCr = lastKnownCrVersionByIP[ip], !cachedCr.isEmpty {
            cr = cachedCr
        }
        cacheKnownVersions(ip: ip, wa: wa, cr: cr)
    }

    private enum RedEncryptNegotiationResult {
        case success(Data)
        case failure(String)
    }

    /// Negotiates `MU3353` `IS_SUPPORT_RED_ENCRYPT` session AES-256-GCM key via `web_crt_get -> RSA PKCS#1 v1.5 -> web_http_enstr_set`.
    /// Returns the negotiated 32-byte AES key on success, or a secret-free diagnostic stage message on failure.
    /// Propagates `CancellationError` instead of swallowing task cancellation.
    @discardableResult
    private func negotiateRedEncryptKeyIfNeeded(
        ip: String,
        wa: inout String,
        cr: inout String,
        expectedGen: UInt64,
        holdingRedLock: Bool = false
    ) async throws -> RedEncryptNegotiationResult {
        var localWa = wa
        var localCr = cr
        let performNegotiation: () async throws -> RedEncryptNegotiationResult = {
            if expectedGen != self.sessionGeneration {
                return .failure("会话已重置")
            }
            if let existing = self.redEncryptKeyByIP[ip] {
                return .success(existing)
            }

            let crtData: Data
            do {
                crtData = try await self.sendGet(ip: ip, query: "isTest=false&cmd=web_crt_get", isWriteContext: true)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return .failure("web_crt_get 请求失败")
            }
            guard let crtResp = self.decodeWebCrtResponse(from: crtData) else {
                return .failure("web_crt_get 响应解析失败")
            }
            let resultPem = crtResp.result?.trimmed ?? ""
            let fallbackPem = crtResp.web_crt_get?.trimmed ?? ""
            let crtPem = !resultPem.isEmpty ? resultPem : fallbackPem
            guard !crtPem.isEmpty else {
                return .failure("web_crt_get 未返回公钥")
            }
            if let crtWa = crtResp.wa_inner_version?.trimmed, !crtWa.isEmpty {
                localWa = crtWa
            }
            if let crtCr = crtResp.cr_version?.trimmed, !crtCr.isEmpty {
                localCr = crtCr
            }
            if localWa.isEmpty || localCr.isEmpty {
                await self.refreshPostAuthVersionsIfNeeded(ip: ip, wa: &localWa, cr: &localCr)
            } else {
                self.cacheKnownVersions(ip: ip, wa: localWa, cr: localCr)
            }
            guard !localWa.isEmpty else {
                return .failure("缺少固件版本号")
            }

            let (rawKey, lowerHex) = ZteCrypto.generateRedEncryptSessionKey()
            guard let webEnstr = ZteCrypto.rsaEncryptPKCS1Base64(plaintextUTF8: lowerHex, publicKeyPEM: crtPem) else {
                return .failure("RSA 公钥解析或加密失败")
            }
            let rdData: Data
            do {
                rdData = try await self.sendGet(ip: ip, query: "isTest=false&cmd=RD", isWriteContext: true)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return .failure("获取 RD 签名参数失败")
            }
            guard let rdResp = try? self.jsonDecoder.decode(NonceResponse.self, from: rdData),
                  let rd = rdResp.RD?.trimmed, !rd.isEmpty else {
                return .failure("获取 RD 签名参数失败")
            }
            let ad = ZteCrypto.writeADSignature(waInnerVersion: localWa, crVersion: localCr, rd: rd)
            let setRespData: Data
            do {
                guard let (respData, _) = try await self.sendPost(ip: ip, pairs: [
                    ("isTest", "false"),
                    ("goformId", "web_http_enstr_set"),
                    ("web_enstr", webEnstr),
                    ("AD", ad)
                ]) else {
                    return .failure("web_http_enstr_set 请求失败")
                }
                setRespData = respData
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return .failure("web_http_enstr_set 请求失败")
            }

            // Require a valid JSON object response (`{}` or `{"result":"0"|"success"|"true"|""}`); reject HTML pages or unknown failure codes.
            guard (try? JSONSerialization.jsonObject(with: setRespData)) is [String: Any] else {
                return .failure("web_http_enstr_set 响应格式异常")
            }
            let setResp = try? self.jsonDecoder.decode(NonceResponse.self, from: setRespData)
            let res = setResp?.result?.trimmed.lowercased() ?? ""
            let isAccepted = res.isEmpty || res == "0" || res == "success" || res == "true"
            if !isAccepted {
                return .failure("web_http_enstr_set 被设备拒绝 (\(res))")
            }
            guard expectedGen == self.sessionGeneration else {
                return .failure("会话已重置")
            }
            self.redEncryptKeyByIP[ip] = rawKey
            self.redEncryptNegotiationFailedByIP.removeValue(forKey: ip)
            return .success(rawKey)
        }

        let outcome: RedEncryptNegotiationResult
        if holdingRedLock {
            outcome = try await performNegotiation()
        } else {
            outcome = try await withRedEncryptLock(ip: ip) {
                try await performNegotiation()
            }
        }
        wa = localWa
        cr = localCr
        return outcome
    }

    private static func isAccountLockedOut(lockSeconds: Int, rawRemainingAttempts: String) -> Bool {
        let trimmed = rawRemainingAttempts.trimmingCharacters(in: .whitespacesAndNewlines)
        if let remInt = Int(trimmed) {
            // ZTE `/js/login.js`: account is locked ONLY when remaining attempts reach 0 (`loginCount == MAX_LOGIN_COUNT && leftSeconds != -1`).
            // On `MU3353`, `login_lock_time` runs a 300s countdown even while `psw_fail_num_str` is "5".."1"!
            return remInt <= 0 && lockSeconds != -1
        }
        // Legacy fallback when firmware omits `psw_fail_num_str`
        return lockSeconds > 0
    }

    private func performEnsureAuthenticated(
        ip: String,
        overridePassword: String?,
        allowUnverifiedWrites: Bool,
        expectedGen: UInt64
    ) async throws -> (waVersion: String, crVersion: String, isMU3353: Bool) {
        let preData = try await sendGet(
            ip: ip,
            query: "isTest=false&cmd=model_name,device_market_name,wa_inner_version,cr_version,loginfo,login_lock_time,psw_fail_num_str&multi_data=1",
            isWriteContext: true
        )
        let preWire: TelemetryParser.OverviewWirePayload
        do {
            preWire = try TelemetryParser.decodeOverviewWire(data: preData, decoder: jsonDecoder)
        } catch {
            throw RouterClientError.networkFailure("无法解析鉴权状态")
        }

        let profile: ZteDeviceProfile
        do {
            profile = try TelemetryParser.identifyProfile(
                from: preWire,
                allowAuthSubset: true,
                fallbackProfile: cachedProfileByIP[ip]
            )
        } catch TelemetryParser.ParseError.modelMismatch(let found) {
            throw RouterClientError.notF50Pro(found: found)
        } catch {
            throw RouterClientError.networkFailure("无法解析鉴权状态")
        }

        // Note: Do NOT populate `cachedProfileByIP[ip]` from `preData` (`allowAuthSubset` lacks `dual_sim_support`/`sim_slot`/`is_support_esim_*`!).
        // `fetchOverview` exclusively populates `cachedProfileByIP[ip]` with full capability discovery.

        if profile.writeSupportTier == .unverifiedReadOnly && !allowUnverifiedWrites {
            throw RouterClientError.unverifiedModelWriteBlocked(profile.displayName)
        }

        var wa = preWire.string("wa_inner_version")
        var cr = preWire.string("cr_version")
        cacheKnownVersions(ip: ip, wa: wa, cr: cr)
        let isMU3353 = Self.isMU3353Profile(profile) || preWire.string("model_name").uppercased() == "MU3353" || wa.uppercased().contains("MU3353")

        // If already logged in on this session cookie and no explicit password test was requested, reuse session!
        if overridePassword == nil, preWire.string("loginfo").lowercased() == "ok" {
            if (profile.family == .f40RedCap || isMU3353), expectedGen == sessionGeneration {
                hasActiveReadSessionByIP[ip] = true
            }
            if wa.isEmpty || cr.isEmpty {
                await refreshPostAuthVersionsIfNeeded(ip: ip, wa: &wa, cr: &cr)
            }
            if isMU3353 && redEncryptKeyByIP[ip] == nil {
                _ = try await negotiateRedEncryptKeyIfNeeded(ip: ip, wa: &wa, cr: &cr, expectedGen: expectedGen)
            }
            return (wa, cr, isMU3353)
        }

        guard let password = overridePassword ?? credentials.readPassword(for: ip), !password.isEmpty else {
            if overridePassword == nil && credentials.wasReadDenied(for: ip) {
                throw RouterClientError.writeRejected(Self.keychainAccessDeniedPrompt)
            }
            throw RouterClientError.missingPassword
        }

        let pwdDigest = ZteCrypto.sha256UpperHex(password)
        if rejectedPasswordDigestByIP[ip] == pwdDigest {
            throw RouterClientError.badPasswordRepeated
        }

        let lockSec = preWire.scalar("login_lock_time")?.intValue ?? 0
        let rawRemAttempts = preWire.scalar("psw_fail_num_str")?.trimmed ?? ""
        if Self.isAccountLockedOut(lockSeconds: lockSec, rawRemainingAttempts: rawRemAttempts) {
            throw RouterClientError.lockedOut(seconds: max(lockSec, 60))
        }

        let ldData = try await sendGet(ip: ip, query: "isTest=false&cmd=LD", isWriteContext: true)
        guard let ldResp = try? jsonDecoder.decode(NonceResponse.self, from: ldData),
              let ld = ldResp.LD?.trimmed, !ld.isEmpty else {
            throw RouterClientError.missingNonce
        }

        let digest = ZteCrypto.loginPasswordDigest(password: password, ld: ld)
        guard let (loginData, loginHttpResp) = try await sendPost(ip: ip, pairs: [
            ("isTest", "false"),
            ("goformId", "LOGIN"),
            ("password", digest)
        ]) else {
            throw RouterClientError.loginFailed
        }
        let loginResp = try? jsonDecoder.decode(NonceResponse.self, from: loginData)
        let res = loginResp?.result?.trimmed ?? ""

        switch res {
        case "0", "4":
            rejectedPasswordDigestByIP.removeValue(forKey: ip)
            if expectedGen == sessionGeneration {
                latchedReadAuthErrorByIP.removeValue(forKey: ip)
                lockedOutUntilByIP.removeValue(forKey: ip)
                redEncryptKeyByIP.removeValue(forKey: ip)
                redEncryptNegotiationFailedByIP.removeValue(forKey: ip)
                if let zsidn = Self.extractZsidnCookie(from: loginHttpResp) {
                    sessionCookieHeaderByIP[ip] = zsidn
                }
                if profile.family == .f40RedCap || isMU3353 {
                    hasActiveReadSessionByIP[ip] = true
                }
            }
            if wa.isEmpty || cr.isEmpty {
                await refreshPostAuthVersionsIfNeeded(ip: ip, wa: &wa, cr: &cr)
            }
            if isMU3353 {
                _ = try await negotiateRedEncryptKeyIfNeeded(ip: ip, wa: &wa, cr: &cr, expectedGen: expectedGen)
            }
            return (wa, cr, isMU3353)
        case "3":
            rejectedPasswordDigestByIP[ip] = pwdDigest
            if let postFailData = try? await sendGet(
                ip: ip,
                query: "isTest=false&cmd=psw_fail_num_str,login_lock_time&multi_data=1",
                isWriteContext: true
            ),
            let postFail = try? jsonDecoder.decode(PreAuthCheckResponse.self, from: postFailData) {
                let updatedLockSec = postFail.login_lock_time?.intValue ?? 0
                let rem = postFail.psw_fail_num_str?.trimmed ?? ""
                if Self.isAccountLockedOut(lockSeconds: updatedLockSec, rawRemainingAttempts: rem) {
                    throw RouterClientError.lockedOut(seconds: max(updatedLockSec, 60))
                }
                throw RouterClientError.badPassword(remainingAttempts: Int(rem))
            }
            throw RouterClientError.badPassword(remainingAttempts: nil)
        case "2":
            throw RouterClientError.duplicateUser
        case "5":
            throw RouterClientError.lcdBusy
        default:
            throw RouterClientError.loginFailed
        }
    }

    private func executeSignedWrite(
        ip: String,
        pairs: [(String, String)],
        allowUnverifiedWrites: Bool = false,
        tolerateDisconnectReset: Bool = false,
        preAuth: (waVersion: String, crVersion: String)? = nil
    ) async throws {
        let (wa, cr): (String, String)
        if let preAuth {
            (wa, cr) = preAuth
        } else {
            let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
            (wa, cr) = (authed.waVersion, authed.crVersion)
        }
        guard !wa.isEmpty else {
            throw RouterClientError.missingNonce
        }
        let rdData = try await sendGet(ip: ip, query: "isTest=false&cmd=RD", isWriteContext: true)
        guard let rdResp = try? jsonDecoder.decode(NonceResponse.self, from: rdData),
              let rd = rdResp.RD?.trimmed, !rd.isEmpty else {
            throw RouterClientError.missingNonce
        }

        let ad = ZteCrypto.writeADSignature(waInnerVersion: wa, crVersion: cr, rd: rd)
        var signedPairs = pairs
        signedPairs.append(("AD", ad))

        guard let (respData, _) = try await sendPost(
            ip: ip,
            pairs: signedPairs,
            tolerateDisconnectReset: tolerateDisconnectReset
        ) else {
            return
        }
        let parsed = try? jsonDecoder.decode(NonceResponse.self, from: respData)
        let result = parsed?.result?.trimmed.lowercased() ?? ""
        if result != "success" && result != "0" && result != "true" {
            throw RouterClientError.writeRejected("设备拒绝了该操作 (\(result.isEmpty ? "unknown" : result))")
        }
    }

    // MARK: - Write Operations

    public func renameDevice(
        ip: String,
        wireMac: String,
        rawWireMac: String? = nil,
        newName: String,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let validatedName: String
        switch DeviceNameValidator.validate(newName) {
        case .success(let v): validatedName = v
        case .failure(let err): throw RouterClientError.writeRejected(err.localizedDescription)
        }
        guard let norm = MacAddressHelper.normalize(wireMac) else {
            throw RouterClientError.writeRejected("无效的设备 MAC 地址")
        }
        // Preserve `station_list` original MAC casing when supplied (`MU3353` Web UI compares `hostNameList.mac == station.mac_addr` case-sensitively);
        // fall back to lowercase for legacy direct callers and `MU3356` lowercase `station_list`.
        let effectiveMac: String = {
            if let rawWireMac,
               let preserved = MacAddressHelper.normalizePreservingCase(rawWireMac),
               preserved.lowercased() == norm.wireLower {
                return preserved
            }
            return norm.wireLower
        }()
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "EDIT_HOSTNAME"),
                ("mac", effectiveMac),
                ("hostname", validatedName)
            ],
            allowUnverifiedWrites: allowUnverifiedWrites
        )
    }

    private func fetchAclBeforeWrite(
        ip: String,
        allowUnverifiedWrites: Bool
    ) async throws -> (acl: TelemetryParser.AclWireResponse, preAuth: (waVersion: String, crVersion: String)?) {
        // On session-authenticated read models (F40 RedCap & MU3353), ensure valid session before pre-reading ACL;
        // unauthenticated T760 models keep 0-LOGIN ACL pre-check unchanged.
        var preAuth: (waVersion: String, crVersion: String)?
        if cachedProfileByIP[ip]?.requiresAuthForRead == true || Self.isMU3353Profile(cachedProfileByIP[ip]) {
            let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
            preAuth = (authed.waVersion, authed.crVersion)
        }

        // Pre-fetch fresh ACL right before write; on cold cache only probe model read-only before deciding whether auth is needed.
        var aclData = try await sendGet(ip: ip, query: "isTest=false&cmd=queryDeviceAccessControlList", isWriteContext: true)
        var decodedAcl = try? jsonDecoder.decode(TelemetryParser.AclWireResponse.self, from: aclData)
        if preAuth == nil,
           cachedProfileByIP[ip] == nil,
           (decodedAcl == nil || decodedAcl?.hasCompleteFields != true) {
            if let probeData = try? await sendGet(
                ip: ip,
                query: "isTest=false&cmd=model_name,device_market_name,wa_inner_version,cr_version&multi_data=1",
                isWriteContext: true
            ),
            let probeWire = try? TelemetryParser.decodeOverviewWire(data: probeData, decoder: jsonDecoder),
            let probed = try? TelemetryParser.identifyProfile(from: probeWire, allowAuthSubset: true) {
                let isProbeMU3353 = Self.isMU3353Profile(probed)
                    || probeWire.string("model_name").uppercased() == "MU3353"
                    || probeWire.string("wa_inner_version").uppercased().contains("MU3353")
                if probed.requiresAuthForRead || isProbeMU3353 {
                    let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
                    preAuth = (authed.waVersion, authed.crVersion)
                    aclData = try await sendGet(ip: ip, query: "isTest=false&cmd=queryDeviceAccessControlList", isWriteContext: true)
                    decodedAcl = try? jsonDecoder.decode(TelemetryParser.AclWireResponse.self, from: aclData)
                }
            }
        }
        guard let acl = decodedAcl,
              acl.hasCompleteFields,
              ["0", "1", "2"].contains(acl.aclMode) else {
            throw RouterClientError.networkFailure("无法读取完整的访问控制列表，已中止修改")
        }
        return (acl, preAuth)
    }

    public func blockDevice(
        ip: String,
        device: ConnectedDevice,
        userIpAddr: String,
        localIdentity: LocalNetworkIdentity,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        guard let norm = MacAddressHelper.normalize(device.wireMac) else {
            throw RouterClientError.writeRejected("无效的设备 MAC 地址")
        }
        // Defense-in-depth self-lockout check inside core service
        if device.isSelf
            || localIdentity.macAddressesLower.contains(norm.wireLower)
            || (!device.ip.isEmpty && localIdentity.ipv4Addresses.contains(device.ip))
            || (!userIpAddr.isEmpty && device.ip == userIpAddr) {
            throw RouterClientError.selfBlockForbidden
        }

        let (acl, preAuth) = try await fetchAclBeforeWrite(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        if acl.aclMode == "1" {
            throw RouterClientError.whitelistModeActive
        }

        var pairs = parsePairedAcl(macList: acl.blackMacList, nameList: acl.blackNameList)
        let safeName = DeviceNameValidator.sanitizeForBlacklist(device.name)

        if let existingIdx = pairs.firstIndex(where: { $0.mac.lowercased() == norm.wireLower }) {
            pairs[existingIdx] = (norm.wireLower, safeName)
        } else {
            if pairs.count >= 32 {
                throw RouterClientError.blacklistFull
            }
            pairs.append((norm.wireLower, safeName))
        }

        let newMacStr = pairs.isEmpty ? "" : pairs.map { $0.mac.lowercased() }.joined(separator: ";") + ";"
        let newNameStr = pairs.isEmpty ? "" : pairs.map { $0.name }.joined(separator: ";") + ";"
        let switchingFromOff = (acl.aclMode == "0")

        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "setDeviceAccessControlList"),
                ("AclMode", "2"),
                ("WhiteMacList", acl.whiteMacList),
                ("WhiteNameList", acl.whiteNameList),
                ("BlackMacList", newMacStr),
                ("BlackNameList", newNameStr)
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            tolerateDisconnectReset: switchingFromOff,
            preAuth: preAuth
        )
    }

    public func unblockDevice(
        ip: String,
        wireMac: String,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        guard let norm = MacAddressHelper.normalize(wireMac) else {
            throw RouterClientError.writeRejected("无效的设备 MAC 地址")
        }
        let (acl, preAuth) = try await fetchAclBeforeWrite(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        if acl.aclMode == "1" {
            throw RouterClientError.whitelistModeActive
        }

        var pairs = parsePairedAcl(macList: acl.blackMacList, nameList: acl.blackNameList)
        pairs.removeAll { $0.mac.lowercased() == norm.wireLower }

        // CRITICAL: Keep `AclMode = "2"` even when emptying the last blocked device so hostapd never reloads!
        let newMacStr = pairs.isEmpty ? "" : pairs.map { $0.mac.lowercased() }.joined(separator: ";") + ";"
        let newNameStr = pairs.isEmpty ? "" : pairs.map { $0.name }.joined(separator: ";") + ";"

        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "setDeviceAccessControlList"),
                ("AclMode", "2"),
                ("WhiteMacList", acl.whiteMacList),
                ("WhiteNameList", acl.whiteNameList),
                ("BlackMacList", newMacStr),
                ("BlackNameList", newNameStr)
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: preAuth
        )
    }

    private func parsePairedAcl(macList: String, nameList: String) -> [(mac: String, name: String)] {
        guard !macList.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        var macs = macList.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        if macs.last?.isEmpty == true { macs.removeLast() }
        let names = nameList.split(separator: ";", omittingEmptySubsequences: false).map(String.init)

        var seen = Set<String>()
        var out: [(String, String)] = []
        out.reserveCapacity(macs.count)
        for (i, m) in macs.enumerated() {
            guard let norm = MacAddressHelper.normalize(m), !seen.contains(norm.wireLower) else {
                continue
            }
            seen.insert(norm.wireLower)
            let rawName = i < names.count ? names[i] : ""
            out.append((norm.wireLower, DeviceNameValidator.sanitizeForBlacklist(rawName)))
        }
        return out
    }

    public func markSmsRead(
        ip: String,
        id: String,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        try await markSmsReadBatch(ip: ip, ids: [id], allowUnverifiedWrites: allowUnverifiedWrites)
    }

    public func markSmsReadBatch(
        ip: String,
        ids: [String],
        allowUnverifiedWrites: Bool = false
    ) async throws {
        var seen = Set<String>()
        var cleanIds: [String] = []
        cleanIds.reserveCapacity(ids.count)
        for raw in ids {
            let cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: "; \t\r\n"))
            if !cleaned.isEmpty, !seen.contains(cleaned) {
                seen.insert(cleaned)
                cleanIds.append(cleaned)
            }
        }
        guard !cleanIds.isEmpty else { return }
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "SET_MSG_READ"),
                ("msg_id", cleanIds.joined(separator: ";") + ";"),
                ("tag", "0")
            ],
            allowUnverifiedWrites: allowUnverifiedWrites
        )
    }

    public func deleteSms(
        ip: String,
        id: String,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        try await deleteSmsBatch(ip: ip, ids: [id], allowUnverifiedWrites: allowUnverifiedWrites)
    }

    public func deleteSmsBatch(
        ip: String,
        ids: [String],
        allowUnverifiedWrites: Bool = false
    ) async throws {
        var seen = Set<String>()
        var cleanIds: [String] = []
        cleanIds.reserveCapacity(ids.count)
        for raw in ids {
            let cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: "; \t\r\n"))
            if !cleaned.isEmpty, !seen.contains(cleaned) {
                seen.insert(cleaned)
                cleanIds.append(cleaned)
            }
        }
        guard !cleanIds.isEmpty else { return }
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "DELETE_SMS"),
                ("msg_id", cleanIds.joined(separator: ";") + ";"),
                ("notCallback", "true")
            ],
            allowUnverifiedWrites: allowUnverifiedWrites
        )
        let timeoutSec: TimeInterval = cleanIds.count > 20 ? 30 : 15
        try await pollSmsCommandStatus(ip: ip, smsCmd: 6, maxSeconds: timeoutSec)
    }

    public func sendSms(
        ip: String,
        recipient: String,
        body: String,
        activeSim: SimCardOption?,
        scheme: SimSlotScheme = .f50ProDualPhysicalAndEsim,
        smsUsed: Int,
        smsTotal: Int,
        allowUnverifiedWrites: Bool = false,
        now: Date = Date()
    ) async throws {
        let effectiveSim: SimCardOption? = (scheme == .singlePhysical) ? (activeSim ?? .sim1) : activeSim
        if let sim = effectiveSim, sim.isBuiltInESIM(for: scheme) {
            throw RouterClientError.esimSmsDisabled
        }
        let cleanTo = recipient.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SmsComposerHelper.isValidRecipient(cleanTo) else {
            throw RouterClientError.invalidRecipient
        }
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RouterClientError.smsBodyInvalid("短信内容不能为空")
        }
        let counter = SmsComposerHelper.counterInfo(for: body)
        guard !counter.isOverLimit else {
            throw RouterClientError.smsBodyInvalid("短信内容超出 5 条长短信上限（最多 335 字符）")
        }
        if smsTotal > 0 && smsUsed >= smsTotal {
            throw RouterClientError.smsCapacityFull
        }

        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        var wa = authed.waVersion
        var cr = authed.crVersion
        let hexBody = SmsComposerHelper.encodeUnicodeHex(body)
        let smsTime = ZteDateFormatter.makeSendSmsTimeString(date: now)

        if authed.isMU3353 {
            try await withRedEncryptLock(ip: ip) {
                let redKey: Data
                if let existing = redEncryptKeyByIP[ip] {
                    redKey = existing
                } else {
                    let gen = sessionGeneration
                    switch try await negotiateRedEncryptKeyIfNeeded(
                        ip: ip,
                        wa: &wa,
                        cr: &cr,
                        expectedGen: gen,
                        holdingRedLock: true
                    ) {
                    case .success(let negotiated):
                        redKey = negotiated
                    case .failure(let reason):
                        // NEVER silently fall back to sending plaintext `Number`/`MessageBody` on `MU3353` (`IS_SUPPORT_RED_ENCRYPT: true`)
                        throw RouterClientError.writeRejected("短信加密通道协商失败：\(reason)")
                    }
                }
                guard let encNum = ZteCrypto.aes256GcmRedEncrypt(cleanTo, key: redKey),
                      let encMsg = ZteCrypto.aes256GcmRedEncrypt(hexBody, key: redKey) else {
                    throw RouterClientError.missingNonce
                }
                let pairs: [(String, String)] = [
                    ("isTest", "false"),
                    ("goformId", "SEND_SMS"),
                    ("notCallback", "true"),
                    ("Number", encNum),
                    ("sms_time", smsTime),
                    ("MessageBody", encMsg),
                    ("ID", "-1"),
                    ("encode_type", "UNICODE")
                ]
                do {
                    try await executeSignedWrite(
                        ip: ip,
                        pairs: pairs,
                        allowUnverifiedWrites: allowUnverifiedWrites,
                        preAuth: (wa, cr)
                    )
                } catch let err as RouterClientError {
                    if case .writeRejected = err {
                        // Evict possibly stale/rotated RED_ENCRYPT key so the next manual retry re-negotiates cleanly (never auto-retry non-idempotent POST).
                        redEncryptKeyByIP.removeValue(forKey: ip)
                    }
                    throw err
                }
            }
        } else {
            var pairs: [(String, String)] = [
                ("isTest", "false"),
                ("goformId", "SEND_SMS"),
                ("notCallback", "true"),
                ("Number", cleanTo),
                ("sms_time", smsTime),
                ("MessageBody", hexBody),
                ("ID", "-1"),
                ("encode_type", "UNICODE")
            ]
            // Single-SIM `.singlePhysical` or firmwares omitting `sim_slot` omit `sim_slot`;
            // other multi-SIM schemes pass the mapped wire slot value (`11`/`12` or `0`/`1`).
            if let wireSlot = effectiveSim?.wireSlotValue(for: scheme) {
                pairs.append(("sim_slot", wireSlot))
            }
            try await executeSignedWrite(
                ip: ip,
                pairs: pairs,
                allowUnverifiedWrites: allowUnverifiedWrites,
                preAuth: (wa, cr)
            )
        }
        try await pollSmsCommandStatus(ip: ip, smsCmd: 4, maxSeconds: 35)
    }

    private struct SmsCmdStatusWire: Decodable {
        var sms_cmd_status_result: FlexibleScalar?
    }

    private func pollSmsCommandStatus(ip: String, smsCmd: Int, maxSeconds: TimeInterval) async throws {
        let deadline = Date().addingTimeInterval(maxSeconds)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: pollSleepNs)
            if let data = try? await sendGet(ip: ip, query: "isTest=false&cmd=sms_cmd_status_info&sms_cmd=\(smsCmd)", isWriteContext: true),
               let parsed = try? jsonDecoder.decode(SmsCmdStatusWire.self, from: data) {
                let status = parsed.sms_cmd_status_result?.trimmed ?? ""
                if status == "3" {
                    return
                }
                if status == "2" {
                    throw RouterClientError.writeRejected(smsCmd == 4 ? "短信发送失败" : "短信删除失败")
                }
            }
        }
        throw RouterClientError.operationTimedOut
    }

    private struct SimSwitchPollWire: Decodable {
        var switch_sim_result: FlexibleScalar?
        var is_sim_switching: FlexibleScalar?
        var mc_modem_main_state: FlexibleScalar?
        var modem_main_state: FlexibleScalar?
        var sim_slot: FlexibleScalar?
        var simcard_active_slot_temp_web: FlexibleScalar?
    }

    public func switchSim(
        ip: String,
        target: SimCardOption,
        scheme: SimSlotScheme = .f50ProDualPhysicalAndEsim,
        allowUnverifiedWrites: Bool = false,
        maxSeconds: TimeInterval = 45
    ) async throws {
        guard let expectedWireSlot = target.wireSlotValue(for: scheme) else {
            throw RouterClientError.writeRejected("当前单卡机型不支持切换卡槽")
        }
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)

        if authed.isMU3353 {
            let expectedCardIndex = target.activeSlotTempWebCardIndex
            try await executeSignedWrite(
                ip: ip,
                pairs: [
                    ("isTest", "false"),
                    ("goformId", "SIM_SWITCH_SIMCARD"),
                    ("card_index", expectedCardIndex),
                    ("notCallback", "true")
                ],
                allowUnverifiedWrites: allowUnverifiedWrites,
                preAuth: (authed.waVersion, authed.crVersion)
            )

            let switchDeadline = Date().addingTimeInterval(maxSeconds)
            var muxSucceeded = false
            while Date() < switchDeadline {
                try await Task.sleep(nanoseconds: pollSleepNs)
                guard let data = try? await sendGet(ip: ip, query: "isTest=false&cmd=is_sim_switching", isWriteContext: true),
                      let wire = try? jsonDecoder.decode(SimSwitchPollWire.self, from: data) else {
                    continue
                }
                let switching = wire.is_sim_switching?.trimmed ?? ""
                if switching == "0" {
                    muxSucceeded = true
                    break
                }
            }
            guard muxSucceeded else {
                throw RouterClientError.operationTimedOut
            }

            let modemDeadline = Date().addingTimeInterval(min(20, maxSeconds))
            let emptyStates: Set<String> = ["modem_sim_undetected", "modem_undetected", "modem_sim_destroy"]
            let lockedStates: Set<String> = ["modem_waitpin", "modem_waitpuk", "modem_imsi_waitnck"]
            var consecutiveEmptyHits = 0

            while Date() < modemDeadline {
                try await Task.sleep(nanoseconds: pollSleepNs)
                guard let data = try? await sendGet(
                    ip: ip,
                    query: "isTest=false&cmd=mc_modem_main_state,simcard_active_slot_temp_web,modem_main_state&multi_data=1",
                    isWriteContext: true
                ),
                let wire = try? jsonDecoder.decode(SimSwitchPollWire.self, from: data) else {
                    consecutiveEmptyHits = 0
                    continue
                }
                let slot = wire.simcard_active_slot_temp_web?.trimmed ?? ""
                guard !slot.isEmpty, slot == expectedCardIndex else {
                    consecutiveEmptyHits = 0
                    continue
                }
                let mcState = wire.mc_modem_main_state?.trimmed ?? ""
                let st = (!mcState.isEmpty ? mcState : (wire.modem_main_state?.trimmed ?? "")).lowercased()
                if st == "modem_init_complete" {
                    return
                }
                if emptyStates.contains(st) {
                    consecutiveEmptyHits += 1
                    if consecutiveEmptyHits >= 2 {
                        throw RouterClientError.simSlotEmpty
                    }
                    continue
                }
                consecutiveEmptyHits = 0
                if lockedStates.contains(st) {
                    throw RouterClientError.simPinRequired
                }
            }
            throw RouterClientError.operationTimedOut
        }

        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "SET_SIM_SLOT"),
                ("sim_slot", expectedWireSlot),
                ("notCallback", "true")
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )

        let switchDeadline = Date().addingTimeInterval(maxSeconds)
        var muxSucceeded = false

        while Date() < switchDeadline {
            try await Task.sleep(nanoseconds: pollSleepNs)
            // Tolerate transient socket drops while modem switches
            guard let data = try? await sendGet(ip: ip, query: "isTest=false&cmd=switch_sim_result", isWriteContext: true),
                  let wire = try? jsonDecoder.decode(SimSwitchPollWire.self, from: data) else {
                continue
            }
            let res = wire.switch_sim_result?.trimmed ?? ""
            if res == "0" {
                muxSucceeded = true
                break
            } else if res == "2" {
                throw RouterClientError.writeRejected("切卡指令执行失败")
            }
        }

        guard muxSucceeded else {
            throw RouterClientError.operationTimedOut
        }

        // Verify post-mux modem state (empty SIM or PIN-locked SIM still returns `switch_sim_result == "0"`)
        let modemDeadline = Date().addingTimeInterval(min(20, maxSeconds))
        let emptyStates: Set<String> = ["modem_sim_undetected", "modem_undetected", "modem_sim_destroy"]
        let lockedStates: Set<String> = ["modem_waitpin", "modem_waitpuk", "modem_imsi_waitnck"]
        var consecutiveEmptyHits = 0

        while Date() < modemDeadline {
            try await Task.sleep(nanoseconds: pollSleepNs)
            guard let data = try? await sendGet(ip: ip, query: "isTest=false&cmd=mc_modem_main_state,sim_slot,modem_main_state&multi_data=1", isWriteContext: true),
                  let wire = try? jsonDecoder.decode(SimSwitchPollWire.self, from: data) else {
                consecutiveEmptyHits = 0
                continue
            }
            if let slot = wire.sim_slot?.trimmed, !slot.isEmpty, slot != expectedWireSlot {
                consecutiveEmptyHits = 0
                continue
            }
            let mcState = wire.mc_modem_main_state?.trimmed ?? ""
            let st = (!mcState.isEmpty ? mcState : (wire.modem_main_state?.trimmed ?? "")).lowercased()
            if st == "modem_init_complete" {
                return
            }
            if emptyStates.contains(st) {
                consecutiveEmptyHits += 1
                if consecutiveEmptyHits >= 2 {
                    throw RouterClientError.simSlotEmpty
                }
                continue
            }
            consecutiveEmptyHits = 0
            if lockedStates.contains(st) {
                throw RouterClientError.simPinRequired
            }
        }
        throw RouterClientError.operationTimedOut
    }

    // MARK: - Wi-Fi & Guest Wi-Fi Management

    private struct WifiModuleSwitchWire: Decodable {
        var WiFiModuleSwitch: FlexibleScalar?
    }

    private struct WifiAccessPointItemWire: Decodable {
        var ChipIndex: FlexibleScalar?
        var AccessPointIndex: FlexibleScalar?
        var AccessPointSwitchStatus: FlexibleScalar?
        var SSID: FlexibleScalar?
        var ApMaxStationNumber: FlexibleScalar?
        var ApIsolate: FlexibleScalar?
        var AuthMode: FlexibleScalar?
        var EncrypType: FlexibleScalar?
        var Password: FlexibleScalar?
        var QrImageShow: FlexibleScalar?
        var ApBroadcastDisabled: FlexibleScalar?
        var Pmf_switch: FlexibleScalar?
    }

    private struct WifiAccessPointListWire: Decodable {
        var ResponseList: [WifiAccessPointItemWire]?
    }

    private struct WifiGuestLeftTimeWire: Decodable {
        var WiFiGuestLeftTime: FlexibleScalar?
    }

    private struct WifiExtraParamsWire: Decodable {
        var wifi_lbd_enable: FlexibleScalar?
        var lan_sec_ssid_control: FlexibleScalar?
        var wifi_chip1_guest_ssid_active_time: FlexibleScalar?
        var wifi_chip2_guest_ssid_active_time: FlexibleScalar?
        var wifi_chip1_ssid2_access_sta_num: FlexibleScalar?
        var wifi_chip2_ssid2_access_sta_num: FlexibleScalar?
        var wifi_attr_max_station_number: FlexibleScalar?
    }

    private struct LegacyWifiBasicWire: Decodable {
        var RadioOff: FlexibleScalar?
        var m_ssid_enable: FlexibleScalar?
        var wifi_attr_max_station_number: FlexibleScalar?
        var SSID1: FlexibleScalar?
        var AuthMode: FlexibleScalar?
        var HideSSID: FlexibleScalar?
        var NoForwarding: FlexibleScalar?
        var MAX_Access_num: FlexibleScalar?
        var WPAPSK1_encode: FlexibleScalar?
        var WPAPSK1: FlexibleScalar?
        var m_SSID: FlexibleScalar?
        var m_AuthMode: FlexibleScalar?
        var m_HideSSID: FlexibleScalar?
        var m_NoForwarding: FlexibleScalar?
        var m_MAX_Access_num: FlexibleScalar?
        var m_WPAPSK1_encode: FlexibleScalar?
        var m_WPAPSK1: FlexibleScalar?
    }

    private static func decodeWifiPassword(_ raw: String, redEncryptKey: Data?, base64Encoded: Bool) -> (value: String, failed: Bool) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", false) }

        let stage1: String
        if let redKey = redEncryptKey {
            guard let decrypted = ZteCrypto.aes256GcmRedDecrypt(trimmed, key: redKey) else {
                return ("", true)
            }
            stage1 = decrypted
        } else {
            stage1 = trimmed
        }

        if base64Encoded,
           !stage1.isEmpty,
           let decodedData = Data(base64Encoded: stage1),
           let decodedStr = String(data: decodedData, encoding: .utf8) {
            return (decodedStr, false)
        }
        return (stage1, false)
    }

    private static func encodeWifiPassword(_ plain: String, redEncryptKey: Data?, base64Encode: Bool) throws -> String {
        let stage1 = base64Encode ? Data(plain.utf8).base64EncodedString() : plain
        if let redKey = redEncryptKey {
            guard let encrypted = ZteCrypto.aes256GcmRedEncrypt(stage1, key: redKey) else {
                throw RouterClientError.writeRejected("Wi-Fi 密码加密失败，请重新登录后重试")
            }
            return encrypted
        }
        return stage1
    }

    private static func resolveWifiChipMode(wifiSwitch: String, main24gOn: Bool, main5gOn: Bool) -> String {
        if wifiSwitch == "0" { return "0" }
        if main24gOn && main5gOn { return "chip1_2" }
        if main24gOn { return "chip1" }
        if main5gOn { return "chip2" }
        return "chip1_2"
    }

    private func waitForWifiModuleReady(ip: String, maxSeconds: TimeInterval = 12) async {
        let deadline = Date().addingTimeInterval(maxSeconds)
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        while Date() < deadline {
            if Task.isCancelled { return }
            if let data = try? await sendGet(ip: ip, query: "isTest=false&cmd=queryWiFiModuleSwitch", isWriteContext: true),
               let wire = try? jsonDecoder.decode(WifiModuleSwitchWire.self, from: data) {
                let sw = wire.WiFiModuleSwitch?.trimmed ?? ""
                if sw == "0" || sw == "1" {
                    return
                }
            }
            try? await Task.sleep(nanoseconds: 800_000_000)
        }
    }

    /// Reads Main Wi-Fi and Guest Wi-Fi settings from the router (requires authenticated management session).
    public func fetchWifiSettings(
        ip: String,
        allowUnverifiedWrites: Bool = false
    ) async throws -> WifiSettingsSnapshot {
        let genBeforeAuth = sessionGeneration
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        var wa = authed.waVersion
        var cr = authed.crVersion
        if authed.isMU3353 && redEncryptKeyByIP[ip] == nil {
            _ = try await negotiateRedEncryptKeyIfNeeded(ip: ip, wa: &wa, cr: &cr, expectedGen: genBeforeAuth)
        }

        async let swDataTask = optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=queryWiFiModuleSwitch")
        async let apDataTask = optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=queryAccessPointInfo")
        async let extraDataTask = optionalGetPropagatingCancel(
            ip: ip,
            query: "isTest=false&cmd=wifi_lbd_enable,lan_sec_ssid_control,wifi_chip1_guest_ssid_active_time,wifi_chip2_guest_ssid_active_time,wifi_chip1_ssid2_access_sta_num,wifi_chip2_ssid2_access_sta_num,wifi_attr_max_station_number&multi_data=1"
        )
        let swData = try await swDataTask
        var apData = try await apDataTask
        let extraData = try await extraDataTask

        var apList = apData.flatMap { try? jsonDecoder.decode(WifiAccessPointListWire.self, from: $0).ResponseList } ?? []

        if !apList.isEmpty {
            let swWire = swData.flatMap { try? jsonDecoder.decode(WifiModuleSwitchWire.self, from: $0) }
            let extraWire = extraData.flatMap { try? jsonDecoder.decode(WifiExtraParamsWire.self, from: $0) }
            let wifiSwitch = swWire?.WiFiModuleSwitch?.trimmed ?? "1"
            let maxTotal = max(1, extraWire?.wifi_attr_max_station_number?.intValue ?? 16)
            let bandSteering = extraWire?.wifi_lbd_enable?.trimmed == "1"
            let allowAdmin = extraWire?.lan_sec_ssid_control?.trimmed == "0"
            let sta24 = max(0, extraWire?.wifi_chip1_ssid2_access_sta_num?.intValue ?? 0)
            let sta5 = max(0, extraWire?.wifi_chip2_ssid2_access_sta_num?.intValue ?? 0)

            var activeRedKey = redEncryptKeyByIP[ip]
            let parseAPs: ([WifiAccessPointItemWire], Data?) -> (bands: [String: WifiBandConfig], hadFail: Bool) = { items, key in
                var mainMaxByChip: [Int: Int] = [:]
                for item in items {
                    let chip = item.ChipIndex?.intValue ?? 0
                    let apIdx = item.AccessPointIndex?.intValue ?? 0
                    if apIdx == 0 {
                        mainMaxByChip[chip] = max(0, item.ApMaxStationNumber?.intValue ?? 8)
                    }
                }
                var dict: [String: WifiBandConfig] = [:]
                var anyFail = false
                for item in items {
                    let chip = item.ChipIndex?.intValue ?? 0
                    let apIdx = item.AccessPointIndex?.intValue ?? 0
                    let secMode = WifiSecurityMode.fromWire(item.AuthMode?.trimmed ?? "")
                    let rawPwd = item.Password?.trimmed ?? ""
                    let decoded = Self.decodeWifiPassword(rawPwd, redEncryptKey: key, base64Encoded: true)
                    if secMode.requiresPassword && !rawPwd.isEmpty && decoded.failed {
                        anyFail = true
                    }
                    let connected = (apIdx == 1) ? (chip == 1 ? sta5 : sta24) : 0
                    let cfg = WifiBandConfig(
                        chipIndex: chip,
                        accessPointIndex: apIdx,
                        enabled: item.AccessPointSwitchStatus?.trimmed == "1",
                        ssid: item.SSID?.trimmed ?? "",
                        securityMode: secMode,
                        password: (secMode.requiresPassword && !decoded.failed) ? decoded.value : "",
                        broadcastEnabled: item.ApBroadcastDisabled?.trimmed != "1",
                        apIsolate: item.ApIsolate?.trimmed == "1",
                        pmfEnabled: item.Pmf_switch?.trimmed == "1",
                        maxStations: max(1, item.ApMaxStationNumber?.intValue ?? 8),
                        mainMaxStations: apIdx == 1 ? (mainMaxByChip[chip] ?? 0) : 0,
                        connectedCount: connected,
                        qrImageShow: item.QrImageShow?.trimmed != "0"
                    )
                    dict["\(chip)-\(apIdx)"] = cfg
                }
                return (dict, anyFail)
            }

            var parsed = parseAPs(apList, activeRedKey)
            if authed.isMU3353 && parsed.hadFail {
                await withRedEncryptLock(ip: ip) {
                    if self.redEncryptKeyByIP[ip] == activeRedKey {
                        self.redEncryptKeyByIP.removeValue(forKey: ip)
                        self.redEncryptNegotiationFailedByIP.removeValue(forKey: ip)
                    }
                }
                let ren = try await negotiateRedEncryptKeyIfNeeded(ip: ip, wa: &wa, cr: &cr, expectedGen: genBeforeAuth)
                if case .success(let newKey) = ren {
                    activeRedKey = newKey
                    if let retryData = try await optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=queryAccessPointInfo"),
                       let retryList = try? jsonDecoder.decode(WifiAccessPointListWire.self, from: retryData).ResponseList,
                       !retryList.isEmpty {
                        apData = retryData
                        apList = retryList
                        parsed = parseAPs(retryList, activeRedKey)
                    }
                }
            }

            let main24 = parsed.bands["0-0"]
            let main5 = parsed.bands["1-0"]
            let guest24 = parsed.bands["0-1"]
            let guest5 = parsed.bands["1-1"]

            let chipMode = Self.resolveWifiChipMode(
                wifiSwitch: wifiSwitch,
                main24gOn: main24?.enabled == true,
                main5gOn: main5?.enabled == true
            )
            // Band steering is only active when BOTH 2.4G and 5G chips are concurrently enabled (`chip1_2`).
            // On single-active-band units like MU3353 (`chip1` or `chip2`), `wifi_lbd_enable` may remain "1" in NVRAM
            // while the Web UI forces single-band mode.
            let effectiveBandSteering = bandSteering && chipMode == "chip1_2"
            let guestOn = (guest24?.enabled == true) || (guest5?.enabled == true)
            let rawActiveTime = (chipMode == "chip2"
                ? extraWire?.wifi_chip2_guest_ssid_active_time?.trimmed
                : extraWire?.wifi_chip1_guest_ssid_active_time?.trimmed) ?? "0"
            let activeTime = GuestWifiActiveTime.fromWire(rawActiveTime)

            let leftChip = (chipMode == "chip2") ? "2" : "1"
            let leftData = try await optionalGetPropagatingCancel(
                ip: ip,
                query: "isTest=false&cmd=queryWiFiGuestLeftTime&chip_index=\(leftChip)"
            )
            let leftWire = leftData.flatMap { try? jsonDecoder.decode(WifiGuestLeftTimeWire.self, from: $0) }
            let leftSeconds = max(0, leftWire?.WiFiGuestLeftTime?.intValue ?? 0)

            return WifiSettingsSnapshot(
                wifiModuleEnabled: wifiSwitch != "0",
                bandSteeringEnabled: effectiveBandSteering,
                activeChipMode: chipMode,
                guestEnabled: guestOn,
                allowGuestAdminAccess: allowAdmin,
                guestActiveTime: activeTime,
                guestRemainingSeconds: leftSeconds,
                maxTotalStations: maxTotal,
                main24g: main24,
                main5g: main5,
                guest24g: guest24,
                guest5g: guest5,
                usesLegacyApi: false
            )
        }

        if authed.isMU3353 {
            throw RouterClientError.writeRejected("未能从 MU3353 读取 Wi-Fi 配置（queryAccessPointInfo 返回为空），请刷新后重试")
        }

        // Legacy ZTE Web UI fallback (`m_ssid_enable` / `SSID1` / `m_SSID`)
        let legacyData = try await sendGet(
            ip: ip,
            query: "isTest=false&cmd=m_ssid_enable,RadioOff,NoForwarding,m_NoForwarding,WPAPSK1_encode,m_WPAPSK1_encode,WPAPSK1,m_WPAPSK1,wifi_attr_max_station_number,SSID1,AuthMode,HideSSID,MAX_Access_num,m_SSID,m_AuthMode,m_HideSSID,m_MAX_Access_num&multi_data=1",
            isWriteContext: true
        )
        guard let legacy = try? jsonDecoder.decode(LegacyWifiBasicWire.self, from: legacyData),
              !(legacy.SSID1?.trimmed ?? "").isEmpty || !(legacy.m_SSID?.trimmed ?? "").isEmpty else {
            throw RouterClientError.writeRejected("当前设备固件暂不支持在 App 中读取客人 Wi-Fi 配置")
        }

        let maxTotal = max(1, legacy.wifi_attr_max_station_number?.intValue ?? 16)
        let radioOn = legacy.RadioOff?.trimmed != "0"
        let guestOn = legacy.m_ssid_enable?.trimmed == "1"
        let mainSec = WifiSecurityMode.fromWire(legacy.AuthMode?.trimmed ?? "WPA2PSK")
        let guestSec = WifiSecurityMode.fromWire(legacy.m_AuthMode?.trimmed ?? "WPA2PSK")
        let mainMax = max(1, legacy.MAX_Access_num?.intValue ?? 8)
        let guestMax = max(1, legacy.m_MAX_Access_num?.intValue ?? 4)
        let mainPwdEnc = !(legacy.WPAPSK1_encode?.trimmed ?? "").isEmpty
        let guestPwdEnc = !(legacy.m_WPAPSK1_encode?.trimmed ?? "").isEmpty
        let mainPwd = Self.decodeWifiPassword(
            mainPwdEnc ? (legacy.WPAPSK1_encode?.trimmed ?? "") : (legacy.WPAPSK1?.trimmed ?? ""),
            redEncryptKey: redEncryptKeyByIP[ip],
            base64Encoded: mainPwdEnc
        ).value
        let guestPwd = Self.decodeWifiPassword(
            guestPwdEnc ? (legacy.m_WPAPSK1_encode?.trimmed ?? "") : (legacy.m_WPAPSK1?.trimmed ?? ""),
            redEncryptKey: redEncryptKeyByIP[ip],
            base64Encoded: guestPwdEnc
        ).value

        let main24 = WifiBandConfig(
            chipIndex: 0,
            accessPointIndex: 0,
            enabled: radioOn,
            ssid: legacy.SSID1?.trimmed ?? "",
            securityMode: mainSec,
            password: mainSec.requiresPassword ? mainPwd : "",
            broadcastEnabled: legacy.HideSSID?.trimmed != "1",
            apIsolate: legacy.NoForwarding?.trimmed == "1",
            maxStations: mainMax,
            mainMaxStations: 0
        )
        let guest24 = WifiBandConfig(
            chipIndex: 0,
            accessPointIndex: 1,
            enabled: guestOn,
            ssid: legacy.m_SSID?.trimmed ?? "",
            securityMode: guestSec,
            password: guestSec.requiresPassword ? guestPwd : "",
            broadcastEnabled: legacy.m_HideSSID?.trimmed != "1",
            apIsolate: legacy.m_NoForwarding?.trimmed == "1",
            maxStations: guestMax,
            mainMaxStations: mainMax
        )

        return WifiSettingsSnapshot(
            wifiModuleEnabled: radioOn,
            bandSteeringEnabled: false,
            activeChipMode: radioOn ? "chip1" : "0",
            guestEnabled: guestOn,
            allowGuestAdminAccess: false,
            guestActiveTime: .unlimited,
            guestRemainingSeconds: 0,
            maxTotalStations: maxTotal,
            main24g: main24,
            main5g: nil,
            guest24g: guest24,
            guest5g: nil,
            usesLegacyApi: true
        )
    }

    /// Toggles Guest Wi-Fi switch, admin-page access policy, and guest access duration.
    public func updateGuestWifiSwitch(
        ip: String,
        current: WifiSettingsSnapshot,
        enabled: Bool,
        allowAdminAccess: Bool,
        activeTime: GuestWifiActiveTime,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        guard current.wifiModuleEnabled else {
            throw RouterClientError.writeRejected("设备 Wi-Fi 总开关未开启，请先开启 Wi-Fi")
        }
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)

        if current.usesLegacyApi {
            try await executeSignedWrite(
                ip: ip,
                pairs: [
                    ("isTest", "false"),
                    ("goformId", "SET_WIFI_INFO"),
                    ("m_ssid_enable", enabled ? "1" : "0")
                ],
                allowUnverifiedWrites: allowUnverifiedWrites,
                preAuth: (authed.waVersion, authed.crVersion)
            )
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            return
        }

        let chipIndex = current.activeChipMode == "chip2" ? "1" : "0"
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "setAccessPointInfo"),
                ("ChipIndex", chipIndex),
                ("AccessPointIndex", "1"),
                ("AccessPointSwitchStatus", enabled ? "1" : "0"),
                ("lan_sec_ssid_control", allowAdminAccess ? "0" : "1"),
                ("GuestSSIDActiveTime", activeTime.rawValue)
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
        await waitForWifiModuleReady(ip: ip)
    }

    /// Updates a Guest Wi-Fi or Main Wi-Fi band's SSID, security mode, password, broadcast, isolation, and max stations.
    public func updateWifiBand(
        ip: String,
        current: WifiSettingsSnapshot,
        updated: WifiBandConfig,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        guard current.wifiModuleEnabled else {
            throw RouterClientError.writeRejected("设备 Wi-Fi 总开关未开启，请先开启 Wi-Fi")
        }
        let cleanSsid: String
        switch WifiConfigValidator.validateSsid(updated.ssid) {
        case .success(let value): cleanSsid = value
        case .failure(let err): throw RouterClientError.writeRejected(err.localizedDescription)
        }
        let cleanPwd: String
        switch WifiConfigValidator.validatePassword(updated.password, securityMode: updated.securityMode) {
        case .success(let value): cleanPwd = value
        case .failure(let err): throw RouterClientError.writeRejected(err.localizedDescription)
        }

        if !current.bandSteeringEnabled {
            let siblingMax = updated.isGuest ? updated.mainMaxStations : 0
            switch WifiConfigValidator.validateMaxStations(
                updated.maxStations,
                connectedCount: updated.connectedCount,
                siblingMaxStations: siblingMax,
                totalLimit: current.maxTotalStations,
                enforceSumLimit: updated.isGuest
            ) {
            case .success: break
            case .failure(let err): throw RouterClientError.writeRejected(err.localizedDescription)
            }
        }

        let genBeforeAuth = sessionGeneration
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        var wa = authed.waVersion
        var cr = authed.crVersion

        guard updated.securityMode.isSupportedForWrite else {
            throw RouterClientError.writeRejected("当前 Wi-Fi 加密模式未知，请先选择明确的加密方式后再保存")
        }
        let broadcastDisabled = updated.broadcastEnabled ? "0" : "1"
        let apIsolate = updated.apIsolate ? "1" : "0"
        let cipher = updated.securityMode.cipherWireValue
        let pmfFlag = (updated.securityMode.forcesPmfOn || updated.pmfEnabled) ? "1" : "0"

        if current.usesLegacyApi {
            guard !authed.isMU3353 else {
                throw RouterClientError.writeRejected("MU3353 机型禁止使用旧版 Wi-Fi 写入接口，请刷新 Wi-Fi 配置后重试")
            }
            var pairs: [(String, String)] = [
                ("isTest", "false"),
                ("goformId", updated.isGuest ? "SET_WIFI_SSID2_SETTINGS" : "SET_WIFI_INFO")
            ]
            if updated.isGuest {
                pairs.append(contentsOf: [
                    ("m_SSID", cleanSsid),
                    ("m_HideSSID", broadcastDisabled),
                    ("m_MAX_Access_num", String(updated.maxStations)),
                    ("m_AuthMode", updated.securityMode.rawValue),
                    ("m_NoForwarding", apIsolate),
                    ("m_EncrypType", cipher)
                ])
                if updated.securityMode.requiresPassword {
                    let wirePwd = try Self.encodeWifiPassword(cleanPwd, redEncryptKey: redEncryptKeyByIP[ip], base64Encode: true)
                    pairs.append(("m_WPAPSK1", wirePwd))
                }
            } else {
                pairs.append(contentsOf: [
                    ("SSID1", cleanSsid),
                    ("HideSSID", broadcastDisabled),
                    ("MAX_Access_num", String(updated.maxStations)),
                    ("AuthMode", updated.securityMode.rawValue),
                    ("NoForwarding", apIsolate),
                    ("EncrypType", cipher)
                ])
                if updated.securityMode.requiresPassword {
                    let wirePwd = try Self.encodeWifiPassword(cleanPwd, redEncryptKey: redEncryptKeyByIP[ip], base64Encode: true)
                    pairs.append(("WPAPSK1", wirePwd))
                }
            }
            try await executeSignedWrite(
                ip: ip,
                pairs: pairs,
                allowUnverifiedWrites: allowUnverifiedWrites,
                preAuth: (wa, cr)
            )
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            return
        }

        let performModernWrite: () async throws -> Void = {
            var activeRedKey = self.redEncryptKeyByIP[ip]
            if authed.isMU3353 && activeRedKey == nil {
                switch try await self.negotiateRedEncryptKeyIfNeeded(
                    ip: ip,
                    wa: &wa,
                    cr: &cr,
                    expectedGen: genBeforeAuth,
                    holdingRedLock: true
                ) {
                case .success(let key):
                    activeRedKey = key
                case .failure(let msg):
                    throw RouterClientError.writeRejected("加密信道初始化失败：\(msg)")
                }
            }

            let wirePassword: String?
            let wirePassword5G: String?
            if updated.securityMode.requiresPassword {
                wirePassword = try Self.encodeWifiPassword(cleanPwd, redEncryptKey: activeRedKey, base64Encode: true)
                wirePassword5G = current.bandSteeringEnabled
                    ? try Self.encodeWifiPassword(cleanPwd, redEncryptKey: activeRedKey, base64Encode: true)
                    : nil
            } else {
                wirePassword = nil
                wirePassword5G = nil
            }

            var pairs: [(String, String)] = [("isTest", "false")]
            if current.bandSteeringEnabled {
                let switchStr = updated.enabled ? "1" : "0"
                pairs.append(contentsOf: [
                    ("goformId", updated.isGuest ? "setAccessPointInfo_24G_5G_ALL" : "setAccessPointInfo_24G_5G"),
                    ("ChipIndex", "9"),
                    ("AccessPointIndex", String(updated.accessPointIndex)),
                    ("AccessPointSwitchStatus", switchStr),
                    ("AccessPointSwitchStatus_5G", switchStr),
                    ("SSID", cleanSsid),
                    ("SSID_5G", cleanSsid),
                    ("ApIsolate", apIsolate),
                    ("ApIsolate_5G", apIsolate),
                    ("AuthMode", updated.securityMode.rawValue),
                    ("AuthMode_5G", updated.securityMode.rawValue),
                    ("ApBroadcastDisabled", broadcastDisabled),
                    ("ApBroadcastDisabled_5G", broadcastDisabled),
                    ("EncrypType", cipher),
                    ("EncrypType_5G", cipher),
                    ("QrImageShow", updated.qrImageShow ? "1" : "0"),
                    ("QrImageShow_5G", updated.qrImageShow ? "1" : "0")
                ])
                if let wirePassword {
                    pairs.append(("Password", wirePassword))
                    pairs.append(("Password_5G", wirePassword5G ?? wirePassword))
                }
                if updated.securityMode.requiresPassword {
                    pairs.append(("Pmf_switch", pmfFlag))
                    pairs.append(("Pmf_switch_5G", pmfFlag))
                }
            } else {
                pairs.append(contentsOf: [
                    ("goformId", "setAccessPointInfo"),
                    ("ChipIndex", String(updated.chipIndex)),
                    ("AccessPointIndex", String(updated.accessPointIndex)),
                    ("AccessPointSwitchStatus", updated.enabled ? "1" : "0"),
                    ("SSID", cleanSsid),
                    ("ApIsolate", apIsolate),
                    ("AuthMode", updated.securityMode.rawValue),
                    ("ApBroadcastDisabled", broadcastDisabled),
                    ("ApMaxStationNumber", String(updated.maxStations)),
                    ("EncrypType", cipher),
                    ("QrImageShow", updated.qrImageShow ? "1" : "0")
                ])
                if let wirePassword {
                    pairs.append(("Password", wirePassword))
                }
                if updated.securityMode.requiresPassword {
                    pairs.append(("Pmf_switch", pmfFlag))
                }
            }

            try await self.executeSignedWrite(
                ip: ip,
                pairs: pairs,
                allowUnverifiedWrites: allowUnverifiedWrites,
                preAuth: (wa, cr)
            )
        }

        if authed.isMU3353 {
            try await withRedEncryptLock(ip: ip) {
                try await performModernWrite()
            }
        } else {
            try await performModernWrite()
        }

        await waitForWifiModuleReady(ip: ip)
    }

    // MARK: - Mobile Network, Smart Switch, Band Lock & SIM PIN

    private struct MobileNetworkWire: Decodable {
        var ppp_status: FlexibleScalar?
        var network_net_select: FlexibleScalar?
        var network_current_network_mode: FlexibleScalar?
        var sim_smart_switch_enabled: FlexibleScalar?
        var connectionMode: FlexibleScalar?
        var ConnectionMode: FlexibleScalar?
        var autoConnectWhenRoaming: FlexibleScalar?
        var dial_roam_setting_option: FlexibleScalar?
    }

    private struct BandLockWire: Decodable {
        var nr5g_band_lock: FlexibleScalar?
        var lte_band_ext_lock: FlexibleScalar?
        var nr5g_band_factory: FlexibleScalar?
        var lte_support_band: FlexibleScalar?
    }

    private struct SimPinWire: Decodable {
        var sim_pin_status: FlexibleScalar?
        var sim_pinnumber: FlexibleScalar?
        var puknumber: FlexibleScalar?
    }

    private static func parseBandInts(_ raw: String?) -> [Int] {
        guard let raw else { return [] }
        return raw.split { $0 == "," || $0 == ";" || $0 == " " }
            .compactMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { $0 > 0 }
    }

    public func fetchMobileNetworkSettings(
        ip: String,
        allowUnverifiedWrites: Bool = false
    ) async throws -> MobileNetworkSettings {
        _ = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        async let netDataTask = sendGet(
            ip: ip,
            query: "isTest=false&cmd=ppp_status,network_net_select,network_current_network_mode,sim_smart_switch_enabled,dial_roam_setting_option&multi_data=1",
            isWriteContext: true
        )
        async let modeDataTask = optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=ConnectionMode")
        let netData = try await netDataTask
        let modeData = try await modeDataTask

        let netWire = try jsonDecoder.decode(MobileNetworkWire.self, from: netData)
        let modeWire = modeData.flatMap { try? jsonDecoder.decode(MobileNetworkWire.self, from: $0) }

        let ppp = netWire.ppp_status?.trimmed ?? ""
        let connected = ppp == "ppp_connected" || ppp == "ipv4_connected" || ppp == "ipv6_connected" || ppp == "ipv4_ipv6_connected"
        let connMode = (modeWire?.connectionMode?.trimmed ?? modeWire?.ConnectionMode?.trimmed ?? "auto_dial").lowercased()
        let roamRaw = (modeWire?.autoConnectWhenRoaming?.trimmed ?? netWire.dial_roam_setting_option?.trimmed ?? "off").lowercased()
        let bearerRaw = netWire.network_net_select?.trimmed ?? netWire.network_current_network_mode?.trimmed ?? "4G_AND_5G"

        return MobileNetworkSettings(
            isDataConnected: connected,
            pppStatus: ppp,
            autoDial: connMode != "manual_dial",
            allowRoaming: roamRaw == "on" || roamRaw == "1",
            bearerMode: NetworkBearerMode.fromWire(bearerRaw),
            dualSimSmartSwitchEnabled: netWire.sim_smart_switch_enabled?.trimmed == "1"
        )
    }

    public func setMobileDataConnected(
        ip: String,
        connected: Bool,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("notCallback", "true"),
                ("goformId", connected ? "CONNECT_NETWORK" : "DISCONNECT_NETWORK")
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
        let deadline = Date().addingTimeInterval(12)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 800_000_000)
            if let data = try await optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=ppp_status&multi_data=1"),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let raw = (json["ppp_status"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !raw.isEmpty {
                let isDisconnected = raw == "ppp_disconnected" || raw == "ipv4_disconnected" || raw == "ipv6_disconnected" || raw == "ipv4_ipv6_disconnected"
                let isConnected = raw == "ppp_connected" || raw == "ipv6_connected" || raw == "ipv4_ipv6_connected"
                if connected && isConnected { return }
                if !connected && isDisconnected { return }
            }
        }
    }

    public func updateConnectionMode(
        ip: String,
        autoDial: Bool,
        allowRoaming: Bool,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "SET_CONNECTION_MODE"),
                ("ConnectionMode", autoDial ? "auto_dial" : "manual_dial"),
                ("dial_roam_setting_option", allowRoaming ? "on" : "off")
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    public func setBearerPreference(
        ip: String,
        mode: NetworkBearerMode,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "SET_BEARER_PREFERENCE"),
                ("BearerPreference", mode.rawValue)
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
        try? await Task.sleep(nanoseconds: 1_500_000_000)
    }

    public func setDualSimSmartSwitch(
        ip: String,
        enabled: Bool,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "SET_DUAL_SIM_SMART_SWITCH"),
                ("sim_smart_switch_enabled", enabled ? "1" : "0")
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    public func fetchBandLockSettings(
        ip: String,
        allowUnverifiedWrites: Bool = false
    ) async throws -> BandLockSettings {
        _ = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        let data = try await sendGet(
            ip: ip,
            query: "isTest=false&cmd=nr5g_band_lock,lte_band_ext_lock,nr5g_band_factory,lte_support_band&multi_data=1",
            isWriteContext: true
        )
        let wire = try jsonDecoder.decode(BandLockWire.self, from: data)
        let sup5 = Self.parseBandInts(wire.nr5g_band_factory?.trimmed)
        let lock5 = Set(Self.parseBandInts(wire.nr5g_band_lock?.trimmed))
        let sup4 = Self.parseBandInts(wire.lte_support_band?.trimmed)
        let lock4 = Set(Self.parseBandInts(wire.lte_band_ext_lock?.trimmed))
        return BandLockSettings(
            supported5GBands: sup5.isEmpty ? BandLockSettings.default5GBands : Array(Set(sup5)).sorted(),
            locked5GBands: lock5,
            supported4GBands: sup4.isEmpty ? BandLockSettings.default4GBands : Array(Set(sup4)).sorted(),
            locked4GBands: lock4
        )
    }

    public func setNr5gBandLock(
        ip: String,
        bands: Set<Int>,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        guard !bands.isEmpty else {
            throw RouterClientError.writeRejected("请至少选择一个 5G 频段")
        }
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "WAN_PERFORM_NR5G_BAND_LOCK"),
                ("nr5g_band_mask", BandLockSettings.encodeNr5gBandList(bands))
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
        try? await Task.sleep(nanoseconds: 2_000_000_000)
    }

    public func setLteBandLock(
        ip: String,
        bands: Set<Int>,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let valid = bands.filter { (1...64).contains($0) }
        guard !valid.isEmpty else {
            throw RouterClientError.writeRejected("请至少选择一个 4G 频段")
        }
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "BAND_SELECT_EX"),
                ("lte_band_ext_1_64", BandLockSettings.encodeLteBandMask1To64(valid))
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
        try? await Task.sleep(nanoseconds: 2_000_000_000)
    }

    public func fetchSimPinStatus(
        ip: String,
        allowUnverifiedWrites: Bool = false
    ) async throws -> SimPinStatus {
        _ = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        let data = try await sendGet(
            ip: ip,
            query: "isTest=false&cmd=sim_pinnumber,sim_pin_status,puknumber&multi_data=1",
            isWriteContext: true
        )
        let wire = try jsonDecoder.decode(SimPinWire.self, from: data)
        return SimPinStatus(
            isEnabled: wire.sim_pin_status?.trimmed == "1",
            remainingPinAttempts: wire.sim_pinnumber?.intValue ?? 3,
            remainingPukAttempts: wire.puknumber?.intValue ?? 10
        )
    }

    private func encryptPinForWire(
        _ pin: String,
        ip: String,
        isMU3353: Bool,
        wa: inout String,
        cr: inout String,
        expectedGen: UInt64
    ) async throws -> String {
        let trimmed = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (4...8).contains(trimmed.count), trimmed.allSatisfy(\.isNumber) else {
            throw RouterClientError.writeRejected("PIN 码应为 4–8 位数字")
        }
        if isMU3353 {
            var activeKey = redEncryptKeyByIP[ip]
            if activeKey == nil {
                switch try await negotiateRedEncryptKeyIfNeeded(ip: ip, wa: &wa, cr: &cr, expectedGen: expectedGen, holdingRedLock: true) {
                case .success(let k): activeKey = k
                case .failure(let msg): throw RouterClientError.writeRejected("加密信道初始化失败：\(msg)")
                }
            }
            guard let key = activeKey, let enc = ZteCrypto.aes256GcmRedEncrypt(trimmed, key: key) else {
                throw RouterClientError.writeRejected("PIN 码加密失败")
            }
            return enc
        }
        return trimmed
    }

    public func setSimPinEnabled(
        ip: String,
        enabled: Bool,
        currentPin: String,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let gen = sessionGeneration
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        var wa = authed.waVersion
        var cr = authed.crVersion

        let run: () async throws -> Void = {
            let wirePin = try await self.encryptPinForWire(currentPin, ip: ip, isMU3353: authed.isMU3353, wa: &wa, cr: &cr, expectedGen: gen)
            try await self.executeSignedWrite(
                ip: ip,
                pairs: [
                    ("isTest", "false"),
                    ("goformId", enabled ? "ENABLE_PIN" : "DISABLE_PIN"),
                    ("OldPinNumber", wirePin)
                ],
                allowUnverifiedWrites: allowUnverifiedWrites,
                preAuth: (wa, cr)
            )
        }
        if authed.isMU3353 {
            try await withRedEncryptLock(ip: ip) { try await run() }
        } else {
            try await run()
        }
    }

    public func changeSimPin(
        ip: String,
        oldPin: String,
        newPin: String,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let gen = sessionGeneration
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        var wa = authed.waVersion
        var cr = authed.crVersion

        let run: () async throws -> Void = {
            let oldWire = try await self.encryptPinForWire(oldPin, ip: ip, isMU3353: authed.isMU3353, wa: &wa, cr: &cr, expectedGen: gen)
            let newWire = try await self.encryptPinForWire(newPin, ip: ip, isMU3353: authed.isMU3353, wa: &wa, cr: &cr, expectedGen: gen)
            try await self.executeSignedWrite(
                ip: ip,
                pairs: [
                    ("isTest", "false"),
                    ("goformId", "ENABLE_PIN"),
                    ("OldPinNumber", oldWire),
                    ("NewPinNumber", newWire)
                ],
                allowUnverifiedWrites: allowUnverifiedWrites,
                preAuth: (wa, cr)
            )
        }
        if authed.isMU3353 {
            try await withRedEncryptLock(ip: ip) { try await run() }
        } else {
            try await run()
        }
    }

    // MARK: - Device Speed Limit & Static IP Binding

    private struct StaticAddrItemWire: Decodable {
        var hostname: FlexibleScalar?
        var mac: FlexibleScalar?
        var ip: FlexibleScalar?
    }

    private struct StaticAddrListWire: Decodable {
        var current_static_addr_list: [StaticAddrItemWire]?
    }

    public func fetchDeviceSpeedLimits(
        ip: String,
        maxSlots: Int = 16,
        allowUnverifiedWrites: Bool = false
    ) async throws -> [DeviceSpeedLimitRule] {
        _ = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        let count = max(1, min(32, maxSlots))
        let keys = (0..<count).map { "userspeedlimit_\($0)" }.joined(separator: ",")
        let data = try await sendGet(ip: ip, query: "isTest=false&cmd=\(keys)&multi_data=1", isWriteContext: true)
        guard let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        var rules: [DeviceSpeedLimitRule] = []
        for idx in 0..<count {
            let raw = (dict["userspeedlimit_\(idx)"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !raw.isEmpty else { continue }
            let parts = raw.split(separator: ",", omittingEmptySubsequences: false).map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            guard parts.count >= 4 else { continue }
            let mac = parts[0]
            let ipAddr = parts[1]
            let up = Int(parts[2]) ?? 0
            let down = Int(parts[3]) ?? 0
            if !mac.isEmpty || !ipAddr.isEmpty {
                rules.append(DeviceSpeedLimitRule(index: idx, mac: mac, ip: ipAddr, uploadKBps: up, downloadKBps: down))
            }
        }
        return rules
    }

    public func setDeviceSpeedLimit(
        ip: String,
        mac: String,
        deviceIp: String,
        uploadKBps: Int,
        downloadKBps: Int,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        guard let normalized = MacAddressHelper.normalize(mac) else {
            throw RouterClientError.writeRejected("无效的 MAC 地址")
        }
        let up = max(0, uploadKBps)
        let down = max(0, downloadKBps)
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "SPEED_CONTROL_ADD"),
                ("option", "mac"),
                ("mac", normalized.wireLower),
                ("ip_addr", deviceIp),
                ("upload_speed", String(up)),
                ("download_speed", String(down))
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    public func deleteDeviceSpeedLimit(
        ip: String,
        ruleIndex: Int,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "SPEED_CONTROL_DELETE"),
                ("delete_id", String(ruleIndex))
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    public func fetchStaticIpBindings(
        ip: String,
        allowUnverifiedWrites: Bool = false
    ) async throws -> [StaticIpBinding] {
        _ = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        let data = try await sendGet(ip: ip, query: "isTest=false&cmd=current_static_addr_list", isWriteContext: true)
        let wire = try? jsonDecoder.decode(StaticAddrListWire.self, from: data)
        return (wire?.current_static_addr_list ?? []).compactMap { item in
            let mac = item.mac?.trimmed ?? ""
            let ipAddr = item.ip?.trimmed ?? ""
            guard !mac.isEmpty, !ipAddr.isEmpty else { return nil }
            return StaticIpBinding(hostName: item.hostname?.trimmed ?? "", mac: mac, ip: ipAddr)
        }
    }

    public func addStaticIpBinding(
        ip: String,
        mac: String,
        staticIp: String,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        guard let normalized = MacAddressHelper.normalize(mac) else {
            throw RouterClientError.writeRejected("请输入有效的 MAC 地址（如 AA:BB:CC:DD:EE:FF）")
        }
        let trimmedIp = staticIp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard GatewayIPValidator.isValidRFC1918(trimmedIp) else {
            throw RouterClientError.writeRejected("请输入有效的局域网 IPv4 地址")
        }
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "BIND_STATIC_ADDRESS_ADD"),
                ("mac_address", normalized.wireLower),
                ("ip_address", trimmedIp)
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    public func deleteStaticIpBinding(
        ip: String,
        mac: String,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let cleaned = mac.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "BIND_STATIC_ADDRESS_DEL"),
                ("mac_address", "\(cleaned);")
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    // MARK: - Wi-Fi Advanced, Sleep, Coverage, WPS & NFC

    private struct WifiChipAdvancedItemWire: Decodable {
        var ChipIndex: FlexibleScalar?
        var WirelessMode: FlexibleScalar?
        var CountryCode: FlexibleScalar?
        var Channel: FlexibleScalar?
        var BandWidth: FlexibleScalar?
        var web_chip1_wifi5_compatible_switch: FlexibleScalar?
        var web_chip2_wifi5_compatible_switch: FlexibleScalar?
    }

    private struct WifiChipAdvancedListWire: Decodable {
        var ResponseList: [WifiChipAdvancedItemWire]?
    }

    private struct WifiWpsItemWire: Decodable {
        var ChipIndex: FlexibleScalar?
        var WpsStatus: FlexibleScalar?
    }

    private struct WifiWpsListWire: Decodable {
        var ResponseList: [WifiWpsItemWire]?
    }

    private struct WifiCoverageWire: Decodable {
        var WiFiCoverage: FlexibleScalar?
    }

    private struct WifiAdvancedExtraWire: Decodable {
        var wifi_lbd_enable: FlexibleScalar?
        var wifi_mbss_isolate: FlexibleScalar?
        var sysIdleTimeToSleep: FlexibleScalar?
        var web_wifi_nfc_switch: FlexibleScalar?
        var web_wifi_nfc_flag: FlexibleScalar?
        var web_chip1_wifi5_compatible_switch: FlexibleScalar?
        var web_chip2_wifi5_compatible_switch: FlexibleScalar?
    }

    public func fetchWifiAdvanced(
        ip: String,
        allowUnverifiedWrites: Bool = false
    ) async throws -> WifiAdvancedSnapshot {
        _ = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        async let swTask = optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=queryWiFiModuleSwitch")
        async let apTask = optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=queryAccessPointInfo")
        async let advTask = optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=queryWiFiChipAdvancedInfo")
        async let covTask = optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=queryWiFiCoverage")
        async let wpsTask = optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=queryWpsStatus")
        async let extraTask = optionalGetPropagatingCancel(
            ip: ip,
            query: "isTest=false&cmd=wifi_lbd_enable,wifi_mbss_isolate,sysIdleTimeToSleep,web_wifi_nfc_switch,web_wifi_nfc_flag,web_chip1_wifi5_compatible_switch,web_chip2_wifi5_compatible_switch&multi_data=1"
        )

        let swData = try await swTask
        let apData = try await apTask
        let advData = try await advTask
        let covData = try await covTask
        let wpsData = try await wpsTask
        let extraData = try await extraTask

        let extra = extraData.flatMap { try? jsonDecoder.decode(WifiAdvancedExtraWire.self, from: $0) }
        let swWire = swData.flatMap { try? jsonDecoder.decode(WifiModuleSwitchWire.self, from: $0) }
        let wifiSwitch = swWire?.WiFiModuleSwitch?.trimmed ?? "1"
        let apList = apData.flatMap { try? jsonDecoder.decode(WifiAccessPointListWire.self, from: $0).ResponseList } ?? []
        var main24On = false
        var main5On = false
        for ap in apList where (ap.AccessPointIndex?.intValue ?? 0) == 0 {
            if (ap.ChipIndex?.intValue ?? 0) == 0 { main24On = ap.AccessPointSwitchStatus?.trimmed == "1" }
            if (ap.ChipIndex?.intValue ?? 0) == 1 { main5On = ap.AccessPointSwitchStatus?.trimmed == "1" }
        }
        let chipMode = Self.resolveWifiChipMode(wifiSwitch: wifiSwitch, main24gOn: main24On, main5gOn: main5On)

        let advList = advData.flatMap { try? jsonDecoder.decode(WifiChipAdvancedListWire.self, from: $0).ResponseList } ?? []
        var chip24: WifiChipAdvancedConfig?
        var chip5: WifiChipAdvancedConfig?
        for item in advList {
            let idx = item.ChipIndex?.intValue ?? 0
            let compatRaw = idx == 1
                ? (item.web_chip2_wifi5_compatible_switch?.trimmed.isEmpty == false ? item.web_chip2_wifi5_compatible_switch?.trimmed : extra?.web_chip2_wifi5_compatible_switch?.trimmed)
                : (item.web_chip1_wifi5_compatible_switch?.trimmed.isEmpty == false ? item.web_chip1_wifi5_compatible_switch?.trimmed : extra?.web_chip1_wifi5_compatible_switch?.trimmed)
            let cfg = WifiChipAdvancedConfig(
                chipIndex: idx,
                wirelessMode: item.WirelessMode?.trimmed ?? "0",
                countryCode: item.CountryCode?.trimmed ?? "CN",
                channel: item.Channel?.trimmed ?? "0",
                bandWidth: item.BandWidth?.trimmed ?? "0",
                wifi5Compatible: compatRaw == "1"
            )
            if idx == 1 { chip5 = cfg } else { chip24 = cfg }
        }

        let covWire = covData.flatMap { try? jsonDecoder.decode(WifiCoverageWire.self, from: $0) }
        let covRaw = covWire?.WiFiCoverage?.trimmed ?? "long_mode"
        let wpsList = wpsData.flatMap { try? jsonDecoder.decode(WifiWpsListWire.self, from: $0).ResponseList } ?? []
        let wps24 = wpsList.first { ($0.ChipIndex?.intValue ?? 0) == 0 }?.WpsStatus?.trimmed == "1"
        let wps5 = wpsList.first { ($0.ChipIndex?.intValue ?? 0) == 1 }?.WpsStatus?.trimmed == "1"

        let rawLbd = extra?.wifi_lbd_enable?.trimmed == "1"
        return WifiAdvancedSnapshot(
            wifiModuleEnabled: wifiSwitch != "0",
            bandSteeringEnabled: rawLbd && chipMode == "chip1_2",
            activeChipMode: chipMode,
            apMultiIsolation: extra?.wifi_mbss_isolate?.trimmed == "1",
            chip24g: chip24,
            chip5g: chip5,
            sleepDuration: WifiSleepDuration.fromWire(extra?.sysIdleTimeToSleep?.trimmed ?? "-1"),
            coverageRaw: covRaw,
            coverage: WifiCoverageLevel.fromWire(covRaw),
            wpsActive24g: wps24,
            wpsActive5g: wps5,
            nfcEnabled: extra?.web_wifi_nfc_switch?.trimmed == "1",
            nfcTarget: NfcTargetAp.fromWire(extra?.web_wifi_nfc_flag?.trimmed ?? "1")
        )
    }

    public func setWifiModuleAndBandSteering(
        ip: String,
        enabled: Bool,
        bandSteering: Bool,
        apMultiIsolation: Bool,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        var pairs: [(String, String)] = [
            ("isTest", "false"),
            ("goformId", "switchWiFiModule"),
            ("SwitchOption", enabled ? "1" : "0")
        ]
        if enabled {
            pairs.append(("wifi_lbd_enable", bandSteering ? "1" : "0"))
            pairs.append(("wifi_mbss_isolate", apMultiIsolation ? "1" : "0"))
        }
        try await executeSignedWrite(
            ip: ip,
            pairs: pairs,
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
        await waitForWifiModuleReady(ip: ip)
    }

    public func setWifiChipMode(
        ip: String,
        chipEnum: String,
        guestEnabled: Bool? = nil,
        apMultiIsolation: Bool? = nil,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        var effectiveGuest = guestEnabled
        var effectiveIsolate = apMultiIsolation
        if effectiveGuest == nil || effectiveIsolate == nil {
            if effectiveGuest == nil,
               let apData = try await optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=queryAccessPointInfo"),
               let list = try? jsonDecoder.decode(WifiAccessPointListWire.self, from: apData).ResponseList {
                effectiveGuest = list.contains { ($0.AccessPointIndex?.intValue ?? 0) == 1 && $0.AccessPointSwitchStatus?.trimmed == "1" }
            }
            if effectiveIsolate == nil,
               let extraData = try await optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=wifi_mbss_isolate&multi_data=1"),
               let extra = try? jsonDecoder.decode(WifiAdvancedExtraWire.self, from: extraData) {
                effectiveIsolate = extra.wifi_mbss_isolate?.trimmed == "1"
            }
        }
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "switchWiFiChip"),
                ("ChipEnum", chipEnum),
                ("GuestEnable", (effectiveGuest ?? false) ? "1" : "0"),
                ("wifi_mbss_isolate", (effectiveIsolate ?? false) ? "1" : "0")
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
        await waitForWifiModuleReady(ip: ip)
    }

    public func updateWifiChipAdvanced(
        ip: String,
        config: WifiChipAdvancedConfig,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        var pairs: [(String, String)] = [
            ("isTest", "false"),
            ("goformId", "setWiFiChipAdvancedInfo"),
            ("ChipIndex", String(config.chipIndex)),
            ("WirelessMode", config.wirelessMode),
            ("CountryCode", config.countryCode),
            ("Channel", config.channel),
            ("BandWidth", config.bandWidth)
        ]
        if config.chipIndex == 0 {
            pairs.append(("web_chip1_wifi5_compatible_switch", config.wifi5Compatible ? "1" : "0"))
        } else {
            pairs.append(("web_chip2_wifi5_compatible_switch", config.wifi5Compatible ? "1" : "0"))
        }
        try await executeSignedWrite(
            ip: ip,
            pairs: pairs,
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
        await waitForWifiModuleReady(ip: ip)
    }

    public func setWifiSleepDuration(
        ip: String,
        duration: WifiSleepDuration,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "SET_WIFI_SLEEP_INFO"),
                ("sysIdleTimeToSleep", duration.rawValue)
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    public func setWifiCoverage(
        ip: String,
        level: WifiCoverageLevel,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "setWiFiCoverage"),
                ("WiFiCoverage", level.rawValue)
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
        await waitForWifiModuleReady(ip: ip)
    }

    public func triggerWps(
        ip: String,
        chipIndex: Int,
        accessPointIndex: Int = 0,
        bandSteering: Bool,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", bandSteering ? "startWps_CAP" : "startWps"),
                ("ChipIndex", bandSteering ? "9" : String(chipIndex)),
                ("ActiveWpsAccessPointIndex", String(accessPointIndex)),
                ("WpsMode", "PBC")
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    public func updateNfcSettings(
        ip: String,
        enabled: Bool,
        target: NfcTargetAp,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "WIFI_NFC_SET"),
                ("web_wifi_nfc_switch", enabled ? "1" : "0"),
                ("web_wifi_nfc_flag", target.rawValue)
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    // MARK: - Device Maintenance, Timed Reboot & OTA

    private struct MaintenanceWire: Decodable {
        var led_off_mode_switch: FlexibleScalar?
        var is_support_indicator_light: FlexibleScalar?
        var reboot_schedule_enable: FlexibleScalar?
        var reboot_schedule_mode: FlexibleScalar?
        var reboot_hour1: FlexibleScalar?
        var reboot_min1: FlexibleScalar?
        var reboot_hour2: FlexibleScalar?
        var reboot_min2: FlexibleScalar?
        var reboot_timeframe_hours1: FlexibleScalar?
        var reboot_timeframe_hours2: FlexibleScalar?
        var reboot_dow: FlexibleScalar?
        var reboot_dod: FlexibleScalar?
        var new_version_state: FlexibleScalar?
        var dm_new_version: FlexibleScalar?
        var dm_description: FlexibleScalar?
        var dm_last_check_time: FlexibleScalar?
        var wa_inner_version: FlexibleScalar?
    }

    private struct OtaAutoSettingWire: Decodable {
        var UpgMode: FlexibleScalar?
        var UpgRoamPermission: FlexibleScalar?
    }

    public func fetchDeviceMaintenance(
        ip: String,
        allowUnverifiedWrites: Bool = false
    ) async throws -> DeviceMaintenanceSnapshot {
        _ = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        async let mainTask = sendGet(
            ip: ip,
            query: "isTest=false&cmd=led_off_mode_switch,is_support_indicator_light,reboot_schedule_enable,reboot_schedule_mode,reboot_hour1,reboot_min1,reboot_hour2,reboot_min2,reboot_timeframe_hours1,reboot_timeframe_hours2,reboot_dow,reboot_dod,new_version_state,dm_new_version,dm_description,dm_last_check_time,wa_inner_version&multi_data=1",
            isWriteContext: true
        )
        async let otaAutoTask = optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=GetUpgAutoSetting")
        let mainData = try await mainTask
        let otaAutoData = try await otaAutoTask

        let wire = try jsonDecoder.decode(MaintenanceWire.self, from: mainData)
        let otaAuto = otaAutoData.flatMap { try? jsonDecoder.decode(OtaAutoSettingWire.self, from: $0) }

        let mode = wire.reboot_schedule_mode?.trimmed == "1" ? "1" : "2"
        let hour = mode == "1" ? (wire.reboot_hour1?.intValue ?? 3) : (wire.reboot_hour2?.intValue ?? 3)
        let minute = mode == "1" ? (wire.reboot_min1?.intValue ?? 0) : (wire.reboot_min2?.intValue ?? 0)
        let timeframe = (mode == "1" ? wire.reboot_timeframe_hours1?.trimmed : wire.reboot_timeframe_hours2?.trimmed) ?? "00-01"

        let schedule = TimedRebootSchedule(
            enabled: wire.reboot_schedule_enable?.trimmed == "1",
            mode: mode,
            hour: hour,
            minute: minute,
            dayOfWeek: wire.reboot_dow?.trimmed ?? "1",
            intervalDays: wire.reboot_dod?.trimmed ?? "1",
            timeframeHours: timeframe.isEmpty ? "00-01" : timeframe
        )

        let otaState = wire.new_version_state?.trimmed ?? ""
        let hasNew = otaState == "1" || otaState == "version_has_new_critical_software" || otaState == "version_has_new_optional_software"
        let ota = OtaUpdateStatus(
            currentVersion: wire.wa_inner_version?.trimmed ?? "",
            state: otaState,
            hasNewVersion: hasNew,
            newVersion: wire.dm_new_version?.trimmed ?? "",
            releaseNotes: wire.dm_description?.trimmed ?? "",
            autoCheckEnabled: otaAuto?.UpgMode?.trimmed == "1",
            allowRoamingUpdate: otaAuto?.UpgRoamPermission?.trimmed == "1",
            lastCheckTime: wire.dm_last_check_time?.trimmed ?? ""
        )

        return DeviceMaintenanceSnapshot(
            indicatorLightOn: wire.led_off_mode_switch?.trimmed == "1",
            supportsIndicatorLight: wire.is_support_indicator_light?.trimmed != "0",
            timedReboot: schedule,
            ota: ota
        )
    }

    public func setIndicatorLight(
        ip: String,
        lightOn: Bool,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "INDICATOR_LIGHT_SETTING"),
                ("led_off_mode_switch", lightOn ? "1" : "0")
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    public func saveTimedReboot(
        ip: String,
        schedule: TimedRebootSchedule,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        let hh = String(schedule.hour)
        let mm = String(format: "%02d", schedule.minute)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "FIX_TIME_REBOOT_SCHEDULE"),
                ("reboot_schedule_enable", schedule.enabled ? "1" : "0"),
                ("reboot_schedule_mode", schedule.mode),
                ("reboot_hour1", hh),
                ("reboot_min1", mm),
                ("reboot_hour2", hh),
                ("reboot_min2", mm),
                ("reboot_timeframe_hours1", schedule.timeframeHours),
                ("reboot_timeframe_hours2", schedule.timeframeHours),
                ("reboot_dow", schedule.dayOfWeek),
                ("reboot_dod", schedule.intervalDays)
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    public func checkOtaUpdate(
        ip: String,
        allowUnverifiedWrites: Bool = false
    ) async throws -> OtaUpdateStatus {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "IF_UPGRADE"),
                ("select_op", "check"),
                ("ota_manual_check_roam_state", "1")
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            let snap = try await fetchDeviceMaintenance(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
            let st = snap.ota.state.lowercased()
            if snap.ota.hasNewVersion || st == "0" || st == "version_no_new_software" || st == "version_checking_failed" || st == "network_unavailable" {
                return snap.ota
            }
        }
        return try await fetchDeviceMaintenance(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites).ota
    }

    public func rebootDevice(
        ip: String,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "REBOOT_DEVICE")
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    public func shutdownDevice(
        ip: String,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "SHUTDOWN_DEVICE")
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    public func restoreFactorySettings(
        ip: String,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "RESTORE_FACTORY_SETTINGS")
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    // MARK: - Full Web Admin APIs (Detail Info, Offline, Diagnostics, Traffic Alert, SMS Settings)

    private func encryptRedSecretIfNeeded(
        _ plain: String,
        ip: String,
        isMU3353: Bool,
        wa: inout String,
        cr: inout String,
        expectedGen: UInt64
    ) async throws -> String {
        guard isMU3353 else { return plain }
        var key = redEncryptKeyByIP[ip]
        if key == nil {
            switch try await negotiateRedEncryptKeyIfNeeded(ip: ip, wa: &wa, cr: &cr, expectedGen: expectedGen, holdingRedLock: true) {
            case .success(let k): key = k
            case .failure(let msg): throw RouterClientError.writeRejected("加密信道初始化失败：\(msg)")
            }
        }
        guard let k = key, let enc = ZteCrypto.aes256GcmRedEncrypt(plain, key: k) else {
            throw RouterClientError.writeRejected("加密敏感参数失败")
        }
        return enc
    }

    private enum RedDecryptOutcome {
        case empty
        case plainOrDecrypted(String)
        case failed
    }

    private func decryptRedSecretStrict(_ raw: String, ip: String, isMU3353: Bool) -> RedDecryptOutcome {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        guard isMU3353 else { return .plainOrDecrypted(trimmed) }
        guard let key = redEncryptKeyByIP[ip],
              let dec = ZteCrypto.aes256GcmRedDecrypt(trimmed, key: key) else {
            return .failed
        }
        return .plainOrDecrypted(dec)
    }

    private func ensureRedKeyReady(
        ip: String,
        isMU3353: Bool,
        wa: inout String,
        cr: inout String,
        expectedGen: UInt64,
        forceRefresh: Bool = false
    ) async throws {
        guard isMU3353 else { return }
        if forceRefresh {
            redEncryptKeyByIP.removeValue(forKey: ip)
            redEncryptNegotiationFailedByIP.removeValue(forKey: ip)
        }
        guard redEncryptKeyByIP[ip] == nil else { return }
        switch try await negotiateRedEncryptKeyIfNeeded(ip: ip, wa: &wa, cr: &cr, expectedGen: expectedGen) {
        case .success:
            return
        case .failure(let msg):
            throw RouterClientError.writeRejected("加密信道初始化失败：\(msg)")
        }
    }

    private func decryptRedSecretIfNeeded(_ raw: String, ip: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let key = redEncryptKeyByIP[ip], let dec = ZteCrypto.aes256GcmRedDecrypt(trimmed, key: key) {
            return dec
        }
        return trimmed
    }

    public func fetchDeviceDetailInfo(
        ip: String,
        allowUnverifiedWrites: Bool = false
    ) async throws -> DeviceDetailInfo {
        let gen = sessionGeneration
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        var wa = authed.waVersion
        var cr = authed.crVersion
        if authed.isMU3353 && redEncryptKeyByIP[ip] == nil {
            _ = try await negotiateRedEncryptKeyIfNeeded(ip: ip, wa: &wa, cr: &cr, expectedGen: gen)
        }

        let idNetCmd = "model_name,device_market_name,imei,sim_imsi,sim_iccid,wa_inner_version,hardware_version,web_version,wan_ipaddr,ipv6_wan_ipaddr,prefer_dns_auto,standby_dns_auto,prefer_dns_manual,standby_dns_manual,lan_ipaddr,wlan_mac_address,mac_address,lan_mac,wa_mac"
        let cellCmd = "network_type,network_Z5g_CELL_ID,network_cell_id,Z5g_CELL_ID,nr5g_cell_id,cell_id,lac_code,Z5g_tac,lte_tac,tac,network_Z5g_PCI,network_Z_PCI,Z5g_pci,nr5g_pci,Lte_pci,lte_pci,pci"

        async let idNetDataTask = sendGet(ip: ip, query: "isTest=false&cmd=\(idNetCmd)&multi_data=1", isWriteContext: true)
        async let cellDataTask = optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=\(cellCmd)&multi_data=1")

        let idNetData = try await idNetDataTask
        let cellData = try await cellDataTask

        var dict = (try? JSONSerialization.jsonObject(with: idNetData) as? [String: Any]) ?? [:]
        if let cellData, let cellDict = try? JSONSerialization.jsonObject(with: cellData) as? [String: Any] {
            for (k, v) in cellDict where dict[k] == nil {
                dict[k] = v
            }
        }

        func rawStr(_ k: String) -> String {
            if let s = dict[k] as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let n = dict[k] as? NSNumber { return n.stringValue }
            return ""
        }

        func isPlaceholder(_ s: String) -> Bool {
            let lower = s.lowercased()
            return lower.isEmpty || lower == "-" || lower == "--" || lower == "n/a" || lower == "null" || lower == "none"
        }

        func firstValidPair(_ keys: [String], decrypt: Bool = false) -> (key: String, value: String)? {
            for k in keys {
                let raw = rawStr(k)
                guard !isPlaceholder(raw) else { continue }
                let val = decrypt ? decryptRedSecretIfNeeded(raw, ip: ip) : raw
                if !isPlaceholder(val) { return (k, val) }
            }
            return nil
        }

        func firstValid(_ keys: [String], decrypt: Bool = false) -> String {
            firstValidPair(keys, decrypt: decrypt)?.value ?? ""
        }

        let netTypeRaw = firstValid(["network_type"])
        let netTypeUpper = netTypeRaw.uppercased()
        let is5GSA = ["SA", "NR", "NR5G", "5G", "5G_SA", "5G SA", "NR5G_SA"].contains(netTypeUpper)
        let is5G = is5GSA || ["ENDC", "NSA", "5G_NSA", "5G NSA", "NR5G_NSA"].contains(netTypeUpper)

        let dns1 = firstValid(["prefer_dns_auto", "prefer_dns_manual"])
        let dns2 = firstValid(["standby_dns_auto", "standby_dns_manual"])

        let cellKeys = is5GSA
            ? ["network_Z5g_CELL_ID", "Z5g_CELL_ID", "nr5g_cell_id", "network_cell_id", "cell_id"]
            : ["network_cell_id", "cell_id", "network_Z5g_CELL_ID", "Z5g_CELL_ID", "nr5g_cell_id"]
        let cellPair = firstValidPair(cellKeys)
        let cellAlwaysHex = authed.isMU3353 || cellPair?.key == "network_Z5g_CELL_ID" || cellPair?.key == "network_cell_id"
        let cellId = Self.formatHexDecimalToken(cellPair?.value ?? "", alwaysHex: cellAlwaysHex)

        let lacPair = firstValidPair(["lac_code", "Z5g_tac", "lte_tac", "tac"])
        let lacAlwaysHex = authed.isMU3353 || lacPair?.key == "lac_code"
        let lac = Self.formatHexDecimalToken(lacPair?.value ?? "", alwaysHex: lacAlwaysHex)

        let pciKeys = is5G
            ? ["network_Z5g_PCI", "Z5g_pci", "nr5g_pci", "network_Z_PCI", "lte_pci", "Lte_pci", "pci"]
            : ["network_Z_PCI", "lte_pci", "Lte_pci", "pci", "network_Z5g_PCI", "Z5g_pci", "nr5g_pci"]
        let pciPair = firstValidPair(pciKeys)
        let pciAlwaysHex = pciPair?.key == "network_Z5g_PCI"
            || pciPair?.key == "network_Z_PCI"
            || (authed.isMU3353 && pciPair?.key == "lte_pci")
        let pciMax: UInt64 = (pciPair?.key == "network_Z5g_PCI" || pciPair?.key == "Z5g_pci" || pciPair?.key == "nr5g_pci" || is5G) ? 1007 : 503
        let pci = Self.formatHexDecimalToken(pciPair?.value ?? "", alwaysHex: pciAlwaysHex, maxDecimalValue: pciMax)
        let lanIp = firstValid(["lan_ipaddr"])

        return DeviceDetailInfo(
            modelName: firstValid(["model_name"]),
            marketName: firstValid(["device_market_name"]),
            imei: firstValid(["imei"]),
            imsi: firstValid(["sim_imsi"], decrypt: true),
            iccid: firstValid(["sim_iccid"]),
            softwareVersion: firstValid(["wa_inner_version"]),
            hardwareVersion: firstValid(["hardware_version"]),
            webVersion: firstValid(["web_version"]),
            wanIpv4: firstValid(["wan_ipaddr"]),
            wanIpv6: firstValid(["ipv6_wan_ipaddr"]),
            dnsPrimary: dns1,
            dnsSecondary: dns2,
            lanIp: lanIp.isEmpty ? ip : lanIp,
            lanMac: firstValid(["wlan_mac_address", "mac_address", "lan_mac", "wa_mac"]),
            cellId: cellId,
            lac: lac,
            pci: pci,
            networkType: netTypeRaw
        )
    }

    public struct MU3353RadioSupplement: Equatable, Sendable {
        public var pciText: String
        public var modulationSummary: String
        public var compactModulationText: String?

        public init(pciText: String, modulationSummary: String, compactModulationText: String?) {
            self.pciText = pciText
            self.modulationSummary = modulationSummary
            self.compactModulationText = compactModulationText
        }
    }

    /// Lightweight MU3353 supplementary GET for fields omitted from the 38-field `mu3353CmdList` budget
    /// (`network_Z5g_PCI`, `network_Z_PCI`, `lte_pci`, and 4G/5G QAM tokens per B09 `network_info.js`).
    public func fetchMU3353RadioSupplement(ip: String, networkBadge: String) async -> MU3353RadioSupplement? {
        let cmd = "network_type,network_Z5g_PCI,network_Z_PCI,lte_pci,ppp_5g_dl_qam,ppp_5g_ul_qam,ppp_4g_dl_qam,ppp_4g_ul_qam"
        guard let data = try? await optionalGetPropagatingCancel(
            ip: ip,
            query: "isTest=false&cmd=\(cmd)&multi_data=1"
        ),
        let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }

        func scalar(_ k: String) -> String {
            if let s = dict[k] as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let n = dict[k] as? NSNumber { return n.stringValue }
            return ""
        }
        func valid(_ k: String) -> String {
            let s = scalar(k)
            let l = s.lowercased()
            return (l.isEmpty || l == "-" || l == "--" || l == "n/a" || l == "null" || l == "none") ? "" : s
        }

        let netType = valid("network_type").uppercased()
        let is5GSA = ["SA", "NR", "NR5G", "5G", "5G_SA", "5G SA", "NR5G_SA"].contains(netType)
            || (netType.isEmpty && networkBadge.uppercased().contains("5G SA"))
        let is5GNSA = ["ENDC", "NSA", "5G_NSA", "5G NSA", "NR5G_NSA"].contains(netType)
            || (netType.isEmpty && networkBadge.uppercased().contains("5G NSA"))
        let is5G = is5GSA || is5GNSA

        let pciDecimal: String = {
            let candidates: [(key: String, maxVal: UInt64)] = is5G
                ? [("network_Z5g_PCI", 1007), ("network_Z_PCI", 503), ("lte_pci", 503)]
                : [("network_Z_PCI", 503), ("lte_pci", 503), ("network_Z5g_PCI", 1007)]
            for (k, maxVal) in candidates {
                let raw = valid(k)
                guard !raw.isEmpty else { continue }
                if let dec = Self.parseHexDecimalNumber(raw, alwaysHex: true, maxDecimalValue: maxVal), dec > 0 || raw == "0" {
                    return String(dec)
                }
            }
            return ""
        }()

        let dlQam: String
        let ulQam: String
        if is5GSA {
            dlQam = valid("ppp_5g_dl_qam")
            ulQam = valid("ppp_5g_ul_qam")
        } else if is5GNSA {
            let d5 = valid("ppp_5g_dl_qam")
            let u5 = valid("ppp_5g_ul_qam")
            dlQam = (!d5.isEmpty && d5 != "0") ? d5 : valid("ppp_4g_dl_qam")
            ulQam = (!u5.isEmpty && u5 != "0") ? u5 : valid("ppp_4g_ul_qam")
        } else {
            dlQam = valid("ppp_4g_dl_qam")
            ulQam = valid("ppp_4g_ul_qam")
        }

        let pciText = pciDecimal.isEmpty ? "PCI —" : "PCI \(pciDecimal)"
        let modSummary = TelemetryParser.formatModulationSummary(dl: dlQam, ul: ulQam)
        let compactMod = TelemetryParser.formatCompactModulationSummary(dl: dlQam, ul: ulQam)
        return MU3353RadioSupplement(
            pciText: pciText,
            modulationSummary: modSummary,
            compactModulationText: compactMod
        )
    }

    private static func parseHexDecimalNumber(
        _ raw: String,
        alwaysHex: Bool,
        maxDecimalValue: UInt64? = nil
    ) -> UInt64? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("0x") {
            return UInt64(lower.dropFirst(2), radix: 16)
        }
        guard trimmed.range(of: "^[0-9a-fA-F]+$", options: .regularExpression) != nil else {
            return nil
        }
        let hasHexLetters = trimmed.range(of: "[a-fA-F]", options: .regularExpression) != nil
        if alwaysHex || hasHexLetters {
            if let hexVal = UInt64(trimmed, radix: 16) {
                if let maxVal = maxDecimalValue, hexVal > maxVal,
                   !hasHexLetters, let decVal = UInt64(trimmed, radix: 10), decVal <= maxVal {
                    return decVal
                }
                return hexVal
            }
        }
        return UInt64(trimmed, radix: 10)
    }

    private static func formatHexDecimalToken(
        _ raw: String,
        alwaysHex: Bool,
        maxDecimalValue: UInt64? = nil
    ) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("0x") {
            let hexPart = String(trimmed.dropFirst(2))
            if let dec = UInt64(hexPart, radix: 16) {
                return "\(dec) (0x\(hexPart.uppercased()))"
            }
            return trimmed
        }
        guard trimmed.range(of: "^[0-9a-fA-F]+$", options: .regularExpression) != nil else {
            return trimmed
        }
        let hasHexLetters = trimmed.range(of: "[a-fA-F]", options: .regularExpression) != nil
        if alwaysHex || hasHexLetters, let hexVal = UInt64(trimmed, radix: 16) {
            if let maxVal = maxDecimalValue, hexVal > maxVal,
               !hasHexLetters, let decVal = UInt64(trimmed, radix: 10), decVal <= maxVal {
                return String(decVal)
            }
            return "\(hexVal) (0x\(trimmed.uppercased()))"
        }
        return trimmed
    }

    private struct OfflineStationWire: Decodable {
        var hostname: FlexibleScalar?
        var mac_addr: FlexibleScalar?
        var ip_addr: FlexibleScalar?
    }

    private struct OfflineListWire: Decodable {
        var offline_station_list: [OfflineStationWire]?
    }

    public func fetchOfflineDevices(
        ip: String,
        allowUnverifiedWrites: Bool = false
    ) async throws -> [OfflineDevice] {
        _ = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        let data = try await sendGet(ip: ip, query: "isTest=false&cmd=offline_station_list", isWriteContext: true)
        let wire = try? jsonDecoder.decode(OfflineListWire.self, from: data)
        return (wire?.offline_station_list ?? []).compactMap { item in
            let mac = item.mac_addr?.trimmed ?? ""
            guard !mac.isEmpty else { return nil }
            return OfflineDevice(
                name: item.hostname?.trimmed ?? "",
                mac: mac,
                ip: item.ip_addr?.trimmed ?? ""
            )
        }
    }

    public func runNetworkDiagnostic(
        ip: String,
        host: String,
        mode: DiagToolMode,
        pingCount: Int = 4,
        allowUnverifiedWrites: Bool = false
    ) async throws -> String {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty else {
            throw RouterClientError.writeRejected("请输入有效的目标域名或 IP 地址")
        }
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        var pairs: [(String, String)] = [
            ("isTest", "false"),
            ("goformId", "DIAGLOG"),
            ("DIAG_URL", cleanHost),
            ("DIAG_CHECK", mode.rawValue)
        ]
        if mode == .ping {
            pairs.append(contentsOf: [
                ("ping_count", String(max(1, min(10, pingCount)))),
                ("ping_type", "0"),
                ("ping_quiet", "0"),
                ("ping_size", "32")
            ])
        }
        try await executeSignedWrite(
            ip: ip,
            pairs: pairs,
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
        try? await Task.sleep(nanoseconds: 2_500_000_000)

        let endpoint: String
        switch mode {
        case .ping: endpoint = "PingMessages"
        case .traceroute: endpoint = "TracerouteMessages"
        case .nslookup: endpoint = "NslookupMessages"
        }
        guard let url = URL(string: "http://\(ip)/\(endpoint)?_=\(Int(Date().timeIntervalSince1970 * 1000))") else {
            return "诊断命令已执行，未读取到输出文本。"
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 12
        req.setValue("http://\(ip)/index.html", forHTTPHeaderField: "Referer")
        if let cookie = sessionCookieHeaderByIP[ip] {
            req.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        if let (data, _) = try? await transport.send(req, isWrite: true),
           let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            return text
        }
        return "诊断指令已提交，请稍后再次点击查看输出。"
    }

    private struct TrafficAlertWire: Decodable {
        var flux_data_volume_limit_switch: FlexibleScalar?
        var flux_data_volume_limit_unit: FlexibleScalar?
        var flux_data_volume_limit_size: FlexibleScalar?
        var flux_data_volume_alert_percent: FlexibleScalar?
        var flux_auto_clear_flow_data_switch: FlexibleScalar?
        var flux_clear_date: FlexibleScalar?
        var flux_limited_disconnect: FlexibleScalar?
    }

    public func fetchTrafficAlertSettings(
        ip: String,
        allowUnverifiedWrites: Bool = false
    ) async throws -> RouterTrafficAlertSettings {
        _ = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        let data = try await sendGet(
            ip: ip,
            query: "isTest=false&cmd=flux_data_volume_limit_switch,flux_data_volume_limit_unit,flux_data_volume_limit_size,flux_data_volume_alert_percent,flux_auto_clear_flow_data_switch,flux_clear_date,flux_limited_disconnect&multi_data=1",
            isWriteContext: true
        )
        let wire = try jsonDecoder.decode(TrafficAlertWire.self, from: data)
        let limitUnit = wire.flux_data_volume_limit_unit?.trimmed.isEmpty == false ? (wire.flux_data_volume_limit_unit?.trimmed ?? "data") : "data"
        let sizeRaw = wire.flux_data_volume_limit_size?.trimmed ?? "100_1024"
        var multiplier = 1024
        let limitGB: Double
        if sizeRaw.contains("_") {
            let parts = sizeRaw.split(separator: "_")
            let val = Double(parts.first ?? "0") ?? 0
            let unit = Int(parts.last ?? "1024") ?? 1024
            multiplier = unit
            limitGB = unit == 1 ? (val / 1024.0) : (unit == 1_048_576 ? val * 1024.0 : val)
        } else {
            limitGB = Double(sizeRaw) ?? 100
        }
        return RouterTrafficAlertSettings(
            enabled: wire.flux_data_volume_limit_switch?.trimmed == "1",
            limitGB: max(0, limitGB),
            alertPercent: wire.flux_data_volume_alert_percent?.intValue ?? 80,
            autoClearEnabled: wire.flux_auto_clear_flow_data_switch?.trimmed == "on" || wire.flux_auto_clear_flow_data_switch?.trimmed == "1",
            clearDay: wire.flux_clear_date?.intValue ?? 1,
            disconnectWhenOverLimit: wire.flux_limited_disconnect?.trimmed == "1",
            limitUnit: limitUnit,
            sizeUnitMultiplier: multiplier
        )
    }

    public func saveTrafficAlertSettings(
        ip: String,
        settings: RouterTrafficAlertSettings,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        guard settings.limitGB.isFinite, settings.limitGB >= 0 else {
            throw RouterClientError.writeRejected("流量限额无效")
        }
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        let sizeToken: String
        if settings.limitGB > 0 && settings.limitGB < 1 {
            let mb = max(1, Int((settings.limitGB * 1024.0).rounded()))
            sizeToken = "\(mb)_1"
        } else if settings.sizeUnitMultiplier == 1 {
            let mb = max(1, Int((settings.limitGB * 1024.0).rounded()))
            sizeToken = "\(mb)_1"
        } else if settings.sizeUnitMultiplier == 1_048_576 && settings.limitGB >= 1024 {
            let tb = max(1, Int((settings.limitGB / 1024.0).rounded()))
            sizeToken = "\(tb)_1048576"
        } else {
            let gb = max(1, Int(settings.limitGB.rounded()))
            sizeToken = "\(gb)_1024"
        }
        var pairs: [(String, String)] = [
            ("isTest", "false"),
            ("goformId", "DATA_LIMIT_SETTING"),
            ("flux_data_volume_limit_switch", settings.enabled ? "1" : "0"),
            ("flux_auto_clear_flow_data_switch", settings.autoClearEnabled ? "on" : "off"),
            ("flux_limited_disconnect", settings.disconnectWhenOverLimit ? "1" : "0"),
            ("notify_deviceui_enable", "0")
        ]
        if settings.enabled {
            pairs.append(contentsOf: [
                ("flux_data_volume_limit_unit", settings.limitUnit == "time" ? "time" : "data"),
                ("flux_data_volume_limit_size", sizeToken),
                ("flux_data_volume_alert_percent", String(settings.alertPercent))
            ])
        }
        if settings.autoClearEnabled {
            pairs.append(("flux_clear_date", String(settings.clearDay)))
        }
        try await executeSignedWrite(
            ip: ip,
            pairs: pairs,
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    private struct SmsSettingWire: Decodable {
        var sms_para_sca: FlexibleScalar?
        var sms_para_status_report: FlexibleScalar?
        var sms_para_validity_period: FlexibleScalar?
    }

    public func fetchSmsCenterSettings(
        ip: String,
        allowUnverifiedWrites: Bool = false
    ) async throws -> SmsCenterSettings {
        _ = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        let data = try await sendGet(ip: ip, query: "isTest=false&cmd=sms_parameter_info", isWriteContext: true)
        let wire = try jsonDecoder.decode(SmsSettingWire.self, from: data)
        let validity: SmsValidityPeriod
        switch wire.sms_para_validity_period?.intValue ?? 143 {
        case 143: validity = .twelveHours
        case 167: validity = .oneDay
        case 173: validity = .oneWeek
        case 244, 255: validity = .largest
        default: validity = .twelveHours
        }
        return SmsCenterSettings(
            centerNumber: wire.sms_para_sca?.trimmed ?? "",
            validity: validity,
            deliveryReport: wire.sms_para_status_report?.trimmed == "1"
        )
    }

    public func saveSmsCenterSettings(
        ip: String,
        settings: SmsCenterSettings,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "SET_MESSAGE_CENTER"),
                ("save_time", settings.validity.rawValue),
                ("MessageCenter", settings.centerNumber.trimmingCharacters(in: .whitespacesAndNewlines)),
                ("status_save", settings.deliveryReport ? "1" : "0"),
                ("save_location", "native"),
                ("notCallback", "true")
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
        try await pollSmsCommandStatus(ip: ip, smsCmd: 3, maxSeconds: 12)
    }

    // MARK: - APN, Manual Network Scan & Cell Lock

    public func fetchApnSettings(
        ip: String,
        allowUnverifiedWrites: Bool = false
    ) async throws -> ApnSettingsSnapshot {
        let gen = sessionGeneration
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        var wa = authed.waVersion
        var cr = authed.crVersion
        try await ensureRedKeyReady(ip: ip, isMU3353: authed.isMU3353, wa: &wa, cr: &cr, expectedGen: gen)

        let v4Keys = (0..<20).map { "APN_config\($0)" }.joined(separator: ",")
        let v6Keys = (0..<20).map { "ipv6_APN_config\($0)" }.joined(separator: ",")

        func loadRawDicts() async throws -> ([String: Any], [String: Any]) {
            async let metaTask = sendGet(
                ip: ip,
                query: "isTest=false&cmd=apn_mode,apn_Current_index,apn_num_preset,\(v4Keys)&multi_data=1",
                isWriteContext: true
            )
            async let v6Task = optionalGetPropagatingCancel(
                ip: ip,
                query: "isTest=false&cmd=\(v6Keys)&multi_data=1"
            )
            let metaData = try await metaTask
            let v6Data = try await v6Task
            let d4 = (try? JSONSerialization.jsonObject(with: metaData) as? [String: Any]) ?? [:]
            let d6 = v6Data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            return (d4, d6)
        }

        func intVal(_ dict: [String: Any], _ key: String, fallback: Int) -> Int {
            if let n = dict[key] as? NSNumber { return n.intValue }
            if let s = dict[key] as? String, let i = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) { return i }
            return fallback
        }

        func splitApnRecord(_ plain: String) -> [String] {
            if plain.contains("($)") {
                return plain.components(separatedBy: "($)")
            }
            return plain.split(separator: "$", omittingEmptySubsequences: false).map(String.init)
        }

        func parseDicts(_ d4: [String: Any], _ d6: [String: Any]) -> (snapshot: ApnSettingsSnapshot, hadDecryptFail: Bool) {
            let isManual = ((d4["apn_mode"] as? String) ?? "").lowercased() == "manual"
            let activeIdx = intVal(d4, "apn_Current_index", fallback: 0)
            let presetCount = intVal(d4, "apn_num_preset", fallback: 0)

            var hadFail = false
            var profiles: [ApnProfile] = []

            for idx in 0..<20 {
                let raw4 = ((d4["APN_config\(idx)"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let raw6 = ((d6["ipv6_APN_config\(idx)"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !raw4.isEmpty || !raw6.isEmpty else { continue }

                var cols4: [String] = []
                if !raw4.isEmpty {
                    switch decryptRedSecretStrict(raw4, ip: ip, isMU3353: authed.isMU3353) {
                    case .empty: break
                    case .plainOrDecrypted(let plain): cols4 = splitApnRecord(plain)
                    case .failed: hadFail = true; continue
                    }
                }

                var cols6: [String] = []
                if !raw6.isEmpty {
                    switch decryptRedSecretStrict(raw6, ip: ip, isMU3353: authed.isMU3353) {
                    case .empty: break
                    case .plainOrDecrypted(let plain): cols6 = splitApnRecord(plain)
                    case .failed: hadFail = true; continue
                    }
                }

                func col(_ arr: [String], _ i: Int) -> String {
                    i < arr.count ? arr[i].trimmingCharacters(in: .whitespacesAndNewlines) : ""
                }

                let name = !col(cols4, 0).isEmpty ? col(cols4, 0) : col(cols6, 0)
                let apn4 = col(cols4, 1)
                let apn6 = col(cols6, 1)
                guard !name.isEmpty || !apn4.isEmpty || !apn6.isEmpty else { continue }

                let pdpRaw = !col(cols4, 7).isEmpty ? col(cols4, 7) : col(cols6, 7)
                let pdp: String = {
                    switch pdpRaw.lowercased() {
                    case "ip", "ipv4": return "IP"
                    case "ipv6": return "IPv6"
                    case "ipv4v6": return "IPv4v6"
                    default:
                        if !apn4.isEmpty && !apn6.isEmpty { return "IPv4v6" }
                        return apn4.isEmpty ? "IPv6" : "IP"
                    }
                }()

                let auth4 = col(cols4, 4).isEmpty ? "none" : col(cols4, 4).lowercased()
                let auth6 = col(cols6, 4).isEmpty ? auth4 : col(cols6, 4).lowercased()

                profiles.append(ApnProfile(
                    index: idx,
                    profileName: name.isEmpty ? "APN \(idx + 1)" : name,
                    apn: !apn4.isEmpty ? apn4 : apn6,
                    pdpType: pdp,
                    authMode: auth4,
                    username: col(cols4, 5),
                    password: col(cols4, 6),
                    dnsMode: col(cols4, 10).isEmpty ? "auto" : col(cols4, 10),
                    preferDnsManual: col(cols4, 11),
                    standbyDnsManual: col(cols4, 12),
                    ipv6Apn: apn6,
                    ipv6AuthMode: auth6,
                    ipv6Username: col(cols6, 5),
                    ipv6Password: col(cols6, 6),
                    ipv6DnsMode: col(cols6, 10).isEmpty ? "auto" : col(cols6, 10),
                    ipv6PreferDnsManual: col(cols6, 11),
                    ipv6StandbyDnsManual: col(cols6, 12),
                    isDefault: idx == activeIdx,
                    isPreset: idx < presetCount || idx == 0
                ))
            }
            return (ApnSettingsSnapshot(isManualMode: isManual, activeIndex: activeIdx, profiles: profiles), hadFail)
        }

        var (d4, d6) = try await loadRawDicts()
        var parsed = parseDicts(d4, d6)
        if authed.isMU3353 && parsed.hadDecryptFail {
            try await ensureRedKeyReady(ip: ip, isMU3353: true, wa: &wa, cr: &cr, expectedGen: gen, forceRefresh: true)
            (d4, d6) = try await loadRawDicts()
            parsed = parseDicts(d4, d6)
            if parsed.hadDecryptFail {
                throw RouterClientError.writeRejected("APN 加密记录解密失败，请重新登录后重试")
            }
        }
        return parsed.snapshot
    }

    public func setDefaultApn(
        ip: String,
        manualMode: Bool,
        profile: ApnProfile?,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        var pairs: [(String, String)] = [
            ("isTest", "false"),
            ("goformId", "APN_PROC_EX"),
            ("apn_mode", manualMode ? "manual" : "auto")
        ]
        if manualMode, let profile {
            pairs.append(contentsOf: [
                ("apn_action", "set_default"),
                ("set_default_flag", "1"),
                ("apn_pdp_type", profile.pdpType),
                ("index", String(profile.index))
            ])
        }
        try await executeSignedWrite(
            ip: ip,
            pairs: pairs,
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    public func saveApnProfile(
        ip: String,
        profile: ApnProfile,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let cleanName = profile.profileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanApn = profile.apn.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !cleanApn.isEmpty else {
            throw RouterClientError.writeRejected("配置文件名和 APN 名称不能为空")
        }
        guard (0..<20).contains(profile.index) else {
            throw RouterClientError.writeRejected("APN 槽位索引超出有效范围 (0–19)")
        }
        let gen = sessionGeneration
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        var wa = authed.waVersion
        var cr = authed.crVersion

        let run: () async throws -> Void = {
            var pairs: [(String, String)] = [
                ("isTest", "false"),
                ("goformId", "APN_PROC_EX"),
                ("apn_action", "save"),
                ("apn_mode", "manual"),
                ("profile_name", cleanName),
                ("apn_wan_dial", "*99#"),
                ("apn_select", "manual"),
                ("apn_pdp_type", profile.pdpType),
                ("apn_pdp_select", "auto"),
                ("apn_pdp_addr", ""),
                ("index", String(profile.index))
            ]
            if profile.pdpType == "IP" || profile.pdpType == "IPv4v6" {
                let wirePwd = try await self.encryptRedSecretIfNeeded(
                    profile.password, ip: ip, isMU3353: authed.isMU3353, wa: &wa, cr: &cr, expectedGen: gen
                )
                pairs.append(contentsOf: [
                    ("apn_wan_apn", cleanApn),
                    ("apn_ppp_auth_mode", profile.authMode),
                    ("apn_ppp_username", profile.username),
                    ("apn_ppp_passwd", wirePwd),
                    ("dns_mode", profile.dnsMode),
                    ("prefer_dns_manual", profile.preferDnsManual),
                    ("standby_dns_manual", profile.standbyDnsManual)
                ])
            }
            if profile.pdpType == "IPv4v6" || profile.pdpType == "IPv6" {
                let v6Apn = profile.ipv6Apn.isEmpty ? cleanApn : profile.ipv6Apn
                let v6User = profile.ipv6Username.isEmpty ? profile.username : profile.ipv6Username
                let v6RawPwd = profile.ipv6Password.isEmpty ? profile.password : profile.ipv6Password
                let wirePwd6 = try await self.encryptRedSecretIfNeeded(
                    v6RawPwd, ip: ip, isMU3353: authed.isMU3353, wa: &wa, cr: &cr, expectedGen: gen
                )
                pairs.append(contentsOf: [
                    ("apn_ipv6_wan_apn", v6Apn),
                    ("apn_ipv6_ppp_auth_mode", profile.ipv6AuthMode),
                    ("apn_ipv6_ppp_username", v6User),
                    ("apn_ipv6_ppp_passwd", wirePwd6),
                    ("ipv6_dns_mode", profile.ipv6DnsMode),
                    ("ipv6_prefer_dns_manual", profile.ipv6PreferDnsManual),
                    ("ipv6_standby_dns_manual", profile.ipv6StandbyDnsManual)
                ])
            }
            try await self.executeSignedWrite(
                ip: ip,
                pairs: pairs,
                allowUnverifiedWrites: allowUnverifiedWrites,
                preAuth: (wa, cr)
            )
        }
        if authed.isMU3353 {
            try await withRedEncryptLock(ip: ip) { try await run() }
        } else {
            try await run()
        }
    }

    public func deleteApnProfile(
        ip: String,
        index: Int,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        guard index > 0 else {
            throw RouterClientError.writeRejected("默认预置 APN (槽位 0) 不可删除")
        }
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "APN_PROC_EX"),
                ("apn_action", "delete"),
                ("apn_mode", "manual"),
                ("index", String(index))
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    private struct NetworkScanWire: Decodable {
        var m_netselect_status: FlexibleScalar?
        var network_m_netselect_contents: FlexibleScalar?
        var m_netselect_result: FlexibleScalar?
    }

    public func scanAvailableNetworks(
        ip: String,
        disconnectMobileDataFirst: Bool = false,
        allowUnverifiedWrites: Bool = false
    ) async throws -> [ScannedNetworkItem] {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)

        if disconnectMobileDataFirst {
            try await setMobileDataConnected(ip: ip, connected: false, allowUnverifiedWrites: allowUnverifiedWrites)
            if let d = try await optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=ppp_status&multi_data=1"),
               let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let p = (j["ppp_status"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !(p == "ppp_disconnected" || p == "ipv4_disconnected" || p == "ipv6_disconnected" || p == "ipv4_ipv6_disconnected") {
                throw RouterClientError.writeRejected("移动数据尚未完全断开（当前状态：\(p)），请稍后再试。")
            }
        }

        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "SCAN_NETWORK")
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
        let deadline = Date().addingTimeInterval(45)
        var scanCompleted = false
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 1_200_000_000)
            guard let data = try? await sendGet(ip: ip, query: "isTest=false&cmd=m_netselect_status", isWriteContext: true),
                  let wire = try? jsonDecoder.decode(NetworkScanWire.self, from: data) else { continue }
            let status = wire.m_netselect_status?.trimmed ?? ""
            if status.isEmpty || status == "manual_selecting" || status == "searching" {
                continue
            }
            scanCompleted = true
            break
        }
        guard scanCompleted else {
            throw RouterClientError.operationTimedOut
        }

        let contentData = try await sendGet(ip: ip, query: "isTest=false&cmd=network_m_netselect_contents", isWriteContext: true)
        let contentWire = try? jsonDecoder.decode(NetworkScanWire.self, from: contentData)
        let contents = contentWire?.network_m_netselect_contents?.trimmed ?? ""
        guard !contents.isEmpty else { return [] }
        let entries = contents.split(separator: ";").map(String.init)
        var result: [ScannedNetworkItem] = []
        for entry in entries {
            let cols = entry.split(separator: ",", omittingEmptySubsequences: false).map {
                String($0).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard cols.count >= 4, let rat = Int(cols[3]) else { continue }
            let opName = cols[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            let plmn = cols[2].filter(\.isNumber)
            guard !plmn.isEmpty else { continue }
            result.append(ScannedNetworkItem(status: cols[0], operatorName: opName, plmn: plmn, rat: rat))
        }
        return result
    }

    public func registerManualNetwork(
        ip: String,
        plmn: String,
        rat: Int,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        guard [0, 2, 7, 12].contains(rat) else {
            throw RouterClientError.writeRejected("不支持的网络制式 RAT=\(rat)")
        }
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("notCallback", "true"),
                ("goformId", "SET_NETWORK"),
                ("NetworkNumber", plmn.filter(\.isNumber)),
                ("Rat", String(rat))
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 1_500_000_000)
            guard let data = try? await sendGet(ip: ip, query: "isTest=false&cmd=m_netselect_result", isWriteContext: true),
                  let wire = try? jsonDecoder.decode(NetworkScanWire.self, from: data) else { continue }
            let res = wire.m_netselect_result?.trimmed.lowercased() ?? ""
            if res == "manual_success" { return }
            if res == "manual_fail" {
                throw RouterClientError.writeRejected("注册至所选运营商网络失败")
            }
        }
        throw RouterClientError.operationTimedOut
    }

    private struct CellLockWire: Decodable {
        var lte_pci_lock: FlexibleScalar?
        var lte_earfcn_lock: FlexibleScalar?
        var nr5g_cell_lock: FlexibleScalar?
    }

    public func fetchCellLockSettings(
        ip: String,
        allowUnverifiedWrites: Bool = false
    ) async throws -> CellLockSettings {
        _ = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        let data = try await sendGet(
            ip: ip,
            query: "isTest=false&cmd=lte_pci_lock,lte_earfcn_lock,nr5g_cell_lock&multi_data=1",
            isWriteContext: true
        )
        let wire = try jsonDecoder.decode(CellLockWire.self, from: data)
        let nrParts = (wire.nr5g_cell_lock?.trimmed ?? "").split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        return CellLockSettings(
            ltePci: wire.lte_pci_lock?.trimmed ?? "",
            lteEarfcn: wire.lte_earfcn_lock?.trimmed ?? "",
            nrPci: nrParts.count > 0 ? nrParts[0] : "",
            nrEarfcn: nrParts.count > 1 ? nrParts[1] : "",
            nrBand: nrParts.count > 2 ? nrParts[2] : "",
            nrScs: nrParts.count > 3 ? nrParts[3] : ""
        )
    }

    public func saveLteCellLock(
        ip: String,
        pci: String,
        earfcn: String,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "LTE_LOCK_CELL_SET"),
                ("lte_pci_lock", pci.trimmingCharacters(in: .whitespacesAndNewlines)),
                ("lte_earfcn_lock", earfcn.trimmingCharacters(in: .whitespacesAndNewlines))
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    public func saveNr5gCellLock(
        ip: String,
        pci: String,
        earfcn: String,
        band: String,
        scs: String,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        let p = pci.trimmingCharacters(in: .whitespacesAndNewlines)
        let e = earfcn.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = band.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = scs.trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = (p.isEmpty && e.isEmpty && b.isEmpty) ? ",,," : "\(p),\(e),\(b),\(s)"
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "NR5G_LOCK_CELL_SET"),
                ("nr5g_cell_lock", combined)
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    // MARK: - LAN/DHCP, Admin Password & WatchDog

    private struct LanDhcpWire: Decodable {
        var lan_ipaddr: FlexibleScalar?
        var lan_netmask: FlexibleScalar?
        var mac_address: FlexibleScalar?
        var dhcpEnabled: FlexibleScalar?
        var dhcpStart: FlexibleScalar?
        var dhcpEnd: FlexibleScalar?
        var dhcpLease_hour: FlexibleScalar?
        var mtu: FlexibleScalar?
        var tcp_mss: FlexibleScalar?
    }

    public func fetchLanDhcpSettings(
        ip: String,
        allowUnverifiedWrites: Bool = false
    ) async throws -> LanDhcpSettings {
        _ = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        let data = try await sendGet(
            ip: ip,
            query: "isTest=false&cmd=lan_ipaddr,lan_netmask,mac_address,dhcpEnabled,dhcpStart,dhcpEnd,dhcpLease_hour,mtu,tcp_mss&multi_data=1",
            isWriteContext: true
        )
        let wire = try jsonDecoder.decode(LanDhcpWire.self, from: data)
        guard let lanIp = wire.lan_ipaddr?.trimmed, GatewayIPValidator.isValidRFC1918(lanIp),
              let mask = wire.lan_netmask?.trimmed, !mask.isEmpty else {
            throw RouterClientError.writeRejected("未能完整读取路由器 LAN/DHCP 配置，已禁止写入以防修改管理网段")
        }
        return LanDhcpSettings(
            ipAddress: lanIp,
            subnetMask: mask,
            macAddress: wire.mac_address?.trimmed ?? "",
            dhcpEnabled: wire.dhcpEnabled?.trimmed != "0" && wire.dhcpEnabled?.trimmed.uppercased() != "DISABLE",
            dhcpStart: wire.dhcpStart?.trimmed ?? "",
            dhcpEnd: wire.dhcpEnd?.trimmed ?? "",
            dhcpLeaseHours: wire.dhcpLease_hour?.intValue ?? 24,
            mtu: wire.mtu?.intValue ?? 1500,
            mss: wire.tcp_mss?.intValue ?? 1460
        )
    }

    public func saveLanDhcpSettings(
        ip: String,
        settings: LanDhcpSettings,
        previousSubnetIp: String? = nil,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        guard GatewayIPValidator.isValidRFC1918(settings.ipAddress) else {
            throw RouterClientError.writeRejected("LAN IP 必须是有效的私有局域网 IPv4 地址")
        }
        let maskParts = settings.subnetMask.split(separator: ".").compactMap { UInt32($0) }
        guard maskParts.count == 4, maskParts.allSatisfy({ $0 <= 255 }) else {
            throw RouterClientError.writeRejected("子网掩码格式无效")
        }
        let maskBits: UInt32 = (maskParts[0] << 24) | (maskParts[1] << 16) | (maskParts[2] << 8) | maskParts[3]
        let invMask = ~maskBits
        guard maskBits != 0, maskBits != 0xFFFF_FFFF, (invMask & (invMask &+ 1)) == 0 else {
            throw RouterClientError.writeRejected("子网掩码必须是连续的有效掩码（例如 255.255.255.0）")
        }
        func ipv4ToUInt32(_ s: String) -> UInt32? {
            let p = s.split(separator: ".").compactMap { UInt32($0) }
            guard p.count == 4, p.allSatisfy({ $0 <= 255 }) else { return nil }
            return (p[0] << 24) | (p[1] << 16) | (p[2] << 8) | p[3]
        }
        guard let gwNum = ipv4ToUInt32(settings.ipAddress) else {
            throw RouterClientError.writeRejected("LAN IP 格式无效")
        }
        if settings.dhcpEnabled {
            guard GatewayIPValidator.isValidRFC1918(settings.dhcpStart),
                  GatewayIPValidator.isValidRFC1918(settings.dhcpEnd),
                  let startNum = ipv4ToUInt32(settings.dhcpStart),
                  let endNum = ipv4ToUInt32(settings.dhcpEnd) else {
                throw RouterClientError.writeRejected("DHCP 起止 IP 地址无效")
            }
            guard (startNum & maskBits) == (gwNum & maskBits),
                  (endNum & maskBits) == (gwNum & maskBits) else {
                throw RouterClientError.writeRejected("DHCP 地址池必须与 LAN 网关处于同一子网")
            }
            guard startNum <= endNum else {
                throw RouterClientError.writeRejected("DHCP 起始 IP 不能大于结束 IP")
            }
            guard !(startNum...endNum).contains(gwNum) else {
                throw RouterClientError.writeRejected("DHCP 地址池不能包含路由器 LAN 网关本身")
            }
        }
        let subnetChanged: Bool = {
            guard let prev = previousSubnetIp, let prevNum = ipv4ToUInt32(prev) else { return false }
            return (prevNum & maskBits) != (gwNum & maskBits)
        }()
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        var pairs: [(String, String)] = [
            ("isTest", "false"),
            ("goformId", "DHCP_SETTING"),
            ("lanIp", settings.ipAddress),
            ("lanNetmask", settings.subnetMask),
            ("lanDhcpType", settings.dhcpEnabled ? "SERVER" : "DISABLE"),
            ("dhcp_reboot_flag", "1"),
            ("mac_ip_reset", subnetChanged ? "1" : "0")
        ]
        if settings.dhcpEnabled {
            pairs.append(contentsOf: [
                ("dhcpStart", settings.dhcpStart),
                ("dhcpEnd", settings.dhcpEnd),
                ("dhcpLease", String(settings.dhcpLeaseHours))
            ])
        }
        try await executeSignedWrite(
            ip: ip,
            pairs: pairs,
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    public func saveMtuMss(
        ip: String,
        mtu: Int,
        mss: Int,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        guard (1300...1500).contains(mtu), (1260...1460).contains(mss), mtu - mss >= 40 else {
            throw RouterClientError.writeRejected("MTU 范围为 1300–1500，MSS 范围为 1260–1460，且 MTU − MSS 须 ≥ 40")
        }
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "SET_DEVICE_MTU"),
                ("mtu", String(mtu)),
                ("tcp_mss", String(mss))
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    public func changeAdminPassword(
        ip: String,
        oldPassword: String,
        newPassword: String,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        guard !oldPassword.isEmpty else {
            throw RouterClientError.writeRejected("请输入当前管理密码")
        }
        guard (5...32).contains(newPassword.count) else {
            throw RouterClientError.writeRejected("新密码长度应在 5–32 位之间")
        }
        let gen = sessionGeneration
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        var wa = authed.waVersion
        var cr = authed.crVersion

        let run: () async throws -> Void = {
            let oldHash = ZteCrypto.sha256UpperHex(oldPassword)
            let newWire = try await self.encryptRedSecretIfNeeded(
                newPassword, ip: ip, isMU3353: authed.isMU3353, wa: &wa, cr: &cr, expectedGen: gen
            )
            try await self.executeSignedWrite(
                ip: ip,
                pairs: [
                    ("isTest", "false"),
                    ("goformId", "CHANGE_PASSWORD"),
                    ("oldPassword", oldHash),
                    ("newPassword", newWire)
                ],
                allowUnverifiedWrites: allowUnverifiedWrites,
                preAuth: (wa, cr)
            )
        }
        if authed.isMU3353 {
            try await withRedEncryptLock(ip: ip) { try await run() }
        } else {
            try await run()
        }
    }

    private struct WatchDogWire: Decodable {
        var net_link_detect_enable: FlexibleScalar?
        var net_link_detect_url: FlexibleScalar?
        var net_link_detect_time_gap: FlexibleScalar?
        var net_link_detect_ping_times: FlexibleScalar?
        var watch_dog_reboot_enable: FlexibleScalar?
    }

    public func fetchWatchDogSettings(
        ip: String,
        allowUnverifiedWrites: Bool = false
    ) async throws -> WatchDogSettings {
        _ = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        let data = try await sendGet(
            ip: ip,
            query: "isTest=false&cmd=net_link_detect_enable,net_link_detect_url,net_link_detect_time_gap,net_link_detect_ping_times,watch_dog_reboot_enable&multi_data=1",
            isWriteContext: true
        )
        let wire = try jsonDecoder.decode(WatchDogWire.self, from: data)
        return WatchDogSettings(
            enabled: wire.net_link_detect_enable?.trimmed == "1",
            detectUrl: wire.net_link_detect_url?.trimmed ?? "www.baidu.com",
            intervalMinutes: wire.net_link_detect_time_gap?.intValue ?? 5,
            pingTimes: wire.net_link_detect_ping_times?.intValue ?? 3,
            rebootOnFail: wire.watch_dog_reboot_enable?.trimmed == "1"
        )
    }

    public func saveWatchDogSettings(
        ip: String,
        settings: WatchDogSettings,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        var pairs: [(String, String)] = [
            ("isTest", "false"),
            ("notCallback", "true"),
            ("goformId", "WATCH_DOG_SWITCH"),
            ("net_link_detect_enable", settings.enabled ? "1" : "0")
        ]
        if settings.enabled {
            pairs.append(contentsOf: [
                ("net_link_detect_url", settings.detectUrl.trimmingCharacters(in: .whitespacesAndNewlines)),
                ("net_link_detect_ping_times", String(settings.pingTimes)),
                ("net_link_detect_time_gap", String(settings.intervalMinutes)),
                ("watch_dog_reboot_enable", settings.rebootOnFail ? "1" : "0")
            ])
        }
        try await executeSignedWrite(
            ip: ip,
            pairs: pairs,
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
        if settings.enabled {
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline {
                try await Task.sleep(nanoseconds: 1_000_000_000)
                if let d = try await optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=check_watchdog_urlip_valid&multi_data=1"),
                   let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                   let valid = (j["check_watchdog_urlip_valid"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                   !valid.isEmpty {
                    if valid == "invalid" {
                        throw RouterClientError.writeRejected("看门狗检测地址校验失败，请检查域名或 IP 是否可达")
                    }
                    if valid == "valid" {
                        break
                    }
                }
            }
        }
    }

    // MARK: - Firewall (DMZ, UPnP, System Security, Port Filter/Forward/Map, URL Filter)

    private struct FirewallSecurityWire: Decodable {
        var DMZEnable: FlexibleScalar?
        var DMZIPAddress: FlexibleScalar?
        var upnpEnabled: FlexibleScalar?
        var RemoteManagement: FlexibleScalar?
        var WANPingFilter: FlexibleScalar?
    }

    public func fetchFirewallSecurity(
        ip: String,
        allowUnverifiedWrites: Bool = false
    ) async throws -> FirewallSecuritySettings {
        _ = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        let data = try await sendGet(
            ip: ip,
            query: "isTest=false&cmd=DMZEnable,DMZIPAddress,upnpEnabled,RemoteManagement,WANPingFilter&multi_data=1",
            isWriteContext: true
        )
        let wire = try jsonDecoder.decode(FirewallSecurityWire.self, from: data)
        return FirewallSecuritySettings(
            dmzEnabled: wire.DMZEnable?.trimmed == "1",
            dmzIpAddress: wire.DMZIPAddress?.trimmed ?? "",
            upnpEnabled: wire.upnpEnabled?.trimmed == "1",
            remoteManagementEnabled: wire.RemoteManagement?.trimmed == "1",
            wanPingBlocked: wire.WANPingFilter?.trimmed == "1"
        )
    }

    public func saveDmz(ip: String, enabled: Bool, dmzIp: String, allowUnverifiedWrites: Bool = false) async throws {
        let trimmed = dmzIp.trimmingCharacters(in: .whitespacesAndNewlines)
        if enabled && !GatewayIPValidator.isValidRFC1918(trimmed) {
            throw RouterClientError.writeRejected("请输入有效的局域网 DMZ 主机 IP 地址")
        }
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        var pairs: [(String, String)] = [
            ("isTest", "false"),
            ("goformId", "DMZ_SETTING"),
            ("DMZEnabled", enabled ? "1" : "0")
        ]
        if enabled { pairs.append(("DMZIPAddress", trimmed)) }
        try await executeSignedWrite(ip: ip, pairs: pairs, allowUnverifiedWrites: allowUnverifiedWrites, preAuth: (authed.waVersion, authed.crVersion))
    }

    public func saveUpnp(ip: String, enabled: Bool, allowUnverifiedWrites: Bool = false) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [("isTest", "false"), ("goformId", "UPNP_SETTING"), ("upnp_setting_option", enabled ? "1" : "0")],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    public func saveSystemSecurity(ip: String, remoteManagement: Bool, wanPingBlocked: Bool, allowUnverifiedWrites: Bool = false) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        let r = remoteManagement ? "1" : "0"
        let p = wanPingBlocked ? "1" : "0"
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "FW_SYS"),
                ("remoteManagementEnabled", r),
                ("pingFrmWANFilterEnabled", p),
                ("RemoteManagement", r),
                ("WANPingFilter", p)
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    public func fetchPortFilter(ip: String, allowUnverifiedWrites: Bool = false) async throws -> PortFilterSnapshot {
        _ = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        let v4Keys = (0..<10).map { "IPPortFilterRules_\($0)" }.joined(separator: ",")
        let v6Keys = (0..<10).map { "IPPortFilterRulesv6_\($0)" }.joined(separator: ",")
        async let v4Task = sendGet(ip: ip, query: "isTest=false&cmd=IPPortFilterEnable,DefaultFirewallPolicy,\(v4Keys)&multi_data=1", isWriteContext: true)
        async let v6Task = optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=\(v6Keys)&multi_data=1")
        let data = try await v4Task
        let v6Data = try await v6Task
        let dict = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let v6Dict = v6Data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        var rules: [PortFilterRule] = []
        for idx in 0..<10 {
            let raw = ((dict["IPPortFilterRules_\(idx)"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty {
                rules.append(PortFilterRule(index: idx, isIpv6: false, raw: raw, summary: "IPv4 · " + raw.replacingOccurrences(of: ",", with: " · ")))
            }
        }
        for idx in 0..<10 {
            let raw6 = ((v6Dict["IPPortFilterRulesv6_\(idx)"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw6.isEmpty {
                rules.append(PortFilterRule(index: idx, isIpv6: true, raw: raw6, summary: "IPv6 · " + raw6.replacingOccurrences(of: ",", with: " · ")))
            }
        }
        return PortFilterSnapshot(
            enabled: ((dict["IPPortFilterEnable"] as? String) ?? "") == "1",
            defaultPolicyDrop: ((dict["DefaultFirewallPolicy"] as? String) ?? "") == "1",
            rules: rules
        )
    }

    public func savePortFilterBasic(ip: String, enabled: Bool, defaultPolicyDrop: Bool, allowUnverifiedWrites: Bool = false) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "BASIC_SETTING"),
                ("portFilterEnabled", enabled ? "1" : "0"),
                ("defaultFirewallPolicy", defaultPolicyDrop ? "1" : "0")
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    public func addPortFilterRule(
        ip: String,
        mac: String,
        sourceIp: String,
        destIp: String,
        sourcePortStart: String,
        sourcePortEnd: String,
        destPortStart: String,
        destPortEnd: String,
        protocolType: String,
        action: String,
        comment: String,
        ipVersion: String = "ipv4",
        allowUnverifiedWrites: Bool = false
    ) async throws {
        let proto = protocolType == "TCP&UDP" ? "None" : protocolType
        let isPortless = proto == "None" || proto == "ICMP"
        let sFrom = isPortless ? "0" : (sourcePortStart.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "1" : sourcePortStart.trimmingCharacters(in: .whitespacesAndNewlines))
        let sTo = isPortless ? "0" : (sourcePortEnd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "65535" : sourcePortEnd.trimmingCharacters(in: .whitespacesAndNewlines))
        let dFrom = isPortless ? "0" : (destPortStart.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "1" : destPortStart.trimmingCharacters(in: .whitespacesAndNewlines))
        let dTo = isPortless ? "0" : (destPortEnd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "65535" : destPortEnd.trimmingCharacters(in: .whitespacesAndNewlines))
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "ADD_IP_PORT_FILETER_V4V6"),
                ("ip_version", ipVersion),
                ("mac_address", mac.trimmingCharacters(in: .whitespacesAndNewlines)),
                ("sip_address", sourceIp.trimmingCharacters(in: .whitespacesAndNewlines)),
                ("dip_address", destIp.trimmingCharacters(in: .whitespacesAndNewlines)),
                ("sFromPort", sFrom),
                ("sToPort", sTo),
                ("dFromPort", dFrom),
                ("dToPort", dTo),
                ("protocol", proto),
                ("action", action),
                ("comment", comment.trimmingCharacters(in: .whitespacesAndNewlines))
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    public func deletePortFilterRule(ip: String, index: Int, isIpv6: Bool = false, allowUnverifiedWrites: Bool = false) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "DEL_IP_PORT_FILETER_V4V6"),
                ("delete_id", isIpv6 ? "" : "\(index);"),
                ("delete_id_v6", isIpv6 ? "\(index);" : "")
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    public func fetchPortForward(ip: String, allowUnverifiedWrites: Bool = false) async throws -> PortForwardSnapshot {
        _ = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        let ruleKeys = (0..<10).map { "PortForwardRules_\($0)" }.joined(separator: ",")
        let data = try await sendGet(ip: ip, query: "isTest=false&cmd=PortForwardEnable,\(ruleKeys)&multi_data=1", isWriteContext: true)
        let dict = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        var rules: [PortForwardRule] = []
        for idx in 0..<10 {
            let raw = ((dict["PortForwardRules_\(idx)"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { continue }
            let p = raw.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            rules.append(PortForwardRule(
                index: idx,
                ipAddress: p.count > 0 ? p[0] : "",
                portStart: p.count > 1 ? p[1] : "",
                portEnd: p.count > 2 ? p[2] : "",
                protocolType: p.count > 3 ? p[3] : "TCP&UDP",
                comment: p.count > 4 ? p[4] : ""
            ))
        }
        return PortForwardSnapshot(enabled: ((dict["PortForwardEnable"] as? String) ?? "") == "1", rules: rules)
    }

    public func setPortForwardEnabled(ip: String, enabled: Bool, allowUnverifiedWrites: Bool = false) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "VIRTUAL_SERVER"),
                ("PortForwardEnable", enabled ? "1" : "0")
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    public func addPortForwardRule(
        ip: String,
        targetIp: String,
        portStart: String,
        portEnd: String,
        protocolType: String,
        comment: String,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        guard GatewayIPValidator.isValidRFC1918(targetIp.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw RouterClientError.writeRejected("请输入有效的局域网目标 IP")
        }
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "FW_FORWARD_ADD"),
                ("ipAddress", targetIp.trimmingCharacters(in: .whitespacesAndNewlines)),
                ("portStart", portStart.trimmingCharacters(in: .whitespacesAndNewlines)),
                ("portEnd", portEnd.trimmingCharacters(in: .whitespacesAndNewlines)),
                ("protocol", protocolType),
                ("comment", comment.trimmingCharacters(in: .whitespacesAndNewlines))
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    public func deletePortForwardRule(ip: String, index: Int, allowUnverifiedWrites: Bool = false) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [("isTest", "false"), ("goformId", "FW_FORWARD_DEL"), ("delete_id", "\(index);")],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    public func fetchPortMap(ip: String, allowUnverifiedWrites: Bool = false) async throws -> PortMapSnapshot {
        _ = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        let ruleKeys = (0..<10).map { "PortMapRules_\($0)" }.joined(separator: ",")
        let data = try await sendGet(ip: ip, query: "isTest=false&cmd=PortMapEnable,\(ruleKeys)&multi_data=1", isWriteContext: true)
        let dict = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        var rules: [PortMapRule] = []
        for idx in 0..<10 {
            let raw = ((dict["PortMapRules_\(idx)"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { continue }
            let p = raw.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            // B09 xt(): PortMapRules_N = [destIp, sourcePort, destPort, protocol, comment]
            rules.append(PortMapRule(
                index: idx,
                sourcePort: p.count > 1 ? p[1] : "",
                destIp: p.count > 0 ? p[0] : "",
                destPort: p.count > 2 ? p[2] : "",
                protocolType: p.count > 3 ? p[3] : "TCP&UDP",
                comment: p.count > 4 ? p[4] : ""
            ))
        }
        return PortMapSnapshot(enabled: ((dict["PortMapEnable"] as? String) ?? "") == "1", rules: rules)
    }

    public func setPortMapEnabled(ip: String, enabled: Bool, allowUnverifiedWrites: Bool = false) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [("isTest", "false"), ("goformId", "ADD_PORT_MAP"), ("portMapEnabled", enabled ? "1" : "0")],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    public func addPortMapRule(
        ip: String,
        sourcePort: String,
        destIp: String,
        destPort: String,
        protocolType: String,
        comment: String,
        portMapEnabled: Bool = true,
        allowUnverifiedWrites: Bool = false
    ) async throws {
        guard GatewayIPValidator.isValidRFC1918(destIp.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw RouterClientError.writeRejected("请输入有效的局域网目标 IP")
        }
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "ADD_PORT_MAP"),
                ("portMapEnabled", portMapEnabled ? "1" : "0"),
                ("fromPort", sourcePort.trimmingCharacters(in: .whitespacesAndNewlines)),
                ("ip_address", destIp.trimmingCharacters(in: .whitespacesAndNewlines)),
                ("toPort", destPort.trimmingCharacters(in: .whitespacesAndNewlines)),
                ("protocol", protocolType),
                ("comment", comment.trimmingCharacters(in: .whitespacesAndNewlines))
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    public func deletePortMapRule(ip: String, index: Int, allowUnverifiedWrites: Bool = false) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [("isTest", "false"), ("goformId", "DEL_PORT_MAP"), ("delete_id", "\(index);")],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    private struct UrlFilterWire: Decodable {
        var websURLFilters: FlexibleScalar?
    }

    public func fetchUrlFilterRules(ip: String, allowUnverifiedWrites: Bool = false) async throws -> [UrlFilterRule] {
        _ = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        let data = try await sendGet(ip: ip, query: "isTest=false&cmd=websURLFilters", isWriteContext: true)
        let wire = try? jsonDecoder.decode(UrlFilterWire.self, from: data)
        let raw = wire?.websURLFilters?.trimmed ?? ""
        guard !raw.isEmpty else { return [] }
        return raw.split(separator: ";").enumerated().compactMap { idx, item in
            let url = String(item).trimmingCharacters(in: .whitespacesAndNewlines)
            return url.isEmpty ? nil : UrlFilterRule(index: idx, url: url)
        }
    }

    public func addUrlFilterRule(ip: String, domain: String, allowUnverifiedWrites: Bool = false) async throws {
        let clean = domain.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw RouterClientError.writeRejected("请输入要过滤的域名") }
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [("isTest", "false"), ("goformId", "URL_FILTER_ADD"), ("addURLFilter", clean)],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    public func deleteUrlFilterRule(ip: String, index: Int, allowUnverifiedWrites: Bool = false) async throws {
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [("isTest", "false"), ("goformId", "URL_FILTER_DELETE"), ("url_filter_delete_id", "\(index);")],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }

    // MARK: - VPN Client, DDNS & Syslog Level

    private struct VpnClientWire: Decodable {
        var vpn_type: FlexibleScalar?
        var vpn_auto_start: FlexibleScalar?
        var vpn_server_ip: FlexibleScalar?
        var vpn_account: FlexibleScalar?
        var vpn_passwd: FlexibleScalar?
        var vpn_l2tp_passwd: FlexibleScalar?
        var ipsec_enable: FlexibleScalar?
        var ipsec_password: FlexibleScalar?
        var vpn_ipsec_password: FlexibleScalar?
        var vpn_conn_status: FlexibleScalar?
    }

    public func fetchVpnClientSettings(ip: String, allowUnverifiedWrites: Bool = false) async throws -> VpnClientSettings {
        let gen = sessionGeneration
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        var wa = authed.waVersion
        var cr = authed.crVersion
        try await ensureRedKeyReady(ip: ip, isMU3353: authed.isMU3353, wa: &wa, cr: &cr, expectedGen: gen)

        func loadWire() async throws -> VpnClientWire {
            let data = try await sendGet(
                ip: ip,
                query: "isTest=false&cmd=vpn_type,vpn_auto_start,vpn_server_ip,vpn_account,vpn_passwd,vpn_l2tp_passwd,ipsec_enable,ipsec_password,vpn_ipsec_password,vpn_conn_status&multi_data=1",
                isWriteContext: true
            )
            return try jsonDecoder.decode(VpnClientWire.self, from: data)
        }

        func decode(_ wire: VpnClientWire) -> (VpnClientSettings, Bool) {
            var failed = false
            func dec(_ raw: String?) -> String {
                switch decryptRedSecretStrict(raw ?? "", ip: ip, isMU3353: authed.isMU3353) {
                case .empty: return ""
                case .plainOrDecrypted(let v): return v
                case .failed: failed = true; return ""
                }
            }
            let type = VpnProtocolType(rawValue: (wire.vpn_type?.trimmed ?? "L2TP").uppercased()) ?? .l2tp
            let settings = VpnClientSettings(
                vpnType: type,
                autoStart: wire.vpn_auto_start?.trimmed == "1",
                serverIp: wire.vpn_server_ip?.trimmed ?? "",
                account: wire.vpn_account?.trimmed ?? "",
                password: dec(wire.vpn_passwd?.trimmed),
                l2tpSecret: dec(wire.vpn_l2tp_passwd?.trimmed),
                ipsecEnabled: wire.ipsec_enable?.trimmed == "1",
                ipsecPassword: dec(wire.ipsec_password?.trimmed),
                vpnIpsecPassword: dec(wire.vpn_ipsec_password?.trimmed),
                connectionStatus: wire.vpn_conn_status?.trimmed ?? ""
            )
            return (settings, failed)
        }

        var wire = try await loadWire()
        var (settings, hadFail) = decode(wire)
        if authed.isMU3353 && hadFail {
            try await ensureRedKeyReady(ip: ip, isMU3353: true, wa: &wa, cr: &cr, expectedGen: gen, forceRefresh: true)
            wire = try await loadWire()
            (settings, hadFail) = decode(wire)
            if hadFail {
                throw RouterClientError.writeRejected("VPN 敏感字段解密失败，请重新登录后重试")
            }
        }
        return settings
    }

    public func saveVpnClientSettings(ip: String, settings: VpnClientSettings, allowUnverifiedWrites: Bool = false) async throws {
        guard settings.isSupportedForSave else {
            throw RouterClientError.writeRejected("当前版本仅支持保存 PPTP / L2TP 配置；GRE / IPsec 请在原厂网页后台配置以防覆盖参数")
        }
        let gen = sessionGeneration
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        var wa = authed.waVersion
        var cr = authed.crVersion

        let run: () async throws -> Void = {
            let wirePwd = try await self.encryptRedSecretIfNeeded(
                settings.password, ip: ip, isMU3353: authed.isMU3353, wa: &wa, cr: &cr, expectedGen: gen
            )
            var pairs: [(String, String)] = [
                ("isTest", "false"),
                ("goformId", "VPN_CLIENT_SET"),
                ("vpn_type", settings.vpnType.rawValue),
                ("vpn_auto_start", settings.autoStart ? "1" : "0"),
                ("vpn_server_ip", settings.serverIp.trimmingCharacters(in: .whitespacesAndNewlines)),
                ("vpn_account", settings.account.trimmingCharacters(in: .whitespacesAndNewlines)),
                ("vpn_passwd", wirePwd)
            ]
            if settings.vpnType == .l2tp {
                // B09 to() asymmetric contract: L2TP secret & IPsec PSK are sent plaintext on write
                pairs.append(contentsOf: [
                    ("vpn_l2tp_passwd", settings.l2tpSecret),
                    ("ipsec_enable", settings.ipsecEnabled ? "1" : "0"),
                    ("ipsec_password", settings.ipsecPassword)
                ])
            }
            try await self.executeSignedWrite(ip: ip, pairs: pairs, allowUnverifiedWrites: allowUnverifiedWrites, preAuth: (wa, cr))
        }
        if authed.isMU3353 {
            try await withRedEncryptLock(ip: ip) { try await run() }
        } else {
            try await run()
        }
    }

    private struct DdnsWire: Decodable {
        var DDNS_Enable: FlexibleScalar?
        var DDNS_Mode: FlexibleScalar?
        var DDNSProvider: FlexibleScalar?
        var DDNSAccount: FlexibleScalar?
        var DDNSPassword: FlexibleScalar?
        var DDNS: FlexibleScalar?
        var DDNS_Hash_Value: FlexibleScalar?
        var getddns_status: FlexibleScalar?
    }

    public func fetchDdnsSettings(ip: String, allowUnverifiedWrites: Bool = false) async throws -> DdnsSettings {
        let gen = sessionGeneration
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        var wa = authed.waVersion
        var cr = authed.crVersion
        try await ensureRedKeyReady(ip: ip, isMU3353: authed.isMU3353, wa: &wa, cr: &cr, expectedGen: gen)

        func loadWire() async throws -> (DdnsWire, DdnsWire?) {
            async let paramsTask = sendGet(
                ip: ip,
                query: "isTest=false&cmd=DDNS_Enable,DDNS_Mode,DDNSProvider,DDNSAccount,DDNSPassword,DDNS,DDNS_Hash_Value&multi_data=1",
                isWriteContext: true
            )
            async let statusTask = optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=getddns_status")
            let data = try await paramsTask
            let stData = try await statusTask
            return (try jsonDecoder.decode(DdnsWire.self, from: data), stData.flatMap { try? jsonDecoder.decode(DdnsWire.self, from: $0) })
        }

        func decode(_ wire: DdnsWire, _ stWire: DdnsWire?) -> (DdnsSettings, Bool) {
            var failed = false
            func dec(_ raw: String?) -> String {
                switch decryptRedSecretStrict(raw ?? "", ip: ip, isMU3353: authed.isMU3353) {
                case .empty: return ""
                case .plainOrDecrypted(let v): return v.trimmingCharacters(in: .whitespaces)
                case .failed: failed = true; return ""
                }
            }
            let statusText: String
            switch stWire?.getddns_status?.trimmed ?? "" {
            case "0": statusText = "注册成功"
            case "1": statusText = "账号或密码错误"
            case "2": statusText = "网络异常"
            case "3": statusText = "正在注册…"
            case "4": statusText = "未注册"
            case "5": statusText = "注册失败"
            default: statusText = ""
            }
            let account = dec(wire.DDNSAccount?.trimmed)
            let password = dec(wire.DDNSPassword?.trimmed)
            let domain = (wire.DDNS?.trimmed ?? "").trimmingCharacters(in: .whitespaces)
            let provider = wire.DDNSProvider?.trimmed ?? "dyndns.org"
            return (DdnsSettings(
                enabled: wire.DDNS_Enable?.trimmed == "1",
                mode: wire.DDNS_Mode?.trimmed ?? "manual",
                provider: DdnsSettings.providers.contains(provider) ? provider : "dyndns.org",
                domain: domain,
                account: account,
                password: password,
                hashValueText: wire.DDNS_Hash_Value?.trimmed ?? "",
                statusText: statusText
            ), failed)
        }

        var (wire, stWire) = try await loadWire()
        var (settings, hadFail) = decode(wire, stWire)
        if authed.isMU3353 && hadFail {
            try await ensureRedKeyReady(ip: ip, isMU3353: true, wa: &wa, cr: &cr, expectedGen: gen, forceRefresh: true)
            (wire, stWire) = try await loadWire()
            (settings, hadFail) = decode(wire, stWire)
            if hadFail {
                throw RouterClientError.writeRejected("DDNS 凭据解密失败，请重新登录后重试")
            }
        }
        return settings
    }

    public func saveDdnsSettings(ip: String, settings: DdnsSettings, allowUnverifiedWrites: Bool = false) async throws {
        let gen = sessionGeneration
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        var wa = authed.waVersion
        var cr = authed.crVersion

        let run: () async throws -> Void = {
            var pairs: [(String, String)] = [
                ("isTest", "false"),
                ("goformId", "DDNS"),
                ("DDNS_Enable", settings.enabled ? "1" : "0")
            ]
            if settings.enabled {
                let accRaw = settings.account.isEmpty ? " " : settings.account
                let pwdRaw = settings.password.isEmpty ? " " : settings.password
                let accWire = try await self.encryptRedSecretIfNeeded(accRaw, ip: ip, isMU3353: authed.isMU3353, wa: &wa, cr: &cr, expectedGen: gen)
                let pwdWire = try await self.encryptRedSecretIfNeeded(pwdRaw, ip: ip, isMU3353: authed.isMU3353, wa: &wa, cr: &cr, expectedGen: gen)
                pairs.append(contentsOf: [
                    ("DDNS_Mode", settings.mode),
                    ("DDNSProvider", settings.provider),
                    ("DDNSAccount", accWire),
                    ("DDNSPassword", pwdWire),
                    ("DDNS", settings.domain.isEmpty ? " " : settings.domain)
                ])
                if settings.provider == "freedns.afraid.org" {
                    pairs.append(("DDNS_Hash_Value", settings.hashValueText))
                }
            }
            try await self.executeSignedWrite(ip: ip, pairs: pairs, allowUnverifiedWrites: allowUnverifiedWrites, preAuth: (wa, cr))
        }
        if authed.isMU3353 {
            try await withRedEncryptLock(ip: ip) { try await run() }
        } else {
            try await run()
        }
    }

    private struct SyslogWire: Decodable {
        var syslog_level: FlexibleScalar?
    }

    public func fetchSyslogLevel(ip: String, allowUnverifiedWrites: Bool = false) async throws -> SyslogLevelOption {
        _ = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        let data = try await sendGet(ip: ip, query: "isTest=false&cmd=syslog_level&multi_data=1", isWriteContext: true)
        let wire = try jsonDecoder.decode(SyslogWire.self, from: data)
        return SyslogLevelOption.fromWire(wire.syslog_level?.trimmed ?? "OTHER")
    }

    public func saveSyslogLevel(ip: String, level: SyslogLevelOption, allowUnverifiedWrites: Bool = false) async throws {
        guard level != .other else { return }
        let authed = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "SYSLOG_LEVEL_SET"),
                ("syslog_level", level.rawValue)
            ],
            allowUnverifiedWrites: allowUnverifiedWrites,
            preAuth: (authed.waVersion, authed.crVersion)
        )
    }
}
