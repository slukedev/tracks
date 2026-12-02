import Foundation
import Security

/// One generic password: a service and an account.
struct KeychainItem: Hashable, Sendable {
    let service: String
    let account: String
    /// The Mac's older file-based keychain, which earlier Mac builds used, rather than the
    /// data protection one. Only the data protection keychain honours "this device only".
    var isLegacyMacKeychain = false
}

enum KeychainAccessibility: Sendable, Equatable {
    /// Readable once the device has been unlocked after starting up, and restored with an
    /// encrypted backup onto another device.
    case afterFirstUnlock
    /// The same, but never moved to another device by a backup, Quick Start or Migration
    /// Assistant.
    case afterFirstUnlockThisDeviceOnly
}

enum KeychainRead: Equatable, Sendable {
    case found(Data)
    case missing
    /// Couldn't be read right now: before the first unlock, or in a build without keychain
    /// access. Not the same as missing, so nothing is minted or deleted because of it.
    case unavailable(OSStatus)
}

/// The keychain calls Tracks makes, so code that keeps secrets and identities can be tested
/// without touching the developer's own keychain.
protocol KeychainStoring: Sendable {
    func read(_ item: KeychainItem) -> KeychainRead
    /// Replaces the item's data and accessibility, adding the item if it's missing.
    func write(_ data: Data, to item: KeychainItem, accessibility: KeychainAccessibility) -> OSStatus
    @discardableResult
    func delete(_ item: KeychainItem) -> OSStatus
    /// Nil when the item is missing, can't be read now, or is in the legacy Mac keychain.
    func accessibility(of item: KeychainItem) -> KeychainAccessibility?
    /// Changes an existing item's accessibility and never adds one, so an item another process
    /// just deleted stays deleted.
    func changeAccessibility(of item: KeychainItem, to accessibility: KeychainAccessibility) -> OSStatus
}

struct SystemKeychain: KeychainStoring {
    func read(_ item: KeychainItem) -> KeychainRead {
        var query = Self.query(for: item)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { return .missing }
            return .found(data)
        case errSecItemNotFound:
            return .missing
        default:
            return .unavailable(status)
        }
    }

    func write(_ data: Data, to item: KeychainItem, accessibility: KeychainAccessibility) -> OSStatus {
        let query = Self.query(for: item)
        var attributes: [String: Any] = [kSecValueData as String: data]
        if !item.isLegacyMacKeychain {
            attributes[kSecAttrAccessible as String] = Self.value(for: accessibility)
        }
        let updated = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        guard updated == errSecItemNotFound else { return updated }
        let added = SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
        // Another process added it between the two calls.
        guard added == errSecDuplicateItem else { return added }
        return SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }

    @discardableResult
    func delete(_ item: KeychainItem) -> OSStatus {
        SecItemDelete(Self.query(for: item) as CFDictionary)
    }

    func accessibility(of item: KeychainItem) -> KeychainAccessibility? {
        guard !item.isLegacyMacKeychain else { return nil }
        var query = Self.query(for: item)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let attributes = result as? [String: Any],
              let value = attributes[kSecAttrAccessible as String] as? String
        else { return nil }
        return [KeychainAccessibility.afterFirstUnlock, .afterFirstUnlockThisDeviceOnly].first { Self.value(for: $0) as String == value }
    }

    func changeAccessibility(of item: KeychainItem, to accessibility: KeychainAccessibility) -> OSStatus {
        guard !item.isLegacyMacKeychain else { return errSecSuccess }
        let attributes = [kSecAttrAccessible as String: Self.value(for: accessibility)]
        return SecItemUpdate(Self.query(for: item) as CFDictionary, attributes as CFDictionary)
    }

    private static func query(for item: KeychainItem) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: item.service,
            kSecAttrAccount as String: item.account,
        ]
        if !item.isLegacyMacKeychain {
            query[kSecUseDataProtectionKeychain as String] = true
        }
        return query
    }

    private static func value(for accessibility: KeychainAccessibility) -> CFString {
        switch accessibility {
        case .afterFirstUnlock: kSecAttrAccessibleAfterFirstUnlock
        case .afterFirstUnlockThisDeviceOnly: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        }
    }
}
