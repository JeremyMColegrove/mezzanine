import Foundation
import Security

/// Small secret key-value storage. The app uses the Keychain; tests and previews use memory.
public protocol SecureStore: Sendable {
    func string(for key: String) throws -> String?
    /// Passing nil deletes the value.
    func set(_ value: String?, for key: String) throws
}

public struct SecureStoreError: Error, Equatable {
    public let status: OSStatus
}

/// Generic-password Keychain items under one service name.
public struct KeychainStore: SecureStore {
    let service: String

    public init(service: String = "app.mezzanine") {
        self.service = service
    }

    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }

    public func string(for key: String) throws -> String? {
        var query = query(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            return (result as? Data).flatMap { String(data: $0, encoding: .utf8) }
        case errSecItemNotFound:
            return nil
        default:
            throw SecureStoreError(status: status)
        }
    }

    /// Updates in place, so a crash can never leave the value deleted but not yet re-added.
    public func set(_ value: String?, for key: String) throws {
        guard let value else {
            let status = SecItemDelete(query(key) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw SecureStoreError(status: status) }
            return
        }
        let data = Data(value.utf8)
        let updateStatus = SecItemUpdate(query(key) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else { throw SecureStoreError(status: updateStatus) }
        var attributes = query(key)
        attributes[kSecValueData as String] = data
        // Readable after the first unlock so background refresh and Top Shelf can use it.
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw SecureStoreError(status: status) }
    }
}

/// For tests and SwiftUI previews.
public final class InMemorySecureStore: SecureStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String]

    public init(_ values: [String: String] = [:]) {
        self.values = values
    }

    public func string(for key: String) throws -> String? {
        lock.withLock { values[key] }
    }

    public func set(_ value: String?, for key: String) throws {
        lock.withLock { values[key] = value }
    }
}
