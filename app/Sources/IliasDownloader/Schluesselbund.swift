import Foundation
import Security

/// Speichert die ILIAS-Zugangsdaten sicher im Apple Schlüsselbund
/// (nur dieses Gerät, nach dem ersten Entsperren lesbar – auch beim
/// Hintergrundstart über das Login-Item).
enum Schluesselbund {
    private static let service = "de.iliasdownloader"

    static func speichere(password: String, fuer benutzer: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: benutzer,
        ]
        let attributesToUpdate: [String: Any] = [
            kSecValueData as String: Data(password.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, attributesToUpdate as CFDictionary)
        if status == errSecItemNotFound {
            var neu = query
            for (k, v) in attributesToUpdate { neu[k] = v }
            return SecItemAdd(neu as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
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