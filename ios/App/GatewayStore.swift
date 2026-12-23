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
    static func query(_ ip: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "MiFiBar.iPhone.gateway",
         kSecAttrAccount as String: ip]
    }

    static func read(_ ip: String) -> String? {
        var q = query(ip)
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ password: String, ip: String) throws {
        var q = query(ip)
        let fields: [String: Any] = [
            kSecValueData as String: Data(password.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(q as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            q.merge(fields) { _, new in new }
            status = SecItemAdd(q as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    static func remove(_ ip: String) throws {
        let status = SecItemDelete(query(ip) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}
