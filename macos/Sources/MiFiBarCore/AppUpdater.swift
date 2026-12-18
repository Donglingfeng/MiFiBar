import AppKit
import CryptoKit
import Darwin
import Foundation

// MARK: - Semantic Version

public struct SemanticVersion: Comparable, Equatable, Sendable, CustomStringConvertible {
    public let components: [Int]

    public var description: String {
        components.map(String.init).joined(separator: ".")
    }

    public init?(_ raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        guard !trimmed.isEmpty,
              !trimmed.contains("-"),
              !trimmed.contains("+") else {
            return nil
        }
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }
        var nums: [Int] = []
        nums.reserveCapacity(parts.count)
        for part in parts {
            guard !part.isEmpty, part.allSatisfy(\.isNumber), let val = Int(part), val >= 0 else {
                return nil
            }
            nums.append(val)
        }
        self.components = nums
    }

    public static func == (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for idx in 0..<count {
            let l = idx < lhs.components.count ? lhs.components[idx] : 0
            let r = idx < rhs.components.count ? rhs.components[idx] : 0
            if l != r { return false }
        }
        return true
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for idx in 0..<count {
            let l = idx < lhs.components.count ? lhs.components[idx] : 0
            let r = idx < rhs.components.count ? rhs.components[idx] : 0
            if l != r { return l < r }
        }
        return false
    }
}

// MARK: - Release & Update State Models

public struct AvailableRelease: Equatable, Sendable {
    public let version: String
    public let tagName: String
    public let releaseNotes: String
    public let htmlURL: URL
    public let zipDownloadURLs: [URL]
    public let sha256DownloadURLs: [URL]
    public let expectedSize: Int?
    public let inlineSHA256Hex: String?
    public let isPrerelease: Bool

    public init(
        version: String,
        tagName: String,
        releaseNotes: String,
        htmlURL: URL,
        zipDownloadURLs: [URL],
        sha256DownloadURLs: [URL] = [],
        expectedSize: Int? = nil,
        inlineSHA256Hex: String? = nil,
        isPrerelease: Bool = false
    ) {
        self.version = version
        self.tagName = tagName
        self.releaseNotes = releaseNotes
        self.htmlURL = htmlURL
        self.zipDownloadURLs = zipDownloadURLs
        self.sha256DownloadURLs = sha256DownloadURLs
        self.expectedSize = expectedSize
        self.inlineSHA256Hex = inlineSHA256Hex
        self.isPrerelease = isPrerelease
    }
}

public enum AppUpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(checkedVersion: String)
    case available(AvailableRelease)
    case downloading(AvailableRelease, progress: Double)
    case verifying(AvailableRelease)
    case installing(AvailableRelease)
    case failed(message: String, fallbackRelease: AvailableRelease?)
}

public enum AppUpdateError: LocalizedError, Equatable, Sendable {
    case networkFailed(String)
    case invalidReleasePayload
    case missingDownloadAsset
    case missingChecksum
    case sizeMismatch(expected: Int, actual: Int)
    case checksumMismatch
    case unpackFailed
    case invalidAppBundle(String)
    case codesignInvalid
    case bundleNotWritable
    case writeOperationInProgress
    case installerLaunchFailed

    public var errorDescription: String? {
        switch self {
        case .networkFailed(let detail):
            return detail.isEmpty ? "无法连接更新服务器，请检查网络或代理设置" : detail
        case .invalidReleasePayload:
            return "更新服务器返回的数据格式无效"
        case .missingDownloadAsset:
            return "未在最新发布中找到 macOS 安装包附件"
        case .missingChecksum:
            return "未找到安装包 SHA-256 校验信息，已中止更新"
        case .sizeMismatch:
            return "安装包下载不完整，请重试"
        case .checksumMismatch:
            return "安装包 SHA-256 校验未通过，已放弃替换"
        case .unpackFailed:
            return "解压更新安装包失败，请重试"
        case .invalidAppBundle(let reason):
            return reason
        case .codesignInvalid:
            return "新版应用签名校验未通过，已放弃替换"
        case .bundleNotWritable:
            return "当前应用目录无写入权限，请先移入「应用程序」文件夹"
        case .writeOperationInProgress:
            return "正在执行随身 Wi-Fi 操作，请等待完成后再更新"
        case .installerLaunchFailed:
            return "无法启动更新替换程序，请前往下载页手动覆盖"
        }
    }
}

// MARK: - Transport & Feed Source Abstractions (Multi-Source Ready)

public protocol UpdaterHTTPTransport: Sendable {
    func getData(from url: URL, accept: String?) async throws -> (Data, HTTPURLResponse)
    func downloadFile(
        from url: URL,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> HTTPURLResponse
}

public protocol UpdateFeedSource: Sendable {
    var name: String { get }
    func fetchLatestRelease(
        using transport: UpdaterHTTPTransport,
        includePrerelease: Bool
    ) async throws -> AvailableRelease
    func fetchRelease(
        matchingVersion version: String,
        using transport: UpdaterHTTPTransport,
        includePrerelease: Bool
    ) async throws -> AvailableRelease?
}

extension UpdateFeedSource {
    public func fetchLatestRelease(using transport: UpdaterHTTPTransport) async throws -> AvailableRelease {
        try await fetchLatestRelease(using: transport, includePrerelease: false)
    }

    public func fetchRelease(
        matchingVersion version: String,
        using transport: UpdaterHTTPTransport,
        includePrerelease: Bool
    ) async throws -> AvailableRelease? {
        let candidate = try await fetchLatestRelease(
            using: transport,
            includePrerelease: includePrerelease
        )
        return candidate.version == version ? candidate : nil
    }
}

/// Primary GitHub Releases source (`repos/<owner>/<repo>/releases/latest` for stable, `releases?per_page=10` for preview).
public struct GitHubReleaseSource: UpdateFeedSource {
    public let name: String
    public let apiURL: URL
    public let releasesListURL: URL

    public init(owner: String = "xxooioo", repo: String = "MiFiBar", name: String = "GitHub") {
        self.name = name
        self.apiURL = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases/latest")!
        self.releasesListURL = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases?per_page=10")!
    }

    private struct WireRelease: Decodable {
        struct WireAsset: Decodable {
            let name: String
            let size: Int?
            let digest: String?
            let browser_download_url: String
        }
        let tag_name: String
        let body: String?
        let html_url: String
        let draft: Bool?
        let prerelease: Bool?
        let assets: [WireAsset]
    }

    public func fetchLatestRelease(
        using transport: UpdaterHTTPTransport,
        includePrerelease: Bool
    ) async throws -> AvailableRelease {
        let targetURL = includePrerelease ? releasesListURL : apiURL
        let (data, response) = try await transport.getData(
            from: targetURL,
            accept: "application/vnd.github+json"
        )
        guard (200...299).contains(response.statusCode) else {
            if response.statusCode == 403 || response.statusCode == 429 {
                throw AppUpdateError.networkFailed("GitHub 接口请求受限（HTTP \(response.statusCode)），请稍后再试")
            }
            throw AppUpdateError.networkFailed("检查更新失败（HTTP \(response.statusCode)）")
        }

        if includePrerelease {
            guard let list = try? JSONDecoder().decode([WireRelease].self, from: data) else {
                throw AppUpdateError.invalidReleasePayload
            }
            var best: (semver: SemanticVersion, release: AvailableRelease)?
            var sawValidTagWithoutMacAsset = false

            for wire in list {
                guard wire.draft != true,
                      let normalizedTag = Self.normalizeMacVersionTag(wire.tag_name),
                      let semver = SemanticVersion(normalizedTag) else {
                    continue
                }
                do {
                    let candidate = try Self.makeAvailableRelease(
                        from: wire,
                        semver: semver,
                        isPrerelease: wire.prerelease == true
                    )
                    if let currentBest = best {
                        if semver > currentBest.semver
                            || (semver == currentBest.semver && !candidate.isPrerelease && currentBest.release.isPrerelease) {
                            best = (semver, candidate)
                        }
                    } else {
                        best = (semver, candidate)
                    }
                } catch AppUpdateError.missingDownloadAsset {
                    sawValidTagWithoutMacAsset = true
                } catch {
                    continue
                }
            }

            if let resolved = best?.release {
                return resolved
            }
            if sawValidTagWithoutMacAsset {
                throw AppUpdateError.missingDownloadAsset
            }
            throw AppUpdateError.invalidReleasePayload
        }

        guard let wire = try? JSONDecoder().decode(WireRelease.self, from: data),
              wire.draft != true,
              wire.prerelease != true,
              let normalizedTag = Self.normalizeMacVersionTag(wire.tag_name),
              let semver = SemanticVersion(normalizedTag) else {
            throw AppUpdateError.invalidReleasePayload
        }

        return try Self.makeAvailableRelease(from: wire, semver: semver, isPrerelease: false)
    }

    public func fetchRelease(
        matchingVersion version: String,
        using transport: UpdaterHTTPTransport,
        includePrerelease: Bool
    ) async throws -> AvailableRelease? {
        guard let targetSemver = SemanticVersion(version) else { return nil }
        if let latest = try? await fetchLatestRelease(using: transport, includePrerelease: includePrerelease),
           let latestVer = SemanticVersion(latest.version),
           latestVer == targetSemver,
           latest.isPrerelease == includePrerelease || includePrerelease {
            return latest
        }

        // Single-platform macOS stable hotfixes (`mac-vX.Y.Z`) are published with `--latest=false`,
        // so scan `/releases?per_page=10` when `/releases/latest` does not match `version`.
        let (data, response) = try await transport.getData(
            from: releasesListURL,
            accept: "application/vnd.github+json"
        )
        guard (200...299).contains(response.statusCode),
              let list = try? JSONDecoder().decode([WireRelease].self, from: data) else {
            return nil
        }

        var matched: AvailableRelease?
        for wire in list {
            let wireIsPre = (wire.prerelease == true)
            guard wire.draft != true,
                  (includePrerelease || !wireIsPre),
                  let normalizedTag = Self.normalizeMacVersionTag(wire.tag_name),
                  let semver = SemanticVersion(normalizedTag),
                  semver == targetSemver else {
                continue
            }
            if let candidate = try? Self.makeAvailableRelease(from: wire, semver: semver, isPrerelease: wireIsPre) {
                if !candidate.isPrerelease {
                    return candidate
                }
                if matched == nil {
                    matched = candidate
                }
            }
        }
        return matched
    }

    private static func makeAvailableRelease(
        from wire: WireRelease,
        semver: SemanticVersion,
        isPrerelease: Bool
    ) throws -> AvailableRelease {
        guard let pageURL = URL(string: wire.html_url) else {
            throw AppUpdateError.invalidReleasePayload
        }

        let zipCandidates = wire.assets.filter { asset in
            let lower = asset.name.lowercased()
            return lower.hasSuffix(".zip")
                && !lower.hasSuffix(".sha256")
                && !lower.contains("windows")
                && !lower.contains("-win")
        }
        guard let zipAsset = zipCandidates.first(where: { $0.name.localizedCaseInsensitiveContains("macos") })
            ?? zipCandidates.first,
              let zipURL = URL(string: zipAsset.browser_download_url) else {
            throw AppUpdateError.missingDownloadAsset
        }

        let shaAsset = wire.assets.first(where: { $0.name == "\(zipAsset.name).sha256" })
            ?? wire.assets.first(where: {
                let lower = $0.name.lowercased()
                return lower.hasSuffix(".zip.sha256")
                    && !lower.contains("windows")
                    && !lower.contains("-win")
            })
            ?? wire.assets.first(where: {
                let lower = $0.name.lowercased()
                return lower.hasSuffix(".sha256")
                    && !lower.hasSuffix(".dmg.sha256")
                    && !lower.hasSuffix(".exe.sha256")
                    && !lower.contains("windows")
                    && !lower.contains("-win")
            })
        let shaAssetURL = shaAsset.flatMap { URL(string: $0.browser_download_url) }

        let inlineSha = extractInlineSHA256(from: zipAsset.digest)
        let cleanedNotes = cleanReleaseNotes(wire.body ?? "")

        return AvailableRelease(
            version: semver.description,
            tagName: wire.tag_name,
            releaseNotes: cleanedNotes,
            htmlURL: pageURL,
            zipDownloadURLs: [zipURL],
            sha256DownloadURLs: shaAssetURL.map { [$0] } ?? [],
            expectedSize: zipAsset.size,
            inlineSHA256Hex: inlineSha,
            isPrerelease: isPrerelease
        )
    }

    /// Accepts dual-platform `vX.Y.Z` and macOS-only `mac-vX.Y.Z` tags while strictly rejecting `win-v*` tags.
    static func normalizeMacVersionTag(_ rawTag: String) -> String? {
        let trimmed = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("win-") {
            return nil
        }
        let versionPart: String
        if lower.hasPrefix("mac-") {
            versionPart = String(trimmed.dropFirst(4))
        } else {
            versionPart = trimmed
        }
        guard versionPart.hasPrefix("v") || versionPart.hasPrefix("V") else {
            return nil
        }
        let body = versionPart.dropFirst()
        guard !body.contains("-"), !body.contains("+") else {
            return nil
        }
        let parts = body.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) && Int($0) != nil }) else {
            return nil
        }
        return versionPart
    }

    static func isStandardVersionTag(_ rawTag: String) -> Bool {
        normalizeMacVersionTag(rawTag) != nil
    }

    static func extractInlineSHA256(from rawDigest: String?) -> String? {
        guard let raw = rawDigest?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let hexPart: String
        if raw.lowercased().hasPrefix("sha256:") {
            hexPart = String(raw.dropFirst("sha256:".count))
        } else {
            hexPart = raw
        }
        return parseFirstSHA256Token(in: hexPart)
    }

    static func parseFirstSHA256Token(in text: String) -> String? {
        let tokens = text.components(separatedBy: .whitespacesAndNewlines)
        for token in tokens where token.count == 64 && token.allSatisfy(\.isHexDigit) {
            return token.lowercased()
        }
        return nil
    }

    static func cleanReleaseNotes(_ raw: String) -> String {
        let lines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .compactMap { line -> String? in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.contains("Full Changelog:") else { return nil }
                let cleaned = line.replacingOccurrences(
                    of: #"\[(?:preview|prerelease)\]\s*"#,
                    with: "",
                    options: [.regularExpression, .caseInsensitive]
                )
                if !trimmed.isEmpty && cleaned.trimmingCharacters(in: .whitespaces).isEmpty {
                    return nil
                }
                return cleaned
            }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Optional static JSON manifest feed source so a domestic mirror / CNB / CDN source can be plugged in seamlessly.
public struct StaticManifestUpdateSource: UpdateFeedSource {
    public let name: String
    public let manifestURL: URL
    public let previewManifestURL: URL?

    public init(name: String, manifestURL: URL, previewManifestURL: URL? = nil) {
        self.name = name
        self.manifestURL = manifestURL
        self.previewManifestURL = previewManifestURL
    }

    private struct ManifestPayload: Decodable {
        let tag_name: String
        let prerelease: Bool?
        let release_notes: String?
        let html_url: String
        let zip_url: String
        let sha256: String
        let size: Int?
    }

    public func fetchLatestRelease(
        using transport: UpdaterHTTPTransport,
        includePrerelease: Bool
    ) async throws -> AvailableRelease {
        guard includePrerelease, let previewURL = previewManifestURL else {
            return try await fetchManifest(from: manifestURL, using: transport, allowPrerelease: includePrerelease)
        }

        async let previewOutcome: Result<AvailableRelease, Error> = {
            do {
                return .success(try await fetchManifest(from: previewURL, using: transport, allowPrerelease: true))
            } catch {
                return .failure(error)
            }
        }()
        async let stableOutcome: Result<AvailableRelease, Error> = {
            do {
                return .success(try await fetchManifest(from: manifestURL, using: transport, allowPrerelease: true))
            } catch {
                return .failure(error)
            }
        }()

        let (pRes, sRes) = await (previewOutcome, stableOutcome)
        if case .failure(let err) = pRes, err is CancellationError {
            throw CancellationError()
        }
        if case .failure(let err) = sRes, err is CancellationError {
            throw CancellationError()
        }

        let previewCandidate = try? pRes.get()
        let stableCandidate = try? sRes.get()
        let previewError: Error? = { if case .failure(let e) = pRes { return e }; return nil }()
        let stableError: Error? = { if case .failure(let e) = sRes { return e }; return nil }()

        if let preview = previewCandidate, let stable = stableCandidate,
           let previewVer = SemanticVersion(preview.version),
           let stableVer = SemanticVersion(stable.version) {
            if stableVer > previewVer || (stableVer == previewVer && !stable.isPrerelease) {
                return stable
            }
            return preview
        }
        if let preview = previewCandidate {
            return preview
        }
        if let stable = stableCandidate {
            return stable
        }
        throw stableError ?? previewError ?? AppUpdateError.invalidReleasePayload
    }

    private func fetchManifest(
        from url: URL,
        using transport: UpdaterHTTPTransport,
        allowPrerelease: Bool
    ) async throws -> AvailableRelease {
        let (data, response) = try await transport.getData(from: url, accept: "application/json")
        guard (200...299).contains(response.statusCode) else {
            throw AppUpdateError.networkFailed("\(name) 检查更新失败（HTTP \(response.statusCode)）")
        }
        guard let payload = try? JSONDecoder().decode(ManifestPayload.self, from: data),
              let normalizedTag = GitHubReleaseSource.normalizeMacVersionTag(payload.tag_name),
              let semver = SemanticVersion(normalizedTag),
              let pageURL = URL(string: payload.html_url),
              let zipURL = URL(string: payload.zip_url),
              let shaHex = GitHubReleaseSource.parseFirstSHA256Token(in: payload.sha256) else {
            throw AppUpdateError.invalidReleasePayload
        }
        let isPre = (payload.prerelease == true)
        guard allowPrerelease || !isPre else {
            throw AppUpdateError.invalidReleasePayload
        }
        return AvailableRelease(
            version: semver.description,
            tagName: payload.tag_name,
            releaseNotes: GitHubReleaseSource.cleanReleaseNotes(payload.release_notes ?? ""),
            htmlURL: pageURL,
            zipDownloadURLs: [zipURL],
            sha256DownloadURLs: [],
            expectedSize: payload.size,
            inlineSHA256Hex: shaHex,
            isPrerelease: isPre
        )
    }
}

// MARK: - System Proxy-Aware URLSession Transport

public final class URLSessionUpdaterTransport: UpdaterHTTPTransport {
    private let userAgent: String

    public init(appVersion: String = "1.1.9") {
        self.userAgent = "MiFiBar/\(appVersion)"
    }

    private func makeConfiguration(
        requestTimeout: TimeInterval,
        resourceTimeout: TimeInterval
    ) -> URLSessionConfiguration {
        // Deliberately do NOT clear `connectionProxyDictionary` so system HTTP/SOCKS proxies accelerate GitHub.
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = resourceTimeout
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return config
    }

    public func getData(from url: URL, accept: String?) async throws -> (Data, HTTPURLResponse) {
        let session = URLSession(configuration: makeConfiguration(requestTimeout: 8.0, resourceTimeout: 12.0))
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        if let accept {
            req.setValue(accept, forHTTPHeaderField: "Accept")
        }

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                throw AppUpdateError.networkFailed("更新服务器响应异常")
            }
            return (data, http)
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            throw CancellationError()
        } catch let err as AppUpdateError {
            throw err
        } catch {
            throw AppUpdateError.networkFailed("无法连接更新源，请检查网络或代理设置")
        }
    }

    public func downloadFile(
        from url: URL,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> HTTPURLResponse {
        let delegate = DownloadProgressDelegate(destinationURL: destinationURL, onProgress: onProgress)
        let session = URLSession(
            configuration: makeConfiguration(requestTimeout: 10.0, resourceTimeout: 90.0),
            delegate: delegate,
            delegateQueue: nil
        )

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")

        let task = session.downloadTask(with: req)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(task: task, session: session, continuation: continuation)
            }
        } onCancel: {
            delegate.cancel(task: task, session: session)
        }
    }
}

private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destinationURL: URL
    private let onProgress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<HTTPURLResponse, Error>?
    private var completedResult: Result<HTTPURLResponse, Error>?
    private var session: URLSession?
    private var moveError: Error?
    private var isCancelled: Bool = false
    private var lastReportedRatio: Double = -1.0
    private var lastReportedTime: CFTimeInterval = 0

    init(destinationURL: URL, onProgress: @escaping @Sendable (Double) -> Void) {
        self.destinationURL = destinationURL
        self.onProgress = onProgress
    }

    func start(
        task: URLSessionDownloadTask,
        session: URLSession,
        continuation: CheckedContinuation<HTTPURLResponse, Error>
    ) {
        lock.lock()
        if isCancelled {
            completedResult = nil
            lock.unlock()
            task.cancel()
            session.invalidateAndCancel()
            continuation.resume(throwing: CancellationError())
            return
        }
        if let earlyResult = completedResult {
            completedResult = nil
            lock.unlock()
            session.finishTasksAndInvalidate()
            continuation.resume(with: earlyResult)
            return
        }
        self.continuation = continuation
        self.session = session
        lock.unlock()
        task.resume()
    }

    func cancel(task: URLSessionDownloadTask, session: URLSession) {
        lock.lock()
        isCancelled = true
        let cont = continuation
        continuation = nil
        let sess = self.session ?? session
        self.session = nil
        if cont == nil && completedResult == nil {
            completedResult = .failure(CancellationError())
        }
        lock.unlock()

        task.cancel()
        sess.invalidateAndCancel()
        cont?.resume(throwing: CancellationError())
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let ratio = min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        let now = CFAbsoluteTimeGetCurrent()
        let shouldReport: Bool = lock.withLock {
            guard !isCancelled else { return false }
            if ratio >= 1.0 || lastReportedRatio < 0 || abs(ratio - lastReportedRatio) >= 0.01 || (now - lastReportedTime) >= 0.05 {
                lastReportedRatio = ratio
                lastReportedTime = now
                return true
            }
            return false
        }
        if shouldReport {
            onProgress(ratio)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: location, to: destinationURL)
        } catch {
            lock.lock()
            moveError = error
            lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let result: Result<HTTPURLResponse, Error> = {
            if let error {
                if (error as? URLError)?.code == .cancelled {
                    return .failure(CancellationError())
                }
                return .failure(AppUpdateError.networkFailed("下载安装包中断或超时，请重试或改用浏览器下载"))
            }
            lock.lock()
            let savedMoveErr = moveError
            lock.unlock()
            if savedMoveErr != nil {
                return .failure(AppUpdateError.unpackFailed)
            }
            guard let http = task.response as? HTTPURLResponse else {
                return .failure(AppUpdateError.networkFailed("下载响应异常"))
            }
            return .success(http)
        }()

        lock.lock()
        let cont = continuation
        continuation = nil
        let sess = self.session
        self.session = nil
        if cont == nil {
            completedResult = result
        }
        lock.unlock()

        sess?.finishTasksAndInvalidate()
        cont?.resume(with: result)
    }
}

// MARK: - Package Verification & Detached Swap Abstractions

public protocol BundlePackageVerifying: Sendable {
    func unpackAndVerify(
        zipURL: URL,
        stagingDirectory: URL,
        expectedBundleID: String,
        expectedVersion: String
    ) throws -> URL
}

public struct SystemBundlePackageVerifier: BundlePackageVerifying {
    public init() {}

    public func unpackAndVerify(
        zipURL: URL,
        stagingDirectory: URL,
        expectedBundleID: String,
        expectedVersion: String
    ) throws -> URL {
        let unpackedDir = stagingDirectory.appendingPathComponent("unpacked", isDirectory: true)
        try FileManager.default.createDirectory(at: unpackedDir, withIntermediateDirectories: true)

        let dittoStatus = try Self.runTool(
            executablePath: "/usr/bin/ditto",
            arguments: ["-x", "-k", zipURL.path, unpackedDir.path]
        )
        guard dittoStatus == 0 else {
            throw AppUpdateError.unpackFailed
        }

        let appURL = unpackedDir.appendingPathComponent("MiFiBar.app", isDirectory: true)
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard FileManager.default.fileExists(atPath: plistURL.path),
              let plistData = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any] else {
            throw AppUpdateError.invalidAppBundle("安装包中未找到有效的 MiFiBar.app")
        }

        let bundleID = (plist["CFBundleIdentifier"] as? String) ?? ""
        guard bundleID == expectedBundleID else {
            throw AppUpdateError.invalidAppBundle("安装包应用标识不匹配（\(bundleID)）")
        }

        let shortVersion = (plist["CFBundleShortVersionString"] as? String) ?? ""
        guard let actualSemver = SemanticVersion(shortVersion),
              let targetSemver = SemanticVersion(expectedVersion),
              actualSemver == targetSemver else {
            throw AppUpdateError.invalidAppBundle("安装包内部版本号（\(shortVersion)）与目标版本（\(expectedVersion)）不一致")
        }

        let codesignStatus = try Self.runTool(
            executablePath: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", appURL.path]
        )
        guard codesignStatus == 0 else {
            throw AppUpdateError.codesignInvalid
        }

        return appURL
    }

    private static func runTool(executablePath: String, arguments: [String]) throws -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = arguments
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()
        return proc.terminationStatus
    }
}

public protocol UpdateEnvironmentProviding: Sendable {
    var currentVersion: String { get }
    var currentBundleID: String { get }
    var currentBundleURL: URL { get }
    var canUpdateInPlace: Bool { get }
    @MainActor func terminateCurrentApp()
    func launchDetachedSwapAndRelaunch(stagedAppURL: URL, targetAppURL: URL, stagingDirectory: URL) throws
}

public struct SystemUpdateEnvironment: UpdateEnvironmentProviding {
    public static let expectedBundleID = "com.mifibar.app"
    public let fallbackVersion: String

    public init(fallbackVersion: String = "1.1.9") {
        self.fallbackVersion = fallbackVersion
    }

    public var currentVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            ?? fallbackVersion
    }

    public var currentBundleID: String {
        Self.expectedBundleID
    }

    public var currentBundleURL: URL {
        Bundle.main.bundleURL
    }

    public var canUpdateInPlace: Bool {
        let bundleURL = currentBundleURL.standardizedFileURL
        guard bundleURL.pathExtension == "app" else { return false }
        if bundleURL.path.contains("/AppTranslocation/") {
            return false
        }
        if (try? bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true {
            return false
        }
        let parentPath = bundleURL.deletingLastPathComponent().path
        return Darwin.access(parentPath, W_OK) == 0 && Darwin.access(bundleURL.path, W_OK) == 0
    }

    @MainActor
    public func terminateCurrentApp() {
        NSApp.terminate(nil)
    }

    public func launchDetachedSwapAndRelaunch(
        stagedAppURL: URL,
        targetAppURL: URL,
        stagingDirectory: URL
    ) throws {
        let pid = ProcessInfo.processInfo.processIdentifier
        let parentDir = targetAppURL.standardizedFileURL.deletingLastPathComponent()
        let backupURL = parentDir.appendingPathComponent(".MiFiBar.app.backup-\(pid)", isDirectory: true)

        // Zero string interpolation of paths: all values passed via environment variables.
        let script = #"""
        trap '' HUP
        i=0
        while kill -0 "$MIFIBAR_OLD_PID" 2>/dev/null && [ "$i" -lt 50 ]; do
          /bin/sleep 0.1
          i=$((i + 1))
        done
        if kill -0 "$MIFIBAR_OLD_PID" 2>/dev/null; then
          /bin/rm -rf "$MIFIBAR_STAGING_DIR"
          exit 1
        fi
        /bin/rm -rf "$MIFIBAR_BACKUP_APP"
        if /bin/mv "$MIFIBAR_TARGET_APP" "$MIFIBAR_BACKUP_APP"; then
          if /usr/bin/ditto "$MIFIBAR_STAGED_APP" "$MIFIBAR_TARGET_APP"; then
            /bin/rm -rf "$MIFIBAR_BACKUP_APP" "$MIFIBAR_STAGING_DIR"
            /usr/bin/open "$MIFIBAR_TARGET_APP"
            exit 0
          else
            /bin/rm -rf "$MIFIBAR_TARGET_APP"
            /bin/mv "$MIFIBAR_BACKUP_APP" "$MIFIBAR_TARGET_APP"
          fi
        fi
        /bin/rm -rf "$MIFIBAR_STAGING_DIR"
        exit 1
        """#

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", script]
        var env = ProcessInfo.processInfo.environment
        env["MIFIBAR_OLD_PID"] = "\(pid)"
        env["MIFIBAR_STAGED_APP"] = stagedAppURL.path
        env["MIFIBAR_TARGET_APP"] = targetAppURL.standardizedFileURL.path
        env["MIFIBAR_BACKUP_APP"] = backupURL.path
        env["MIFIBAR_STAGING_DIR"] = stagingDirectory.path
        proc.environment = env
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            throw AppUpdateError.installerLaunchFailed
        }
    }
}

// MARK: - AppUpdater Coordinator

@MainActor
public final class AppUpdater {
    nonisolated public static let cnbManifestURL = URL(
        string: "https://cnb.cool/xxooioo/MiFiBar/-/git/raw/releases/latest.json"
    )!
    nonisolated public static let cnbPreviewManifestURL = URL(
        string: "https://cnb.cool/xxooioo/MiFiBar/-/git/raw/releases/latest-preview.json"
    )!

    nonisolated public static var defaultSources: [UpdateFeedSource] {
        [
            StaticManifestUpdateSource(
                name: "CNB",
                manifestURL: cnbManifestURL,
                previewManifestURL: cnbPreviewManifestURL
            ),
            GitHubReleaseSource(owner: "xxooioo", repo: "MiFiBar", name: "GitHub")
        ]
    }

    private let sources: [UpdateFeedSource]
    private let transport: UpdaterHTTPTransport
    private let verifier: BundlePackageVerifying
    private let environment: UpdateEnvironmentProviding

    public init(
        sources: [UpdateFeedSource] = AppUpdater.defaultSources,
        transport: UpdaterHTTPTransport? = nil,
        verifier: BundlePackageVerifying = SystemBundlePackageVerifier(),
        environment: UpdateEnvironmentProviding = SystemUpdateEnvironment()
    ) {
        self.sources = sources
        self.environment = environment
        self.transport = transport ?? URLSessionUpdaterTransport(appVersion: environment.currentVersion)
        self.verifier = verifier
    }

    public var currentVersion: String {
        environment.currentVersion
    }

    public var canUpdateInPlace: Bool {
        environment.canUpdateInPlace
    }

    /// Queries configured feed sources in priority order (falling back automatically if primary is unreachable).
    public func checkForUpdates(includePrerelease: Bool = false) async throws -> AvailableRelease? {
        guard let currentSemver = SemanticVersion(environment.currentVersion) else {
            throw AppUpdateError.invalidReleasePayload
        }

        var lastError: Error?
        for source in sources {
            try Task.checkCancellation()
            do {
                let candidate = try await source.fetchLatestRelease(
                    using: transport,
                    includePrerelease: includePrerelease
                )
                guard includePrerelease || !candidate.isPrerelease else { continue }
                guard let candidateSemver = SemanticVersion(candidate.version) else { continue }
                return candidateSemver > currentSemver ? candidate : nil
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }

        if let err = lastError {
            throw err
        }
        return nil
    }

    /// Determines whether a freshly fetched release should supersede an older cached release snapshot.
    /// Always adopts equal-or-newer versions (newer release, preview->stable promotion, or re-uploaded asset),
    /// and also adopts an older version when it shares the exact same mutable download URL (e.g. rollback on CNB `releases`).
    nonisolated public static func shouldAdoptRefreshedRelease(
        _ fresh: AvailableRelease,
        over cached: AvailableRelease
    ) -> Bool {
        if let freshVer = SemanticVersion(fresh.version),
           let cachedVer = SemanticVersion(cached.version),
           freshVer >= cachedVer {
            return true
        }
        return !fresh.zipDownloadURLs.isEmpty && fresh.zipDownloadURLs == cached.zipDownloadURLs
    }

    /// True when the release points to a mutable unversioned raw branch path (CNB `/-/git/raw/releases/...`)
    /// whose binary is overwritten or deleted in place whenever a subsequent release ships.
    nonisolated public static func hasMutableDownloadURL(_ release: AvailableRelease) -> Bool {
        release.zipDownloadURLs.contains { url in
            url.absoluteString.contains("/-/git/raw/releases/")
        }
    }

    nonisolated private static func hasMateriallyDifferentPackage(
        _ fresh: AvailableRelease,
        from current: AvailableRelease
    ) -> Bool {
        fresh.version != current.version
            || fresh.tagName != current.tagName
            || fresh.inlineSHA256Hex != current.inlineSHA256Hex
            || fresh.expectedSize != current.expectedSize
            || fresh.zipDownloadURLs != current.zipDownloadURLs
            || fresh.sha256DownloadURLs != current.sha256DownloadURLs
            || fresh.isPrerelease != current.isPrerelease
    }

    nonisolated private static func isLikelyStalePackageError(_ error: Error) -> Bool {
        guard let updErr = error as? AppUpdateError else { return false }
        switch updErr {
        case .sizeMismatch, .checksumMismatch, .invalidAppBundle, .missingDownloadAsset:
            return true
        case .networkFailed(let detail):
            return detail.contains("HTTP 404") || detail.contains("HTTP 410")
        default:
            return false
        }
    }

    /// Downloads, verifies SHA-256 + bundle signature, spawns the atomic swap helper, and terminates current app.
    /// If the remote package was replaced mid-flight (size/SHA/version mismatch or 404), refreshes the feed once
    /// and retries only when the feed reports materially updated release metadata.
    public func downloadVerifyAndInstall(
        release: AvailableRelease,
        includePrerelease: Bool? = nil,
        canProceedBeforeTerminate: (@MainActor () -> Bool)? = nil,
        onStageChange: @escaping @MainActor (AppUpdateState) -> Void
    ) async throws {
        guard environment.canUpdateInPlace else {
            throw AppUpdateError.bundleNotWritable
        }

        let effectiveIncludePrerelease = includePrerelease ?? release.isPrerelease
        var activeRelease = release
        var didRefreshAfterStaleError = false

        while true {
            do {
                try await performDownloadVerifyAndInstall(
                    release: activeRelease,
                    canProceedBeforeTerminate: canProceedBeforeTerminate,
                    onStageChange: onStageChange
                )
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard !didRefreshAfterStaleError,
                      Self.isLikelyStalePackageError(error) else {
                    throw error
                }
                didRefreshAfterStaleError = true
                if let refreshed = try? await checkForUpdates(includePrerelease: effectiveIncludePrerelease),
                   (effectiveIncludePrerelease || !refreshed.isPrerelease),
                   Self.shouldAdoptRefreshedRelease(refreshed, over: activeRelease),
                   Self.hasMateriallyDifferentPackage(refreshed, from: activeRelease) {
                    activeRelease = refreshed
                    continue
                }
                throw error
            }
        }
    }

    private func performDownloadVerifyAndInstall(
        release: AvailableRelease,
        canProceedBeforeTerminate: (@MainActor () -> Bool)?,
        onStageChange: @escaping @MainActor (AppUpdateState) -> Void
    ) async throws {
        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory.appendingPathComponent(
            "mifibar-update-\(UUID().uuidString)",
            isDirectory: true
        )
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        var handedOffToInstaller = false
        defer {
            if !handedOffToInstaller {
                try? fm.removeItem(at: stagingDir)
            }
        }

        // 1. Resolve mandatory SHA-256 digest (inline from API or downloaded from `.sha256` sidecar)
        let expectedShaHex = try await resolveExpectedSHA256(for: release)

        // 2. Download `.zip` trying primary URLs first, then lazy backup feed sources if configured
        let zipPath = stagingDir.appendingPathComponent("update.zip")
        var downloadFinished = false
        defer { downloadFinished = true }
        onStageChange(.downloading(release, progress: 0.0))
        try await downloadZipWithFallback(for: release, to: zipPath) { ratio in
            Task { @MainActor in
                guard !downloadFinished else { return }
                onStageChange(.downloading(release, progress: ratio))
            }
        }
        downloadFinished = true

        // 3. Verify file size + SHA-256 + unpack + Info.plist + codesign off the main actor
        try Task.checkCancellation()
        onStageChange(.verifying(release))

        let expectedSize = release.expectedSize
        let expectedBundleID = environment.currentBundleID
        let expectedVersion = release.version
        let pkgVerifier = verifier

        let stagedAppURL = try await Task.detached(priority: .userInitiated) {
            let zipData: Data
            do {
                zipData = try Data(contentsOf: zipPath, options: .mappedIfSafe)
            } catch {
                throw AppUpdateError.unpackFailed
            }

            if let expectedSize, expectedSize > 0, zipData.count != expectedSize {
                throw AppUpdateError.sizeMismatch(expected: expectedSize, actual: zipData.count)
            }

            let actualDigest = SHA256.hash(data: zipData)
                .map { String(format: "%02x", $0) }
                .joined()
            guard actualDigest == expectedShaHex.lowercased() else {
                throw AppUpdateError.checksumMismatch
            }

            return try pkgVerifier.unpackAndVerify(
                zipURL: zipPath,
                stagingDirectory: stagingDir,
                expectedBundleID: expectedBundleID,
                expectedVersion: expectedVersion
            )
        }.value

        try Task.checkCancellation()
        if let canProceedBeforeTerminate, !canProceedBeforeTerminate() {
            throw AppUpdateError.writeOperationInProgress
        }
        onStageChange(.installing(release))

        // 4. Spawn detached swap process and terminate current app
        try environment.launchDetachedSwapAndRelaunch(
            stagedAppURL: stagedAppURL,
            targetAppURL: environment.currentBundleURL,
            stagingDirectory: stagingDir
        )
        handedOffToInstaller = true
        environment.terminateCurrentApp()
    }

    private func resolveExpectedSHA256(for release: AvailableRelease) async throws -> String {
        if let inline = release.inlineSHA256Hex,
           let valid = GitHubReleaseSource.parseFirstSHA256Token(in: inline) {
            return valid
        }
        for shaURL in release.sha256DownloadURLs {
            try Task.checkCancellation()
            if let (data, resp) = try? await transport.getData(from: shaURL, accept: "text/plain"),
               (200...299).contains(resp.statusCode),
               let text = String(data: data, encoding: .utf8),
               let parsed = GitHubReleaseSource.parseFirstSHA256Token(in: text) {
                return parsed
            }
        }
        throw AppUpdateError.missingChecksum
    }

    private func downloadZipWithFallback(
        for release: AvailableRelease,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        var candidateURLs = release.zipDownloadURLs
        guard !candidateURLs.isEmpty else {
            throw AppUpdateError.missingDownloadAsset
        }

        var lastError: Error?
        var queriedBackupSources = false
        var index = 0

        while index < candidateURLs.count {
            let url = candidateURLs[index]
            index += 1
            try Task.checkCancellation()
            do {
                let resp = try await transport.downloadFile(from: url, to: destinationURL, onProgress: onProgress)
                guard (200...299).contains(resp.statusCode) else {
                    throw AppUpdateError.networkFailed("下载安装包失败（HTTP \(resp.statusCode)）")
                }
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                if index == candidateURLs.count && !queriedBackupSources && sources.count > 1 {
                    queriedBackupSources = true
                    for source in sources.dropFirst() {
                        try Task.checkCancellation()
                        if let mirror = try? await source.fetchRelease(
                            matchingVersion: release.version,
                            using: transport,
                            includePrerelease: release.isPrerelease
                        ) {
                            for extraURL in mirror.zipDownloadURLs where !candidateURLs.contains(extraURL) {
                                candidateURLs.append(extraURL)
                            }
                        }
                    }
                }
            }
        }
        throw lastError ?? AppUpdateError.networkFailed("下载安装包失败，请重试")
    }
}
