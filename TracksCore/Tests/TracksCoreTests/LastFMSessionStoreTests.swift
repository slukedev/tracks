import Testing
import Foundation
import Security
@testable import TracksCore

/// Keeping the Last.fm session: a Keychain that refuses a write mustn't sign the person out
/// or leave Settings saying Connected with no key behind it.
@Suite("Last.fm session store")
struct LastFMSessionStoreTests {
    let keychain = FakeKeychain()
    private let scratch = ScratchDefaults()

    var vault: LastFMSessionStore.Vault {
        LastFMSessionStore.Vault(keychain: keychain, defaults: scratch.defaults)
    }

    let first = LastFMSession(username: "listener", sessionKey: "first-key")

    @Test("a saved session is read back")
    func roundTrip() {
        #expect(vault.save(first))
        #expect(vault.current == first)
    }

    /// The key used to be deleted before the new one was added, so a refused add (locked,
    /// or a build without an access group) signed the person out of the account they had.
    @Test("a refused save keeps the account that was connected", arguments: [errSecInteractionNotAllowed, errSecMissingEntitlement, errSecNotAvailable])
    func refusedSaveKeepsThePreviousSession(status: OSStatus) {
        #expect(vault.save(first))
        keychain.refusesWrites = status

        #expect(!vault.save(LastFMSession(username: "listener", sessionKey: "second-key")))
        #expect(!vault.save(LastFMSession(username: "someone-else", sessionKey: "other-key")))

        #expect(vault.current == first)
    }

    @Test("a refused first save leaves nothing connected")
    func refusedFirstSave() {
        keychain.refusesWrites = errSecInteractionNotAllowed
        #expect(!vault.save(first))
        #expect(vault.current == nil)
        #expect(scratch.defaults.string(forKey: LastFMSessionStore.usernameKey) == nil)
    }

    @Test("reconnecting the same account replaces its key")
    func reconnectReplacesKey() {
        #expect(vault.save(first))
        let renewed = LastFMSession(username: "listener", sessionKey: "renewed-key")
        #expect(vault.save(renewed))
        #expect(vault.current == renewed)
        #expect(keychain.items.count == 1)
    }

    /// A key left behind for the old account also stopped the reinstall recovery, which only
    /// restores an account when exactly one key is there.
    @Test("connecting another account forgets the old one's key")
    func switchingAccountsForgetsTheOldKey() {
        #expect(vault.save(first))
        let other = LastFMSession(username: "someone-else", sessionKey: "other-key")
        #expect(vault.save(other))
        #expect(vault.current == other)
        #expect(keychain.items.keys.map(\.account) == ["someone-else"])
    }

    @Test("a Keychain that can't be read yet shows no session and deletes nothing")
    func lockedKeychain() {
        #expect(vault.save(first))
        keychain.refusesReads = errSecInteractionNotAllowed
        #expect(vault.current == nil)
        keychain.refusesReads = nil
        #expect(vault.current == first)
    }

    @Test("the key is kept for this device only, and one an earlier build saved is moved across in place")
    func thisDeviceOnly() throws {
        #expect(vault.save(first))
        #expect(keychain.items.values.map(\.accessibility) == [.afterFirstUnlockThisDeviceOnly])

        // What an earlier build left, or a downgrade saved again: a key a backup could carry
        // to another device.
        let item = LastFMSessionStore.Vault.item(for: "listener")
        #expect(keychain.write(Data("old-key".utf8), to: item, accessibility: .afterFirstUnlock) == errSecSuccess)

        keychain.refusesWrites = errSecInteractionNotAllowed
        #expect(vault.current?.sessionKey == "old-key")
        #expect(keychain.items[item]?.accessibility == .afterFirstUnlock)

        keychain.refusesWrites = nil
        #expect(vault.current?.sessionKey == "old-key")
        let moved = try #require(keychain.items[item])
        #expect(moved.accessibility == .afterFirstUnlockThisDeviceOnly)
        #expect(moved.data == Data("old-key".utf8))
        #expect(keychain.items.count == 1)
        #expect(keychain.adds == 1)
    }

    @Test("signing out in another process while the key is moved across leaves it signed out")
    func migrationNeverRecreatesADeletedKey() {
        let item = LastFMSessionStore.Vault.item(for: "listener")
        #expect(keychain.write(Data("old-key".utf8), to: item, accessibility: .afterFirstUnlock) == errSecSuccess)
        scratch.defaults.set("listener", forKey: LastFMSessionStore.usernameKey)
        // The widget or the Mac watchdog signs out between this read and the move.
        keychain.afterRead = { [keychain] in keychain.delete(item) }

        _ = vault.current
        #expect(keychain.items.isEmpty)
    }

    @Test("signing out removes the key and the username")
    func clear() {
        #expect(vault.save(first))
        vault.clear()
        #expect(vault.current == nil)
        #expect(keychain.items.isEmpty)
    }
}

/// An in-memory Keychain that can be made to refuse reads or writes.
final class FakeKeychain: KeychainStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var _items: [KeychainItem: (data: Data, accessibility: KeychainAccessibility)] = [:]
    private var _refusesWrites: OSStatus?
    private var _refusesReads: OSStatus?
    private var _adds = 0
    private var _afterRead: (@Sendable () -> Void)?

    var items: [KeychainItem: (data: Data, accessibility: KeychainAccessibility)] { lock.withLock { _items } }
    var refusesWrites: OSStatus? {
        get { lock.withLock { _refusesWrites } }
        set { lock.withLock { _refusesWrites = newValue } }
    }
    /// How many writes added an item rather than replacing one.
    var adds: Int { lock.withLock { _adds } }
    /// Runs once, after the next read, as another process would between two calls.
    var afterRead: (@Sendable () -> Void)? {
        get { lock.withLock { _afterRead } }
        set { lock.withLock { _afterRead = newValue } }
    }
    var refusesReads: OSStatus? {
        get { lock.withLock { _refusesReads } }
        set { lock.withLock { _refusesReads = newValue } }
    }

    func read(_ item: KeychainItem) -> KeychainRead {
        let (read, after) = lock.withLock { () -> (KeychainRead, (@Sendable () -> Void)?) in
            defer { _afterRead = nil }
            if let status = _refusesReads { return (.unavailable(status), _afterRead) }
            return (_items[item].map { .found($0.data) } ?? .missing, _afterRead)
        }
        after?()
        return read
    }

    func write(_ data: Data, to item: KeychainItem, accessibility: KeychainAccessibility) -> OSStatus {
        lock.withLock {
            if let status = _refusesWrites { return status }
            if _items[item] == nil { _adds += 1 }
            _items[item] = (data, accessibility)
            return errSecSuccess
        }
    }

    @discardableResult
    func delete(_ item: KeychainItem) -> OSStatus {
        lock.withLock { _items.removeValue(forKey: item) == nil ? errSecItemNotFound : errSecSuccess }
    }

    func accessibility(of item: KeychainItem) -> KeychainAccessibility? {
        lock.withLock { _refusesReads == nil ? _items[item]?.accessibility : nil }
    }

    func changeAccessibility(of item: KeychainItem, to accessibility: KeychainAccessibility) -> OSStatus {
        lock.withLock {
            if let status = _refusesWrites { return status }
            guard let existing = _items[item] else { return errSecItemNotFound }
            _items[item] = (existing.data, accessibility)
            return errSecSuccess
        }
    }
}
