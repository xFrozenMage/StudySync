import Foundation
import Security

/// Speichert die ILIAS-Zugangsdaten sicher im Apple Schlüsselbund
/// (nur dieses Gerät, nach dem ersten Entsperren lesbar – auch beim
/// Hintergrundstart über das Login-Item).
enum Schluesselbund {
    private static let service = "de.davidfeil.iliasdownloader"

    static func speichere(password: String, fuer benutzer: String) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: benutzer,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: Data(password.utf8),
        ]
        let status = SecItemCopyMatching(base as CFDictionary, nil)
        if status == errSecSuccess {
            let update: [String: Any] = [kSecValueData as String: Data(password.utf8)]
            return SecItemUpdate(base as CFDictionary, update as CFDictionary) == errSecSuccess
        }
        return SecItemAdd(base as CFDictionary, nil) == errSecSuccess
    }

    static func holePassword(fuer benutzer: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: benutzer,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func loesche(benutzer: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: benutzer,
        ]
        SecItemDelete(query as CFDictionary)
    }
}