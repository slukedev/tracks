// Stubs standing in for Security, which the test extractor can't import.
typealias OSStatus = Int32
typealias CFString = String
typealias CFDictionary = [String: Any]
let kSecClass: CFString = "class"
let kSecValueData: CFString = "v_Data"
let kSecAttrAccessible: CFString = "pdmn"
let kSecAttrAccessibleWhenUnlocked: CFString = "ak"
let kSecAttrAccessibleAfterFirstUnlock: CFString = "ck"
let kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly: CFString = "cku"
let kSecAttrAccessibleWhenUnlockedThisDeviceOnly: CFString = "aku"
func SecItemAdd(_ attributes: CFDictionary, _ result: UnsafeMutablePointer<AnyObject?>?) -> OSStatus { 0 }

func addDefault() -> OSStatus {
    let item: [String: Any] = [kSecClass: "genp", kSecValueData: [UInt8]()]
    return SecItemAdd(item, nil) // flagged: no accessibility
}

func addMigrating() -> OSStatus {
    let item: [String: Any] = [kSecClass: "genp", kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock] // flagged
    return SecItemAdd(item, nil)
}

func addWhenUnlocked() -> OSStatus {
    var item: [String: Any] = [kSecClass: "genp"]
    item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlocked // flagged
    return SecItemAdd(item, nil)
}

func addDeviceOnly() -> OSStatus {
    let item: [String: Any] = [kSecClass: "genp", kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
    return SecItemAdd(item, nil)
}

func addDeviceOnlyLater() -> OSStatus {
    var item: [String: Any] = [kSecClass: "genp"]
    item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    return SecItemAdd(item, nil)
}
