import Foundation
import UIKit

// MARK: - Compte mémorisé (style Facebook — reconnecter avec mot de passe ou Face ID)

struct RememberedAccount: Codable, Equatable {
    let email: String
    let displayName: String
    let initials: String
}

enum RememberedAccountStore {
    private static let accountKey = "com.busconnect.remembered_account"
    private static let avatarFilename = "remembered_avatar.jpg"

    static var account: RememberedAccount? {
        guard let data = UserDefaults.standard.data(forKey: accountKey),
              let decoded = try? JSONDecoder().decode(RememberedAccount.self, from: data)
        else { return nil }
        return decoded
    }

    static var hasAccount: Bool { account != nil }

    static var avatarImage: UIImage? {
        guard let url = avatarFileURL,
              FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url)
        else { return nil }
        return UIImage(data: data)
    }

    static func save(profile: UserProfile, avatar: UIImage? = nil) {
        save(
            email: profile.email,
            displayName: profile.displayName,
            initials: profile.initials,
            avatar: avatar
        )
    }

    static func save(email: String, displayName: String, initials: String, avatar: UIImage? = nil) {
        let remembered = RememberedAccount(
            email: email.trimmingCharacters(in: .whitespacesAndNewlines),
            displayName: displayName,
            initials: initials
        )
        guard let data = try? JSONEncoder().encode(remembered) else { return }
        UserDefaults.standard.set(data, forKey: accountKey)
        BiometricAuthService.saveLastLoginEmail(remembered.email)
        persistAvatar(avatar)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: accountKey)
        if let url = avatarFileURL {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private static var avatarFileURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(avatarFilename)
    }

    private static func persistAvatar(_ image: UIImage?) {
        guard let url = avatarFileURL else { return }
        if let image, let data = image.jpegData(compressionQuality: 0.82) {
            try? data.write(to: url, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
