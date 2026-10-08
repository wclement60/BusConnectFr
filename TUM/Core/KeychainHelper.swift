import Foundation
import Security

// MARK: - Keychain Helper
//
// Lecture / écriture simple dans le Keychain système.
// Contrairement à UserDefaults, les données Keychain persistent
// après désinstallation de l'app sur le même device.
// Utilisé pour conserver un device_id stable à travers les réinstallations.

enum KeychainHelper {
    private static let service = Bundle.main.bundleIdentifier ?? "com.busconnect.app"

    static func string(for key: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass:       kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: key,
            kSecReturnData:  true,
            kSecMatchLimit:  kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func set(_ value: String, for key: String) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }
        let query: [CFString: Any] = [
            kSecClass:       kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: key
        ]
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData] = data
            return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }
}

// MARK: - Device ID persistant

extension KeychainHelper {
    private static let deviceIdentityLock = NSLock()

    enum DeviceIdentityError: LocalizedError {
        case keychain(OSStatus)
        case invalidData

        var errorDescription: String? {
            switch self {
            case .keychain(let status):
                return "Identifiant de l’appareil indisponible (Keychain \(status))."
            case .invalidData:
                return "Identifiant de l’appareil invalide dans le Keychain."
            }
        }
    }

    /// UUID stable sur cet appareil, sans migration vers un autre iPhone/iPad.
    /// En cas d’indisponibilité du Keychain, l’appelant doit réessayer l’inscription
    /// push : ne jamais envoyer un UUID provisoire qui ne serait pas sauvegardé.
    static func getPersistentDeviceId(
        copyMatching: (CFDictionary) -> (OSStatus, AnyObject?) = { query in
            var result: AnyObject?
            let status = SecItemCopyMatching(query, &result)
            return (status, result)
        },
        add: (CFDictionary) -> OSStatus = { SecItemAdd($0, nil) }
    ) throws -> String {
        deviceIdentityLock.lock()
        defer { deviceIdentityLock.unlock() }

        // L’ancienne clé utilisait la protection migrable par défaut. Son UUID
        // peut déjà exister sur plusieurs appareils restaurés depuis la même
        // sauvegarde : le recopier conserverait cette collision. Chaque appareil
        // crée donc une fois son identité v2, puis la conserve aux appels suivants.
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: "com.busconnect.persistent_device_id.v2",
            kSecAttrSynchronizable: false
        ]

        func readExistingId() throws -> String? {
            var readQuery = query
            readQuery[kSecReturnData] = true
            readQuery[kSecMatchLimit] = kSecMatchLimitOne
            let (status, result) = copyMatching(readQuery as CFDictionary)
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess else {
                throw DeviceIdentityError.keychain(status)
            }
            guard let data = result as? Data,
                  let value = String(data: data, encoding: .utf8),
                  UUID(uuidString: value) != nil else {
                throw DeviceIdentityError.invalidData
            }
            return value
        }

        if let existing = try readExistingId() { return existing }

        let newId = UUID().uuidString
        var addQuery = query
        addQuery[kSecValueData] = Data(newId.utf8)
        // Disponible en arrière-plan après le premier déverrouillage, et lié
        // au matériel : absent d’une sauvegarde restaurée sur un autre appareil.
        addQuery[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = add(addQuery as CFDictionary)
        if status == errSecSuccess { return newId }
        // Un autre processus peut avoir créé la clé entre la lecture et l’ajout.
        if status == errSecDuplicateItem, let existing = try readExistingId() {
            return existing
        }
        throw DeviceIdentityError.keychain(status)
    }
}
