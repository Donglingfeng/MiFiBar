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
    private var cachedProfileByIP: [String: ZteDeviceProfile] = [:]
    private var sessionCookieHeaderByIP: [String: String] = [:]
    private var hasActiveReadSessionByIP: [String: Bool] = [:]
    private var mu3353PostAuthTelemetryEmptyByIP: [String: Bool] = [:]
    private var inFlightAuthTaskByIP: [String: Task<(waVersion: String, crVersion: String), Error>] = [:]
    private var activeAuthBarrierByIP: [String: Task<Void, Never>] = [:]
    private var sessionGeneration: UInt64 = 0
    private let pollSleepNs: UInt64

    private struct CachedSmsResult {
        var ip: String
        var listData: Data
        var capData: Data?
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
        pollSleepNs: UInt64 = 1_000_000_000
    ) {
        self.transport = transport
        self.credentials = credentials
        self.pollSleepNs = pollSleepNs
    }

    public func clearRejectedLatch(for ip: String) {
        rejectedPasswordDigestByIP.removeValue(forKey: ip)
        latchedReadAuthErrorByIP.removeValue(forKey: ip)
    }

    public func clearReadAuthLatch(for ip: String) {
        latchedReadAuthErrorByIP.removeValue(forKey: ip)
    }

    public func resetSession(preservingIP: String? = nil) {
        cachedSmsResult = nil
        if let keepIP = preservingIP {
            for key in Array(cachedProfileByIP.keys) where key != keepIP {
                cachedProfileByIP.removeValue(forKey: key)
            }
            for key in Array(sessionCookieHeaderByIP.keys) where key != keepIP {
                sessionCookieHeaderByIP.removeValue(forKey: key)
            }
            for key in Array(hasActiveReadSessionByIP.keys) where key != keepIP {
                hasActiveReadSessionByIP.removeValue(forKey: key)
            }
            for key in Array(mu3353PostAuthTelemetryEmptyByIP.keys) where key != keepIP {
                mu3353PostAuthTelemetryEmptyByIP.removeValue(forKey: key)
            }
            for key in Array(latchedReadAuthErrorByIP.keys) where key != keepIP {
                latchedReadAuthErrorByIP.removeValue(forKey: key)
            }
            for (key, task) in inFlightAuthTaskByIP where key != keepIP {
                task.cancel()
                inFlightAuthTaskByIP.removeValue(forKey: key)
            }
            return
        }

        sessionGeneration &+= 1
        transport.resetCookies()
        for task in inFlightAuthTaskByIP.values {
            task.cancel()
        }
        inFlightAuthTaskByIP.removeAll()
        cachedProfileByIP.removeAll()
        sessionCookieHeaderByIP.removeAll()
        hasActiveReadSessionByIP.removeAll()
        mu3353PostAuthTelemetryEmptyByIP.removeAll()
        latchedReadAuthErrorByIP.removeAll()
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
            // (F50 Pro Refresh / `BD_CNMU3353*`) through `t760GenericCmdList` so fallback
            // `Z5g_*`, `wan_active_band`, `monthly_*`, and `cpu_temp` keys are queried.
            if profile.probedModelName?.uppercased() == "MU3353" {
                return TelemetryParser.t760GenericCmdList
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
                cachedProfileByIP.removeValue(forKey: ip)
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
                cachedProfileByIP.removeValue(forKey: ip)
                throw RouterClientError.notF50Pro(found: found)
            } catch {
                throw RouterClientError.networkFailure(error.localizedDescription)
            }

            if !parsed.snapshot.isLockedAwaitingReadPassword {
                latchedReadAuthErrorByIP.removeValue(forKey: ip)
                cachedProfileByIP[ip] = Self.makeUpdatedProfile(from: parsed, previous: profile)
                return parsed
            }

            // Session cookie expired (`wa_inner_version` present while `network_type` & `ppp_status` emptied):
            // Clear stale session & cookie jar and perform a single reactive re-login if a saved password exists.
            hasActiveReadSessionByIP[ip] = false
            sessionCookieHeaderByIP.removeValue(forKey: ip)
            transport.resetCookies()
            guard let savedPwd = credentials.readPassword(for: ip), !savedPwd.isEmpty else {
                return parsed
            }
            let genBeforeReauth = sessionGeneration
            do {
                _ = try await ensureAuthenticated(ip: ip)
                if genBeforeReauth == sessionGeneration {
                    hasActiveReadSessionByIP[ip] = true
                }
            } catch let authErr as RouterClientError where Self.isNonFatalReadAuthError(authErr) {
                let errMsg = authErr.errorDescription ?? authErr.localizedDescription
                if genBeforeReauth == sessionGeneration {
                    latchedReadAuthErrorByIP[ip] = errMsg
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
                cachedProfileByIP.removeValue(forKey: ip)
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
                    latchedReadAuthErrorByIP[ip] = msg
                    retryParsed.snapshot.readAuthErrorMessage = msg
                }
            } else if genBeforeReauth == sessionGeneration {
                latchedReadAuthErrorByIP.removeValue(forKey: ip)
                cachedProfileByIP[ip] = Self.makeUpdatedProfile(from: retryParsed, previous: profile)
            }
            return retryParsed
        }

        // 2. If a previous foreground read-auth attempt already failed (e.g. duplicateUser / lcdBusy / wrong password),
        //    keep showing the original error message WITHOUT hammering `POST LOGIN` every 2.5s until the user refreshes or edits password.
        if let latchedMsg = latchedReadAuthErrorByIP[ip] {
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
                    latchedReadAuthErrorByIP.removeValue(forKey: ip)
                    hasActiveReadSessionByIP[ip] = true
                    cachedProfileByIP[ip] = Self.makeUpdatedProfile(from: parsed, previous: profile)
                } else {
                    parsed.snapshot.readAuthErrorMessage = latchedMsg
                }
                return parsed
            } catch TelemetryParser.ParseError.modelMismatch(let found) {
                cachedProfileByIP.removeValue(forKey: ip)
                throw RouterClientError.notF50Pro(found: found)
            } catch {
                throw RouterClientError.networkFailure(error.localizedDescription)
            }
        }

        // 3. No active read session yet:
        //    - If no saved password exists: 0 `LOGIN` POSTs, return locked F40 snapshot immediately.
        guard let savedPwd = credentials.readPassword(for: ip), !savedPwd.isEmpty else {
            let genAtStart = sessionGeneration
            let data: Data
            if let initialRawData {
                // Send one F40-header GET (`Connection: close` + `X-Requested-With`) or fall back to initialRawData
                data = (try? await sendGet(ip: ip, query: "isTest=false&cmd=\(TelemetryParser.f40RedCapCmdList)&multi_data=1")) ?? initialRawData
            } else {
                data = try await sendGet(ip: ip, query: "isTest=false&cmd=\(TelemetryParser.f40RedCapCmdList)&multi_data=1")
            }
            do {
                let parsed = try parseOverviewUsingDecoder(data: data, expectedProfile: profile)
                if !parsed.snapshot.isLockedAwaitingReadPassword, genAtStart == sessionGeneration {
                    hasActiveReadSessionByIP[ip] = true
                }
                return parsed
            } catch TelemetryParser.ParseError.modelMismatch(let found) {
                cachedProfileByIP.removeValue(forKey: ip)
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
                latchedReadAuthErrorByIP[ip] = errMsg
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
                cachedProfileByIP.removeValue(forKey: ip)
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
                    latchedReadAuthErrorByIP[ip] = msg
                    parsed.snapshot.readAuthErrorMessage = msg
                }
            } else if genBeforeAuth == sessionGeneration {
                latchedReadAuthErrorByIP.removeValue(forKey: ip)
                cachedProfileByIP[ip] = Self.makeUpdatedProfile(from: parsed, previous: profile)
            }
            return parsed
        } catch TelemetryParser.ParseError.modelMismatch(let found) {
            cachedProfileByIP.removeValue(forKey: ip)
            throw RouterClientError.notF50Pro(found: found)
        } catch {
            throw RouterClientError.networkFailure(error.localizedDescription)
        }
    }

    private func evictCachedDeviceState(for ip: String) {
        cachedProfileByIP.removeValue(forKey: ip)
        sessionCookieHeaderByIP.removeValue(forKey: ip)
        hasActiveReadSessionByIP.removeValue(forKey: ip)
        mu3353PostAuthTelemetryEmptyByIP.removeValue(forKey: ip)
        latchedReadAuthErrorByIP.removeValue(forKey: ip)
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
        isMU3353Model(parsed.snapshot, profile: profile)
            && parsed.snapshot.activeSim == nil
            && parsed.rxBytes == nil
            && parsed.txBytes == nil
            && parsed.snapshot.crVersion.isEmpty
    }

    private func fetchMU3353PostAuthOverview(
        ip: String,
        profile: ZteDeviceProfile,
        genBeforeAuth: UInt64
    ) async throws -> ParsedOverviewResult {
        let retryData = try await sendGet(ip: ip, query: "isTest=false&cmd=\(TelemetryParser.t760GenericCmdList)&multi_data=1")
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
                cachedProfileByIP[ip] = Self.makeUpdatedProfile(from: retryParsed, previous: refinedProfile)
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
        guard allowSessionAuth,
              Self.isMU3353PartialReadLocked(parsed, profile: profile) else {
            return parsed
        }
        if latchedReadAuthErrorByIP[ip] != nil || mu3353PostAuthTelemetryEmptyByIP[ip] == true {
            return parsed
        }
        guard let savedPwd = credentials.readPassword(for: ip), !savedPwd.isEmpty else {
            return parsed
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
            transport.resetCookies()
        }

        let genBeforeAuth = sessionGeneration
        do {
            _ = try await ensureAuthenticated(ip: ip)
        } catch let authErr as RouterClientError where Self.isNonFatalReadAuthError(authErr) {
            let errMsg = authErr.errorDescription ?? authErr.localizedDescription
            if genBeforeAuth == sessionGeneration {
                latchedReadAuthErrorByIP[ip] = errMsg
            }
            return parsed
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
                        let curUpper = parsed.snapshot.modelName.uppercased()
                        if curIs3353 && !prevIs3353 { return false }
                        if curUpper == "MU3356" && prevIs3353 { return false }
                    }
                    return true
                }()
                if sameCmdRoute {
                    let updatedProfile = Self.makeUpdatedProfile(from: parsed, previous: cached)
                    cachedProfileByIP[ip] = updatedProfile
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
        let hData: Data?
        let aData: Data?
        if isF40 {
            // Sequential sub-queries with independent graceful degradation for single-threaded HTTP/1.0 embedded server
            hData = try await optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=hostNameList")
            aData = try await optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=queryDeviceAccessControlList")
        } else {
            async let hostTask = optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=hostNameList")
            async let aclTask = optionalGetPropagatingCancel(ip: ip, query: "isTest=false&cmd=queryDeviceAccessControlList")
            (hData, aData) = try await (hostTask, aclTask)
        }

        let hostMap = hData.map { TelemetryParser.parseHostNameMap(data: $0, decoder: jsonDecoder) } ?? [:]
        let acl = aData.flatMap { try? jsonDecoder.decode(TelemetryParser.AclWireResponse.self, from: $0) }
            ?? TelemetryParser.AclWireResponse(aclMode: "0", hasCompleteFields: false)
        let blocked = TelemetryParser.parseBlacklistEntries(acl: acl, hostNameOverrides: hostMap)
        let activeBlockedMacs = acl.aclMode == "2" ? Set(blocked.map(\.wireMac)) : Set<String>()
        let online = TelemetryParser.parseConnectedDevices(
            stations: rawStations,
            hostNameOverrides: hostMap,
            userIpAddr: userIpAddr,
            localIPv4s: localIdentity.ipv4Addresses,
            localMacsLower: localIdentity.macAddressesLower
        ).filter { $0.isSelf || !activeBlockedMacs.contains($0.wireMac) }
        return (online, blocked, acl)
    }

    public func fetchSmsAndCapacity(ip: String, now: Date = Date()) async throws -> (items: [SmsItem], used: Int, total: Int) {
        let smsQuery = "isTest=false&cmd=sms_data_total&page=0&data_per_page=500&mem_store=1&tags=10&order_by=order%20by%20id%20desc"
        let isF40 = (cachedProfileByIP[ip]?.family == .f40RedCap)
        let lData: Data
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

        let cal = Calendar.autoupdatingCurrent
        let comps = cal.dateComponents([.year, .month, .day], from: now)
        let curDayKey = (comps.year ?? 1970) * 10_000 + (comps.month ?? 1) * 100 + (comps.day ?? 1)
        let tzOffset = cal.timeZone.secondsFromGMT(for: now)
        if let cached = cachedSmsResult,
           cached.ip == ip,
           cached.dayKey == curDayKey,
           cached.tzOffsetSeconds == tzOffset,
           cached.listData == lData,
           cached.capData == cData {
            return (cached.items, cached.used, cached.total)
        }

        let items = TelemetryParser.parseSmsList(data: lData, now: now, decoder: jsonDecoder)
        let cap = cData.flatMap { TelemetryParser.parseSmsCapacity(data: $0, decoder: jsonDecoder) } ?? (used: items.count, total: 150)
        let result = (items: items, used: max(cap.used, items.count), total: cap.total)
        cachedSmsResult = CachedSmsResult(
            ip: ip,
            listData: lData,
            capData: cData,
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
            let supplementaryLists: [String] = [
                TelemetryParser.overviewCmdList,
                TelemetryParser.t760GenericCmdList,
                TelemetryParser.probeCmdList,
                TelemetryParser.diagnosticRadioTrafficCmdList,
                TelemetryParser.diagnosticSimExtraCmdList
            ].filter { $0 != targetCmd }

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
    }

    /// Verifies supported ZTE gateway BEFORE touching credentials; optionally tests/authenticates when password is provided.
    /// On F40 (`isLockedAwaitingReadPassword == true`), immediately re-fetches `fetchOverview` after explicit password login to return the unlocked snapshot!
    public func verifyGatewayAndOptionalAuth(
        ip: String,
        explicitPassword: String?,
        allowUnverifiedWrites: Bool = false
    ) async throws -> ParsedOverviewResult {
        latchedReadAuthErrorByIP.removeValue(forKey: ip)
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
                latchedReadAuthErrorByIP.removeValue(forKey: ip)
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
    ) async throws -> (waVersion: String, crVersion: String) {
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
        let task = Task<(waVersion: String, crVersion: String), Error> {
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

    private func performEnsureAuthenticated(
        ip: String,
        overridePassword: String?,
        allowUnverifiedWrites: Bool,
        expectedGen: UInt64
    ) async throws -> (waVersion: String, crVersion: String) {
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

        // If already logged in on this session cookie and no explicit password test was requested, reuse session!
        if overridePassword == nil, preWire.string("loginfo").lowercased() == "ok" {
            if profile.family == .f40RedCap, expectedGen == sessionGeneration {
                hasActiveReadSessionByIP[ip] = true
            }
            return (wa, cr)
        }

        guard let password = overridePassword ?? credentials.readPassword(for: ip), !password.isEmpty else {
            throw RouterClientError.missingPassword
        }

        let pwdDigest = ZteCrypto.sha256UpperHex(password)
        if rejectedPasswordDigestByIP[ip] == pwdDigest {
            throw RouterClientError.badPasswordRepeated
        }

        let lockSec = preWire.scalar("login_lock_time")?.intValue ?? 0
        let remAttempts = preWire.scalar("psw_fail_num_str")?.trimmed ?? "5"
        if lockSec > 0 || remAttempts == "0" {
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
                if let zsidn = Self.extractZsidnCookie(from: loginHttpResp) {
                    sessionCookieHeaderByIP[ip] = zsidn
                }
                if profile.family == .f40RedCap {
                    hasActiveReadSessionByIP[ip] = true
                }
            }
            if (wa.isEmpty || cr.isEmpty),
               let postVerData = try? await sendGet(ip: ip, query: "isTest=false&cmd=wa_inner_version,cr_version&multi_data=1", isWriteContext: true),
               let postVer = try? jsonDecoder.decode(PreAuthCheckResponse.self, from: postVerData) {
                let refreshedWa = postVer.wa_inner_version?.trimmed ?? ""
                let refreshedCr = postVer.cr_version?.trimmed ?? ""
                if !refreshedWa.isEmpty {
                    wa = refreshedWa
                }
                if !refreshedCr.isEmpty {
                    cr = refreshedCr
                }
            }
            return (wa, cr)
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
                if updatedLockSec > 0 || rem == "0" {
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
            (wa, cr) = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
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
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "EDIT_HOSTNAME"),
                ("mac", norm.wireLower),
                ("hostname", validatedName)
            ],
            allowUnverifiedWrites: allowUnverifiedWrites
        )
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

        // On session-authenticated read models (F40 RedCap), ensure valid `zsidn` session before pre-reading ACL;
        // unauthenticated T760 models keep 0-LOGIN ACL pre-check unchanged.
        var preAuth: (waVersion: String, crVersion: String)?
        if cachedProfileByIP[ip]?.requiresAuthForRead == true {
            preAuth = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        }

        // Pre-fetch fresh ACL right before write inside serial actor; abort if response omitted fields or mode is unrecognized
        let aclData = try await sendGet(ip: ip, query: "isTest=false&cmd=queryDeviceAccessControlList", isWriteContext: true)
        guard let acl = try? jsonDecoder.decode(TelemetryParser.AclWireResponse.self, from: aclData),
              acl.hasCompleteFields,
              ["0", "1", "2"].contains(acl.aclMode) else {
            throw RouterClientError.networkFailure("无法读取完整的访问控制列表，已中止修改")
        }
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
        var preAuth: (waVersion: String, crVersion: String)?
        if cachedProfileByIP[ip]?.requiresAuthForRead == true {
            preAuth = try await ensureAuthenticated(ip: ip, allowUnverifiedWrites: allowUnverifiedWrites)
        }
        let aclData = try await sendGet(ip: ip, query: "isTest=false&cmd=queryDeviceAccessControlList", isWriteContext: true)
        guard let acl = try? jsonDecoder.decode(TelemetryParser.AclWireResponse.self, from: aclData),
              acl.hasCompleteFields,
              ["0", "1", "2"].contains(acl.aclMode) else {
            throw RouterClientError.networkFailure("无法读取完整的访问控制列表，已中止修改")
        }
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

        let hexBody = SmsComposerHelper.encodeUnicodeHex(body)
        let smsTime = ZteDateFormatter.makeSendSmsTimeString(date: now)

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
        // Single-SIM `.singlePhysical` or firmwares omitting `sim_slot` (`effectiveSim == nil`) omit `sim_slot`;
        // multi-SIM schemes with known physical slot pass the mapped wire slot value (`11`/`12` or `0`/`1`).
        if let wireSlot = effectiveSim?.wireSlotValue(for: scheme) {
            pairs.append(("sim_slot", wireSlot))
        }

        try await executeSignedWrite(ip: ip, pairs: pairs, allowUnverifiedWrites: allowUnverifiedWrites)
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
        var mc_modem_main_state: FlexibleScalar?
        var modem_main_state: FlexibleScalar?
        var sim_slot: FlexibleScalar?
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
        try await executeSignedWrite(
            ip: ip,
            pairs: [
                ("isTest", "false"),
                ("goformId", "SET_SIM_SLOT"),
                ("sim_slot", expectedWireSlot),
                ("notCallback", "true")
            ],
            allowUnverifiedWrites: allowUnverifiedWrites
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
}
