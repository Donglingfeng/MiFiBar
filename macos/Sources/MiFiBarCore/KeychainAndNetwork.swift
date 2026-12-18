import AppKit
import Darwin
import Foundation
import Security
import SystemConfiguration

// MARK: - Keychain Abstraction & Classic File-Based Keychain Store

public protocol CredentialStoring: Sendable {
    func hasPassword(for gatewayIP: String) -> Bool
    func readPassword(for gatewayIP: String) -> String?
    func savePassword(_ password: String, for gatewayIP: String) throws
    func deletePassword(for gatewayIP: String)
    func wasReadDenied(for gatewayIP: String) -> Bool
    func resetAccessDenial(for gatewayIP: String)
}

public extension CredentialStoring {
    func wasReadDenied(for gatewayIP: String) -> Bool { false }
    func resetAccessDenial(for gatewayIP: String) {}
}

/// Classic macOS file-based Keychain store (`SecItem*` WITHOUT `kSecUseDataProtectionKeychain`,
/// avoiding `-34018 errSecMissingEntitlement` under ad-hoc signing).
/// Uses lazy in-memory caching and `SecItemUpdate` so Keychain item ACLs remain intact.
public final class ClassicKeychainStore: CredentialStoring, @unchecked Sendable {
    public enum KeychainError: LocalizedError {
        case unexpectedStatus(OSStatus)

        public var errorDescription: String? {
            switch self {
            case .unexpectedStatus(let status):
                return "钥匙串写入失败 (OSStatus \(status))"
            }
        }
    }

    private let serviceName: String
    private let lock = NSLock()
    private var memoryCache: [String: String] = [:]
    private var existenceCache: [String: Bool] = [:]
    private var deniedReadByIP: Set<String> = []

    public init(serviceName: String = "com.mifibar.router") {
        self.serviceName = serviceName
    }

    /// Invalidates cached Keychain existence metadata (e.g. if user modified Keychain Access externally).
    public func invalidateExistenceCache() {
        lock.lock()
        existenceCache.removeAll()
        lock.unlock()
    }

    public func wasReadDenied(for gatewayIP: String) -> Bool {
        let ip = gatewayIP.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ip.isEmpty else { return false }
        lock.lock()
        let denied = deniedReadByIP.contains(ip)
        lock.unlock()
        return denied
    }

    public func resetAccessDenial(for gatewayIP: String) {
        let ip = gatewayIP.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ip.isEmpty else { return }
        lock.lock()
        deniedReadByIP.remove(ip)
        lock.unlock()
    }

    private func accountKey(for ip: String) -> String {
        "admin@\(ip.trimmingCharacters(in: .whitespacesAndNewlines))"
    }

    private func baseQuery(for ip: String) -> [String: Any] {
        // Deliberately omit `kSecUseDataProtectionKeychain`, `kSecAttrSynchronizable`, and `kSecAttrAccessGroup`.
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: accountKey(for: ip)
        ]
    }

    /// Queries item metadata ONLY (`kSecReturnData = false`), which never triggers a Keychain data-access prompt.
    /// Caches existence in memory so SwiftUI rendering & typing never block the main thread on `securityd` IPC.
    public func hasPassword(for gatewayIP: String) -> Bool {
        let ip = gatewayIP.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ip.isEmpty else { return false }
        lock.lock()
        if let cached = memoryCache[ip], !cached.isEmpty {
            existenceCache[ip] = true
            lock.unlock()
            return true
        }
        if let cachedExists = existenceCache[ip] {
            lock.unlock()
            return cachedExists
        }
        lock.unlock()

        var query = baseQuery(for: ip)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnAttributes as String] = true
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        let exists = (status == errSecSuccess)
        lock.lock()
        existenceCache[ip] = exists
        lock.unlock()
        return exists
    }

    /// Lazily reads password data only when a write operation or explicit connection test requires authentication.
    public func readPassword(for gatewayIP: String) -> String? {
        let ip = gatewayIP.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ip.isEmpty else { return nil }
        lock.lock()
        if let cached = memoryCache[ip] {
            lock.unlock()
            return cached
        }
        if existenceCache[ip] == false {
            lock.unlock()
            return nil
        }
        if deniedReadByIP.contains(ip) {
            lock.unlock()
            return nil
        }
        lock.unlock()

        var query = baseQuery(for: ip)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            lock.lock()
            existenceCache[ip] = false
            deniedReadByIP.remove(ip)
            lock.unlock()
            return nil
        }
        if status == errSecAuthFailed || status == errSecUserCanceled || status == errSecInteractionNotAllowed {
            lock.lock()
            deniedReadByIP.insert(ip)
            lock.unlock()
            return nil
        }
        guard status == errSecSuccess,
              let data = item as? Data,
              let password = String(data: data, encoding: .utf8),
              !password.isEmpty else {
            return nil
        }

        lock.lock()
        memoryCache[ip] = password
        existenceCache[ip] = true
        deniedReadByIP.remove(ip)
        lock.unlock()
        return password
    }

    public func savePassword(_ password: String, for gatewayIP: String) throws {
        let ip = gatewayIP.trimmingCharacters(in: .whitespacesAndNewlines)
        let data = Data(password.utf8)
        let query = baseQuery(for: ip)
        let updateAttrs: [String: Any] = [
            kSecValueData as String: data
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, updateAttrs as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrLabel as String] = "MiFiBar (\(ip))"
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainError.unexpectedStatus(addStatus)
            }
        } else if updateStatus != errSecSuccess {
            throw KeychainError.unexpectedStatus(updateStatus)
        }

        lock.lock()
        memoryCache[ip] = password
        existenceCache[ip] = !password.isEmpty
        deniedReadByIP.remove(ip)
        lock.unlock()
    }

    public func deletePassword(for gatewayIP: String) {
        let ip = gatewayIP.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = baseQuery(for: ip)
        SecItemDelete(query as CFDictionary)
        lock.lock()
        memoryCache.removeValue(forKey: ip)
        existenceCache[ip] = false
        deniedReadByIP.remove(ip)
        lock.unlock()
    }
}

public final class InMemoryCredentialStore: CredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var map: [String: String] = [:]

    public init(initial: [String: String] = [:]) {
        self.map = initial
    }

    public func hasPassword(for gatewayIP: String) -> Bool {
        let ip = gatewayIP.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.lock(); defer { lock.unlock() }
        return map[ip]?.isEmpty == false
    }

    public func readPassword(for gatewayIP: String) -> String? {
        let ip = gatewayIP.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.lock(); defer { lock.unlock() }
        return map[ip]
    }

    public func savePassword(_ password: String, for gatewayIP: String) throws {
        let ip = gatewayIP.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.lock(); defer { lock.unlock() }
        map[ip] = password
    }

    public func deletePassword(for gatewayIP: String) {
        let ip = gatewayIP.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.lock(); defer { lock.unlock() }
        map.removeValue(forKey: ip)
    }
}

// MARK: - Active Local Interface & Self-Lockout Inspector (`getifaddrs`)

public struct LocalNetworkIdentity: Equatable, Sendable {
    public var ipv4Addresses: Set<String>
    public var macAddressesLower: Set<String>

    public init(ipv4Addresses: Set<String> = [], macAddressesLower: Set<String> = []) {
        self.ipv4Addresses = ipv4Addresses
        self.macAddressesLower = macAddressesLower
    }
}

public enum LocalNetworkInspector {
    private static let ignoredPrefixes = ["lo", "utun", "bridge", "awdl", "llw", "ipsec", "ppp", "gif", "stf", "anpi"]

    public static func isPhysicalOrUsbLanInterface(_ name: String) -> Bool {
        let lower = name.lowercased()
        return !ignoredPrefixes.contains(where: { lower.hasPrefix($0) })
    }

    /// Reads active IPv4 addresses and active `AF_LINK` MAC addresses (including macOS Private Wi-Fi randomized MACs).
    public static func activeIdentity() -> LocalNetworkIdentity {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
            return LocalNetworkIdentity()
        }
        defer { freeifaddrs(firstAddr) }

        var activeIfNames = Set<String>()
        var ipv4s = Set<String>()
        var linkMacByIf: [String: String] = [:]

        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let ptr = cursor {
            let ifa = ptr.pointee
            cursor = ifa.ifa_next

            let flags = Int32(ifa.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            guard let nameC = ifa.ifa_name else { continue }
            let ifName = String(cString: nameC)
            guard isPhysicalOrUsbLanInterface(ifName) else { continue }
            guard let addr = ifa.ifa_addr else { continue }

            let family = Int32(addr.pointee.sa_family)
            if family == AF_INET, (flags & IFF_RUNNING) != 0 {
                var sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                if inet_ntop(AF_INET, &sin.sin_addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                    let ip = String(cString: buf)
                    if !ip.isEmpty && !ip.hasPrefix("169.254.") {
                        ipv4s.insert(ip)
                        activeIfNames.insert(ifName)
                    }
                }
            } else if family == AF_LINK {
                let sdl = addr.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { $0.pointee }
                let alen = Int(sdl.sdl_alen)
                let nlen = Int(sdl.sdl_nlen)
                if alen == 6 {
                    let rawPtr = UnsafeRawPointer(addr)
                    let dataOffset = MemoryLayout<sockaddr_dl>.offset(of: \sockaddr_dl.sdl_data) ?? 8
                    let macStart = dataOffset + nlen
                    var bytes: [UInt8] = []
                    bytes.reserveCapacity(6)
                    for i in 0..<6 {
                        bytes.append(rawPtr.load(fromByteOffset: macStart + i, as: UInt8.self))
                    }
                    if bytes.contains(where: { $0 != 0 }) {
                        let mac = bytes.map { String(format: "%02x", $0) }.joined(separator: ":")
                        linkMacByIf[ifName] = mac
                    }
                }
            }
        }

        var macs = Set<String>()
        if activeIfNames.isEmpty {
            for (_, m) in linkMacByIf { macs.insert(m) }
        } else {
            for name in activeIfNames {
                if let m = linkMacByIf[name] {
                    macs.insert(m)
                }
            }
        }
        return LocalNetworkIdentity(ipv4Addresses: ipv4s, macAddressesLower: macs)
    }

    /// Zero-packet discovery: returns deduplicated RFC1918 IPv4 `Router` gateways from active physical/USB interfaces (`SCDynamicStore`),
    /// excluding VPN (`utun`) and virtual bridge interfaces.
    public static func activeRouterIPs(dynamicStore: SCDynamicStore? = nil) -> [String] {
        let store = dynamicStore ?? SCDynamicStoreCreate(nil, "com.mifibar.oneshot" as CFString, nil, nil)
        guard let store = store,
              let keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/[^/]+/IPv4" as CFString) as? [String] else {
            return []
        }
        var seen = Set<String>()
        var result: [String] = []
        for key in keys.sorted() {
            guard let dict = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any] else { continue }
            let ifName = (dict["InterfaceName"] as? String) ?? ""
            if !ifName.isEmpty && !isPhysicalOrUsbLanInterface(ifName) {
                continue
            }
            if let router = (dict["Router"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               GatewayIPValidator.isValidRFC1918(router),
               !seen.contains(router) {
                seen.insert(router)
                result.append(router)
            }
        }
        return result
    }

    /// Zero-packet check: returns true if any non-`utun`/non-`bridge` interface has `Router == gatewayIP` in `SCDynamicStore`
    /// OR shares a direct IPv4 subnet with `gatewayIP` via `getifaddrs()`.
    public static func isGatewayOnActiveNetwork(
        gatewayIP: String,
        dynamicStore: SCDynamicStore? = nil,
        knownActiveRouters: [String]? = nil
    ) -> Bool {
        guard GatewayIPValidator.isValidRFC1918(gatewayIP) else { return false }

        // 1. Check per-service SCDynamicStore IPv4 Router (immune to `utun` global route override)
        let routers = knownActiveRouters ?? activeRouterIPs(dynamicStore: dynamicStore)
        if routers.contains(gatewayIP) {
            return true
        }

        // 2. Fallback: direct subnet check on active physical/USB interfaces via `getifaddrs()`
        var targetAddr = in_addr()
        guard gatewayIP.withCString({ inet_pton(AF_INET, $0, &targetAddr) }) == 1 else {
            return false
        }
        let targetU32 = UInt32(bigEndian: targetAddr.s_addr)

        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
            return false
        }
        defer { freeifaddrs(firstAddr) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let ptr = cursor {
            let ifa = ptr.pointee
            cursor = ifa.ifa_next
            let flags = Int32(ifa.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_RUNNING) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            guard let nameC = ifa.ifa_name else { continue }
            let ifName = String(cString: nameC)
            guard isPhysicalOrUsbLanInterface(ifName) else { continue }
            guard let addr = ifa.ifa_addr, Int32(addr.pointee.sa_family) == AF_INET,
                  let maskPtr = ifa.ifa_netmask, Int32(maskPtr.pointee.sa_family) == AF_INET else { continue }

            let sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            let smask = maskPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            let ipU32 = UInt32(bigEndian: sin.sin_addr.s_addr)
            let maskU32 = UInt32(bigEndian: smask.sin_addr.s_addr)
            // Ignore link-local 169.254.0.0/16 and overly broad masks (< /8)
            if (ipU32 & 0xFFFF_0000) == 0xA9FE_0000 || maskU32 < 0xFF00_0000 {
                continue
            }
            if (ipU32 & maskU32) == (targetU32 & maskU32) {
                return true
            }
        }
        return false
    }

    private static func preferredInterfaceIndices(forGatewayIP gatewayIP: String, targetU32: UInt32) -> Set<UInt16> {
        var indices = Set<UInt16>()
        if let store = SCDynamicStoreCreate(nil, "com.mifibar.arpif" as CFString, nil, nil),
           let keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/[^/]+/IPv4" as CFString) as? [String] {
            for key in keys.sorted() {
                guard let dict = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                      let router = (dict["Router"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      router == gatewayIP,
                      let ifName = (dict["InterfaceName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !ifName.isEmpty,
                      isPhysicalOrUsbLanInterface(ifName) else {
                    continue
                }
                let idx = if_nametoindex(ifName)
                if idx > 0 && idx <= UInt32(UInt16.max) {
                    indices.insert(UInt16(idx))
                }
            }
        }
        if !indices.isEmpty {
            return indices
        }

        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else {
            return indices
        }
        defer { freeifaddrs(ifaddrPtr) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            guard let namePtr = current.pointee.ifa_name else { continue }
            let name = String(cString: namePtr)
            guard isPhysicalOrUsbLanInterface(name),
                  let addr = current.pointee.ifa_addr,
                  let mask = current.pointee.ifa_netmask,
                  addr.pointee.sa_family == UInt8(AF_INET),
                  mask.pointee.sa_family == UInt8(AF_INET) else { continue }
            let ipU32 = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            let maskU32 = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            if (ipU32 & 0xFFFF_0000) == 0xA9FE_0000 || maskU32 < 0xFF00_0000 {
                continue
            }
            if (ipU32 & maskU32) == (targetU32 & maskU32) {
                let idx = if_nametoindex(name)
                if idx > 0 && idx <= UInt32(UInt16.max) {
                    indices.insert(UInt16(idx))
                }
            }
        }
        return indices
    }

    /// Zero-packet BSD kernel ARP cache lookup (`sysctl` `NET_RT_FLAGS` / `RTF_LLINFO`) for `gatewayIP`.
    /// Returns normalized lowercase hardware MAC (`"5c:ff:a9:73:05:15"`) to distinguish multiple physical MiFi units sharing `192.168.0.1`.
    public static func gatewayHardwareMac(forIPv4 gatewayIP: String) -> String? {
        let trimmedIP = gatewayIP.trimmingCharacters(in: .whitespacesAndNewlines)
        guard GatewayIPValidator.isValidRFC1918(trimmedIP) else { return nil }
        var targetAddr = in_addr()
        guard trimmedIP.withCString({ inet_pton(AF_INET, $0, &targetAddr) }) == 1 else {
            return nil
        }
        let targetBytes: [UInt8] = withUnsafeBytes(of: targetAddr.s_addr) { Array($0) }
        guard targetBytes.count == 4 else { return nil }
        let targetU32 = UInt32(bigEndian: targetAddr.s_addr)
        let preferredIfIndices = preferredInterfaceIndices(forGatewayIP: trimmedIP, targetU32: targetU32)

        // CTL_NET (4), PF_ROUTE (17), 0, AF_INET (2), NET_RT_FLAGS (2), RTF_LLINFO (0x400)
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, 2, 0x400]
        var needed: Int = 0
        guard sysctl(&mib, 6, nil, &needed, nil, 0) == 0, needed > 0, needed <= 4_194_304 else {
            return nil
        }
        var buf = [UInt8](repeating: 0, count: needed + 256)
        var actual = buf.count
        guard sysctl(&mib, 6, &buf, &actual, nil, 0) == 0, actual > 0 else {
            return nil
        }

        // `struct rt_msghdr` is 92 bytes on Darwin (arm64 & x86_64):
        // rtm_msglen @ 0 (u_short), rtm_index @ 4 (u_short), rtm_addrs @ 12 (int; RTA_DST=0x1, RTA_GATEWAY=0x2)
        let rtmHeaderLen = 92
        let rtaDstAndGatewayMask = 0x3
        var offset = 0
        var fallbackMac: String?
        while offset + rtmHeaderLen <= actual {
            let msglen = Int(buf[offset]) | (Int(buf[offset + 1]) << 8)
            if msglen < rtmHeaderLen || offset + msglen > actual {
                break
            }
            let entryEnd = offset + msglen
            let rtmIndex = UInt16(buf[offset + 4]) | (UInt16(buf[offset + 5]) << 8)
            let rtmAddrs = Int(buf[offset + 12])
                | (Int(buf[offset + 13]) << 8)
                | (Int(buf[offset + 14]) << 16)
                | (Int(buf[offset + 15]) << 24)
            let saOffset = offset + rtmHeaderLen
            if (rtmAddrs & rtaDstAndGatewayMask) == rtaDstAndGatewayMask,
               saOffset + 8 <= entryEnd {
                let sinLen = Int(buf[saOffset])
                let sinFamily = Int32(buf[saOffset + 1])
                if sinFamily == AF_INET,
                   sinLen >= 8,
                   saOffset + sinLen <= entryEnd,
                   buf[saOffset + 4] == targetBytes[0],
                   buf[saOffset + 5] == targetBytes[1],
                   buf[saOffset + 6] == targetBytes[2],
                   buf[saOffset + 7] == targetBytes[3] {
                    let alignedSinLen = (sinLen + 3) & ~3
                    let sdlOffset = saOffset + alignedSinLen
                    if sdlOffset + 8 <= entryEnd {
                        let sdlLen = Int(buf[sdlOffset])
                        let sdlFamily = Int32(buf[sdlOffset + 1])
                        let sdlIndex = UInt16(buf[sdlOffset + 2]) | (UInt16(buf[sdlOffset + 3]) << 8)
                        let nlen = Int(buf[sdlOffset + 5])
                        let alen = Int(buf[sdlOffset + 6])
                        let macStart = sdlOffset + 8 + nlen
                        if sdlFamily == AF_LINK,
                           alen == 6,
                           sdlLen >= 8 + nlen + 6,
                           sdlOffset + sdlLen <= entryEnd,
                           macStart + 6 <= entryEnd {
                            let macBytes = Array(buf[macStart..<(macStart + 6)])
                            if macBytes.contains(where: { $0 != 0 }) && !macBytes.allSatisfy({ $0 == 0xFF }) {
                                let rawMac = macBytes.map { String(format: "%02x", $0) }.joined(separator: ":")
                                if let norm = MacAddressHelper.normalize(rawMac) {
                                    let entryIfIndex = (rtmIndex != 0) ? rtmIndex : sdlIndex
                                    if !preferredIfIndices.isEmpty && preferredIfIndices.contains(entryIfIndex) {
                                        return norm.wireLower
                                    }
                                    if fallbackMac == nil {
                                        fallbackMac = norm.wireLower
                                    }
                                }
                            }
                        }
                    }
                }
            }
            offset += msglen
        }
        return fallbackMac
    }
}

// MARK: - Zero-Packet SCDynamicStore + Sleep/Wake Monitor

public final class GatewayRouteMonitor {
    private final class WeakMonitorBox {
        weak var monitor: GatewayRouteMonitor?
        init(_ monitor: GatewayRouteMonitor) {
            self.monitor = monitor
        }
    }

    private let queue = DispatchQueue(label: "com.mifibar.routemonitor", qos: .utility)
    private let storeLock = NSLock()
    /// Scheduled exclusively on `queue` for network change notifications (never accessed concurrently from other threads).
    private var dynamicStore: SCDynamicStore?
    /// Dedicated unscheduled `SCDynamicStore` for synchronous route queries, synchronized by `storeLock`.
    private var queryStore: SCDynamicStore?
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    public var onNetworkChange: (@Sendable () -> Void)?
    public var onWillSleep: (@Sendable () -> Void)?
    public var onSleepOrWake: (@Sendable () -> Void)?
    private let routerIPsOverride: (@Sendable () -> [String])?
    private let reachableOverride: (@Sendable (String) -> Bool)?
    private let gatewayMacOverride: (@Sendable (String) -> String?)?

    public init(
        routerIPsOverride: (@Sendable () -> [String])? = nil,
        reachableOverride: (@Sendable (String) -> Bool)? = nil,
        gatewayMacOverride: (@Sendable (String) -> String?)? = nil
    ) {
        self.routerIPsOverride = routerIPsOverride
        self.reachableOverride = reachableOverride
        self.gatewayMacOverride = gatewayMacOverride
    }

    private func withQueryStore<T>(_ body: (SCDynamicStore?) -> T) -> T {
        storeLock.lock()
        defer { storeLock.unlock() }
        if queryStore == nil {
            queryStore = SCDynamicStoreCreate(nil, "com.mifibar.routequery" as CFString, nil, nil)
        }
        return body(queryStore)
    }

    public func start() {
        storeLock.lock()
        if dynamicStore != nil {
            storeLock.unlock()
            return
        }
        storeLock.unlock()

        let box = WeakMonitorBox(self)
        let boxPtr = Unmanaged.passRetained(box).toOpaque()
        defer { Unmanaged<WeakMonitorBox>.fromOpaque(boxPtr).release() }

        var context = SCDynamicStoreContext(
            version: 0,
            info: boxPtr,
            retain: { ptr in
                _ = Unmanaged<WeakMonitorBox>.fromOpaque(ptr).retain()
                return ptr
            },
            release: { ptr in
                Unmanaged<WeakMonitorBox>.fromOpaque(ptr).release()
            },
            copyDescription: nil
        )

        let callback: SCDynamicStoreCallBack = { _, changedKeys, info in
            guard let info = info else { return }
            if let keys = changedKeys as? [String], !keys.isEmpty {
                let hasRelevantKey = keys.contains { key in
                    let prefix = "State:/Network/Interface/"
                    let suffix = "/Link"
                    if key.hasPrefix(prefix) && key.hasSuffix(suffix) {
                        let start = key.index(key.startIndex, offsetBy: prefix.count)
                        let end = key.index(key.endIndex, offsetBy: -suffix.count)
                        if start < end {
                            let ifName = String(key[start..<end])
                            return LocalNetworkInspector.isPhysicalOrUsbLanInterface(ifName)
                        }
                    }
                    return true
                }
                guard hasRelevantKey else { return }
            }
            let box = Unmanaged<WeakMonitorBox>.fromOpaque(info).takeUnretainedValue()
            box.monitor?.onNetworkChange?()
        }

        if let store = SCDynamicStoreCreate(nil, "com.mifibar.routemonitor" as CFString, callback, &context) {
            let patterns = [
                "State:/Network/Service/[^/]+/IPv4" as CFString,
                "State:/Network/Interface/[^/]+/Link" as CFString
            ] as CFArray
            SCDynamicStoreSetNotificationKeys(store, nil, patterns)
            SCDynamicStoreSetDispatchQueue(store, queue)
            storeLock.lock()
            self.dynamicStore = store
            storeLock.unlock()
        }

        let nc = NSWorkspace.shared.notificationCenter
        sleepObserver = nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            if let onWillSleep = self?.onWillSleep {
                onWillSleep()
            } else {
                self?.onSleepOrWake?()
            }
        }
        wakeObserver = nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.onSleepOrWake?()
        }
    }

    public func stop() {
        storeLock.lock()
        let store = dynamicStore
        dynamicStore = nil
        queryStore = nil
        storeLock.unlock()

        if let store {
            SCDynamicStoreSetDispatchQueue(store, nil)
        }
        let nc = NSWorkspace.shared.notificationCenter
        if let s = sleepObserver { nc.removeObserver(s); sleepObserver = nil }
        if let w = wakeObserver { nc.removeObserver(w); wakeObserver = nil }
    }

    public func checkReachable(gatewayIP: String, knownActiveRouters: [String]? = nil) -> Bool {
        if let reachableOverride {
            return reachableOverride(gatewayIP)
        }
        return withQueryStore { store in
            LocalNetworkInspector.isGatewayOnActiveNetwork(
                gatewayIP: gatewayIP,
                dynamicStore: store,
                knownActiveRouters: knownActiveRouters
            )
        }
    }

    public func activeRouterIPs() -> [String] {
        if let routerIPsOverride {
            return routerIPsOverride()
        }
        return withQueryStore { store in
            LocalNetworkInspector.activeRouterIPs(dynamicStore: store)
        }
    }

    public func lookupGatewayMac(gatewayIP: String) -> String? {
        if let gatewayMacOverride {
            return gatewayMacOverride(gatewayIP)
        }
        if routerIPsOverride != nil || reachableOverride != nil {
            return nil
        }
        return LocalNetworkInspector.gatewayHardwareMac(forIPv4: gatewayIP)
    }

    deinit {
        stop()
    }
}
