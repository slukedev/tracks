import Security

func addDefault(data: Data) -> OSStatus {
    let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecValueData as String: data]
    // ruleid: keychain-add-without-accessibility
    return SecItemAdd(item as CFDictionary, nil)
}

func addMigrating(data: Data) -> OSStatus {
    // ruleid: keychain-accessibility-leaves-device
    let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
    return SecItemAdd(item as CFDictionary, nil)
}

func addWhenUnlocked(data: Data) -> OSStatus {
    var item: [String: Any] = [kSecClass as String: kSecClassGenericPassword]
    // ruleid: keychain-accessibility-leaves-device
    item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
    return SecItemAdd(item as CFDictionary, nil)
}

func addDeviceOnly(data: Data) -> OSStatus {
    // ok: keychain-accessibility-leaves-device
    let item: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
    // ok: keychain-add-without-accessibility
    return SecItemAdd(item as CFDictionary, nil)
}

func addDeviceOnlyLater(data: Data) -> OSStatus {
    var item: [CFString: Any] = [kSecClass: kSecClassGenericPassword]
    item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    // ok: keychain-add-without-accessibility
    return SecItemAdd(item as CFDictionary, nil)
}
