import CryptoKit
import Foundation
import Security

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
public struct LocalNetworkIdentity: Equatable, Sendable {
    public var ipv4Addresses: Set<String>
    public var macAddressesLower: Set<String>

    public init(ipv4Addresses: Set<String> = [], macAddressesLower: Set<String> = []) {
        self.ipv4Addresses = ipv4Addresses
        self.macAddressesLower = macAddressesLower
    }
}

// RouterClient's default initializer refers to the desktop type name.
// Only explicitly unlocked credentials are available to a foreground session.
public typealias ClassicKeychainStore = InMemoryCredentialStore

enum Vault {
    private static let missingEntitlementStatus: OSStatus = -34018

    static func query(_ ip: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "MiFiBar.iPhone.gateway",
         kSecAttrAccount as String: ip]
    }

    static func read(_ ip: String) -> String? {
        let host = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return nil }
        var q = query(host)
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, let pwd = String(data: data, encoding: .utf8), !pwd.isEmpty {
            return pwd
        }
        return readFallback(host)
    }

    static func save(_ password: String, ip: String) throws {
        let host = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return }
        var q = query(host)
        let fields: [String: Any] = [
            kSecValueData as String: Data(password.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(q as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            q.merge(fields) { _, new in new }
            status = SecItemAdd(q as CFDictionary, nil)
        }
        if status == errSecSuccess {
            removeFallback(host)
            #if os(iOS)
            SharedCredentialVault.save(password, ip: host)
            #endif
            return
        }
        if status == missingEntitlementStatus {
            try saveFallback(password, ip: host)
            #if os(iOS)
            SharedCredentialVault.save(password, ip: host)
            #endif
            return
        }
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }

    static func remove(_ ip: String) throws {
        let host = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return }
        removeFallback(host)
        #if os(iOS)
        SharedCredentialVault.remove(host)
        #endif
        let status = SecItemDelete(query(host) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound || status == missingEntitlementStatus else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    // MARK: - Sandbox Encrypted Fallback (used only when Keychain entitlement -34018 is unavailable)

    private static func fallbackDirectory() throws -> URL {
        let fm = FileManager.default
        let base = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        var dir = base.appendingPathComponent("MiFiBarVault", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir
    }

    private static func fallbackKey(in dir: URL, create: Bool) -> SymmetricKey? {
        let keyURL = dir.appendingPathComponent(".vault.key")
        if let raw = try? Data(contentsOf: keyURL), raw.count == 32 {
            return SymmetricKey(data: raw)
        }
        guard create else { return nil }
        let key = SymmetricKey(size: .bits256)
        let data = key.withUnsafeBytes { Data($0) }
        #if os(iOS)
        let writeOpts: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        let writeOpts: Data.WritingOptions = [.atomic]
        #endif
        try? data.write(to: keyURL, options: writeOpts)
        return key
    }

    private static func fallbackFile(for ip: String, in dir: URL) -> URL {
        let digest = SHA256.hash(data: Data(ip.utf8)).map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent("\(digest).bin")
    }

    private static func saveFallback(_ password: String, ip: String) throws {
        let dir = try fallbackDirectory()
        guard let key = fallbackKey(in: dir, create: true) else {
            throw NSError(domain: "MiFiBarVault", code: 1)
        }
        let sealed = try AES.GCM.seal(Data(password.utf8), using: key)
        guard let combined = sealed.combined else {
            throw NSError(domain: "MiFiBarVault", code: 2)
        }
        let url = fallbackFile(for: ip, in: dir)
        #if os(iOS)
        let writeOpts: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        let writeOpts: Data.WritingOptions = [.atomic]
        #endif
        try combined.write(to: url, options: writeOpts)
    }

    private static func readFallback(_ ip: String) -> String? {
        guard let dir = try? fallbackDirectory(),
              let key = fallbackKey(in: dir, create: false) else { return nil }
        let url = fallbackFile(for: ip, in: dir)
        guard let data = try? Data(contentsOf: url),
              let box = try? AES.GCM.SealedBox(combined: data),
              let plain = try? AES.GCM.open(box, using: key),
              let pwd = String(data: plain, encoding: .utf8),
              !pwd.isEmpty else { return nil }
        return pwd
    }

    private static func removeFallback(_ ip: String) {
        guard let dir = try? fallbackDirectory() else { return }
        let url = fallbackFile(for: ip, in: dir)
        try? FileManager.default.removeItem(at: url)
    }
}
