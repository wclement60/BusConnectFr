import Foundation
import LocalAuthentication
import Security

// MARK: - Biometric Auth (Face ID / Touch ID)

enum BiometricAuthService {
    private static let service = Bundle.main.bundleIdentifier ?? "com.busconnect.app"
    private static let loginKey = "com.busconnect.biometric.login"
    private static let lastEmailKey = "com.busconnect.biometric.last_email"
    private static let enrolledAdminUserIdsKey = "com.busconnect.biometric.admin_user_ids"

    struct LoginCredentials: Codable {
        let email: String
        let password: String
    }

    static var isAvailable: Bool {
        var error: NSError?
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    }

    static var biometryLabel: String {
        switch LAContext().biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        default: return "Biométrie"
        }
    }

    static var biometrySymbol: String {
        switch LAContext().biometryType {
        case .faceID: return "faceid"
        case .touchID: return "touchid"
        default: return "lock.fill"
        }
    }

    static var hasSavedLoginCredentials: Bool {
        hasBiometricItem(for: loginKey)
    }

    static var lastLoginEmail: String? {
        UserDefaults.standard.string(forKey: lastEmailKey)
    }

    static func saveLastLoginEmail(_ email: String) {
        UserDefaults.standard.set(email, forKey: lastEmailKey)
    }

    @discardableResult
    static func saveLoginCredentials(email: String, password: String) -> Bool {
        guard isAvailable,
              let data = try? JSONEncoder().encode(LoginCredentials(email: email, password: password))
        else { return false }

        UserDefaults.standard.set(email, forKey: lastEmailKey)
        return setBiometricProtected(data, for: loginKey)
    }

    static func loadLoginCredentials(reason: String) async -> LoginCredentials? {
        guard isAvailable,
              let data = await readBiometricProtected(for: loginKey, reason: reason),
              let credentials = try? JSONDecoder().decode(LoginCredentials.self, from: data)
        else { return nil }
        return credentials
    }

    static func clearLoginCredentials() {
        deleteBiometricItem(for: loginKey)
        UserDefaults.standard.removeObject(forKey: lastEmailKey)
    }

    // MARK: Admin PIN unlock

    private static func adminKey(userId: String) -> String {
        "com.busconnect.biometric.admin.\(userId)"
    }

    static func hasAdminBiometricUnlock(userId: String) -> Bool {
        enrolledAdminUserIds.contains(userId) || hasBiometricItem(for: adminKey(userId: userId))
    }

    @discardableResult
    static func enableAdminBiometricUnlock(userId: String) -> Bool {
        guard isAvailable else { return false }
        let token = UUID().uuidString.data(using: .utf8) ?? Data()
        guard setBiometricProtected(token, for: adminKey(userId: userId)) else { return false }
        markAdminEnrolled(userId: userId)
        return true
    }

    static func tryAdminBiometricUnlock(userId: String) async -> Bool {
        guard isAvailable, hasAdminBiometricUnlock(userId: userId) else { return false }
        let reason = "Déverrouiller l'accès administration"
        return await readBiometricProtected(for: adminKey(userId: userId), reason: reason) != nil
    }

    static func clearAdminBiometricUnlock(userId: String) {
        deleteBiometricItem(for: adminKey(userId: userId))
        var ids = Set(enrolledAdminUserIds)
        ids.remove(userId)
        UserDefaults.standard.set(Array(ids), forKey: enrolledAdminUserIdsKey)
    }

    static func clearAllBiometricData() {
        clearLoginCredentials()
        for userId in enrolledAdminUserIds {
            deleteBiometricItem(for: adminKey(userId: userId))
        }
        UserDefaults.standard.removeObject(forKey: enrolledAdminUserIdsKey)
    }

    // MARK: Keychain (biometric-protected)

    private static var enrolledAdminUserIds: [String] {
        UserDefaults.standard.stringArray(forKey: enrolledAdminUserIdsKey) ?? []
    }

    private static func markAdminEnrolled(userId: String) {
        var ids = Set(enrolledAdminUserIds)
        ids.insert(userId)
        UserDefaults.standard.set(Array(ids), forKey: enrolledAdminUserIdsKey)
    }

    private static func accessControl() -> SecAccessControl? {
        SecAccessControlCreateWithFlags(
            kCFAllocatorDefault,
            kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
            .biometryCurrentSet,
            nil
        )
    }

    private static func hasBiometricItem(for key: String) -> Bool {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: key,
            kSecReturnData: false,
            kSecMatchLimit: kSecMatchLimitOne,
            kSecUseAuthenticationUI: kSecUseAuthenticationUIFail
        ]
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        // errSecInteractionNotAllowed = l'entrée existe mais nécessite Face ID.
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    @discardableResult
    private static func setBiometricProtected(_ data: Data, for key: String) -> Bool {
        guard let access = accessControl() else { return false }

        deleteBiometricItem(for: key)

        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: key,
            kSecValueData: data,
            kSecAttrAccessControl: access
        ]
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    private static func readBiometricProtected(for key: String, reason: String) async -> Data? {
        await MainActor.run {
            let context = LAContext()
            context.localizedReason = reason

            let query: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: service,
                kSecAttrAccount: key,
                kSecReturnData: true,
                kSecMatchLimit: kSecMatchLimitOne,
                kSecUseAuthenticationContext: context
            ]

            var result: AnyObject?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecSuccess, let data = result as? Data {
                return data
            }
            return nil
        }
    }

    private static func deleteBiometricItem(for key: String) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: key
        ]
        SecItemDelete(query as CFDictionary)
    }
}
