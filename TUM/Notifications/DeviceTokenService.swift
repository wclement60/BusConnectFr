import Foundation
import UIKit
import UserNotifications

// MARK: - Device Token Service
//
// Gère l'enregistrement APNs et la persistance du device token dans Supabase.
// Le token est stocké dans la table `device_tokens` (network_id, user_id).
// Quand l'utilisateur se déconnecte, le token est supprimé pour ne plus recevoir
// de notifications.
//
// SQL à exécuter dans Supabase :
// -----------------------------------------------------------
// CREATE TABLE device_tokens (
//   id          uuid DEFAULT gen_random_uuid() PRIMARY KEY,
//   user_id     uuid NOT NULL,
//   token       text NOT NULL,
//   platform    text NOT NULL DEFAULT 'ios',
//   created_at  timestamptz DEFAULT now(),
//   updated_at  timestamptz DEFAULT now(),
//   UNIQUE (user_id, token)
// );
// ALTER TABLE device_tokens ENABLE ROW LEVEL SECURITY;
// CREATE POLICY "Users manage own tokens"
//   ON device_tokens FOR ALL
//   USING (auth.uid() = user_id)
//   WITH CHECK (auth.uid() = user_id);
// -----------------------------------------------------------

@MainActor
final class DeviceTokenService {
    static let shared = DeviceTokenService()
    private init() {}

    private let tokenKey = "apns_device_token"
    private var liveToken: String?
    private var uploadTask: Task<Void, Never>?
    private var submittedTokensByUser: [String: Set<String>] = [:]

    // MARK: - Registration

    /// À appeler au lancement après que l'utilisateur a accordé la permission.
    func registerForRemoteNotifications() {
        UIApplication.shared.registerForRemoteNotifications()
    }

    /// Appelé par AppDelegate quand Apple fournit le token.
    func didRegisterToken(_ tokenData: Data) {
        let token = tokenData.map { String(format: "%02.2hhx", $0) }.joined()
        // Apple ne garantit pas une longueur fixe pour les tokens APNs.
        guard !tokenData.isEmpty else { return }
        liveToken = token
        UserDefaults.standard.set(token, forKey: tokenKey)
        enqueueUpload(token)
    }

    func didFailToRegister(error: Error) {
        print("❌ APNs registration failed: \(error.localizedDescription)")
    }

    // MARK: - Upload / Delete

    /// Envoie le token à Supabase, lié à l'utilisateur connecté.
    /// Si permission OK mais pas de token local : force un ré-enregistrement APNs.
    func uploadCurrentToken() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        let authorized =
            settings.authorizationStatus == .authorized
            || settings.authorizationStatus == .provisional
            || settings.authorizationStatus == .ephemeral

        guard authorized else { return }

        // Toujours re-register : Apple peut rotater le token (sandbox ↔ prod, réinstall…).
        registerForRemoteNotifications()

        // Ne jamais réenvoyer le cache disque : après restauration d'une sauvegarde,
        // il peut appartenir à l'ancien appareil. Le callback APNs fournit le bon token.
        if let token = liveToken {
            enqueueUpload(token)
            await uploadTask?.value
        }
    }

    /// Attend les uploads déjà partis pour ne pas laisser un token réapparaître
    /// après la déconnexion. Ne supprime jamais le token restauré d'un autre appareil.
    func deleteCurrentToken(userId: String, afterSignOut: Bool = false) async {
        guard let token = liveToken else { return }
        let previous = uploadTask
        let task = Task {
            if let previous { await previous.value }
            if afterSignOut, AuthStore.shared.currentUser != nil { return }
            let tokens = (submittedTokensByUser[userId] ?? []).union([token])
            do {
                for tokenToDelete in tokens {
                    try await SupabaseService.shared.deleteDeviceToken(userId: userId, token: tokenToDelete)
                }
                submittedTokensByUser.removeValue(forKey: userId)
                print("🗑️ Device token supprimé de Supabase")
            } catch {
                print("⚠️ Impossible de supprimer le device token : \(error.localizedDescription)")
            }
        }
        uploadTask = task
        await task.value
    }

    // MARK: - Private

    private func enqueueUpload(_ token: String) {
        guard let userId = AuthStore.shared.currentUser?.id else { return }
        let previous = uploadTask
        uploadTask = Task {
            // Un ancien upload ne doit pas finir après celui du token renouvelé.
            if let previous { await previous.value }
            for attempt in 0..<3 {
                guard liveToken == token, AuthStore.shared.currentUser?.id == userId else { return }
                do {
                    submittedTokensByUser[userId, default: []].insert(token)
                    try await SupabaseService.shared.upsertDeviceToken(userId: userId, token: token)
                    print("✅ Device token enregistré pour push notifications")
                    return
                } catch {
                    print("⚠️ Erreur upload device token (essai \(attempt + 1)/3) : \(error.localizedDescription)")
                    if attempt < 2 {
                        try? await Task.sleep(nanoseconds: UInt64(attempt + 1) * 1_000_000_000)
                    }
                }
            }
        }
    }
}
