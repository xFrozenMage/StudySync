import Foundation
import Security

/// Speichert Zugangsdaten sicher im Apple Schlüsselbund
/// (nur dieses Gerät, nach dem ersten Entsperren lesbar – auch beim
/// Hintergrundstart über das Login-Item).
///
/// Jede Quelle hat ihr eigenes Konto ("quellen.<quelle>"), damit wirklich jede
/// Quelle ihr eigenes Passwort hat. Die Konten sind unabhängig änderbar und
/// löschbar; ein "Entfernen" bei einer Quelle fasst die anderen nicht an.
enum Schluesselbund {
    private static let service = "de.studysync"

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

    @discardableResult
    static func loesche(benutzer: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: benutzer,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    // MARK: - Zugangsdaten je Quelle

    /// Keychain-Konto einer Quelle. Der Benutzername steckt mit im Konto, damit
    /// ein Passwortwechsel für einen anderen Account nicht versehentlich das
    /// falsche trifft.
    static func konto(fuer quelle: String, benutzer: String) -> String {
        "quellen.\(quelle).\(benutzer)"
    }

    /// Ist für diese Quelle ein Passwort hinterlegt? Fragt den Schlüsselbund ab,
    /// ohne das Passwort selbst zu laden.
    static func hatPasswort(fuer quelle: String, benutzer: String) -> Bool {
        holePasswort(fuer: quelle, benutzer: benutzer) != nil
    }

    static func holePasswort(fuer quelle: String, benutzer: String) -> String? {
        guard !benutzer.isEmpty else { return nil }
        return holePassword(fuer: konto(fuer: quelle, benutzer: benutzer))
    }

    @discardableResult
    static func speicherePasswort(_ passwort: String, quelle: String, benutzer: String) -> Bool {
        guard !benutzer.isEmpty else { return false }
        return speichere(password: passwort, fuer: konto(fuer: quelle, benutzer: benutzer))
    }

    static func loeschePasswort(quelle: String, benutzer: String) -> Bool {
        guard !benutzer.isEmpty else { return true }
        return loesche(benutzer: konto(fuer: quelle, benutzer: benutzer))
    }
}