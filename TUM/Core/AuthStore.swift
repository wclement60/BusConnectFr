import Foundation
import Combine
import UIKit

@MainActor
final class AuthStore: ObservableObject {
    static let shared = AuthStore()

    private init() {
        let hasSessionToken = UserDefaults.standard.string(forKey: "auth_access_token") != nil
            || UserDefaults.standard.string(forKey: "auth_refresh_token") != nil

        if let savedId = UserDefaults.standard.string(forKey: "auth_user_id"), hasSessionToken {
            isAuthenticated = true
            currentUser = AuthUser(id: savedId, email: UserDefaults.standard.string(forKey: "auth_email"))
            restoreRememberedAvatarIfMatching()
            // CONNECT+ sera synchronisé par ConnectPlusStore (évite une init circulaire).
            WidgetAccessGate.sync(isAuthenticated: true, hasConnectPlus: false)
            Task {
                await SupabaseService.shared.refreshSessionAfterReconnect()
                await loadProfile(userId: savedId)
                await NotificationPreferencesStore.shared.syncFromServer(userId: savedId)
                await syncDarkModeFromServer(userId: savedId)
                await FavoritesStore.shared.syncFromServer()
                await SupabaseService.shared.syncNetworkFavoritesFromLineFavorites(userId: savedId)
            }
        } else if UserDefaults.standard.string(forKey: "auth_user_id") != nil {
            // Evite un faux etat "connecte" si les tokens de session ne sont plus presents.
            UserDefaults.standard.removeObject(forKey: "auth_user_id")
            UserDefaults.standard.removeObject(forKey: "auth_email")
            WidgetAccessGate.sync(isAuthenticated: false, hasConnectPlus: false)
        } else {
            WidgetAccessGate.sync(isAuthenticated: false, hasConnectPlus: false)
        }
    }

    @Published var isAuthenticated: Bool = false
    @Published var currentUser: AuthUser? = nil
    @Published var profile: UserProfile? = nil
    @Published var isLoading = false
    @Published var error: String? = nil
    /// Avatar pré-téléchargé → disponible instantanément dans la vue sans AsyncImage
    @Published var cachedAvatar: UIImage? = nil
    /// Passe à true quand la session expire silencieusement (sans déconnexion manuelle).
    @Published var sessionWasInvalidated: Bool = false
    /// Préférence mode sombre récupérée depuis Supabase (nil = pas encore chargée)
    @Published var serverDarkMode: Bool? = nil

    /// Incrémenté à chaque connexion/déconnexion pour ignorer les signOut réseau obsolètes.
    private var sessionGeneration = 0

    func signIn(email: String, password: String) async {
        sessionGeneration += 1
        isLoading = true
        error = nil
        do {
            let user = try await SupabaseService.shared.signIn(email: email, password: password)
            currentUser = user
            UserDefaults.standard.set(user.id, forKey: "auth_user_id")
            UserDefaults.standard.set(user.email, forKey: "auth_email")
            isAuthenticated = true
            WidgetAccessGate.sync(
                isAuthenticated: true,
                hasConnectPlus: ConnectPlusStore.shared.hasConnectPlusAccess
            )
            restoreRememberedAvatarIfMatching()
            await loadProfile(userId: user.id)
            if RememberedAccountStore.account == nil, let userEmail = user.email {
                let name = userEmail.components(separatedBy: "@").first ?? userEmail
                RememberedAccountStore.save(
                    email: userEmail,
                    displayName: name,
                    initials: String(name.prefix(2)).uppercased(),
                    avatar: nil
                )
            }
            await NotificationPreferencesStore.shared.syncFromServer(userId: user.id)
            await syncDarkModeFromServer(userId: user.id)
            // Vide l'inbox de l'éventuel compte précédent
            InAppNotificationStore.shared.clearLocal()
            await DeviceTokenService.shared.uploadCurrentToken()
            await FavoritesStore.shared.syncFromServer()
            await SupabaseService.shared.syncNetworkFavoritesFromLineFavorites(userId: user.id)
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
    }

    func signUp(
        email: String,
        password: String,
        profile: SupabaseService.SignUpProfileData
    ) async {
        sessionGeneration += 1
        isLoading = true
        error = nil
        do {
            let user = try await SupabaseService.shared.signUp(
                email: email,
                password: password,
                profile: profile
            )
            currentUser = user
            UserDefaults.standard.set(user.id, forKey: "auth_user_id")
            UserDefaults.standard.set(user.email, forKey: "auth_email")
            isAuthenticated = true
            WidgetAccessGate.sync(
                isAuthenticated: true,
                hasConnectPlus: ConnectPlusStore.shared.hasConnectPlusAccess
            )
            restoreRememberedAvatarIfMatching()
            await loadProfile(userId: user.id)
            await NotificationPreferencesStore.shared.syncFromServer(userId: user.id)
            InAppNotificationStore.shared.clearLocal()
            await DeviceTokenService.shared.uploadCurrentToken()
            await FavoritesStore.shared.syncFromServer()
            await SupabaseService.shared.syncNetworkFavoritesFromLineFavorites(userId: user.id)
            await syncDarkModeFromServer(userId: user.id)
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
    }

    func loadProfile(userId: String, keepLocalAvatar: Bool = false) async {
        let preservedAvatar = keepLocalAvatar ? cachedAvatar : nil

        for attempt in 0..<2 {
            await SupabaseService.shared.refreshSessionAfterReconnect()
            do {
                let p = try await SupabaseService.shared.fetchProfile(userId: userId)
                profile = p.email.isEmpty && !(currentUser?.email ?? "").isEmpty
                    ? UserProfile(
                        id: p.id,
                        email: currentUser?.email ?? p.email,
                        firstName: p.firstName,
                        lastName: p.lastName,
                        avatarUrl: p.avatarUrl,
                        modtools: p.modtools,
                        connectPlusExpiresAt: p.connectPlusExpiresAt
                    )
                    : p
                if let preservedAvatar {
                    cachedAvatar = preservedAvatar
                } else if let url = profile?.avatarURL, let downloaded = await Self.downloadImage(from: url) {
                    cachedAvatar = downloaded
                } else if cachedAvatar == nil {
                    restoreRememberedAvatarIfMatching()
                }
                if let profile {
                    await AdminPermissionsStore.shared.load(userId: userId, modtools: profile.modtools)
                    RememberedAccountStore.save(profile: profile, avatar: cachedAvatar)
                }
                refreshConnectPlusAccessFromLoadedState()
                return
            } catch {
                print("⚠️ AuthStore.loadProfile attempt \(attempt + 1):", error)
                if attempt == 0 { continue }
            }
        }

        applyLocalProfileFallback(userId: userId)
        refreshConnectPlusAccessFromLoadedState()
    }

    private func applyLocalProfileFallback(userId: String) {
        guard profile == nil else { return }

        let email = currentUser?.email ?? RememberedAccountStore.account?.email ?? ""
        guard !email.isEmpty else { return }

        var firstName: String?
        var lastName: String?
        if let remembered = RememberedAccountStore.account,
           Self.emailsMatch(email, remembered.email) {
            let parts = remembered.displayName
                .split(whereSeparator: \.isWhitespace)
                .map(String.init)
            firstName = parts.first
            if parts.count > 1 {
                lastName = parts.dropFirst().joined(separator: " ")
            }
        } else if let localPart = email.components(separatedBy: "@").first, !localPart.isEmpty {
            firstName = localPart
        }

        let cacheKey = "connect_plus_expires_at_cache_\(userId)"
        let cachedExpiry: Date? = {
            guard let timestamp = UserDefaults.standard.object(forKey: cacheKey) as? TimeInterval else {
                return nil
            }
            let date = Date(timeIntervalSince1970: timestamp)
            return date > Date() ? date : nil
        }()

        profile = UserProfile(
            id: userId,
            email: email,
            firstName: firstName,
            lastName: lastName,
            avatarUrl: nil,
            modtools: nil,
            connectPlusExpiresAt: cachedExpiry
        )
        restoreRememberedAvatarIfMatching()
        if let profile {
            RememberedAccountStore.save(profile: profile, avatar: cachedAvatar)
        }
        Task {
            await AdminPermissionsStore.shared.load(userId: userId, modtools: nil)
        }
    }

    /// Recharge le profil si la session est active mais les données serveur manquent encore.
    func reloadProfileIfNeeded() async {
        guard isAuthenticated, profile == nil, let userId = currentUser?.id else { return }
        await loadProfile(userId: userId)
    }

    private func refreshConnectPlusAccessFromLoadedState() {
        ConnectPlusStore.shared.syncAccessFromAuthState()
    }

    private func restoreRememberedAvatarIfMatching() {
        guard cachedAvatar == nil,
              let user = currentUser,
              let remembered = RememberedAccountStore.account,
              Self.emailsMatch(user.email, remembered.email) else { return }
        cachedAvatar = RememberedAccountStore.avatarImage
    }

    private static func emailsMatch(_ lhs: String?, _ rhs: String) -> Bool {
        guard let lhs else { return false }
        return lhs.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            == rhs.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func downloadImage(from url: URL) async -> UIImage? {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var queryItems = components?.queryItems ?? []
        queryItems.append(URLQueryItem(name: "t", value: String(Int(Date().timeIntervalSince1970))))
        components?.queryItems = queryItems
        guard let requestURL = components?.url else { return nil }

        var request = URLRequest(url: requestURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
        return UIImage(data: data)
    }

    func updateAvatar(imageData: Data, mimeType: String) async throws {
        guard let userId = currentUser?.id else { return }
        error = nil
        let publicURL = try await SupabaseService.shared.uploadUserAvatar(
            userId: userId,
            imageData: imageData,
            mimeType: mimeType
        )
        try await SupabaseService.shared.updateUserAvatarUrl(userId: userId, avatarUrl: publicURL)
        guard let uploadedImage = UIImage(data: imageData) else { return }
        cachedAvatar = uploadedImage
        if let profile {
            RememberedAccountStore.save(profile: profile, avatar: uploadedImage)
        }
        await loadProfile(userId: userId, keepLocalAvatar: true)
    }

    func syncDarkModeFromServer(userId: String) async {
        await SupabaseService.shared.refreshSessionAfterReconnect()
        if let enabled = try? await SupabaseService.shared.fetchDarkMode(userId: userId) {
            serverDarkMode = enabled
        }
    }

    func saveDarkMode(enabled: Bool) {
        guard let userId = currentUser?.id else { return }
        Task {
            try? await SupabaseService.shared.setDarkMode(userId: userId, enabled: enabled)
        }
    }

    func deleteAccount() async {
        guard let userId = currentUser?.id else { return }
        isLoading = true
        error = nil
        do {
            await DeviceTokenService.shared.deleteCurrentToken(userId: userId)
            try await SupabaseService.shared.deleteAccount(userId: userId)
            FavoritesStore.shared.clearLocal()
            InAppNotificationStore.shared.clearLocal()
            NotificationPreferencesStore.shared.clearLocal(for: userId)
            clearLocalSession()
            BiometricAuthService.clearAllBiometricData()
            RememberedAccountStore.clear()
            await SupabaseService.shared.signOut()
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
    }

    func signOut() {
        sessionGeneration += 1
        let generation = sessionGeneration
        NativeAppTrackingStore.shared.handleUserDidSignOut()

        let signedOutUserId = currentUser?.id

        if let profile {
            RememberedAccountStore.save(profile: profile, avatar: cachedAvatar)
        } else if let email = currentUser?.email {
            let name = email.components(separatedBy: "@").first ?? email
            RememberedAccountStore.save(
                email: email,
                displayName: name,
                initials: String(name.prefix(2)).uppercased(),
                avatar: cachedAvatar
            )
        }

        // Nettoyage local SYNCHRONE et IMMÉDIAT → la vue se met à jour tout de suite
        FavoritesStore.shared.clearLocal()
        InAppNotificationStore.shared.clearLocal()
        NotificationPreferencesStore.shared.clearLocal(for: currentUser?.id)
        clearLocalSession()

        // Le service attend les uploads en cours avant de supprimer cet appareil.
        Task {
            guard generation == sessionGeneration else { return }
            if let userId = signedOutUserId {
                await DeviceTokenService.shared.deleteCurrentToken(userId: userId, afterSignOut: true)
            }
            guard generation == sessionGeneration else { return }
            await SupabaseService.shared.signOut()
        }
    }

    func handleSessionInvalidated() {
        // Une nouvelle connexion peut avoir terminé avant la livraison de l'ancien
        // événement d'invalidation depuis l'acteur réseau.
        guard UserDefaults.standard.string(forKey: "auth_access_token") == nil else { return }
        NotificationPreferencesStore.shared.clearLocal(for: currentUser?.id)
        clearLocalSession()
        sessionWasInvalidated = true
    }

    private func clearLocalSession() {
        UserDefaults.standard.removeObject(forKey: "auth_user_id")
        UserDefaults.standard.removeObject(forKey: "auth_email")
        currentUser = nil
        profile = nil
        cachedAvatar = nil
        serverDarkMode = nil
        isAuthenticated = false
        AdminPermissionsStore.shared.clear()
        AdminPinService.clearVerification()
        WidgetAccessGate.sync(isAuthenticated: false, hasConnectPlus: false)
    }
}
