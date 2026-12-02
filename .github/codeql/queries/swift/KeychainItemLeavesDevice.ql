/**
 * @name Keychain item that can leave the device
 * @description Tracks keeps server keys and device identities in the keychain. An item without
 *              a `...ThisDeviceOnly` accessibility moves to another device with an encrypted
 *              backup, Quick Start or Migration Assistant, taking the secret with it. This
 *              flags accessibility values that allow that, and `SecItemAdd` calls whose
 *              function never sets an accessibility (the default, `WhenUnlocked`, migrates).
 * @kind problem
 * @problem.severity warning
 * @security-severity 4.0
 * @precision high
 * @id swift/tracks/keychain-item-leaves-device
 * @tags security
 *       external/cwe/cwe-312
 */

import swift

/** The accessibility constants that let an item be restored onto another device. */
predicate isMigratingAccessibility(string name) {
  name =
    [
      "kSecAttrAccessibleWhenUnlocked", "kSecAttrAccessibleAfterFirstUnlock",
      "kSecAttrAccessibleAlways"
    ]
}

/** A reference to the global named `name`. */
predicate refersTo(DeclRefExpr e, string name) { e.getDecl().(VarDecl).getName() = name }

from Expr e, string message
where
  exists(string name |
    refersTo(e, name) and
    isMigratingAccessibility(name) and
    message =
      "`" + name +
        "` lets this keychain item move to another device; use the ThisDeviceOnly variant."
  )
  or
  exists(CallExpr add |
    e = add and
    add.getStaticTarget().getName() = "SecItemAdd(_:_:)" and
    not exists(DeclRefExpr accessible |
      refersTo(accessible, "kSecAttrAccessible") and
      accessible.getEnclosingFunction() = add.getEnclosingFunction()
    ) and
    message =
      "This keychain item gets the default accessibility, which moves to another device; set kSecAttrAccessible to a ThisDeviceOnly value."
  )
select e, message
