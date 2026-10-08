import Foundation

struct SupabaseAdminAccessSnapshot: Decodable {
    let allowed: Bool
    let codes: [String]
}
import CoreLocation
import Compression
import Darwin

struct NetworkMapSummaryDTO: Sendable {
    let networkId: String
    let stopCount: Int
    let centroidLat: Double
    let centroidLon: Double
}

/// A few numbers per publication keep nationwide maps from downloading every
/// network's complete stop catalogue. Empty networks remain explicit; a failed
/// request must not silently make a network disappear from the map.
private actor PublishedGTFSNetworkBounds {
    static let shared = PublishedGTFSNetworkBounds()
    private struct Key: Hashable { let networkId: String; let version: String }
    private var client: GTFSPrototypeClient?
    private var cache: [Key: GTFSPrototypeStopBounds] = [:]
    private var order: [Key] = []

    init(client: GTFSPrototypeClient? = nil) { self.client = client }

    func bounds(networkId: String, version: String) async throws -> GTFSPrototypeStopBounds {
        try Task.checkCancellation()
        let key = Key(networkId: networkId, version: version)
        if let existing = cache[key] {
            order.removeAll { $0 == key }; order.append(key)
            return existing
        }
        let transport: GTFSPrototypeClient
        if let client { transport = client }
        else {
            guard let address = Config.gtfsServiceURL, let url = URL(string: address) else {
                throw GTFSAppDataError.invalidConfiguration
            }
            transport = try GTFSPrototypeClient(baseURL: url)
            client = transport
        }
        // The transport coalesces equal URLs and cancels an HTTP request once
        // its last caller leaves; do not hide that cancellation in another Task.
        let value = try await transport.stopBounds(networkId: networkId, version: version)
        try Task.checkCancellation()
        cache[key] = value
        order.removeAll { $0 == key }; order.append(key)
        while order.count > 100 { cache.removeValue(forKey: order.removeFirst()) }
        return value
    }
}

private enum PublishedGTFSGeography {
    static func intersects(_ bounds: GTFSPrototypeStopBounds,
                           minLat: Double, maxLat: Double, minLon: Double, maxLon: Double) -> Bool {
        guard bounds.count > 0, let south = bounds.minLat, let north = bounds.maxLat,
              let west = bounds.minLon, let east = bounds.maxLon else { return false }
        // Inclusive numeric intervals match the existing stop predicate. Bounds
        // spanning the date line may load extra data, but never exclude a stop.
        // Viewports extending past a pole/date line need not be clamped here.
        return north >= minLat && south <= maxLat && east >= minLon && west <= maxLon
    }

    static func publicationMatches(_ expected: GTFSPublishedNetworks, _ current: GTFSPublishedNetworks) -> Bool {
        Dictionary(uniqueKeysWithValues: expected.networks.map { ($0.networkId, $0.version) })
            == Dictionary(uniqueKeysWithValues: current.networks.map { ($0.networkId, $0.version) })
    }
}

struct NotificationPreferences: Equatable {
    var tripCancelled: Bool
    var tripDelay: Bool
    var busApproaching: Bool
    var networkAlerts: Bool

    static let defaults = NotificationPreferences(
        tripCancelled: true,
        tripDelay: true,
        busApproaching: false,
        networkAlerts: true
    )
}

enum FavoriteTripSaveError: LocalizedError {
    case alertPreferencesUnavailable
    case favoriteNoLongerExists
    case differentTrip

    var errorDescription: String? {
        switch self {
        case .alertPreferencesUnavailable:
            return "Les réglages de trajet ne sont pas encore disponibles sur le serveur. Vos choix n’ont pas été enregistrés. Réessayez après la mise à jour du service."
        case .favoriteNoLongerExists:
            return "Ce trajet favori n’est plus disponible. Actualisez vos trajets avant de réessayer."
        case .differentTrip:
            return "Ce trajet ne correspond plus au favori enregistré. Actualisez avant de réessayer."
        }
    }
}

// MARK: - Supabase REST client (no SDK, pure URLSession + async/await)

actor SupabaseService {
    static let shared = SupabaseService()

    /// Session partagée app ↔ widget (App Group).
    private static var sessionDefaults: UserDefaults {
        UserDefaults(suiteName: AppGroupConstants.suiteName) ?? .standard
    }

    private init() {
        Self.migrateSessionToAppGroupIfNeeded()
        locallySignedOut = UserDefaults.standard.bool(forKey: "auth_local_sign_out_pending")
        guard !locallySignedOut else { return }
        accessToken = Self.sessionDefaults.string(forKey: accessTokenKey)
            ?? UserDefaults.standard.string(forKey: accessTokenKey)
        refreshToken = Self.sessionDefaults.string(forKey: refreshTokenKey)
            ?? UserDefaults.standard.string(forKey: refreshTokenKey)
        accessTokenExpiresAt = Self.readStoredExpiry()
    }

    /// Copie la session locale vers l'App Group pour que le widget lise les mêmes données admin.
    private static func migrateSessionToAppGroupIfNeeded() {
        #if !WIDGET_EXTENSION
        let shared = sessionDefaults
        let accessKey = "auth_access_token"
        guard shared.string(forKey: accessKey) == nil else { return }
        let keys = [accessKey, "auth_refresh_token", "auth_access_token_expires_at"]
        for key in keys {
            if let value = UserDefaults.standard.object(forKey: key) {
                shared.set(value, forKey: key)
            }
        }
        #endif
    }

    private let baseURL = Config.supabaseURL + "/rest/v1"
    private let authURL = Config.supabaseURL + "/auth/v1"

    private var accessToken: String? = nil
    private var refreshToken: String? = nil
    private var accessTokenExpiresAt: Date? = nil

    private let accessTokenKey = "auth_access_token"
    private let refreshTokenKey = "auth_refresh_token"
    private let networkMapCacheTTL: TimeInterval = 600
    private var networkMapDataCache: [String: (data: NetworkMapData, fetchedAt: Date)] = [:]
    private var stopRouteMappingCache: [String: (mapping: [String: Set<String>], fetchedAt: Date)] = [:]
    /// Cache tracés / arrêts ligne (préchauffé depuis Timetable → ouverture carte instantanée).
    private let routeMapGeometryTTL: TimeInterval = 600
    private var routeShapesCache: [String: (shapes: [[CLLocationCoordinate2D]], fetchedAt: Date)] = [:]
    private var routeStopsCache: [String: (stops: [MapStopItem], fetchedAt: Date)] = [:]
    private var ongoingRouteShapes: [String: Task<[[CLLocationCoordinate2D]], Never>] = [:]
    private var ongoingRouteStops: [String: Task<[MapStopItem], Never>] = [:]
    private let accessTokenExpiryKey = "auth_access_token_expires_at"
    /// Coalescing dans le process ; le fichier App Group sérialise aussi app ↔ widget.
    private var ongoingRefresh: Task<Bool, Never>?
    private var sessionGeneration = 0
    private var locallySignedOut = false
    private var rejectedRefreshToken: String?
    private var refreshLockURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroupConstants.suiteName)?
            .appendingPathComponent("auth-refresh.lock")
    }

    private var effectiveToken: String {
        guard !locallySignedOut else { return Config.supabaseAnonKey }
        return accessToken
            ?? Self.sessionDefaults.string(forKey: accessTokenKey)
            ?? UserDefaults.standard.string(forKey: accessTokenKey)
            ?? Config.supabaseAnonKey
    }

    /// JWT de session (sans fallback anon) — Realtime + RLS.
    var userJwt: String? {
        guard !locallySignedOut else { return nil }
        let token = accessToken
            ?? Self.sessionDefaults.string(forKey: accessTokenKey)
            ?? UserDefaults.standard.string(forKey: accessTokenKey)
        guard let token, !token.isEmpty, token != Config.supabaseAnonKey else { return nil }
        return token
    }

    // MARK: - Auth

    func signIn(email: String, password: String) async throws -> AuthUser {
        let body = ["email": email, "password": password]
        let data = try await post(path: authURL + "/token?grant_type=password", body: body, auth: true)

        // Décodage permissif avec dictionnaire brut d'abord
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            print("🔐 Auth response keys:", json.keys.sorted())
            if let errMsg = Self.extractRawAuthErrorMessage(from: json) {
                throw SupabaseError.authError(Self.userFacingAuthErrorMessage(errMsg, errorCode: json["error_code"] as? String))
            }
            guard let token = json["access_token"] as? String else {
                throw SupabaseError.decodingError("access_token manquant")
            }
            guard let userDict = json["user"] as? [String: Any],
                  let userId = userDict["id"] as? String else {
                throw SupabaseError.decodingError("user.id manquant")
            }
            let userEmail = userDict["email"] as? String
            let newRefreshToken = json["refresh_token"] as? String
            let expiry = Self.parseExpiryDate(from: json)
            try await commitNewAuthSession(accessToken: token, refreshToken: newRefreshToken, expiresAt: expiry)
            return AuthUser(id: userId, email: userEmail)
        }
        throw SupabaseError.decodingError("Réponse auth invalide")
    }

    struct SignUpProfileData {
        let firstName: String
        let lastName: String
        let birthDate: String
        let gender: String
        let departement: String
    }

    func signUp(email: String, password: String, profile: SignUpProfileData) async throws -> AuthUser {
        let payload: [String: Any] = [
            "email": email,
            "password": password,
            "data": [
                "first_name": profile.firstName,
                "last_name": profile.lastName,
                "birth_date": profile.birthDate,
                "gender": profile.gender,
                "departement": profile.departement,
            ],
        ]
        var request = URLRequest(url: URL(string: authURL + "/signup")!)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")

        let (data, response) = try await performRequest(request)
        try validate(response, data: data)

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SupabaseError.decodingError("Réponse auth invalide")
        }

        if let errMsg = Self.extractRawAuthErrorMessage(from: json) {
            throw SupabaseError.authError(Self.userFacingAuthErrorMessage(errMsg, errorCode: json["error_code"] as? String))
        }

        guard let token = json["access_token"] as? String else {
            if json["user"] != nil {
                throw SupabaseError.authError("Un compte existe déjà avec cette adresse email.")
            }
            throw SupabaseError.authError("L'inscription a échoué. Veuillez réessayer.")
        }

        guard let userDict = json["user"] as? [String: Any],
              let userId = userDict["id"] as? String else {
            throw SupabaseError.decodingError("user.id manquant")
        }

        let userEmail = userDict["email"] as? String
        let newRefreshToken = json["refresh_token"] as? String
        let expiry = Self.parseExpiryDate(from: json)
        try await commitNewAuthSession(accessToken: token, refreshToken: newRefreshToken, expiresAt: expiry)

        try? await createReferralCode(for: userId)

        return AuthUser(id: userId, email: userEmail)
    }

    private func createReferralCode(for userId: String) async throws {
        let urlStr = baseURL + "/rpc/create_referral_code_for_user"
        var request = URLRequest(url: URL(string: urlStr)!)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: ["user_id_param": userId])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        let (_, response) = try await performRequest(request)
        try validate(response)
    }

    func signOut() async {
        // Invalider la réponse en vol immédiatement, sans bloquer l'acteur/UI.
        sessionGeneration += 1
        let generation = sessionGeneration
        clearLocalSessionCredentials()
        guard let refreshLockURL,
              let lock = await SupabaseRefreshFileLock.acquire(at: refreshLockURL, timeout: nil) else { return }
        defer { lock.release() }
        guard generation == sessionGeneration else { return }
        clearSessionUnderLock()
    }

    private func clearLocalSessionCredentials() {
        locallySignedOut = true
        accessToken = nil
        refreshToken = nil
        accessTokenExpiresAt = nil
        // Ce marqueur reste local : si le verrou est indisponible, le miroir partagé
        // ne peut pas reconnecter implicitement ce process au prochain lancement.
        UserDefaults.standard.set(true, forKey: "auth_local_sign_out_pending")
        for key in [accessTokenKey, refreshTokenKey, accessTokenExpiryKey] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        UserDefaults.standard.synchronize()
    }

    private func clearSessionUnderLock() {
        sessionGeneration += 1
        clearLocalSessionCredentials()
        for defaults in [UserDefaults.standard, Self.sessionDefaults] {
            defaults.removeObject(forKey: accessTokenKey)
            defaults.removeObject(forKey: refreshTokenKey)
            defaults.removeObject(forKey: accessTokenExpiryKey)
        }
        Self.sessionDefaults.synchronize()
    }

    /// Envoie un code de réinitialisation par email (OTP Supabase — template « magic_link »).
    func requestPasswordReset(email: String) async throws {
        let body: [String: Any] = [
            "email": email,
            "create_user": false,
        ]
        _ = try await postAuth(path: authURL + "/otp", body: body)
    }

    /// Vérifie le code à 6 chiffres reçu par email et ouvre une session temporaire.
    func verifyPasswordResetCode(email: String, code: String) async throws {
        let body: [String: Any] = [
            "email": email,
            "token": code,
            "type": "email",
        ]
        let data = try await postAuth(path: authURL + "/verify", body: body)
        try await parseAndPersistAuthSession(from: data)
    }

    /// Met à jour le mot de passe (session recovery requise).
    func updatePassword(_ password: String) async throws {
        var request = URLRequest(url: URL(string: authURL + "/user")!)
        request.httpMethod = "PUT"
        request.httpBody = try JSONSerialization.data(withJSONObject: ["password": password])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(effectiveToken)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await URLSession.shared.data(for: request)
        try validate(response, data: data)

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let errMsg = Self.extractRawAuthErrorMessage(from: json) {
            throw SupabaseError.authError(Self.userFacingAuthErrorMessage(errMsg, errorCode: json["error_code"] as? String))
        }
    }

    /// Supprime définitivement le compte et les données associées (aligné sur bus-connect Account.js).
    func deleteAccount(userId: String) async throws {
        let userScopedTables = [
            "favorite_networks",
            "favorite_lines",
            "favorite_stops",
            "favorite_trips",
            "user_preferences",
            "user_reports",
            "map_live_reports",
            "map_live_report_bans",
            "admin_trip_live_gps",
            "device_tokens",
            "user_notifications",
            "user_badge",
            "user_pins",
        ]
        for table in userScopedTables {
            try? await delete(from: table, query: ["user_id": "eq.\(userId)"])
        }
        try await delete(from: "users", query: ["id": "eq.\(userId)"])
        try await rpcVoid("delete_user")
    }

    var isAuthenticated: Bool {
        guard !locallySignedOut else { return false }
        return accessToken != nil
            || UserDefaults.standard.string(forKey: accessTokenKey) != nil
            || refreshToken != nil
            || UserDefaults.standard.string(forKey: refreshTokenKey) != nil
    }

    /// Session utilisateur enregistrée localement (≠ visiteur anonyme).
    private var hasPersistedUserSession: Bool {
        UserDefaults.standard.string(forKey: "auth_user_id") != nil || isAuthenticated
    }

    func fetchProfile(userId: String) async throws -> UserProfile {
        let profiles: [UserProfile] = try await fetch(
            from: "users",
            query: ["id": "eq.\(userId)"],
            select: "id,email,first_name,last_name,avatar_url,modtools,connect_plus_expires_at",
            limit: 1
        )
        guard let profile = profiles.first else {
            throw SupabaseError.decodingError("Profil introuvable")
        }
        return profile
    }

    // MARK: - Admin permissions

    func fetchMyAdminAccessSnapshot() async throws -> SupabaseAdminAccessSnapshot {
        let (data, response) = try await rpcRequest(name: "admin_access_snapshot", params: [:])
        try validate(response, data: data)
        return try JSONDecoder().decode(SupabaseAdminAccessSnapshot.self, from: data)
    }

    func userHasAdminAccess(userId: String) async throws -> Bool {
        try await rpcBool(
            "user_has_admin_access",
            params: ["user_uuid": userId]
        )
    }

    func userHasPermission(userId: String, permissionCode: String) async throws -> Bool {
        try await rpcBool(
            "user_has_permission",
            params: ["user_uuid": userId, "permission_code": permissionCode]
        )
    }

    private struct UserPermissionRow: Decodable {
        let permissionCode: String
    }

    func fetchUserPermissionCodes(userId: String) async throws -> [String] {
        let rows: [UserPermissionRow] = try await fetch(
            from: "user_permissions_view",
            query: ["user_id": "eq.\(userId)"],
            select: "permission_code"
        )
        return rows.map(\.permissionCode)
    }

    func rpcVoid(_ name: String, params: [String: Any] = [:]) async throws {
        let (data, response) = try await rpcRequest(name: name, params: params)
        try validate(response, data: data)
    }

    /// Comme `rpcVoid`, mais retourne `false` sans log si la RPC est absente (404 / PGRST202).
    func rpcVoidIfAvailable(_ name: String, params: [String: Any] = [:]) async -> Bool {
        do {
            let (data, response) = try await rpcRequest(name: name, params: params)
            guard let http = response as? HTTPURLResponse else { return false }
            if http.statusCode == 404 { return false }
            if let body = String(data: data, encoding: .utf8)?.lowercased(),
               body.contains("pgrst202") {
                return false
            }
            try validate(response, data: data)
            return true
        } catch let error as SupabaseError {
            if error.httpStatusCode == 404 { return false }
            return false
        } catch {
            return false
        }
    }

    /// RPC qui renvoie un `text` ; `nil` si la fonction est absente ou en erreur.
    func rpcStringIfAvailable(_ name: String, params: [String: Any] = [:]) async -> String? {
        do {
            let (data, response) = try await rpcRequest(name: name, params: params)
            guard let http = response as? HTTPURLResponse else { return nil }
            if http.statusCode == 404 { return nil }
            if let body = String(data: data, encoding: .utf8)?.lowercased(),
               body.contains("pgrst202") {
                return nil
            }
            try validate(response, data: data)
            if let decoded = try? JSONDecoder().decode(String.self, from: data) {
                return decoded
            }
            if var raw = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) {
                if raw.hasPrefix("\""), raw.hasSuffix("\""), raw.count >= 2 {
                    raw = String(raw.dropFirst().dropLast())
                }
                return raw.isEmpty ? nil : raw
            }
            return nil
        } catch {
            return nil
        }
    }

    private func rpcRequest(name: String, params: [String: Any]) async throws -> (Data, URLResponse) {
        let urlStr = baseURL + "/rpc/\(name)"
        var request = URLRequest(url: URL(string: urlStr)!)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: params)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        return try await performRequest(request)
    }

    func rpcBool(_ name: String, params: [String: Any]) async throws -> Bool {
        let urlStr = baseURL + "/rpc/\(name)"
        var request = URLRequest(url: URL(string: urlStr)!)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: params)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        let (data, response) = try await performRequest(request)
        try validate(response, data: data)
        if let decoded = try? JSONDecoder().decode(Bool.self, from: data) {
            return decoded
        }
        if let raw = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() {
            return raw == "true" || raw == "t" || raw == "1"
        }
        return false
    }

    /// Mise à jour du hash PIN (comme pinService.js `.update()`).
    func updateUserPinHash(userId: String, pinHash: String) async throws {
        struct Body: Encodable {
            let pin_hash: String
            let updated_at: String
        }
        let body = try JSONEncoder().encode(Body(
            pin_hash: pinHash,
            updated_at: ISO8601DateFormatter().string(from: Date())
        ))
        var request = URLRequest(url: URL(string: baseURL + "/user_pins?user_id=eq.\(userId)")!)
        request.httpMethod = "PATCH"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("return=minimal", forHTTPHeaderField: "Prefer")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        let (_, response) = try await performRequest(request)
        try validate(response)
    }

    // MARK: - User preferences (default network)

    private struct UserPreferencesRow: Decodable {
        let defaultNetworkId: String?
    }

    func fetchDefaultNetworkId(userId: String) async throws -> String? {
        let rows: [UserPreferencesRow] = try await fetch(
            from: "user_preferences",
            query: ["user_id": "eq.\(userId)"],
            select: "default_network_id",
            limit: 1
        )
        return rows.first?.defaultNetworkId
    }

    /// Compare deux identifiants réseau (tolère le suffixe `:agence` côté admin).
    static func networkIdsMatch(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs, let rhs else { return lhs == nil && rhs == nil }
        return normalizedNetworkId(lhs).caseInsensitiveCompare(normalizedNetworkId(rhs)) == .orderedSame
    }

    static func normalizedNetworkId(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let idx = trimmed.firstIndex(of: ":") else { return trimmed }
        return String(trimmed[..<idx])
    }

    func setDefaultNetworkId(userId: String, networkId: String?) async throws {
        if let networkId {
            struct SetBody: Encodable {
                let user_id: String
                let default_network_id: String
            }
            let body = try JSONEncoder().encode(SetBody(user_id: userId, default_network_id: networkId))
            var request = URLRequest(url: URL(string: baseURL + "/user_preferences?on_conflict=user_id")!)
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("resolution=merge-duplicates", forHTTPHeaderField: "Prefer")
            request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
            let (_, response) = try await performRequest(request)
            try validate(response)
        } else {
            try await clearDefaultNetworkId(userId: userId)
        }
    }

    /// Efface le réseau par défaut (PATCH null, puis suppression de la ligne si besoin).
    private func clearDefaultNetworkId(userId: String) async throws {
        struct PatchBody: Encodable {
            func encode(to encoder: Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encodeNil(forKey: .default_network_id)
            }

            enum CodingKeys: String, CodingKey {
                case default_network_id
            }
        }

        var patchRequest = URLRequest(
            url: URL(string: baseURL + "/user_preferences?user_id=eq.\(userId)")!
        )
        patchRequest.httpMethod = "PATCH"
        patchRequest.httpBody = try JSONEncoder().encode(PatchBody())
        patchRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        patchRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        patchRequest.setValue("return=representation", forHTTPHeaderField: "Prefer")
        patchRequest.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        let (_, patchResponse) = try await performRequest(patchRequest)
        try validate(patchResponse)

        if let remaining = try await fetchDefaultNetworkId(userId: userId), !remaining.isEmpty {
            try await delete(from: "user_preferences", query: ["user_id": "eq.\(userId)"])
        }

        if let remaining = try await fetchDefaultNetworkId(userId: userId), !remaining.isEmpty {
            throw SupabaseError.decodingError("Impossible d'effacer le réseau par défaut")
        }
    }

    // MARK: - Dark mode preference

    private struct ThemePreferenceRow: Decodable {
        let theme: String?
    }

    func fetchDarkMode(userId: String) async throws -> Bool? {
        let rows: [ThemePreferenceRow] = try await fetch(
            from: "user_preferences",
            query: ["user_id": "eq.\(userId)"],
            select: "theme",
            limit: 1
        )
        guard let theme = rows.first?.theme else { return nil }
        return theme == "dark"
    }

    func setDarkMode(userId: String, enabled: Bool) async throws {
        struct SetBody: Encodable {
            let user_id: String
            let theme: String
        }
        let body = try JSONEncoder().encode(SetBody(user_id: userId, theme: enabled ? "dark" : "light"))
        var request = URLRequest(url: URL(string: baseURL + "/user_preferences?on_conflict=user_id")!)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("resolution=merge-duplicates", forHTTPHeaderField: "Prefer")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        let (_, response) = try await performRequest(request)
        try validate(response)
    }

    // MARK: - Notification preferences

    private struct NotificationPreferencesRow: Decodable {
        let notifyTripCancelled: Bool?
        let notifyTripDelay: Bool?
        let notifyBusApproaching: Bool?
        let notifyNetworkAlerts: Bool?

        var asPreferences: NotificationPreferences {
            NotificationPreferences(
                tripCancelled: notifyTripCancelled ?? true,
                tripDelay: notifyTripDelay ?? true,
                busApproaching: notifyBusApproaching ?? false,
                networkAlerts: notifyNetworkAlerts ?? true
            )
        }
    }

    private func fetchNotificationPreferencesRows(userId: String) async throws -> [NotificationPreferencesRow] {
        try await fetch(
            from: "user_preferences",
            query: ["user_id": "eq.\(userId)"],
            select: "notify_trip_cancelled,notify_trip_delay,notify_bus_approaching,notify_network_alerts",
            limit: 1
        )
    }

    func fetchNotificationPreferences(userId: String) async throws -> NotificationPreferences {
        let rows = try await fetchNotificationPreferencesRows(userId: userId)
        return rows.first?.asPreferences ?? NotificationPreferences.defaults
    }

    /// Retourne `nil` si l'utilisateur n'a pas encore de ligne `user_preferences`.
    func fetchNotificationPreferencesIfExists(userId: String) async throws -> NotificationPreferences? {
        let rows = try await fetchNotificationPreferencesRows(userId: userId)
        return rows.first?.asPreferences
    }

    func setNotificationPreferences(userId: String, preferences: NotificationPreferences) async throws {
        struct NotifyBody: Encodable {
            let notify_trip_cancelled: Bool
            let notify_trip_delay: Bool
            let notify_bus_approaching: Bool
            let notify_network_alerts: Bool
        }
        struct UpsertBody: Encodable {
            let user_id: String
            let notify_trip_cancelled: Bool
            let notify_trip_delay: Bool
            let notify_bus_approaching: Bool
            let notify_network_alerts: Bool
        }

        let notifyPayload = NotifyBody(
            notify_trip_cancelled: preferences.tripCancelled,
            notify_trip_delay: preferences.tripDelay,
            notify_bus_approaching: preferences.busApproaching,
            notify_network_alerts: preferences.networkAlerts
        )

        var patchRequest = URLRequest(
            url: URL(string: baseURL + "/user_preferences?user_id=eq.\(userId)")!
        )
        patchRequest.httpMethod = "PATCH"
        patchRequest.httpBody = try JSONEncoder().encode(notifyPayload)
        patchRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        patchRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        patchRequest.setValue("return=representation", forHTTPHeaderField: "Prefer")
        patchRequest.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")

        let (patchData, patchResponse) = try await performRequest(patchRequest)
        try validate(patchResponse, data: patchData)

        if let rows = try? JSONDecoder.supabase.decode([NotificationPreferencesRow].self, from: patchData),
           !rows.isEmpty {
            return
        }

        let upsertBody = try JSONEncoder().encode(UpsertBody(
            user_id: userId,
            notify_trip_cancelled: preferences.tripCancelled,
            notify_trip_delay: preferences.tripDelay,
            notify_bus_approaching: preferences.busApproaching,
            notify_network_alerts: preferences.networkAlerts
        ))
        var upsertRequest = URLRequest(url: URL(string: baseURL + "/user_preferences?on_conflict=user_id")!)
        upsertRequest.httpMethod = "POST"
        upsertRequest.httpBody = upsertBody
        upsertRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        upsertRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        upsertRequest.setValue("resolution=merge-duplicates", forHTTPHeaderField: "Prefer")
        upsertRequest.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        let (_, upsertResponse) = try await performRequest(upsertRequest)
        try validate(upsertResponse)
    }

    // MARK: - Favorite networks

    struct FavoriteNetworkRow: Decodable {
        let networkId: String
    }

    func fetchFavoriteNetworkIds(userId: String) async throws -> [String] {
        let rows: [FavoriteNetworkRow] = try await fetch(
            from: "favorite_networks",
            query: ["user_id": "eq.\(userId)"],
            select: "network_id",
            order: "created_at.desc"
        )
        return rows.map(\.networkId)
    }

    func addFavoriteNetwork(userId: String, networkId: String) async throws {
        struct Body: Encodable {
            let user_id: String
            let network_id: String
        }
        try await insert(into: "favorite_networks", values: Body(user_id: userId, network_id: networkId))
    }

    /// Ajoute le réseau en favori uniquement s'il n'y figure pas déjà (ex. favori ligne sans réseau).
    func addFavoriteNetworkIfNeeded(userId: String, networkId: String) async throws {
        let current = try await fetchFavoriteNetworkIds(userId: userId)
        guard !current.contains(where: { Self.networkIdsMatch($0, networkId) }) else { return }
        try await addFavoriteNetwork(userId: userId, networkId: networkId)
    }

    /// Garantit un favori réseau pour chaque réseau ayant au moins une ligne favorite.
    func syncNetworkFavoritesFromLineFavorites(userId: String) async {
        struct LineNetworkRow: Decodable { let networkId: String }
        guard let lineRows: [LineNetworkRow] = try? await fetch(
            from: "favorite_lines",
            query: ["user_id": "eq.\(userId)"],
            select: "network_id"
        ) else { return }
        let networkIds = Set(lineRows.map(\.networkId))
        for networkId in networkIds {
            try? await addFavoriteNetworkIfNeeded(userId: userId, networkId: networkId)
        }
    }

    func removeFavoriteNetwork(userId: String, networkId: String) async throws {
        var request = URLRequest(url: URL(string: baseURL + "/favorite_networks?user_id=eq.\(userId)&network_id=eq.\(networkId)")!)
        request.httpMethod = "DELETE"
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(effectiveToken)", forHTTPHeaderField: "Authorization")
        let (_, response) = try await performRequest(request)
        try validate(response)
    }

    // MARK: - Favorite lines

    struct FavoriteLineRow: Decodable {
        let lineId: String
    }

    private struct FavoriteLineDetailsRow: Decodable {
        let networkId: String
        let lineId: String
        let lineName: String?
        let lineColor: String?
    }

    private struct RouteFavoriteEnrichmentRow: Decodable {
        let routeId: String
        let routeLongName: String?
        let routeShortName: String?
        let routeColor: String?
    }

    private struct RouteFavoriteEnrichment {
        var longName: String?
        var shortName: String?
        var color: String?
        var idfmBadgeMode: String? = nil
    }

    private struct FavoriteTripRow: Decodable {
        let networkId: String
        let tripId: String
        let routeId: String?
        let routeShortName: String?
        let routeColor: String?
        let routeTextColor: String?
        let tripHeadsign: String?
        let departureStopId: String
        let departureStopName: String?
        let arrivalStopId: String
        let arrivalStopName: String?
        let directionId: Int?
        let citywayVjourneyId: Int?
        let scheduledDepartureTime: String?
        let scheduledArrivalTime: String?
        let createdAt: Date?
        let alertPreferences: FavoriteTripAlertPreferences?

        var favorite: FavoriteTrip {
            FavoriteTrip(
                networkId: networkId, tripId: tripId, routeId: routeId,
                routeShortName: routeShortName, routeColor: routeColor,
                routeTextColor: routeTextColor, tripHeadsign: tripHeadsign,
                departureStopId: departureStopId,
                departureStopName: departureStopName ?? departureStopId,
                arrivalStopId: arrivalStopId,
                arrivalStopName: arrivalStopName ?? arrivalStopId,
                directionId: directionId, citywayVjourneyId: citywayVjourneyId,
                scheduledDepartureTime: scheduledDepartureTime,
                scheduledArrivalTime: scheduledArrivalTime, createdAt: createdAt,
                alertPreferences: alertPreferences
            )
        }
    }

    func fetchFavoriteLineIds(userId: String, networkId: String) async throws -> [String] {
        let rows: [FavoriteLineRow] = try await fetch(
            from: "favorite_lines",
            query: ["user_id": "eq.\(userId)", "network_id": "eq.\(networkId)"],
            select: "line_id"
        )
        return rows.map(\.lineId)
    }

    func addFavoriteLine(
        userId: String,
        networkId: String,
        lineId: String,
        lineName: String,
        lineColor: String?
    ) async throws {
        struct Body: Encodable {
            let user_id: String
            let network_id: String
            let line_id: String
            let line_name: String
            let line_color: String?
        }
        try await insert(
            into: "favorite_lines",
            values: Body(
                user_id: userId,
                network_id: networkId,
                line_id: lineId,
                line_name: lineName,
                line_color: lineColor
            )
        )
    }

    func removeFavoriteLine(userId: String, networkId: String, lineId: String) async throws {
        var request = URLRequest(
            url: URL(
                string: baseURL + "/favorite_lines?user_id=eq.\(userId)&network_id=eq.\(networkId)&line_id=eq.\(lineId)"
            )!
        )
        request.httpMethod = "DELETE"
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(effectiveToken)", forHTTPHeaderField: "Authorization")
        let (_, response) = try await performRequest(request)
        try validate(response)
    }

    /// Supprime toutes les entrées `favorite_lines` pour ce réseau (lors du retrait du réseau favori).
    func removeAllFavoriteLinesForNetwork(userId: String, networkId: String) async throws {
        var request = URLRequest(
            url: URL(string: baseURL + "/favorite_lines?user_id=eq.\(userId)&network_id=eq.\(networkId)")!
        )
        request.httpMethod = "DELETE"
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(effectiveToken)", forHTTPHeaderField: "Authorization")
        let (_, response) = try await performRequest(request)
        try validate(response)
    }

    /// Retire le réseau des favoris et supprime aussi toutes les lignes favorites de ce réseau.
    func removeFavoriteNetworkAndAssociatedLines(userId: String, networkId: String) async throws {
        try await removeAllFavoriteLinesForNetwork(userId: userId, networkId: networkId)
        try await removeFavoriteNetwork(userId: userId, networkId: networkId)
    }

    // MARK: - Favorite stops

    struct FavoriteStopRow: Decodable {
        let stopId: String
        let networkId: String
        let stopName: String
        let stopLat: Double?
        let stopLon: Double?
    }

    func fetchFavoriteStops(userId: String) async throws -> [FavoriteStopRow] {
        try await fetch(
            from: "favorite_stops",
            query: ["user_id": "eq.\(userId)"],
            select: "stop_id,network_id,stop_name,stop_lat,stop_lon",
            order: "created_at.desc"
        )
    }

    func addFavoriteStop(
        userId: String,
        stopId: String,
        networkId: String,
        stopName: String,
        stopLat: Double? = nil,
        stopLon: Double? = nil
    ) async throws {
        struct Body: Encodable {
            let user_id: String
            let stop_id: String
            let network_id: String
            let stop_name: String
            let stop_lat: Double?
            let stop_lon: Double?
        }
        try await insert(
            into: "favorite_stops",
            values: Body(
                user_id: userId,
                stop_id: stopId,
                network_id: networkId,
                stop_name: stopName,
                stop_lat: stopLat,
                stop_lon: stopLon
            )
        )
    }

    /// Fetch la ville de chaque arrêt favori par batch réseau (comme le JS)
    /// Retourne un dictionnaire "networkId-stopId" → city
    struct FavoriteStopMeta {
        var city: String?
        var stopName: String?
    }

    /// Ville + nom de la source du réseau (le cache favori peut encore être « VILLE - Arrêt »).
    func fetchCitiesForFavoriteStops(_ rows: [FavoriteStopRow]) async -> [String: FavoriteStopMeta] {
        guard !rows.isEmpty else { return [:] }
        struct StopMetaRow: Decodable {
            let stopId: String
            let city: String?
            let stopName: String?
        }

        let byNetwork = Dictionary(grouping: rows, by: \.networkId)
        var metaMap: [String: FavoriteStopMeta] = [:]

        await withTaskGroup(of: [String: FavoriteStopMeta].self) { group in
            for (networkId, stops) in byNetwork {
                let published: Bool
                do { published = try await GTFSAppSource.resolve(networkId: networkId) }
                catch { continue }
                if IDFMTransportSource.matches(networkId), !published {
                    group.addTask {
                        let metadata = await IDFMTransportService.shared.stopMetadata(ids: stops.map(\.stopId))
                        var partial: [String: FavoriteStopMeta] = [:]
                        for (stopId, value) in metadata {
                            partial["\(networkId)-\(stopId)"] = FavoriteStopMeta(city: value.city, stopName: value.stopName)
                        }
                        return partial
                    }
                    continue
                }
                do {
                    if published {
                        group.addTask {
                            let wanted = Set(stops.map(\.stopId))
                            let catalogue = (try? await GTFSAppDataService.shared.stops(networkId: networkId)) ?? []
                            var partial: [String: FavoriteStopMeta] = [:]
                            for stop in catalogue where wanted.contains(stop.stopId) {
                                partial["\(networkId)-\(stop.stopId)"] = FavoriteStopMeta(
                                    city: GTFSAppSource.stopCity(networkId: networkId, stopDescription: stop.stopDesc, explicitCity: stop.stopCity),
                                    stopName: stop.stopName)
                            }
                            return partial
                        }
                        continue
                    }
                } catch { continue }
                let stopIds = stops.map(\.stopId).joined(separator: ",")
                group.addTask {
                    let rows: [StopMetaRow] = (try? await self.fetch(
                        from: "stops",
                        query: ["network_id": "eq.\(networkId)", "stop_id": "in.(\(stopIds))"],
                        select: "stop_id,city,stop_name"
                    )) ?? []
                    var partial: [String: FavoriteStopMeta] = [:]
                    for row in rows {
                        partial["\(networkId)-\(row.stopId)"] = FavoriteStopMeta(
                            city: row.city?.isEmpty == false ? row.city : nil,
                            stopName: row.stopName?.isEmpty == false ? row.stopName : nil
                        )
                    }
                    return partial
                }
            }
            for await partial in group {
                metaMap.merge(partial) { $1 }
            }
        }
        return metaMap
    }

    func removeFavoriteStop(userId: String, stopId: String, networkId: String) async throws {
        var request = URLRequest(
            url: URL(string: baseURL + "/favorite_stops?user_id=eq.\(userId)&stop_id=eq.\(stopId)&network_id=eq.\(networkId)")!
        )
        request.httpMethod = "DELETE"
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(effectiveToken)", forHTTPHeaderField: "Authorization")
        let (_, response) = try await performRequest(request)
        try validate(response)
    }

    func fetchFavoriteLines(userId: String) async throws -> [FavoriteLine] {
        let rows: [FavoriteLineDetailsRow] = try await fetch(
            from: "favorite_lines",
            query: ["user_id": "eq.\(userId)"],
            select: "network_id,line_id,line_name,line_color",
            order: "created_at.desc"
        )
        let lines = rows.map {
            FavoriteLine(
                networkId: $0.networkId,
                lineId: $0.lineId,
                lineName: ($0.lineName?.isEmpty == false ? ($0.lineName ?? $0.lineId) : $0.lineId),
                lineColor: $0.lineColor,
                routeLongName: nil,
                routeShortName: nil,
                routeColor: nil
            )
        }
        return await enrichFavoriteLinesWithRouteLongNames(lines)
    }

    private func enrichFavoriteLinesWithRouteLongNames(_ lines: [FavoriteLine]) async -> [FavoriteLine] {
        guard !lines.isEmpty else { return lines }

        var enrichmentByRouteKey: [String: RouteFavoriteEnrichment] = [:]
        var enrichmentByShortKey: [String: RouteFavoriteEnrichment] = [:]

        for networkId in Set(lines.map(\.networkId)) {
            let routeIds = Set(lines.filter { $0.networkId == networkId }.map(\.lineId))
            guard !routeIds.isEmpty else { continue }

            let published: Bool
            do { published = try await GTFSAppSource.resolve(networkId: networkId) }
            catch { continue }
            if IDFMTransportSource.matches(networkId), !published {
                // Favourite rows are useful even when Cityway is offline. Enrich
                // from the local snapshot; never wait for the full catalogue here.
                let snapshot = await IDFMTransportService.shared.cachedRoutes() ?? []
                for savedRoute in snapshot where routeIds.contains(savedRoute.routeId) {
                    let route = (try? await IDFMTransportService.shared.route(id: savedRoute.routeId)) ?? savedRoute
                    enrichmentByRouteKey["\(networkId)-\(route.routeId)"] = RouteFavoriteEnrichment(
                        longName: route.routeLongName, shortName: route.routeShortName, color: route.routeColor,
                        idfmBadgeMode: IDFMTransportSource.badgeMode(for: route)
                    )
                }
                continue
            }

            do {
                if published {
                    let routes = try await GTFSAppDataService.shared.routes(networkId: networkId)
                    for route in routes where routeIds.contains(route.routeId) {
                        enrichmentByRouteKey["\(networkId)-\(route.routeId)"] = RouteFavoriteEnrichment(
                            longName: route.routeLongName, shortName: route.routeShortName, color: route.routeColor,
                            idfmBadgeMode: IDFMTransportSource.badgeMode(for: route))
                    }
                    continue
                }
            } catch { continue }

            if await BusScheduleService.shared.supportsStorage(networkId: networkId) {
                let storageEnrichment = await BusScheduleService.shared.routeFavoriteMetadata(
                    networkId: networkId,
                    routeIds: routeIds
                )
                for (routeId, entry) in storageEnrichment {
                    let enrichment = RouteFavoriteEnrichment(
                        longName: entry.longName,
                        shortName: entry.shortName,
                        color: entry.color
                    )
                    enrichmentByRouteKey["\(networkId)-\(routeId)"] = enrichment
                    if let short = enrichment.shortName {
                        enrichmentByShortKey["\(networkId)-\(short)"] = enrichment
                    }
                }
                continue
            }

            let idList = routeIds.joined(separator: ",")
            guard let routes: [RouteFavoriteEnrichmentRow] = try? await fetch(
                from: "routes",
                query: [
                    "network_id": "eq.\(networkId)",
                    "route_id": "in.(\(idList))"
                ],
                select: "route_id,route_long_name,route_short_name,route_color"
            ) else { continue }

            for route in routes {
                let enrichment = RouteFavoriteEnrichment(
                    longName: Self.nonEmpty(route.routeLongName),
                    shortName: Self.nonEmpty(route.routeShortName),
                    color: Self.nonEmpty(route.routeColor)
                )
                enrichmentByRouteKey["\(networkId)-\(route.routeId)"] = enrichment
                if let short = enrichment.shortName {
                    enrichmentByShortKey["\(networkId)-\(short)"] = enrichment
                }
            }
        }

        return lines.map { line in
            let enrichment = enrichmentByRouteKey[line.id]
                ?? enrichmentByShortKey["\(line.networkId)-\(line.lineName)"]
                ?? RouteFavoriteEnrichment(longName: nil, shortName: nil, color: nil)
            return FavoriteLine(
                networkId: line.networkId,
                lineId: line.lineId,
                lineName: line.lineName,
                lineColor: line.lineColor,
                routeLongName: enrichment.longName,
                routeShortName: enrichment.shortName,
                routeColor: enrichment.color,
                idfmBadgeMode: enrichment.idfmBadgeMode
            )
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    func fetchFavoriteTrips(userId: String) async throws -> [FavoriteTrip] {
        try await fetchFavoriteTripRows(query: ["user_id": "eq.\(userId)"], order: "created_at.desc")
            .map(\.favorite)
    }

    func fetchFavoriteTripForTrip(userId: String, networkId: String, tripId: String) async throws -> FavoriteTrip? {
        try await fetchFavoriteTripRows(query: [
            "user_id": "eq.\(userId)",
            "network_id": "eq.\(networkId)",
            "trip_id": "eq.\(tripId)"
        ], order: "created_at.desc", limit: 1).first?.favorite
    }

    private func fetchFavoriteTripRows(
        query: [String: String], order: String? = nil, limit: Int? = nil
    ) async throws -> [FavoriteTripRow] {
        var missingColumns = Set<String>()
        while true {
            do {
                return try await fetch(
                    from: "favorite_trips", query: query,
                    select: favoriteTripSelect(excluding: missingColumns), order: order, limit: limit
                )
            } catch {
                // Uniquement les colonnes optionnelles réellement absentes : une
                // erreur réseau, RLS ou de décodage ne déclenche jamais une 2e lecture.
                guard let column = Self.missingFavoriteTripColumn(error),
                      missingColumns.insert(column).inserted else { throw error }
            }
        }
    }

    func addFavoriteTrip(
        userId: String,
        networkId: String,
        tripId: String,
        routeId: String,
        routeShortName: String?,
        routeColor: String?,
        routeTextColor: String?,
        tripHeadsign: String?,
        departureStopId: String,
        departureStopName: String,
        arrivalStopId: String,
        arrivalStopName: String,
        directionId: Int?,
        citywayVjourneyId: Int? = nil,
        scheduledDepartureTime: String? = nil,
        scheduledArrivalTime: String? = nil,
        alertPreferences: FavoriteTripAlertPreferences? = nil,
        replacing existingFavorite: FavoriteTrip? = nil
    ) async throws {
        if let existingFavorite {
            guard existingFavorite.networkId == networkId, existingFavorite.tripId == tripId else {
                throw FavoriteTripSaveError.differentTrip
            }
        }
        struct Body: Encodable {
            let user_id: String
            let network_id: String
            let trip_id: String
            let route_id: String
            let route_short_name: String?
            let route_color: String?
            let route_text_color: String?
            let trip_headsign: String?
            let departure_stop_id: String
            let departure_stop_name: String
            let arrival_stop_id: String
            let arrival_stop_name: String
            let direction_id: Int?
            var cityway_vjourney_id: Int?
            var scheduled_departure_time: String?
            var scheduled_arrival_time: String?
            let alert_preferences: FavoriteTripAlertPreferences?
        }
        var body = Body(
            user_id: userId, network_id: networkId, trip_id: tripId,
            route_id: routeId, route_short_name: routeShortName, route_color: routeColor,
            route_text_color: routeTextColor, trip_headsign: tripHeadsign,
            departure_stop_id: departureStopId, departure_stop_name: departureStopName,
            arrival_stop_id: arrivalStopId, arrival_stop_name: arrivalStopName,
            direction_id: directionId, cityway_vjourney_id: citywayVjourneyId,
            scheduled_departure_time: scheduledDepartureTime,
            scheduled_arrival_time: scheduledArrivalTime,
            // Les anciens appelants qui changent uniquement les arrêts conservent
            // les choix d'alerte déjà enregistrés.
            alert_preferences: alertPreferences ?? existingFavorite?.alertPreferences
        )
        var missingColumns = Set<String>()
        while true {
            do {
                if let existingFavorite {
                    // PATCH atomique : une erreur laisse le favori original intact.
                    try await patchFavoriteTrip(userId: userId, trip: existingFavorite, values: body)
                } else {
                    try await insert(into: "favorite_trips", values: body)
                }
                return
            } catch {
                guard let column = Self.missingFavoriteTripColumn(error),
                      missingColumns.insert(column).inserted else { throw error }
                switch column {
                case "alert_preferences":
                    // Ne jamais confirmer un enregistrement qui a perdu les jours
                    // ou les alertes choisis par l'utilisateur.
                    throw FavoriteTripSaveError.alertPreferencesUnavailable
                case "cityway_vjourney_id": body.cityway_vjourney_id = nil
                case "scheduled_departure_time": body.scheduled_departure_time = nil
                case "scheduled_arrival_time": body.scheduled_arrival_time = nil
                default: throw error
                }
            }
        }
    }

    func updateFavoriteTripAlertPreferences(
        userId: String, trip: FavoriteTrip, preferences: FavoriteTripAlertPreferences
    ) async throws {
        struct Body: Encodable { let alert_preferences: FavoriteTripAlertPreferences }
        do {
            try await patchFavoriteTrip(
                userId: userId, trip: trip, values: Body(alert_preferences: preferences)
            )
        } catch {
            if Self.missingFavoriteTripColumn(error) == "alert_preferences" {
                throw FavoriteTripSaveError.alertPreferencesUnavailable
            }
            throw error
        }
    }

    private func patchFavoriteTrip<T: Encodable>(
        userId: String, trip: FavoriteTrip, values: T
    ) async throws {
        var components = URLComponents(string: baseURL + "/favorite_trips")!
        components.queryItems = Self.favoriteTripIdentityQuery(userId: userId, trip: trip)
            .map { URLQueryItem(name: $0.key, value: $0.value) }
            + [URLQueryItem(name: "select", value: "trip_id")]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "PATCH"
        request.httpBody = try JSONEncoder().encode(values)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("return=representation", forHTTPHeaderField: "Prefer")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        let (data, response) = try await performRequest(request)
        try validate(response, data: data)
        // Une ligne supprimée sur un autre appareil ou refusée par RLS ne doit
        // pas être présentée comme modifiée avec succès (PATCH peut renvoyer []).
        let rows = try JSONDecoder().decode([[String: String]].self, from: data)
        guard rows.count == 1 else { throw FavoriteTripSaveError.favoriteNoLongerExists }
    }

    private static func favoriteTripIdentityQuery(userId: String, trip: FavoriteTrip) -> [String: String] {
        [
            "user_id": "eq.\(userId)",
            "network_id": "eq.\(trip.networkId)",
            "trip_id": "eq.\(trip.tripId)",
            "departure_stop_id": "eq.\(trip.departureStopId)",
            "arrival_stop_id": "eq.\(trip.arrivalStopId)"
        ]
    }

    private static func missingFavoriteTripColumn(_ error: Error) -> String? {
        guard case let SupabaseError.apiError(status, code, message, details) = error,
              [400, 404].contains(status),
              code == "42703" || code == "PGRST204" else { return nil }
        let description = [message, details].compactMap { $0 }.joined(separator: " ").lowercased()
        guard description.contains("favorite_trips") else { return nil }
        return ["alert_preferences", "cityway_vjourney_id", "scheduled_departure_time", "scheduled_arrival_time"]
            .first { description.contains($0) }
    }

    private func favoriteTripSelect(excluding columns: Set<String> = []) -> String {
        [
            "network_id", "trip_id", "route_id", "route_short_name", "route_color", "route_text_color",
            "trip_headsign", "departure_stop_id", "departure_stop_name", "arrival_stop_id", "arrival_stop_name",
            "direction_id", "cityway_vjourney_id", "scheduled_departure_time", "scheduled_arrival_time",
            "alert_preferences", "created_at"
        ].filter { !columns.contains($0) }.joined(separator: ",")
    }

    func removeFavoriteTrip(
        userId: String,
        networkId: String,
        tripId: String,
        departureStopId: String,
        arrivalStopId: String
    ) async throws {
        // URLComponents conserve les identifiants opérateur contenant &, + ou #.
        try await delete(from: "favorite_trips", query: [
            "user_id": "eq.\(userId)", "network_id": "eq.\(networkId)", "trip_id": "eq.\(tripId)",
            "departure_stop_id": "eq.\(departureStopId)", "arrival_stop_id": "eq.\(arrivalStopId)"
        ])
    }

    // MARK: - Generic REST

    private func legacyGTFSQuery(table: String, query: [String: String]) async throws -> [String: String] {
        // Agency names/types and provider settings remain in Supabase after a
        // timetable migration, just like network logos and descriptions. Only
        // the old schedule catalogue must be excluded from these reads.
        guard ["routes", "stops", "trips", "stop_times", "calendar", "calendar_dates", "shapes"].contains(table),
              Config.gtfsServiceURL != nil else { return query }
        if let filter = query["network_id"], filter.hasPrefix("eq.") {
            if try await GTFSAppSource.resolve(networkId: String(filter.dropFirst(3))) { throw GTFSAppDataError.inconsistentData }
            return query
        }
        _ = try await GTFSNetworkRegistry.shared.refresh()
        let ids = GTFSNetworkSelection.shared.networkIds.sorted().map { "\"" + $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }.joined(separator: ",")
        guard !ids.isEmpty else { return query }
        var result = query
        let exclusion = "network_id.not.in.(\(ids))"
        if let existing = query["and"] { result["and"] = "(\(exclusion),and\(existing))" }
        else { result["and"] = "(\(exclusion))" }
        return result
    }

    private func publishedBusStops(minLat: Double, maxLat: Double, minLon: Double, maxLon: Double) async throws -> [BusStop] {
        guard Config.gtfsServiceURL != nil else { return [] }
        guard [minLat, maxLat, minLon, maxLon].allSatisfy(\.isFinite), minLat <= maxLat, minLon <= maxLon else {
            throw GTFSAppDataError.rejectedRequest
        }
        let registry = try await GTFSNetworkRegistry.shared.refresh()
        var result: [BusStop] = []
        for network in registry.networks {
            let bounds = try await PublishedGTFSNetworkBounds.shared.bounds(networkId: network.networkId, version: network.version)
            guard PublishedGTFSGeography.intersects(bounds, minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon) else { continue }
            result += try await GTFSAppDataService.shared.busStops(networkId: network.networkId).filter {
                (minLat...maxLat).contains($0.stopLat) && (minLon...maxLon).contains($0.stopLon)
            }
        }
        guard PublishedGTFSGeography.publicationMatches(registry, try await GTFSNetworkRegistry.shared.refresh()) else {
            throw GTFSAppDataError.unavailableVersion
        }
        return result
    }


    func fetch<T: Decodable>(
        from table: String,
        query: [String: String] = [:],
        select: String = "*",
        order: String? = nil,
        limit: Int? = nil,
        offset: Int? = nil
    ) async throws -> [T] {
        let query = try await legacyGTFSQuery(table: table, query: query)
        var components = URLComponents(string: baseURL + "/\(table)")!
        var items: [URLQueryItem] = [URLQueryItem(name: "select", value: select)]
        for (key, value) in query {
            items.append(URLQueryItem(name: key, value: value))
        }
        if let order { items.append(URLQueryItem(name: "order", value: order)) }
        if let limit { items.append(URLQueryItem(name: "limit", value: "\(limit)")) }
        if let offset { items.append(URLQueryItem(name: "offset", value: "\(offset)")) }
        components.queryItems = items

        var request = URLRequest(url: components.url!)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")

        let (data, response) = try await performRequest(request)
        try validate(response, data: data)
        return try JSONDecoder.supabase.decode([T].self, from: data)
    }

    /// Passenger-visible operational changes are public reads, independent of
    /// an account's session. Never use this transport for profiles, favorites,
    /// admin lists or writes; errors remain errors so a failed read cannot restore a canceled trip.
    func fetchPublicTransitDisruptions<T: Decodable>(
        from table: String,
        query: [String: String] = [:],
        select: String = "*",
        order: String? = nil,
        limit: Int? = nil,
        offset: Int? = nil
    ) async throws -> [T] {
        let publicTables: Set<String> = ["cancelled_trips", "delayed_trips", "manual_stop_suppressions",
                                         "exceptional_terminus", "exceptional_departures"]
        let columns = select.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard publicTables.contains(table),
              let network = query["network_id"], network.hasPrefix("eq."), network.count > 3,
              query.keys.allSatisfy({ !["select", "order", "limit", "offset"].contains($0) }),
              !columns.isEmpty, columns.allSatisfy({ column in
                  column == "*" || (!column.isEmpty && column.utf8.allSatisfy {
                      (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95
                  })
              }), limit.map({ $0 > 0 && $0 <= 1000 }) ?? true,
              offset.map({ $0 >= 0 }) ?? true else { throw SupabaseError.httpError(400) }
        var components = URLComponents(string: baseURL + "/\(table)")!
        var items = [URLQueryItem(name: "select", value: columns.joined(separator: ","))]
        items += query.map { URLQueryItem(name: $0.key, value: $0.value) }
        if let order { items.append(URLQueryItem(name: "order", value: order)) }
        if let limit { items.append(URLQueryItem(name: "limit", value: String(limit))) }
        if let offset { items.append(URLQueryItem(name: "offset", value: String(offset))) }
        components.queryItems = items
        guard let url = components.url else { throw SupabaseError.httpError(400) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(Config.supabaseAnonKey)", forHTTPHeaderField: "Authorization")
        // Deliberately bypass performRequest: it attaches/refreshes the user's JWT.
        let (data, response) = try await URLSession.shared.data(for: request)
        try validate(response, data: data)
        return try JSONDecoder.supabase.decode([T].self, from: data)
    }

    /// Liste paginée avec total exact (header PostgREST `Content-Range`).
    func fetchWithTotalCount<T: Decodable>(
        from table: String,
        query: [String: String] = [:],
        select: String = "*",
        order: String? = nil,
        offset: Int? = nil,
        limit: Int? = nil
    ) async throws -> (items: [T], totalCount: Int) {
        let query = try await legacyGTFSQuery(table: table, query: query)
        var components = URLComponents(string: baseURL + "/\(table)")!
        var items: [URLQueryItem] = [URLQueryItem(name: "select", value: select)]
        for (key, value) in query {
            items.append(URLQueryItem(name: key, value: value))
        }
        if let order { items.append(URLQueryItem(name: "order", value: order)) }
        if let offset { items.append(URLQueryItem(name: "offset", value: "\(offset)")) }
        if let limit { items.append(URLQueryItem(name: "limit", value: "\(limit)")) }
        components.queryItems = items

        var request = URLRequest(url: components.url!)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("count=exact", forHTTPHeaderField: "Prefer")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")

        let (data, response) = try await performRequest(request)
        try validate(response, data: data)
        let total = Self.parseTotalCount(from: response) ?? 0
        let decoded = try JSONDecoder.supabase.decode([T].self, from: data)
        return (decoded, total)
    }

    /// Compte les lignes correspondant aux filtres (`Prefer: count=exact`).
    /// - Parameter selectColumn: colonne projetée pour le décompte (`id` par défaut ; ex. `network_id` pour `networks`).
    func count(from table: String, query: [String: String] = [:], selectColumn: String = "id") async throws -> Int {
        let query = try await legacyGTFSQuery(table: table, query: query)
        var components = URLComponents(string: baseURL + "/\(table)")!
        var items: [URLQueryItem] = [URLQueryItem(name: "select", value: selectColumn)]
        for (key, value) in query {
            items.append(URLQueryItem(name: key, value: value))
        }
        items.append(URLQueryItem(name: "limit", value: "0"))
        components.queryItems = items

        var request = URLRequest(url: components.url!)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("count=exact", forHTTPHeaderField: "Prefer")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")

        let (data, response) = try await performRequest(request)
        try validate(response, data: data)
        return Self.parseTotalCount(from: response) ?? 0
    }

    /// Mise à jour REST (PATCH).
    func update<T: Encodable>(from table: String, query: [String: String], values: T) async throws {
        var components = URLComponents(string: baseURL + "/\(table)")!
        components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: components.url!)
        request.httpMethod = "PATCH"
        request.httpBody = try JSONEncoder().encode(values)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("return=minimal", forHTTPHeaderField: "Prefer")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        let (_, response) = try await performRequest(request)
        try validate(response)
    }

    /// Suppression REST (nécessite droits RLS / admin).
    func delete(from table: String, query: [String: String]) async throws {
        var components = URLComponents(string: baseURL + "/\(table)")!
        components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }

        var request = URLRequest(url: components.url!)
        request.httpMethod = "DELETE"
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")

        let (data, response) = try await performRequest(request)
        try validate(response, data: data)
    }

    private static func parseTotalCount(from response: URLResponse) -> Int? {
        guard let http = response as? HTTPURLResponse,
              let header = http.value(forHTTPHeaderField: "Content-Range") else { return nil }
        let parts = header.split(separator: "/")
        guard parts.count == 2, let total = Int(parts[1]) else { return nil }
        return total
    }

    private struct StopMapStopRow: Decodable {
        let stopId: String
        let stopName: String
        let stopLat: Double
        let stopLon: Double
    }

    struct NetworkMapSummaryRow: Decodable {
        let networkId: String
        let stopCount: Int
        let centroidLat: Double
        let centroidLon: Double
    }

    /// Centroïdes et effectifs par réseau — une requête SQL, pas de chargement de tous les arrêts.
    func fetchNetworkMapSummaries() async throws -> [NetworkMapSummaryDTO] {
        let registry = Config.gtfsServiceURL == nil ? nil : try await GTFSNetworkRegistry.shared.refresh()
        let rows: [NetworkMapSummaryRow] = try await rpc("stopmap_get_network_summaries", params: [:])
        var result = rows.filter { !GTFSAppSource.isEnabled(networkId: $0.networkId) }.map {
            NetworkMapSummaryDTO(networkId: $0.networkId, stopCount: $0.stopCount, centroidLat: $0.centroidLat, centroidLon: $0.centroidLon)
        }
        for network in registry?.networks ?? [] {
            let bounds = try await PublishedGTFSNetworkBounds.shared.bounds(networkId: network.networkId, version: network.version)
            guard bounds.count > 0, let latitude = bounds.centerLat, let longitude = bounds.centerLon else { continue }
            result.append(NetworkMapSummaryDTO(networkId: network.networkId, stopCount: bounds.count,
                centroidLat: latitude, centroidLon: longitude))
        }
        if let registry, !PublishedGTFSGeography.publicationMatches(registry, try await GTFSNetworkRegistry.shared.refresh()) {
            throw GTFSAppDataError.unavailableVersion
        }
        return result
    }

    private struct StopMapBBoxRow: Decodable {
        let stopId: String
        let networkId: String
        let stopName: String
        let stopLat: Double
        let stopLon: Double
    }

    /// Arrêts visibles dans la bbox carte (RPC indexée, limitée côté serveur).
    func fetchStopsInBBox(
        minLat: Double,
        maxLat: Double,
        minLon: Double,
        maxLon: Double,
        limit: Int = 1200
    ) async throws -> [BusStop] {
        let cap = max(50, min(limit, 2500))
        let legacy: [BusStop] = try await fetch(from: "stops", query: [
            "and": "(stop_lat.gte.\(minLat),stop_lat.lte.\(maxLat),stop_lon.gte.\(minLon),stop_lon.lte.\(maxLon))"
        ], select: "stop_id,network_id,stop_name,stop_lat,stop_lon,stop_code,location_type,parent_station", limit: cap)
        let published = try await publishedBusStops(minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon)
        let rows = Array((published + legacy).prefix(cap))
        return rows.compactMap { row -> BusStop? in
            guard (-90.0...90.0).contains(row.stopLat),
                  (-180.0...180.0).contains(row.stopLon) else { return nil }
            return BusStop(
                stopId: row.stopId,
                networkId: row.networkId,
                stopName: row.stopName,
                stopLat: row.stopLat,
                stopLon: row.stopLon,
                stopCode: nil,
                locationType: nil,
                parentStation: nil
            )
        }
    }

    /// Arrêts d'un réseau via RPC `stopmap_get_stops` (index réseau, plus rapide que la pagination REST).
    func fetchBusStopsForNetwork(_ networkId: String) async throws -> [BusStop] {
        if try await GTFSAppSource.resolve(networkId: networkId) { return try await GTFSAppDataService.shared.busStops(networkId: networkId) }
        let rows: [StopMapStopRow] = try await rpc(
            "stopmap_get_stops",
            params: ["p_network_id": networkId],
            order: "stop_name"
        )
        return rows.compactMap { row -> BusStop? in
            guard (-90.0...90.0).contains(row.stopLat),
                  (-180.0...180.0).contains(row.stopLon) else { return nil }
            return BusStop(
                stopId: row.stopId,
                networkId: networkId,
                stopName: row.stopName,
                stopLat: row.stopLat,
                stopLon: row.stopLon,
                stopCode: nil,
                locationType: nil,
                parentStation: nil
            )
        }
    }

    /// Charge tous les arrêts réseau par réseau via RPC `stopmap_get_stops`.
    /// Filtre uniquement les coordonnées invalides et dédoublonne par couple (network_id, stop_id).
    func fetchAllBusStops(batchSize: Int = 1200, maxRecords: Int = 300000) async throws -> [BusStop] {
        let cap = max(1200, maxRecords)

        let networks: [BusNetwork] = try await fetch(
            from: "networks",
            select: "network_id,network_name,network_description,region",
            order: "network_id"
        )

        var allStops: [BusStop] = []
        allStops.reserveCapacity(min(cap, 40_000))
        var seen = Set<String>()

        try await withThrowingTaskGroup(of: [BusStop].self) { group in
            for network in try await GTFSAppSource.includingNetworks(in: networks) {
                group.addTask {
                    try await self.fetchBusStopsForNetwork(network.networkId)
                }
            }
            for try await batch in group {
                for stop in batch {
                    let uniqueKey = "\(stop.networkId)|\(stop.stopId)"
                    guard seen.insert(uniqueKey).inserted else { continue }
                    allStops.append(stop)
                    if allStops.count >= cap { break }
                }
            }
        }

        allStops.sort {
            if $0.networkId == $1.networkId {
                return $0.stopName.localizedCaseInsensitiveCompare($1.stopName) == .orderedAscending
            }
            return $0.networkId.localizedCaseInsensitiveCompare($1.networkId) == .orderedAscending
        }

        return allStops
    }

    /// Arrêts dans un rayon autour d'un point (bbox PostgREST + filtre distance côté client).
    func fetchBusStopsNear(
        coordinate: CLLocationCoordinate2D,
        radiusMeters: CLLocationDistance,
        limit: Int = 200
    ) async throws -> [BusStop] {
        try await fetchBusStopsNearWithCity(
            coordinate: coordinate,
            radiusMeters: radiusMeters,
            limit: limit
        ).map(\.stop)
    }

    /// Comme `fetchBusStopsNear`, avec la colonne `city` pour l’aperçu recherche GPS.
    func fetchBusStopsNearWithCity(
        coordinate: CLLocationCoordinate2D,
        radiusMeters: CLLocationDistance,
        limit: Int = 200
    ) async throws -> [(stop: BusStop, city: String?)] {
        let cap = max(20, min(limit, 2500))
        let latDelta = radiusMeters / 111_320.0
        let cosLat = max(0.05, abs(cos(coordinate.latitude * .pi / 180)))
        let lonDelta = radiusMeters / (111_320.0 * cosLat)
        let minLat = coordinate.latitude - latDelta
        let maxLat = coordinate.latitude + latDelta
        let minLon = coordinate.longitude - lonDelta
        let maxLon = coordinate.longitude + lonDelta

        struct Row: Decodable {
            let stopId: String
            let networkId: String
            let stopName: String
            let stopLat: Double
            let stopLon: Double
            let city: String?
            let stopCode: String?
            let locationType: Int?
            let parentStation: String?
        }

        let andFilter = "(stop_lat.gte.\(minLat),stop_lat.lte.\(maxLat),stop_lon.gte.\(minLon),stop_lon.lte.\(maxLon))"
        let rows: [Row] = try await fetch(
            from: "stops",
            query: ["and": andFilter],
            select: "stop_id,network_id,stop_name,stop_lat,stop_lon,city,stop_code,location_type,parent_station",
            limit: cap * 3
        )

        let origin = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        var seen = Set<String>()
        let published = try await publishedBusStops(minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon)
        let combined = rows + published.map { Row(stopId: $0.stopId, networkId: $0.networkId, stopName: $0.stopName, stopLat: $0.stopLat, stopLon: $0.stopLon, city: $0.city, stopCode: $0.stopCode, locationType: $0.locationType, parentStation: $0.parentStation) }
        return combined
            .compactMap { row -> (stop: BusStop, city: String?)? in
                guard (-90.0...90.0).contains(row.stopLat),
                      (-180.0...180.0).contains(row.stopLon) else { return nil }
                let key = "\(row.networkId)|\(row.stopId)"
                guard seen.insert(key).inserted else { return nil }
                let loc = CLLocation(latitude: row.stopLat, longitude: row.stopLon)
                guard loc.distance(from: origin) <= radiusMeters else { return nil }
                let stop = BusStop(
                    stopId: row.stopId,
                    networkId: row.networkId,
                    stopName: row.stopName,
                    stopLat: row.stopLat,
                    stopLon: row.stopLon,
                    stopCode: row.stopCode,
                    locationType: row.locationType,
                    parentStation: row.parentStation,
                    city: row.city
                )
                return (stop, row.city)
            }
            .sorted {
                let d0 = CLLocation(latitude: $0.stop.stopLat, longitude: $0.stop.stopLon).distance(from: origin)
                let d1 = CLLocation(latitude: $1.stop.stopLat, longitude: $1.stop.stopLon).distance(from: origin)
                return d0 < d1
            }
            .prefix(cap)
            .map { $0 }
    }

    /// Tous les arrêts dans le rayon (jusqu'à `maxTotal`), sans tronquer aux N plus proches.
    /// Utile pour les hubs multi-réseaux où un réseau dominant ne doit pas masquer les autres.
    func fetchBusStopsInHubRadius(
        coordinate: CLLocationCoordinate2D,
        radiusMeters: CLLocationDistance,
        maxTotal: Int = 400
    ) async throws -> [BusStop] {
        let cap = max(50, min(maxTotal, 500))
        let latDelta = radiusMeters / 111_320.0
        let cosLat = max(0.05, abs(cos(coordinate.latitude * .pi / 180)))
        let lonDelta = radiusMeters / (111_320.0 * cosLat)
        let minLat = coordinate.latitude - latDelta
        let maxLat = coordinate.latitude + latDelta
        let minLon = coordinate.longitude - lonDelta
        let maxLon = coordinate.longitude + lonDelta

        let andFilter = "(stop_lat.gte.\(minLat),stop_lat.lte.\(maxLat),stop_lon.gte.\(minLon),stop_lon.lte.\(maxLon))"
        let rows: [BusStop] = try await fetch(
            from: "stops",
            query: ["and": andFilter],
            select: "stop_id,network_id,stop_name,stop_lat,stop_lon,stop_code,location_type,parent_station",
            limit: cap * 3
        )

        let origin = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        var seen = Set<String>()
        let published = try await publishedBusStops(minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon)
        let inRadius = (rows + published)
            .filter { stop in
                guard (-90.0...90.0).contains(stop.stopLat), (-180.0...180.0).contains(stop.stopLon) else { return false }
                let key = "\(stop.networkId)|\(stop.stopId)"
                guard seen.insert(key).inserted else { return false }
                let loc = CLLocation(latitude: stop.stopLat, longitude: stop.stopLon)
                return loc.distance(from: origin) <= radiusMeters
            }
            .sorted {
                let d0 = CLLocation(latitude: $0.stopLat, longitude: $0.stopLon).distance(from: origin)
                let d1 = CLLocation(latitude: $1.stopLat, longitude: $1.stopLon).distance(from: origin)
                return d0 < d1
            }

        guard inRadius.count > cap else { return inRadius }

        let byNetwork = Dictionary(grouping: inRadius) {
            $0.networkId
        }
        var result: [BusStop] = []
        var picked = Set<String>()
        var networkKeys = byNetwork.keys.sorted()

        // Au moins un arrêt par réseau, puis remplissage équitable.
        for netKey in networkKeys {
            guard let closest = byNetwork[netKey]?.first else { continue }
            let key = "\(closest.networkId)|\(closest.stopId)"
            guard picked.insert(key).inserted else { continue }
            result.append(closest)
        }

        var networkQueues = networkKeys.compactMap { key -> (String, ArraySlice<BusStop>)? in
            guard let stops = byNetwork[key], stops.count > 1 else { return nil }
            return (key, stops.dropFirst())
        }

        while result.count < cap, !networkQueues.isEmpty {
            var advanced = false
            networkQueues = networkQueues.compactMap { netKey, queue in
                var remaining = queue
                while let stop = remaining.first {
                    remaining = remaining.dropFirst()
                    let key = "\(stop.networkId)|\(stop.stopId)"
                    if picked.insert(key).inserted {
                        result.append(stop)
                        advanced = true
                        break
                    }
                }
                return remaining.isEmpty ? nil : (netKey, remaining)
            }
            if !advanced { break }
        }

        return result.sorted {
            let d0 = CLLocation(latitude: $0.stopLat, longitude: $0.stopLon).distance(from: origin)
            let d1 = CLLocation(latitude: $1.stopLat, longitude: $1.stopLon).distance(from: origin)
            return d0 < d1
        }
    }

    // MARK: - Device tokens (APNs push)

    func upsertDeviceToken(userId: String, token: String) async throws {
        struct Body: Encodable {
            let user_id: String
            let device_id: String
            let token: String
            let platform: String
            let updated_at: String
        }
        let formatter = ISO8601DateFormatter()
        let body = Body(
            user_id: userId,
            device_id: try KeychainHelper.getPersistentDeviceId(),
            token: token,
            platform: "ios",
            updated_at: formatter.string(from: Date())
        )
        let data = try JSONEncoder().encode(body)
        // on_conflict sur device_id seul : 1 ligne par appareil physique, user_id mis à jour au login
        var request = URLRequest(url: URL(string: baseURL + "/device_tokens?on_conflict=device_id")!)
        request.httpMethod = "POST"
        request.httpBody = data
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("resolution=merge-duplicates", forHTTPHeaderField: "Prefer")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        let (_, response) = try await performRequest(request)
        try validate(response)
    }

    // MARK: - User Notifications (inbox server-side)

    struct UserNotificationRow: Decodable {
        let id: String
        let title: String
        let body: String
        let type: String?
        let networkId: String?
        let routeId: String?
        let tripId: String?
        let ticketId: String?
        let ticketNumber: String?
        let bannerAlertId: Int?
        let externalDisruptionId: String?
        let isRead: Bool
        let createdAt: String
    }

    /// Récupère les notifications non lues depuis Supabase.
    func fetchUnreadNotifications(userId: String) async throws -> [UserNotificationRow] {
        let rows: [UserNotificationRow] = try await fetch(
            from: "user_notifications",
            query: ["user_id": "eq.\(userId)", "is_read": "eq.false"],
            order: "created_at.desc",
            limit: 50
        )
        return rows
    }

    /// Corps complet d'une notif (même déjà lue) via external_disruption_id ou titre.
    func fetchNotificationBody(
        userId: String,
        externalDisruptionId: String?,
        title: String
    ) async throws -> String? {
        if let ext = externalDisruptionId, !ext.isEmpty {
            let rows: [UserNotificationRow] = try await fetch(
                from: "user_notifications",
                query: [
                    "user_id": "eq.\(userId)",
                    "external_disruption_id": "eq.\(ext)",
                ],
                order: "created_at.desc",
                limit: 1
            )
            if let body = rows.first?.body, !body.isEmpty { return body }
        }
        guard !title.isEmpty else { return nil }
        let rows: [UserNotificationRow] = try await fetch(
            from: "user_notifications",
            query: [
                "user_id": "eq.\(userId)",
                "title": "eq.\(title)",
            ],
            order: "created_at.desc",
            limit: 1
        )
        return rows.first?.body
    }

    /// Supprime une notification de la DB par son ID Supabase.
    func deleteNotification(supabaseId: String) async throws {
        var request = URLRequest(url: URL(string: baseURL + "/user_notifications?id=eq.\(supabaseId)")!)
        request.httpMethod = "DELETE"
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        let (data, response) = try await performRequest(request)
        try validate(response, data: data)
    }

    /// Supprime toutes les notifications de l'user en DB.
    func deleteAllNotifications(userId: String) async throws {
        var request = URLRequest(url: URL(string: baseURL + "/user_notifications?user_id=eq.\(userId)")!)
        request.httpMethod = "DELETE"
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        let (data, response) = try await performRequest(request)
        try validate(response, data: data)
    }

    /// Marque toutes les notifications de l'user comme lues en DB.
    func markAllNotificationsRead(userId: String) async throws {
        struct Body: Encodable { let is_read: Bool }
        let body = try JSONEncoder().encode(Body(is_read: true))
        var request = URLRequest(url: URL(string: baseURL + "/user_notifications?user_id=eq.\(userId)&is_read=eq.false")!)
        request.httpMethod = "PATCH"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        // performRequest ajoute automatiquement le Bearer token (nécessaire pour RLS)
        let (data, response) = try await performRequest(request)
        try validate(response, data: data)
    }

    /// Remet à 0 le badge de l'utilisateur dans user_badge (1 ligne par user).
    func resetUserBadge(userId: String) async throws {
        struct Body: Encodable { let count: Int }
        let data = try JSONEncoder().encode(Body(count: 0))
        var request = URLRequest(url: URL(string: baseURL + "/user_badge?user_id=eq.\(userId)")!)
        request.httpMethod = "PATCH"
        request.httpBody = data
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        let (_, response) = try await performRequest(request)
        try validate(response)
    }

    func deleteDeviceToken(userId: String, token: String) async throws {
        var request = URLRequest(
            url: URL(string: baseURL + "/device_tokens?user_id=eq.\(userId)&token=eq.\(token)")!
        )
        request.httpMethod = "DELETE"
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(effectiveToken)", forHTTPHeaderField: "Authorization")
        let (_, response) = try await performRequest(request)
        try validate(response)
    }

    /// Supprime un device token uniquement par sa valeur, sans connaître le user_id.
    /// Utilisé au logout (currentUser peut déjà être nil à ce moment).
    /// Nécessite que RLS autorise la suppression par token — ou utilise le Bearer encore valide.
    func deleteDeviceTokenByValue(token: String) async throws {
        var request = URLRequest(
            url: URL(string: baseURL + "/device_tokens?token=eq.\(token)")!
        )
        request.httpMethod = "DELETE"
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        // performRequest ajoute le Bearer token encore valide à cet instant
        let (data, response) = try await performRequest(request)
        try validate(response, data: data)
    }

    func insert<T: Encodable>(into table: String, values: T) async throws {
        let body = try JSONEncoder().encode(values)
        var request = URLRequest(url: URL(string: baseURL + "/\(table)")!)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("return=minimal", forHTTPHeaderField: "Prefer")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")

        let (data, response) = try await performRequest(request)
        try validate(response, data: data)
    }

    /// Upsert générique : POST avec `on_conflict` dans l'URL et `resolution=merge-duplicates`.
    func upsert(into table: String, values: Data, onConflict conflict: String) async throws {
        let encoded = conflict.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? conflict
        var request = URLRequest(url: URL(string: baseURL + "/\(table)?on_conflict=\(encoded)")!)
        request.httpMethod = "POST"
        request.httpBody = values
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("resolution=merge-duplicates,return=minimal", forHTTPHeaderField: "Prefer")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")

        let (data, response) = try await performRequest(request)
        try validate(response, data: data)
    }

    // MARK: - Route stops (longest trip = tous les arrêts de la ligne)

    /// - `preferAll: true`  → `get_route_all_stops` (toutes directions) puis fallback longest
    /// - `preferAll: false` → `get_route_longest_trip_stops` (terminus) puis fallback all
    func fetchRouteAllStops(networkId: String, routeId: String, preferAll: Bool = true) async throws -> [MapStopItem] {
        if try await GTFSAppSource.resolve(networkId: networkId) {
            return try await GTFSAppDataService.shared.routeStops(networkId: networkId, routeId: routeId).compactMap { row in
                guard let id = row.stopId, let lat = row.stops?.stopLat, let lon = row.stops?.stopLon else { return nil }
                return MapStopItem(stopId: id, stopName: row.stops?.stopName ?? id, city: row.stops?.city, stopLat: lat, stopLon: lon, stopSequence: row.stopSequence ?? 0, cityIsExplicit: true)
            }
        }
        let cacheKey = "\(networkId)|\(routeId)|all=\(preferAll)"
        if let cached = routeStopsCache[cacheKey],
           Date().timeIntervalSince(cached.fetchedAt) < routeMapGeometryTTL,
           !cached.stops.isEmpty {
            return cached.stops
        }
        if let ongoing = ongoingRouteStops[cacheKey] {
            return await ongoing.value
        }

        let task = Task { [self] in
            await self.loadRouteAllStopsUncached(
                networkId: networkId,
                routeId: routeId,
                preferAll: preferAll
            )
        }
        ongoingRouteStops[cacheKey] = task
        let stops = await task.value
        ongoingRouteStops[cacheKey] = nil
        if !stops.isEmpty {
            routeStopsCache[cacheKey] = (stops, Date())
        }
        return stops
    }

    private func loadRouteAllStopsUncached(
        networkId: String,
        routeId: String,
        preferAll: Bool
    ) async -> [MapStopItem] {
        let rpcs: [String] = preferAll
            ? ["get_route_all_stops", "get_route_longest_trip_stops"]
            : ["get_route_longest_trip_stops", "get_route_all_stops"]
        for rpcName in rpcs {
            let urlStr = baseURL + "/rpc/\(rpcName)"
            var request = URLRequest(url: URL(string: urlStr)!)
            request.httpMethod = "POST"
            request.httpBody = try? JSONSerialization.data(withJSONObject: [
                "p_network_id": networkId,
                "p_route_id": routeId
            ])
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")

            guard let (data, response) = try? await performRequest(request),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
            else { continue }

            // Conserver les doublons sur le trip le plus long (boucle : même arrêt départ/arrivée).
            let preserveDuplicates = rpcName == "get_route_longest_trip_stops"
            var seen = Set<String>()
            let stops = rows.compactMap { row -> MapStopItem? in
                guard let lat = (row["stop_lat"] as? NSNumber)?.doubleValue,
                      let lon = (row["stop_lon"] as? NSNumber)?.doubleValue,
                      let stopId = row["stop_id"] as? String
                else { return nil }
                if !preserveDuplicates, !seen.insert(stopId).inserted { return nil }
                return MapStopItem(
                    stopId: stopId,
                    stopName: row["stop_name"] as? String ?? "",
                    city: row["city"] as? String,
                    stopLat: lat,
                    stopLon: lon,
                    stopSequence: row["stop_sequence"] as? Int ?? 0
                )
            }
            if !stops.isEmpty {
                print("🗺 \(rpcName): \(stops.count) arrêts uniques chargés")
                // Pour longest_trip, trier par séquence ; pour all_stops, conserver l'ordre du RPC
                return rpcName == "get_route_longest_trip_stops"
                    ? stops.sorted { $0.stopSequence < $1.stopSequence }
                    : stops
            }
        }
        return []
    }

    // MARK: - Shapes (GTFS)

    /// Tracés d'une ligne — même cascade que `Horaires/map.js` (bus-connect) :
    /// cached → optimized → plan_interactif_shapes → get_route_all_shapes.
    func fetchRouteShapes(
        networkId: String,
        routeId: String,
        routeShortName: String? = nil,
        allowMapboxGeneration: Bool = true
    ) async throws -> [[CLLocationCoordinate2D]] {
        if try await GTFSAppSource.resolve(networkId: networkId) { return try await GTFSAppDataService.shared.routeShapes(networkId: networkId, routeId: routeId) }
        // Réseaux avec shapes embarquées (ex. KEOL) : JSON local, pas de réseau.
        let manualShapes = manualRouteShapesFallback(networkId: networkId, routeShortName: routeShortName)
        if !manualShapes.isEmpty { return manualShapes }

        let cacheKey = "\(networkId)|\(routeId)|mapbox=\(allowMapboxGeneration)"
        if let cached = routeShapesCache[cacheKey],
           Date().timeIntervalSince(cached.fetchedAt) < routeMapGeometryTTL,
           !cached.shapes.isEmpty {
            return cached.shapes
        }
        if let ongoing = ongoingRouteShapes[cacheKey] {
            return await ongoing.value
        }

        let task = Task { [self] in
            await self.loadRouteShapesUncached(
                networkId: networkId,
                routeId: routeId,
                routeShortName: routeShortName,
                allowMapboxGeneration: allowMapboxGeneration
            )
        }
        ongoingRouteShapes[cacheKey] = task
        let shapes = await task.value
        ongoingRouteShapes[cacheKey] = nil
        if !shapes.isEmpty {
            routeShapesCache[cacheKey] = (shapes, Date())
            // Même géométrie utile quel que soit allowMapbox (évite un 2e fetch).
            let altKey = "\(networkId)|\(routeId)|mapbox=\(!allowMapboxGeneration)"
            if routeShapesCache[altKey] == nil {
                routeShapesCache[altKey] = (shapes, Date())
            }
        }
        return shapes
    }

    private func loadRouteShapesUncached(
        networkId: String,
        routeId: String,
        routeShortName: String?,
        allowMapboxGeneration: Bool
    ) async -> [[CLLocationCoordinate2D]] {
        let routeIds = [routeId]

        // get_route_all_shapes en premier : conçu pour retourner toutes les directions (aller+retour).
        // Les RPCs plan_interactif_* peuvent ne contenir qu'une seule direction si le cache
        // a été construit depuis un seul trip.
        if let allShapes = try? await fetchAllShapesViaRouteRPC(networkId: networkId, routeId: routeId),
           !allShapes.isEmpty {
            return allShapes
        }

        let rpcChain = [
            "plan_interactif_shapes_cached",
            "plan_interactif_shapes_optimized",
            "plan_interactif_shapes",
        ]

        for rpcName in rpcChain {
            if let shapes = await fetchPlanInteractifRouteShapes(
                rpcName: rpcName,
                networkId: networkId,
                routeIds: routeIds
            ), !shapes.isEmpty {
                return shapes
            }
        }

        #if !WIDGET_EXTENSION
        // ILE : toujours Mapbox si les RPC GTFS sont vides (shapes absents en base).
        let shouldGenerate = allowMapboxGeneration
            || RouteShapeGenerator.usesGeneratedShapes(networkId: networkId)
        if shouldGenerate {
            let generated = await RouteShapeGenerator.generateShapesForRoute(
                networkId: networkId,
                routeId: routeId
            )
            if !generated.isEmpty { return generated }
        }
        #endif

        return manualRouteShapesFallback(networkId: networkId, routeShortName: routeShortName)
    }

    #if !WIDGET_EXTENSION
    /// Un trip représentatif par direction (génération de tracés ILE, comme bus-connect map.js).
    func fetchRepresentativeTripIdsPerDirection(networkId: String, routeId: String) async -> [String] {
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) {
                let trips = try await GTFSAppDataService.shared.trips(networkId: networkId, routeId: routeId, directionId: nil, date: Date())
                var byDirection: [Int: String] = [:]
                for trip in trips where byDirection[trip.directionId ?? 0] == nil { byDirection[trip.directionId ?? 0] = trip.tripId }
                return byDirection.keys.sorted().compactMap { byDirection[$0] }
            }
        } catch { return [] }
        struct TripRow: Decodable {
            let tripId: String
            let directionId: Int?
        }
        let trips: [TripRow] = (try? await fetch(
            from: "trips",
            query: ["network_id": "eq.\(networkId)", "route_id": "eq.\(routeId)"],
            select: "trip_id,direction_id",
            order: "direction_id",
            limit: 500
        )) ?? []

        var byDirection: [Int: String] = [:]
        for trip in trips {
            let direction = trip.directionId ?? 0
            if byDirection[direction] == nil {
                byDirection[direction] = trip.tripId
            }
        }
        return byDirection.keys.sorted().compactMap { byDirection[$0] }
    }
    #endif

    private func fetchPlanInteractifRouteShapes(
        rpcName: String,
        networkId: String,
        routeIds: [String]
    ) async -> [[CLLocationCoordinate2D]]? {
        let urlStr = baseURL + "/rpc/\(rpcName)"
        var request = URLRequest(url: URL(string: urlStr)!)
        request.httpMethod = "POST"
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "p_network_id": networkId,
            "p_route_ids": routeIds,
        ])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")

        guard let (data, response) = try? await performRequest(request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              !rows.isEmpty
        else { return nil }

        return Self.parsePlanInteractifCoordinatesRows(rows)
    }

    private func fetchAllShapesViaRouteRPC(
        networkId: String,
        routeId: String
    ) async throws -> [[CLLocationCoordinate2D]] {
        let urlStr = baseURL + "/rpc/get_route_all_shapes"
        var request = URLRequest(url: URL(string: urlStr)!)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "p_network_id": networkId,
            "p_route_id": routeId,
        ])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")

        let (data, response) = try await performRequest(request)
        try validate(response, data: data)

        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        return rows.compactMap { row -> [CLLocationCoordinate2D]? in
            Self.parseCoordinatePairs(row["coordinates"])
        }.filter { !$0.isEmpty }
    }

    private static func parsePlanInteractifCoordinatesRows(
        _ rows: [[String: Any]]
    ) -> [[CLLocationCoordinate2D]] {
        var polylines: [[CLLocationCoordinate2D]] = []
        for row in rows {
            guard let raw = row["coordinates"] else { continue }
            polylines.append(contentsOf: parseNestedCoordinates(raw))
        }
        return polylines.filter { $0.count >= 2 }
    }

    private static func parseNestedCoordinates(_ raw: Any) -> [[CLLocationCoordinate2D]] {
        if let nested = raw as? [[[Any]]] {
            return nested.compactMap { parseCoordinatePairs($0) }.filter { $0.count >= 2 }
        }
        if let pairs = raw as? [[Any]], let polyline = parseCoordinatePairs(pairs), polyline.count >= 2 {
            return [polyline]
        }
        if let jsonString = raw as? String,
           let data = jsonString.data(using: .utf8),
           let decoded = try? JSONSerialization.jsonObject(with: data) {
            return parseNestedCoordinates(decoded)
        }
        return []
    }

    private static func parseCoordinatePairs(_ raw: Any?) -> [CLLocationCoordinate2D]? {
        guard let pairs = raw as? [[Any]] else { return nil }
        let points = pairs.compactMap { pair -> CLLocationCoordinate2D? in
            guard let lon = (pair[safe: 0] as? NSNumber)?.doubleValue,
                  let lat = (pair[safe: 1] as? NSNumber)?.doubleValue else { return nil }
            return CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
        return points.isEmpty ? nil : points
    }

    private func manualRouteShapesFallback(
        networkId: String,
        routeShortName: String?
    ) -> [[CLLocationCoordinate2D]] {
        #if WIDGET_EXTENSION
        return []
        #else
        return ManualNetworkShapes.routeShapes(networkId: networkId, routeShortName: routeShortName)
        #endif
    }

    /// Arrêts d'un réseau (requête légère, affichage immédiat du plan interactif).
    func fetchNetworkMapStops(networkId: String) async throws -> [NetworkMapStop] {
        if try await GTFSAppSource.resolve(networkId: networkId) {
            return try await GTFSAppDataService.shared.busStops(networkId: networkId).map { NetworkMapStop(stopId: $0.stopId, stopName: $0.stopName, stopLat: $0.stopLat, stopLon: $0.stopLon, city: $0.city) }
        }
        struct Row: Decodable {
            let stopId: String
            let stopName: String
            let stopLat: Double
            let stopLon: Double
        }
        let rows: [Row] = try await fetch(
            from: "stops",
            query: [
                "network_id": "eq.\(networkId)",
                "stop_lat": "not.is.null",
                "stop_lon": "not.is.null",
            ],
            select: "stop_id,stop_name,stop_lat,stop_lon"
        )
        return rows.map {
            NetworkMapStop(
                stopId: $0.stopId,
                stopName: $0.stopName,
                stopLat: $0.stopLat,
                stopLon: $0.stopLon
            )
        }
    }

    /// Plan interactif réseau — RPC `get_network_map_data_light` (TUM, sans shapes lourds).
    /// N'utilise pas `get_network_map_data` (bus-connect) pour ne pas casser le site React.
    func fetchNetworkMapData(networkId: String, forceRefresh: Bool = false) async throws -> NetworkMapData {
        if try await GTFSAppSource.resolve(networkId: networkId) { return try await GTFSAppDataService.shared.networkMapData(networkId: networkId) }
        if !forceRefresh,
           let cached = networkMapDataCache[networkId],
           Date().timeIntervalSince(cached.fetchedAt) < networkMapCacheTTL {
            return cached.data
        }

        let data: NetworkMapData
        do {
            data = try await rpcOne("get_network_map_data_light", params: ["p_network_id": networkId])
        } catch {
            let reason = Self.isStatementTimeout(error) ? "timeout" : "erreur RPC"
            print("⚠️ get_network_map_data_light \(reason), fallback léger…")
            data = await fetchNetworkMapDataFallback(networkId: networkId)
        }

        networkMapDataCache[networkId] = (data, Date())
        return data
    }

    /// Préchauffe le cache plan interactif (comme bus-connect) pendant la liste des lignes.
    func prefetchNetworkMapData(networkId: String) async {
        _ = try? await fetchNetworkMapData(networkId: networkId)
    }

    /// Cache mémoire plan interactif (affichage instantané si préchargé depuis la liste des lignes).
    func cachedNetworkMapData(networkId: String) async -> NetworkMapData? {
        guard !GTFSAppSource.isEnabled(networkId: networkId) else { return nil }
        guard let cached = networkMapDataCache[networkId],
              Date().timeIntervalSince(cached.fetchedAt) < networkMapCacheTTL else {
            return nil
        }
        return cached.data
    }

    private static func isStatementTimeout(_ error: Error) -> Bool {
        let message = String(describing: error).lowercased()
        return message.contains("57014")
            || message.contains("statement timeout")
            || message.contains("canceling statement")
    }

    /// Fallback léger : routes + arrêts + mapping shape_ids (sans agrégation shapes).
    private func fetchNetworkMapDataFallback(networkId: String) async -> NetworkMapData {
        struct RouteRow: Decodable {
            let routeId: String
            let routeShortName: String?
            let routeLongName: String?
            let routeColor: String?
            let routeTextColor: String?
            let routeType: Int?
            let etat: Int?
        }
        struct TripShapeRow: Decodable {
            let routeId: String
            let shapeId: String?
        }

        let routes: [NetworkMapRoute] = await {
            let rows: [RouteRow] = (try? await fetch(
                from: "routes",
                query: ["network_id": "eq.\(networkId)"],
                select: "route_id,route_short_name,route_long_name,route_color,route_text_color,route_type,etat"
            )) ?? []
            return rows
                .filter { $0.etat == nil || $0.etat == 1 }
                .map {
                    NetworkMapRoute(
                        routeId: $0.routeId,
                        routeShortName: $0.routeShortName,
                        routeLongName: $0.routeLongName,
                        routeColor: $0.routeColor,
                        routeTextColor: $0.routeTextColor,
                        routeType: $0.routeType
                    )
                }
        }()

        let stops: [NetworkMapStop] = (try? await fetchNetworkMapStops(networkId: networkId)) ?? []

        var routeShapeIds: [String: Set<String>] = [:]
        var page = 0
        let pageSize = 1000
        while true {
            let rows: [TripShapeRow] = (try? await fetch(
                from: "trips",
                query: [
                    "network_id": "eq.\(networkId)",
                    "shape_id": "not.is.null",
                ],
                select: "route_id,shape_id",
                limit: pageSize,
                offset: page * pageSize
            )) ?? []
            guard !rows.isEmpty else { break }
            for row in rows {
                guard let shapeId = row.shapeId, !shapeId.isEmpty else { continue }
                routeShapeIds[row.routeId, default: []].insert(shapeId)
            }
            if rows.count < pageSize { break }
            page += 1
        }

        let routeShapes = routeShapeIds.map { routeId, shapeIds in
            NetworkMapRouteShape(routeId: routeId, shapeIds: Array(shapeIds))
        }

        print("✅ Network map fallback léger: \(routes.count) lignes, \(stops.count) arrêts")
        return NetworkMapData(
            routes: routes,
            stops: stops,
            routeShapes: routeShapes,
            shapes: [:]
        )
    }

    /// Tracés par lots via plan_interactif_shapes_* puis get_route_all_shapes (toutes directions).
    func fetchPlanInteractifPolylinesByRoute(
        networkId: String,
        routeIds: [String],
        batchSize: Int = 20
    ) async -> [String: [[CLLocationCoordinate2D]]] {
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) {
                var result: [String: [[CLLocationCoordinate2D]]] = [:]
                for routeId in Set(routeIds) {
                    try Task.checkCancellation()
                    result[routeId] = try await GTFSAppDataService.shared.routeShapes(networkId: networkId, routeId: routeId)
                }
                return result
            }
        } catch { return [:] }
        let ids = Array(Set(routeIds.filter { !$0.isEmpty }))
        guard !ids.isEmpty else { return [:] }

        // Réseaux avec shapes embarquées (ex. KEOL) : les RPCs réseau retournent des tracés
        // incorrects. On construit le résultat depuis le JSON local via routeShortName.
        if ManualNetworkShapes.usesManualShapes(networkId: networkId) {
            return [:]
        }

        var result: [String: [[CLLocationCoordinate2D]]] = [:]
        var index = ids.startIndex
        while index < ids.endIndex {
            let end = ids.index(index, offsetBy: batchSize, limitedBy: ids.endIndex) ?? ids.endIndex
            let batch = Array(ids[index..<end])
            index = end

            let rpcChain = [
                "plan_interactif_shapes_cached",
                "plan_interactif_shapes_optimized",
                "plan_interactif_shapes",
            ]
            for rpcName in rpcChain {
                guard let rows = await fetchPlanInteractifShapeRows(
                    rpcName: rpcName,
                    networkId: networkId,
                    routeIds: batch
                ), !rows.isEmpty else { continue }

                for row in rows {
                    guard let routeId = row["route_id"] as? String,
                          let polylines = fetchPlanInteractifRouteShapesFromRow(row),
                          !polylines.isEmpty
                    else { continue }
                    result[routeId] = polylines
                }
                break
            }
        }

        // Compléter les lignes manquantes via get_route_all_shapes — en petits lots.
        // (Avant : 1 TaskGroup parallèle pour TOUTES les lignes → freeze / saturation réseau.)
        let missing = ids.filter { result[$0] == nil }
        var cursor = missing.startIndex
        let rpcBatch = 4
        while cursor < missing.endIndex {
            let end = missing.index(cursor, offsetBy: rpcBatch, limitedBy: missing.endIndex) ?? missing.endIndex
            let batch = Array(missing[cursor..<end])
            cursor = end
            await withTaskGroup(of: (String, [[CLLocationCoordinate2D]]?).self) { group in
                for routeId in batch {
                    group.addTask {
                        let allShapes = try? await self.fetchAllShapesViaRouteRPC(
                            networkId: networkId,
                            routeId: routeId
                        )
                        return (routeId, allShapes)
                    }
                }
                for await (routeId, allShapes) in group {
                    guard let allShapes, !allShapes.isEmpty else { continue }
                    result[routeId] = allShapes
                }
            }
        }

        return result
    }

    private func fetchPlanInteractifShapeRows(
        rpcName: String,
        networkId: String,
        routeIds: [String]
    ) async -> [[String: Any]]? {
        let urlStr = baseURL + "/rpc/\(rpcName)"
        var request = URLRequest(url: URL(string: urlStr)!)
        request.httpMethod = "POST"
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "p_network_id": networkId,
            "p_route_ids": routeIds,
        ])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")

        guard let (data, response) = try? await performRequest(request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              !rows.isEmpty
        else { return nil }
        return rows
    }

    private func fetchPlanInteractifRouteShapesFromRow(
        _ row: [String: Any]
    ) -> [[CLLocationCoordinate2D]]? {
        Self.parsePlanInteractifCoordinatesRows([row])
    }

    /// Mapping arrêt → lignes (RPC `get_stop_route_mapping`, fallback paginé, cache 10 min).
    func fetchStopRouteMapping(networkId: String, forceRefresh: Bool = false) async -> [String: Set<String>] {
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) { return try await GTFSAppDataService.shared.stopRouteMapping(networkId: networkId) }
        } catch { return [:] }
        if !forceRefresh,
           let cached = stopRouteMappingCache[networkId],
           Date().timeIntervalSince(cached.fetchedAt) < networkMapCacheTTL {
            return cached.mapping
        }

        let urlStr = baseURL + "/rpc/get_stop_route_mapping"
        var request = URLRequest(url: URL(string: urlStr)!)
        request.httpMethod = "POST"
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["p_network_id": networkId])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")

        if let (data, response) = try? await performRequest(request),
           let http = response as? HTTPURLResponse,
           (200..<300).contains(http.statusCode) {
            let mapping = Self.parseStopRouteMappingJSON(data)
            if !mapping.isEmpty {
                print("✅ Stop-route mapping RPC: \(mapping.count) arrêts")
                stopRouteMappingCache[networkId] = (mapping, Date())
                return mapping
            }
            if let body = String(data: data, encoding: .utf8) {
                print("⚠️ Stop-route mapping RPC vide:", body.prefix(200))
            }
        }

        print("⚠️ Stop-route mapping RPC indisponible, fallback paginé…")
        return await fetchStopRouteMappingFallback(networkId: networkId)
    }

    private static func parseStopRouteMappingJSON(_ data: Data) -> [String: Set<String>] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [:] }

        if let jsonString = root as? String,
           let nested = jsonString.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: nested) as? [String: Any] {
            return parseStopRouteMappingDict(parsed)
        }

        if let dict = root as? [String: Any] {
            return parseStopRouteMappingDict(dict)
        }

        return [:]
    }

    private static func parseStopRouteMappingDict(_ dict: [String: Any]) -> [String: Set<String>] {
        var mapping: [String: Set<String>] = [:]
        mapping.reserveCapacity(dict.count)
        for (stopId, value) in dict {
            if let routeIds = value as? [String] {
                mapping[stopId] = Set(routeIds)
            } else if let routeIds = value as? [Any] {
                let strings = routeIds.compactMap { $0 as? String }
                if !strings.isEmpty {
                    mapping[stopId] = Set(strings)
                }
            }
        }
        return mapping
    }

    private func fetchStopRouteMappingFallback(networkId: String) async -> [String: Set<String>] {
        struct TripRouteRow: Decodable {
            let tripId: String
            let routeId: String
        }
        struct StopTimeRow: Decodable {
            let stopId: String
            let tripId: String
        }

        var tripToRoute: [String: String] = [:]
        var page = 0
        let pageSize = 1000
        while true {
            let rows: [TripRouteRow] = (try? await fetch(
                from: "trips",
                query: ["network_id": "eq.\(networkId)"],
                select: "trip_id,route_id",
                limit: pageSize,
                offset: page * pageSize
            )) ?? []
            guard !rows.isEmpty else { break }
            for row in rows {
                tripToRoute[row.tripId] = row.routeId
            }
            if rows.count < pageSize { break }
            page += 1
        }

        guard !tripToRoute.isEmpty else { return [:] }

        var mapping: [String: Set<String>] = [:]
        page = 0
        while true {
            let rows: [StopTimeRow] = (try? await fetch(
                from: "stop_times",
                query: ["network_id": "eq.\(networkId)"],
                select: "stop_id,trip_id",
                limit: pageSize,
                offset: page * pageSize
            )) ?? []
            guard !rows.isEmpty else { break }
            for row in rows {
                guard let routeId = tripToRoute[row.tripId] else { continue }
                mapping[row.stopId, default: []].insert(routeId)
            }
            if rows.count < pageSize { break }
            page += 1
        }

        print("✅ Stop-route mapping fallback: \(mapping.count) arrêts")
        stopRouteMappingCache[networkId] = (mapping, Date())
        return mapping
    }

    // MARK: - RPC

    /// Récupère les détails d'un véhicule (marque + modèle) depuis la table
    /// `vehicle_details`. Suit le même contrat que bus-connect : la table est
    /// indexée par (network_id, vehicle_id). Renvoie `nil` si introuvable.
    func fetchVehicleDetails(networkId: String, vehicleId: String) async -> VehicleDetails? {
        let trimmedId = vehicleId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedId.isEmpty else { return nil }
        let rows: [VehicleDetails] = (try? await fetch(
            from: "vehicle_details",
            query: [
                "network_id": "eq.\(networkId)",
                "vehicle_id": "eq.\(trimmedId)"
            ],
            select: "vehicle_id,brand,model,vehicle_type",
            limit: 1
        )) ?? []
        return rows.first
    }

    /// Routes GTFS par identifiants (couleur, nom, type).
    func fetchRoutes(networkId: String, routeIds: [String]) async -> [BusRoute] {
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) {
                let wanted = Set(routeIds)
                return try await GTFSAppDataService.shared.routes(networkId: networkId).filter { wanted.contains($0.routeId) }
            }
        } catch { return [] }
        let ids = Array(Set(routeIds.filter { !$0.isEmpty }))
        guard !ids.isEmpty else { return [] }
        if IDFMTransportSource.matches(networkId) {
            let wanted = Set(ids)
            return ((try? await IDFMTransportService.shared.routes()) ?? []).filter { wanted.contains($0.routeId) }
        }

        var all: [BusRoute] = []
        let chunkSize = 40
        for chunkStart in stride(from: 0, to: ids.count, by: chunkSize) {
            let chunk = Array(ids[chunkStart..<min(chunkStart + chunkSize, ids.count)])
            let csv = chunk.joined(separator: ",")
            let rows: [BusRoute] = (try? await fetch(
                from: "routes",
                query: [
                    "network_id": "eq.\(networkId)",
                    "route_id": "in.(\(csv))"
                ],
                select: "route_id,network_id,route_short_name,route_long_name,route_desc,route_type,route_color,route_text_color,etat,display_order,route_sort_order",
                limit: chunk.count
            )) ?? []
            all.append(contentsOf: rows)
        }
        return all
    }

    /// Batch-fetches vehicle types for a list of vehicle IDs.
    /// Returns a dictionary mapping vehicleId -> vehicle_type string.
    func fetchVehicleTypes(networkId: String, vehicleIds: [String]) async -> [String: String] {
        guard !vehicleIds.isEmpty else { return [:] }
        let ids = vehicleIds.filter { !$0.isEmpty }
        guard !ids.isEmpty else { return [:] }

        struct VehicleTypeRow: Decodable {
            let vehicleId: String
            let vehicleType: String?
        }

        let csvIds = ids.joined(separator: ",")
        let rows: [VehicleTypeRow] = (try? await fetch(
            from: "vehicle_details",
            query: [
                "network_id": "eq.\(networkId)",
                "vehicle_id": "in.(\(csvIds))"
            ],
            select: "vehicle_id,vehicle_type"
        )) ?? []
        var result: [String: String] = [:]
        for row in rows {
            result[row.vehicleId] = row.vehicleType ?? "bus"
        }
        return result
    }

    /// Types d'objet SIRI FR (2ᵉ segment de `OPERATOR:ObjectType:ID:LOC`).
    /// Aligné BusConnect-RN `SIRI_OBJECT_TYPES`.
    private static let siriObjectTypes: Set<String> = [
        "VehicleJourney", "DatedVehicleJourney", "Line", "StopPoint", "StopPlace",
        "JourneyPattern", "Operator", "CourseOfJourney", "Vehicle",
        "DestinationDisplay", "Quay", "ScheduledStopPoint", "ServiceJourney", "Route",
    ]

    /// Extrait l'ID métier d'un trip/route/stop SIRI/GTFS-RT (aligné RN `shortId`).
    ///
    /// - SIRI / NeTEx `…:ObjectType:ID:LOC` → avant-dernier segment
    /// - Arrêts ATOUMOD `FR:…:ZE:ID:ATOUMOD036` → **conservés** (sinon le match
    ///   GTFS et les retards timeline cassent : séquences RT ≠ séquences GTFS)
    /// - Pysae multi-`:` (`trip:10:28:7`) → conservés
    /// - Ne coupe **pas** sur une horloge embarquée `HH:MM` (Lignes d'Azur)
    static func normalizedTripId(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if containsEmbeddedClockTime(trimmed) {
            return trimmed
        }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
            .map(String.init)
        guard parts.count > 1 else { return trimmed }

        if parts.count >= 4 {
            let last = parts[parts.count - 1]
            let objectType = parts[1]
            if last == "LOC" || siriObjectTypes.contains(objectType) {
                let candidate = parts[parts.count - 2]
                if !candidate.isEmpty { return candidate }
            }
            // GTFS multi-segments (Pysae, arrêts FR:…:ATOUMOD…) — garder brut.
            return trimmed
        }

        if parts.count == 3 {
            let head = parts[0].lowercased()
            if head == "trip" || head == "route" || head == "stop" {
                return trimmed
            }
            return parts[parts.count - 1]
        }

        // 2 segments : `vehicle:uuid`, `agency:id` → dernier
        return parts[1]
    }

    /// Correspondance route feed RT ↔ `route_id` GTFS (Astrobus ATOUMOD, etc.).
    /// `shortId` du flux (`513177…`) doit matcher le GTFS complet
    /// (`ATOUMOD036:Line:513177…:LOC`) — l'égalité stricte vidait le compteur
    /// « Plan interactif ».
    static func routeIdsMatch(_ lhs: String?, _ rhs: String?) -> Bool {
        let a = lhs?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let b = rhs?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !a.isEmpty, !b.isEmpty else { return false }
        return tripIdsMatch(a, b)
    }

    /// `true` si l'identifiant contient une heure `H:MM` / `HH:MM` bordée par
    /// `-` / `_` (format GTFS Lignes d'Azur), et non un préfixe SIRI `A:B:C:D`.
    static func containsEmbeddedClockTime(_ value: String) -> Bool {
        value.range(
            of: #"(?:^|[\-_])\d{1,2}:\d{2}(?:[\-_]|$)"#,
            options: .regularExpression
        ) != nil
    }

    /// Correspondance trip feed RT ↔ trip_id GTFS en base (TimetableView / RouteMapView).
    static func tripIdsMatch(_ lhs: String, _ rhs: String) -> Bool {
        let a = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a.caseInsensitiveCompare(b) == .orderedSame { return true }
        // IDs horloge embarquée : exact (ou normalisé = identité) uniquement.
        // Le match par composant sur un suffixe `04-ETE…` renvoyait de fausses
        // courses Lignes d'Azur.
        if containsEmbeddedClockTime(a) || containsEmbeddedClockTime(b) {
            if let na = normalizedTripId(a), let nb = normalizedTripId(b),
               na.caseInsensitiveCompare(nb) == .orderedSame {
                return true
            }
            return false
        }
        if containsAsIdComponent(a, b) || containsAsIdComponent(b, a) { return true }
        if let na = normalizedTripId(a), let nb = normalizedTripId(b) {
            if na.caseInsensitiveCompare(nb) == .orderedSame { return true }
            if containsAsIdComponent(na, nb) || containsAsIdComponent(nb, na) { return true }
        }
        return false
    }

    /// Choisit le `trip_id` GTFS canonique pour un id feed — refuse l'ambiguïté
    /// fuzzy (`first(where:)` qui prenait une course au hasard).
    static func canonicalTripId(for feedTripId: String, among trips: [String]) -> String? {
        let feed = feedTripId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !feed.isEmpty else { return nil }
        if let exact = trips.first(where: { $0.caseInsensitiveCompare(feed) == .orderedSame }) {
            return exact
        }
        let matches = trips.filter { tripIdsMatch(feed, $0) }
        if matches.count == 1 { return matches[0] }
        let feedNorm = normalizedTripId(feed) ?? feed
        if let preferred = matches.first(where: {
            let a = normalizedTripId($0) ?? $0
            return a.caseInsensitiveCompare(feedNorm) == .orderedSame
        }) {
            return preferred
        }
        return nil
    }

    /// Course GTFS à un arrêt + heure (HH:MM), pour un favori enregistré depuis Cityway.
    func lookupTripId(
        networkId: String,
        routeId: String,
        stopId: String,
        clock: String,
        directionId: Int? = nil,
        headsign: String? = nil,
        serviceDate: Date? = nil
    ) async -> String? {
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) {
                guard let serviceDate else { return nil }
                let departures = try await GTFSAppDataService.shared.departures(networkId: networkId, stopIds: [stopId], serviceDate: GTFSAppSource.serviceDateString(on: serviceDate))
                let candidates = departures.filter { $0.routeId == routeId && $0.stopId == stopId && Self.clocksMatch($0.departureTime, clock) }
                var ids = Set<String>()
                for candidate in candidates {
                    guard let trip = try await GTFSAppDataService.shared.lookupTrip(networkId: networkId, tripId: candidate.tripId),
                        directionId == nil || (trip.directionId ?? 0) == directionId else { continue }
                    if let headsign, !headsign.isEmpty, !trip.matchesHeadsign(headsign) { continue }
                    ids.insert(candidate.tripId)
                }
                return ids.count == 1 ? ids.first : nil
            }
        } catch { return nil }
        // Un fichier d'arrêt peut réunir plusieurs calendriers. Une identité
        // datée doit être validée par les courses actives du jour demandé.
        if serviceDate == nil, await BusScheduleService.shared.supportsStorage(networkId: networkId) {
            if let id = await lookupTripIdFromStorage(
                networkId: networkId,
                routeId: routeId,
                stopId: stopId,
                clock: clock,
                headsign: headsign
            ) {
                return id
            }
        }

        let patterns = Self.clockLikePatterns(clock, includeNextDay: serviceDate != nil)
        guard !patterns.isEmpty else { return nil }
        let orParts = patterns.flatMap { pattern in
            ["departure_time.like.\(pattern)", "arrival_time.like.\(pattern)"]
        }
        struct StopTimeTripRow: Decodable {
            let tripId: String
            let departureTime: String?
            let arrivalTime: String?
        }
        let rows: [StopTimeTripRow] = (try? await fetch(
            from: "stop_times",
            query: [
                "network_id": "eq.\(networkId)",
                "stop_id": "eq.\(stopId)",
                "or": "(\(orParts.joined(separator: ",")))",
            ],
            select: "trip_id,departure_time,arrival_time",
            limit: serviceDate == nil ? 40 : 201
        )) ?? []
        if let serviceDate {
            // Un résultat tronqué ne prouve pas qu'une course est unique.
            guard rows.count <= 200, !rows.isEmpty else { return nil }
            let candidateIds = Set(rows.map(\.tripId))
            let directions = directionId.map { [$0] } ?? [0, 1]
            var active: [AvailableTrip] = []
            for direction in directions {
                guard let trips = await activeTripIdentityCandidates(
                    networkId: networkId,
                    routeId: routeId,
                    directionId: direction,
                    serviceDate: serviceDate
                ) else { return nil }
                active.append(contentsOf: trips)
            }
            var seen = Set<String>()
            var matches = active.filter {
                candidateIds.contains($0.tripId) && seen.insert($0.tripId).inserted
            }
            if matches.count > 1, let headsign,
               !headsign.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let needle = Self.normalizedFavoriteName(headsign)
                let headed = matches.filter {
                    Self.normalizedFavoriteName($0.tripHeadsign ?? "") == needle
                }
                if !headed.isEmpty { matches = headed }
            }
            return matches.count == 1 ? matches[0].tripId : nil
        }
        let candidateIds = Array(Set(rows.map(\.tripId))).prefix(40)
        guard !candidateIds.isEmpty else { return nil }

        struct TripMeta: Decodable {
            let tripId: String
            let routeId: String?
            let directionId: Int?
            let tripHeadsign: String?
        }
        let inList = candidateIds.map { id in
            let escaped = id
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\""
        }.joined(separator: ",")
        let trips: [TripMeta] = (try? await fetch(
            from: "trips",
            query: [
                "network_id": "eq.\(networkId)",
                "trip_id": "in.(\(inList))",
            ],
            select: "trip_id,route_id,direction_id,trip_headsign",
            limit: 40
        )) ?? []
        var matches = trips.filter { trip in
            guard let tripRoute = trip.routeId else { return false }
            return Self.routeIdsMatch(tripRoute, routeId)
        }
        if matches.isEmpty { return nil }
        if let directionId {
            let directed = matches.filter { $0.directionId == nil || $0.directionId == directionId }
            if !directed.isEmpty { matches = directed }
        }
        if let headsign, !headsign.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let needle = Self.normalizedFavoriteName(headsign)
            let headed = matches.filter {
                Self.normalizedFavoriteName($0.tripHeadsign ?? "") == needle
            }
            if headed.count == 1 { return headed[0].tripId }
            if !headed.isEmpty { matches = headed }
        }
        if matches.count == 1 { return matches[0].tripId }
        return matches.first?.tripId
    }

    private var tripIdentityCandidatesCache: [String: (trips: [AvailableTrip], fetchedAt: Date)] = [:]
    private var ongoingTripIdentityCandidates: [String: Task<[AvailableTrip]?, Never>] = [:]

    /// Ne mémorise que l'identité GTFS, jamais les annulations ou les retards.
    private func activeTripIdentityCandidates(
        networkId: String,
        routeId: String,
        directionId: Int,
        serviceDate: Date
    ) async -> [AvailableTrip]? {
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) { return try await GTFSAppDataService.shared.trips(networkId: networkId, routeId: routeId, directionId: directionId, date: serviceDate) }
        } catch { return nil }
        // Cette méthode est aussi compilée par le widget, sans les extensions UI.
        let dayFormatter = DateFormatter()
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.dateFormat = "yyyyMMdd"
        let day = dayFormatter.string(from: serviceDate)
        let key = "\(networkId)|\(routeId)|\(directionId)|\(day)"
        if let cached = tripIdentityCandidatesCache[key],
           Date().timeIntervalSince(cached.fetchedAt) < 300 {
            return cached.trips
        }
        if let task = ongoingTripIdentityCandidates[key] { return await task.value }
        let dayOfWeek = Calendar.current.component(.weekday, from: serviceDate) - 1
        let task = Task<[AvailableTrip]?, Never> {
            guard let rows: [AvailableTrip] = try? await self.rpc(
                "get_available_trips",
                params: [
                    "p_network_id": networkId,
                    "p_route_id": routeId,
                    "p_direction_id": String(directionId),
                    "p_current_date": day,
                    "p_day_of_week": String(dayOfWeek)
                ],
                order: nil
            ) else { return nil }
            return rows.filter {
                ($0.networkId == nil || $0.networkId == networkId)
                    && ($0.routeId == nil || $0.routeId == routeId)
                    && ($0.directionId == nil || $0.directionId == directionId)
            }
        }
        ongoingTripIdentityCandidates[key] = task
        let result = await task.value
        ongoingTripIdentityCandidates[key] = nil
        if let result, !result.isEmpty {
            tripIdentityCandidatesCache[key] = (result, Date())
            if tripIdentityCandidatesCache.count > 16,
               let oldest = tripIdentityCandidatesCache.min(by: { $0.value.fetchedAt < $1.value.fetchedAt })?.key {
                tripIdentityCandidatesCache[oldest] = nil
            }
        } else {
            // Une absence transitoire de calendrier reste réessayable.
            tripIdentityCandidatesCache[key] = nil
        }
        return result
    }

    private func lookupTripIdFromStorage(
        networkId: String,
        routeId: String,
        stopId: String,
        clock: String,
        headsign: String?
    ) async -> String? {
        guard let file = try? await BusScheduleService.shared.loadStopSchedule(
            networkId: networkId,
            stopId: stopId
        ) else { return nil }
        var matches = file.departures.filter {
            Self.routeIdsMatch($0.routeId, routeId) && Self.clocksMatch($0.departureTime, clock)
        }
        if matches.isEmpty { return nil }
        if let headsign, !headsign.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let needle = Self.normalizedFavoriteName(headsign)
            let headed = matches.filter {
                Self.normalizedFavoriteName($0.tripHeadsign ?? "") == needle
            }
            if !headed.isEmpty { matches = headed }
        }
        if matches.count == 1 { return matches[0].tripId }
        return matches.first?.tripId
    }

    private static func clockLikePatterns(_ clock: String, includeNextDay: Bool = false) -> [String] {
        let parts = clock.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return [] }
        let hour = parts[0]
        let minute = parts[1]
        guard (0...47).contains(hour), (0...59).contains(minute) else { return [] }
        // Cityway affiche 00:30 pour une course GTFS à 24:30 du jour de service.
        let hours = includeNextDay && hour < 24 ? [hour, hour + 24] : [hour]
        var patterns = Set<String>()
        for value in hours {
            patterns.insert(String(format: "%02d:%02d:*", value, minute))
            patterns.insert(String(format: "%d:%02d:*", value, minute))
        }
        return Array(patterns)
    }

    static func clocksMatch(_ lhs: String, _ rhs: String) -> Bool {
        let a = lhs.split(separator: ":").compactMap { Int($0) }
        let b = rhs.split(separator: ":").compactMap { Int($0) }
        guard a.count >= 2, b.count >= 2 else { return false }
        return a[0] == b[0] && a[1] == b[1]
    }

    private static func normalizedFavoriteName(_ raw: String) -> String {
        raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    /// `needle` apparaît dans `haystack` comme composant délimité (`AXO:31272`,
    /// `1_31272_0`) et non comme simple suite de caractères : sans cette borne,
    /// `31272` « matche » la course `3127` du même réseau, et on lit alors les
    /// horaires d'un autre trajet.
    private static func containsAsIdComponent(_ haystack: String, _ needle: String) -> Bool {
        guard haystack.count > needle.count else { return false }
        func isIdChar(_ c: Character) -> Bool { c.isLetter || c.isNumber }
        var from = haystack.startIndex
        while let found = haystack.range(
            of: needle,
            options: .caseInsensitive,
            range: from..<haystack.endIndex
        ) {
            let leftOK = found.lowerBound == haystack.startIndex
                || !isIdChar(haystack[haystack.index(before: found.lowerBound)])
            let rightOK = found.upperBound == haystack.endIndex
                || !isIdChar(haystack[found.upperBound])
            if leftOK, rightOK { return true }
            guard found.lowerBound < haystack.endIndex else { break }
            from = haystack.index(after: found.lowerBound)
        }
        return false
    }

    private func tripIdFetchCandidates(
        networkId: String,
        rawTripId: String,
        routeId: String?
    ) async -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        func add(_ value: String?) {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return }
            guard seen.insert(value).inserted else { return }
            result.append(value)
        }

        add(rawTripId)
        add(Self.normalizedTripId(rawTripId))
        // Ne pas éclater `18:04` des trip_id Lignes d'Azur en faux candidats.
        if rawTripId.contains(":"), !Self.containsEmbeddedClockTime(rawTripId) {
            for part in rawTripId.split(separator: ":").map(String.init) where part.count > 2 {
                add(part)
            }
        }

        let needle = Self.normalizedTripId(rawTripId) ?? rawTripId
        if let routeId = routeId?.trimmingCharacters(in: .whitespacesAndNewlines), !routeId.isEmpty {
            struct TripRow: Decodable { let tripId: String }
            let trips: [TripRow] = (try? await fetch(
                from: "trips",
                query: ["network_id": "eq.\(networkId)", "route_id": "eq.\(routeId)"],
                select: "trip_id",
                limit: 500
            )) ?? []
            for row in trips where Self.tripIdsMatch(row.tripId, rawTripId) || Self.tripIdsMatch(row.tripId, needle) {
                add(row.tripId)
            }
        }
        return result
    }

    private func fetchTripStopTimesExact(networkId: String, tripId: String) async -> [VehicleStopRow] {
        struct RawRow: Decodable {
            let stopId: String?
            let stopSequence: Int
            let departureTime: String?
            let arrivalTime: String?
            let stops: StopEmbed?
            struct StopEmbed: Decodable {
                let stopName: String?
                let stopDesc: String?
                let city: String?
                let stopLat: Double?
                let stopLon: Double?
            }
        }
        let rows: [RawRow] = (try? await fetch(
            from: "stop_times",
            query: ["trip_id": "eq.\(tripId)", "network_id": "eq.\(networkId)"],
            select: "stop_id,stop_sequence,departure_time,arrival_time,stops(stop_name,stop_desc,city,stop_lat,stop_lon)",
            order: "stop_sequence"
        )) ?? []
        return rows.map { r in
            VehicleStopRow(
                sequence: r.stopSequence,
                stopId: r.stopId,
                stopName: r.stops?.stopName ?? "?",
                stopDesc: r.stops?.stopDesc,
                city: r.stops?.city,
                lat: r.stops?.stopLat,
                lon: r.stops?.stopLon,
                scheduledTime: r.departureTime ?? r.arrivalTime ?? ""
            )
        }
    }

    /// Fetches stop_times with embedded stop info for a given trip (like bus-connect loadVehicleDetails).
    /// Essaie plusieurs variantes de `trip_id` (SIRI/GTFS-RT préfixés vs GTFS en base).
    func fetchTripStopTimes(networkId: String, tripId: String, routeId: String? = nil) async -> [VehicleStopRow] {
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) {
                return try await GTFSAppDataService.shared.tripStopTimes(networkId: networkId, tripId: tripId).map {
                    VehicleStopRow(sequence: $0.stopSequence ?? 0, stopId: $0.stopId, stopName: $0.stops?.stopName ?? "?",
                        stopDesc: $0.stops?.stopDesc, city: $0.stops?.city, lat: $0.stops?.stopLat, lon: $0.stops?.stopLon,
                        scheduledTime: $0.departureTime ?? $0.arrivalTime ?? "")
                }
            }
        } catch { return [] }
        let candidates = await tripIdFetchCandidates(
            networkId: networkId,
            rawTripId: tripId,
            routeId: routeId
        )
        for candidate in candidates {
            let rows = await fetchTripStopTimesExact(networkId: networkId, tripId: candidate)
            if !rows.isEmpty { return rows }
        }
        return []
    }

    private func fetchTripShapeExact(networkId: String, tripId: String) async -> [[CLLocationCoordinate2D]] {
        struct TripRow: Decodable { let shapeId: String? }
        let trips: [TripRow] = (try? await fetch(
            from: "trips",
            query: ["trip_id": "eq.\(tripId)", "network_id": "eq.\(networkId)"],
            select: "shape_id",
            limit: 1
        )) ?? []
        guard let shapeId = trips.first?.shapeId, !shapeId.isEmpty else { return [] }

        struct ShapeRow: Decodable {
            let shapePtLat: Double
            let shapePtLon: Double
        }
        // PostgREST coupe à ~1000 lignes par défaut : sans pagination, les longs
        // trajets (Amiens→Beauvais, etc.) perdent la fin du shape à la sélection bus.
        var coords: [CLLocationCoordinate2D] = []
        var page = 0
        let pageSize = 1000
        while true {
            let rows: [ShapeRow] = (try? await fetch(
                from: "shapes",
                query: ["shape_id": "eq.\(shapeId)", "network_id": "eq.\(networkId)"],
                select: "shape_pt_lat,shape_pt_lon",
                order: "shape_pt_sequence",
                limit: pageSize,
                offset: page * pageSize
            )) ?? []
            guard !rows.isEmpty else { break }
            coords.append(contentsOf: rows.map {
                CLLocationCoordinate2D(latitude: $0.shapePtLat, longitude: $0.shapePtLon)
            })
            if rows.count < pageSize { break }
            page += 1
        }
        return coords.count >= 2 ? [coords] : []
    }

    /// Tracé GTFS d'une course (shape_id du trip → points ordonnés).
    func fetchTripShape(
        networkId: String,
        tripId: String,
        routeId: String? = nil,
        routeShortName: String? = nil
    ) async -> [[CLLocationCoordinate2D]] {
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) { return try await GTFSAppDataService.shared.tripShapes(networkId: networkId, tripId: tripId) }
        } catch { return [] }
        let candidates = await tripIdFetchCandidates(
            networkId: networkId,
            rawTripId: tripId,
            routeId: routeId
        )
        for candidate in candidates {
            let shape = await fetchTripShapeExact(networkId: networkId, tripId: candidate)
            if !shape.isEmpty { return shape }
        }
        return manualRouteShapesFallback(networkId: networkId, routeShortName: routeShortName)
    }

    func fetchActiveVehicles(networkId: String, minutesAgo: Int = 5) async throws -> [ActiveVehiclePosition] {
        let rows: [ActiveVehiclePosition] = try await rpc(
            "get_active_vehicles_by_network",
            params: [
                "p_network_id": networkId,
                "p_minutes_ago": minutesAgo
            ]
        )
        return rows.filter { $0.coordinate != nil }
    }

    // MARK: - CONNECT+ supporters

    func fetchConnectPlusSupporters() async throws -> [ConnectPlusSupporter] {
        try await rpc("list_connect_plus_supporters", params: [:])
    }

    func fetchLatestConnectPlusSubscriber() async throws -> ConnectPlusSupporter? {
        let rows: [ConnectPlusSupporter] = try await rpc("get_latest_connect_plus_subscriber", params: [:])
        return rows.first
    }

    // MARK: - Support Tickets

    func getUserTickets(status: String? = nil) async throws -> [SupportTicket] {
        var params: [String: Any] = [:]
        if let status { params["p_status"] = status }
        return try await rpc("get_user_tickets", params: params)
    }

    func getTicketDetails(ticketId: Int) async throws -> TicketDetailsResponse {
        try await rpcOne("get_ticket_details", params: ["p_ticket_id": ticketId])
    }

    func createSupportTicket(
        subject: String,
        category: String,
        priority: String,
        initialMessage: String,
        networkId: String? = nil,
        routeId: String? = nil
    ) async throws -> String {
        struct Response: Decodable { let ticketNumber: String }
        var params: [String: Any] = [
            "p_subject": subject,
            "p_category": category,
            "p_priority": priority,
            "p_initial_message": initialMessage
        ]
        if let networkId { params["p_network_id"] = networkId }
        if let routeId { params["p_route_id"] = routeId }
        let result: Response = try await rpcOne("create_support_ticket", params: params)
        return result.ticketNumber
    }

    func addTicketMessage(
        ticketId: Int,
        message: String,
        isInternalNote: Bool = false,
        attachmentURLs: [String] = []
    ) async throws {
        let urlStr = baseURL + "/rpc/add_ticket_message"
        var request = URLRequest(url: URL(string: urlStr)!)
        request.httpMethod = "POST"
        let attachments = attachmentURLs.map { ["url": $0, "type": "image/jpeg"] }
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "p_ticket_id": ticketId,
            "p_message": message,
            "p_is_internal_note": isInternalNote,
            "p_attachments": attachments
        ])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        let (_, response) = try await performRequest(request)
        try validate(response)
    }

    // MARK: - Admin Support Tickets

    func adminGetTicketStats() async throws -> AdminTicketStats {
        try await rpcOne("admin_get_ticket_stats", params: [:])
    }

    func adminGetAllTickets(
        status: String? = nil,
        priority: String? = nil,
        category: String? = nil,
        limit: Int = 20,
        offset: Int = 0
    ) async throws -> AdminTicketsListResponse {
        var params: [String: Any] = [
            "p_limit": limit,
            "p_offset": offset
        ]
        if let status { params["p_status"] = status }
        if let priority { params["p_priority"] = priority }
        if let category { params["p_category"] = category }
        return try await rpcOne("admin_get_all_tickets", params: params)
    }

    func adminUpdateTicketStatus(ticketId: Int, status: String) async throws {
        struct Response: Decodable { let success: Bool? }
        let _: Response = try await rpcOne(
            "admin_update_ticket_status",
            params: ["p_ticket_id": ticketId, "p_status": status]
        )
    }

    func adminGetTicketDetails(ticketId: Int) async throws -> AdminTicketDetailsResponse {
        try await rpcOne("get_ticket_details", params: ["p_ticket_id": ticketId])
    }

    func updateTicketMessage(messageId: Int, newMessage: String) async throws {
        struct Response: Decodable { let success: Bool? }
        let _: Response = try await rpcOne(
            "update_ticket_message",
            params: ["p_message_id": messageId, "p_new_message": newMessage]
        )
    }

    func deleteTicketMessage(messageId: Int) async throws {
        struct Response: Decodable { let success: Bool? }
        let _: Response = try await rpcOne(
            "delete_ticket_message",
            params: ["p_message_id": messageId]
        )
    }

    func uploadInfoImage(pngData: Data, filename: String) async throws -> String {
        let path = "generated/\(filename)"
        let uploadURL = Config.supabaseURL + "/storage/v1/object/info-images/\(path)"

        var request = URLRequest(url: URL(string: uploadURL)!)
        request.httpMethod = "POST"
        request.httpBody = pngData
        request.setValue("image/png", forHTTPHeaderField: "Content-Type")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")

        let (_, response) = try await performRequest(request)
        try validate(response)

        return Config.supabaseURL + "/storage/v1/object/public/info-images/\(path)"
    }

    func uploadUserAvatar(userId: String, imageData: Data, mimeType: String) async throws -> String {
        let ext = mimeType.contains("png") ? "png" : "jpg"
        let path = "avatar_\(userId).\(ext)"
        let uploadURL = Config.supabaseURL + "/storage/v1/object/user-avatars/\(path)"

        var request = URLRequest(url: URL(string: uploadURL)!)
        request.httpMethod = "POST"
        request.httpBody = imageData
        request.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        request.setValue("true", forHTTPHeaderField: "x-upsert")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")

        let (_, response) = try await performRequest(request)
        try validate(response)

        return Config.supabaseURL + "/storage/v1/object/public/user-avatars/\(path)"
    }

    func updateUserAvatarUrl(userId: String, avatarUrl: String) async throws {
        struct PatchBody: Encodable {
            let avatar_url: String
        }
        let body = try JSONEncoder().encode(PatchBody(avatar_url: avatarUrl))
        var request = URLRequest(url: URL(string: baseURL + "/users?id=eq.\(userId)")!)
        request.httpMethod = "PATCH"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        let (_, response) = try await performRequest(request)
        try validate(response)
    }

    func uploadTicketAttachment(ticketId: Int, imageData: Data, mimeType: String) async throws -> String {
        let ext = mimeType.contains("png") ? "png" : "jpg"
        let filename = "\(ticketId)/\(UUID().uuidString).\(ext)"
        let uploadURL = Config.supabaseURL + "/storage/v1/object/ticket-attachments/\(filename)"

        var request = URLRequest(url: URL(string: uploadURL)!)
        request.httpMethod = "POST"
        request.httpBody = imageData
        request.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")

        let (_, response) = try await performRequest(request)
        try validate(response)

        return Config.supabaseURL + "/storage/v1/object/public/ticket-attachments/\(filename)"
    }

    func uploadMouvementSocialFile(
        mouvementSocialId: Int,
        fileName: String,
        data: Data,
        mimeType: String
    ) async throws -> String {
        let ext = (fileName as NSString).pathExtension.isEmpty ? "bin" : (fileName as NSString).pathExtension
        let storageName = "\(mouvementSocialId)_\(Int(Date().timeIntervalSince1970 * 1000))_\(UUID().uuidString.prefix(8)).\(ext)"
        let path = "attachments/\(storageName)"
        let encodedPath = path
            .split(separator: "/")
            .map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
            .joined(separator: "/")
        let uploadURL = Config.supabaseURL + "/storage/v1/object/mouvement-social-files/\(encodedPath)"

        var request = URLRequest(url: URL(string: uploadURL)!)
        request.httpMethod = "POST"
        request.httpBody = data
        request.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")

        let (responseData, response) = try await performRequest(request)
        try validate(response, data: responseData)

        return Config.supabaseURL + "/storage/v1/object/public/mouvement-social-files/\(encodedPath)"
    }

    func uploadNetworkBannerAlertFile(
        alertReseauId: Int,
        fileName: String,
        data: Data,
        mimeType: String
    ) async throws -> String {
        let ext = (fileName as NSString).pathExtension.isEmpty ? "bin" : (fileName as NSString).pathExtension
        let storageName = "\(alertReseauId)_\(Int(Date().timeIntervalSince1970 * 1000))_\(UUID().uuidString.prefix(8)).\(ext)"
        let path = "attachments/\(storageName)"
        let encodedPath = path
            .split(separator: "/")
            .map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
            .joined(separator: "/")
        let uploadURL = Config.supabaseURL + "/storage/v1/object/network-banner-files/\(encodedPath)"

        var request = URLRequest(url: URL(string: uploadURL)!)
        request.httpMethod = "POST"
        request.httpBody = data
        request.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")

        let (responseData, response) = try await performRequest(request)
        try validate(response, data: responseData)

        return Config.supabaseURL + "/storage/v1/object/public/network-banner-files/\(encodedPath)"
    }

    /// Insert REST avec retour de la ligne créée.
    func insertReturning<T: Encodable, R: Decodable>(into table: String, values: T) async throws -> R {
        let body = try JSONEncoder().encode(values)
        var request = URLRequest(url: URL(string: baseURL + "/\(table)")!)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("return=representation", forHTTPHeaderField: "Prefer")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")

        let (data, response) = try await performRequest(request)
        try validate(response, data: data)
        let rows = try JSONDecoder.supabase.decode([R].self, from: data)
        guard let first = rows.first else {
            throw SupabaseError.decodingError("Aucune ligne retournée après insertion")
        }
        return first
    }

    func markTicketAsRead(ticketId: Int) async throws {
        let urlStr = baseURL + "/rpc/mark_ticket_as_read"
        var request = URLRequest(url: URL(string: urlStr)!)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: ["p_ticket_id": ticketId])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        let (_, response) = try await performRequest(request)
        try validate(response)
    }

    func rpcOne<T: Decodable>(_ name: String, params: [String: Any]) async throws -> T {
        let urlStr = baseURL + "/rpc/\(name)"
        var request = URLRequest(url: URL(string: urlStr)!)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: params)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        let (data, response) = try await performRequest(request)
        try validate(response, data: data)
        do {
            return try JSONDecoder.supabase.decode(T.self, from: data)
        } catch {
            print("❌ rpcOne decode error:", error)
            if let body = String(data: data, encoding: .utf8) { print("📦 rpcOne raw:", body.prefix(500)) }
            throw error
        }
    }

    /// Appelle une Edge Function Supabase (POST JSON).
    func invokeEdgeFunction(_ name: String, body: [String: Any] = [:]) async throws -> Data {
        let urlStr = Config.supabaseURL + "/functions/v1/\(name)"
        var request = URLRequest(url: URL(string: urlStr)!)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body.isEmpty ? [:] : body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        let (data, response) = try await performRequest(request)
        try validate(response, data: data)
        return data
    }

    func rpc<T: Decodable>(_ name: String, params: [String: Any], order: String? = nil) async throws -> [T] {
        let urlStr = baseURL + "/rpc/\(name)" + (order.map { "?order=\($0)" } ?? "")
        var request = URLRequest(url: URL(string: urlStr)!)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: params)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        let (data, response) = try await performRequest(request)
        try validate(response, data: data)
        do {
            return try JSONDecoder.supabase.decode([T].self, from: data)
        } catch {
            print("❌ RPC decode error:", error)
            if let body = String(data: data, encoding: .utf8) { print("📦 RPC raw:", body.prefix(500)) }
            throw error
        }
    }

    // MARK: - Helpers

    private func post(path: String, body: [String: String], auth: Bool) async throws -> Data {
        var request = URLRequest(url: URL(string: path)!)
        if body["refresh_token"] != nil { request.timeoutInterval = 8 }
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if auth {
            request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        try validate(response, data: data)
        return data
    }

    private func postAuth(path: String, body: [String: Any]) async throws -> Data {
        var request = URLRequest(url: URL(string: path)!)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        let (data, response) = try await URLSession.shared.data(for: request)
        try validate(response, data: data)
        return data
    }

    private func parseAndPersistAuthSession(from data: Data) async throws {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SupabaseError.decodingError("Réponse auth invalide")
        }
        if let errMsg = Self.extractRawAuthErrorMessage(from: json) {
            throw SupabaseError.authError(Self.userFacingAuthErrorMessage(errMsg, errorCode: json["error_code"] as? String))
        }
        guard let token = json["access_token"] as? String else {
            throw SupabaseError.decodingError("access_token manquant")
        }
        let newRefreshToken = json["refresh_token"] as? String
        let expiry = Self.parseExpiryDate(from: json)
        try await commitNewAuthSession(accessToken: token, refreshToken: newRefreshToken, expiresAt: expiry)
    }

    private func performRequest(_ request: URLRequest) async throws -> (Data, URLResponse) {
        if let url = request.url, url.path.contains("/rpc/"), let data = request.httpBody,
           let params = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let legacyRPCs: Set<String> = ["get_route_directions", "get_available_trips", "stop_schedule_get_trips",
                "get_route_all_stops", "get_route_longest_trip_stops", "get_route_all_shapes", "get_network_map_data_light",
                "get_network_map_data", "plan_interactif_shapes_cached", "plan_interactif_shapes_optimized", "plan_interactif_shapes",
                "get_stop_route_mapping", "stopmap_get_stops", "search_stops_new", "find_itineraries_new", "find_2t_itineraries_new"]
            if legacyRPCs.contains(url.lastPathComponent),
               let networkId = (params["p_network_id"] ?? params["network_id_param"] ?? params["network_id"]) as? String,
               try await GTFSAppSource.resolve(networkId: networkId) { throw GTFSAppDataError.inconsistentData }
        }
        // Evite un premier 401 visible si le JWT est deja expire.
        if isTokenExpiredOrExpiringSoon {
            _ = await refreshAccessTokenIfPossible()
        }

        let requestToken = effectiveToken
        var initialRequest = request
        initialRequest.setValue("Bearer \(requestToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: initialRequest)

        guard let http = response as? HTTPURLResponse, http.statusCode == 401 else {
            return (data, response)
        }

        // Un 401 tardif de l'ancien JWT réutilise une rotation déjà terminée.
        let refreshed = await refreshAccessTokenIfPossible(rejectedAccessToken: requestToken)
        guard refreshed else {
            return (data, response)
        }

        var retryRequest = request
        retryRequest.setValue("Bearer \(effectiveToken)", forHTTPHeaderField: "Authorization")
        return try await URLSession.shared.data(for: retryRequest)
    }

    private var isTokenExpiredOrExpiringSoon: Bool {
        guard !locallySignedOut else { return false }
        if accessToken == nil {
            accessToken = UserDefaults.standard.string(forKey: accessTokenKey)
        }
        if accessTokenExpiresAt == nil {
            accessTokenExpiresAt = Self.readStoredExpiry()
        }
        guard let expiry = accessTokenExpiresAt else {
            return false
        }
        return expiry.timeIntervalSinceNow <= 30
    }

    /// Tente un refresh silencieux après retour réseau (ne déconnecte pas si échec réseau).
    func refreshSessionAfterReconnect() async {
        _ = adoptNewerSessionFromStorageIfAvailable()
        // Profil, préférences et retour réseau appellent ce point plusieurs fois.
        // Une session valide ne nécessite pas une nouvelle rotation à chaque appel.
        guard isTokenExpiredOrExpiringSoon || accessToken == nil else { return }
        _ = await refreshAccessTokenIfPossible()
    }

    /// Vide les caches réseau (feeds temps réel, etc.) pour forcer un rechargement à la reconnexion.
    func invalidateNetworkCachesAfterReconnect() async {
        await RTDataCache.shared.invalidateAll()
        await realtimeConfigCache.invalidateAll()
    }

    private func refreshAccessTokenIfPossible(rejectedAccessToken: String? = nil) async -> Bool {
        guard !locallySignedOut else { return false }
        if let rejectedAccessToken {
            _ = adoptNewerSessionFromStorageIfAvailable()
            if let accessToken, accessToken != rejectedAccessToken, !isTokenExpiredOrExpiringSoon {
                return true
            }
        }
        if let ongoingRefresh {
            return await ongoingRefresh.value
        }

        let task = Task<Bool, Never> { [self] in
            await performRefreshAccessToken()
        }
        ongoingRefresh = task
        let result = await task.value
        ongoingRefresh = nil
        return result
    }

    private func performRefreshAccessToken() async -> Bool {
        let generation = sessionGeneration
        let previousAccessToken = accessToken
        let previousRefreshToken = refreshToken
        // Le délai écoulé n'autorise jamais un second refresh : on abandonne si le
        // verrou reste occupé. Le noyau libère automatiquement le verrou à la mort du process.
        guard let refreshLockURL,
              let refreshLock = await SupabaseRefreshFileLock.acquire(at: refreshLockURL) else {
            return false
        }
        defer { refreshLock.release() }
        guard generation == sessionGeneration else { return false }

        // Relire après acquisition, pas avant : l'autre process a pu tourner le jeton.
        Self.sessionDefaults.synchronize()
        _ = adoptNewerSessionFromStorageIfAvailable()
        let token = Self.sessionDefaults.string(forKey: refreshTokenKey)
        // Le stockage partagé fait autorité, y compris après une déconnexion :
        // ne pas ressusciter un ancien refresh token depuis le miroir local du widget.
        guard let token, !token.isEmpty else { return false }
        refreshToken = token
        if (accessToken != previousAccessToken || token != previousRefreshToken),
           !isTokenExpiredOrExpiringSoon {
            return true
        }
        if rejectedRefreshToken == token {
            clearPersistedUserSession()
            return false
        }

        do {
            let data = try await post(
                path: authURL + "/token?grant_type=refresh_token",
                body: ["refresh_token": token],
                auth: true
            )
            Self.sessionDefaults.synchronize()
            guard generation == sessionGeneration else { return false }
            guard Self.sessionDefaults.string(forKey: refreshTokenKey) == token else {
                return adoptNewerSessionFromStorageIfAvailable(expectedPreviousRefreshToken: token)
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let newAccessToken = json["access_token"] as? String else { return false }

            let newRefreshToken = (json["refresh_token"] as? String) ?? token
            let expiry = Self.parseExpiryDate(from: json)
            persistSession(accessToken: newAccessToken, refreshToken: newRefreshToken, expiresAt: expiry)
            #if !WIDGET_EXTENSION
            Task { @MainActor in
                await DeviceTokenService.shared.uploadCurrentToken()
            }
            #endif
            return true
        } catch {
            Self.sessionDefaults.synchronize()
            guard generation == sessionGeneration else { return false }
            guard Self.sessionDefaults.string(forKey: refreshTokenKey) == token else {
                return adoptNewerSessionFromStorageIfAvailable(expectedPreviousRefreshToken: token)
            }
            // Une erreur définitive ne doit pas être retentée en boucle avec le même
            // jeton brûlé. Une nouvelle session n'est jamais invalidée par cette réponse.
            if shouldInvalidateSessionOnRefreshError(error) {
                rejectedRefreshToken = token
                clearPersistedUserSession()
            }
            return false
        }
    }

    /// Recharge access/refresh depuis l'App Group si un autre process a déjà rafraîchi.
    @discardableResult
    private func adoptNewerSessionFromStorageIfAvailable(
        expectedPreviousRefreshToken: String? = nil
    ) -> Bool {
        guard !locallySignedOut else { return false }
        Self.sessionDefaults.synchronize()
        let storedAccess = Self.sessionDefaults.string(forKey: accessTokenKey)
        let storedRefresh = Self.sessionDefaults.string(forKey: refreshTokenKey)
        let storedExpiry = Self.readStoredExpiry()

        guard let storedAccess, !storedAccess.isEmpty else { return false }

        let refreshChanged = storedRefresh != nil
            && storedRefresh != refreshToken
            && (expectedPreviousRefreshToken == nil || storedRefresh != expectedPreviousRefreshToken)
        let accessChanged = storedAccess != accessToken
        let expiryImproved = {
            guard let storedExpiry else { return false }
            guard let current = accessTokenExpiresAt else { return true }
            return storedExpiry > current
        }()

        guard refreshChanged || accessChanged || expiryImproved else { return false }

        accessToken = storedAccess
        if let storedRefresh { refreshToken = storedRefresh }
        accessTokenExpiresAt = storedExpiry
        // Miroir vers UserDefaults.standard pour AuthStore / lecture locale.
        UserDefaults.standard.set(storedAccess, forKey: accessTokenKey)
        if let storedRefresh {
            UserDefaults.standard.set(storedRefresh, forKey: refreshTokenKey)
        }
        if let storedExpiry {
            UserDefaults.standard.set(storedExpiry.timeIntervalSince1970, forKey: accessTokenExpiryKey)
        }
        return !isAccessTokenActuallyExpired
    }

    /// JWT réellement expiré (pas la fenêtre proactive de 30s).
    private var isAccessTokenActuallyExpired: Bool {
        if accessTokenExpiresAt == nil {
            accessTokenExpiresAt = Self.readStoredExpiry()
        }
        guard let expiry = accessTokenExpiresAt else {
            // Sans date connue, on considère le token encore utilisable tant qu'il est présent.
            return accessToken == nil
                && UserDefaults.standard.string(forKey: accessTokenKey) == nil
                && Self.sessionDefaults.string(forKey: accessTokenKey) == nil
        }
        return expiry.timeIntervalSinceNow <= 0
    }

    private func shouldInvalidateSessionOnRefreshError(_ error: Error) -> Bool {
        if case SupabaseError.apiError(let status, let code, _, _) = error {
            guard (400...499).contains(status), status != 429 else { return false }
            return ["refresh_token_already_used", "refresh_token_not_found", "session_not_found", "session_expired"]
                .contains(code?.lowercased() ?? "")
        }
        if case SupabaseError.httpError(let code) = error {
            if code == 429 || (500...599).contains(code) { return false }
            // 401/403 = refresh définitivement refusé. Les erreurs réseau / 5xx ne déconnectent pas.
            return code == 401 || code == 403
        }
        if case SupabaseError.authError(let message) = error {
            let lower = message.lowercased()
            if lower.contains("rate limit")
                || lower.contains("too many")
                || lower.contains("network")
                || lower.contains("timeout")
                || lower.contains("unavailable")
                || lower.contains("connexion") {
                return false
            }
            // Tout authError après échec de recovery + JWT expiré = session morte.
            // (les messages sont parfois traduits, on ne se fie plus au texte brut seul)
            return true
        }
        return false
    }

    private func clearPersistedUserSession() {
        guard hasPersistedUserSession else { return }

        #if WIDGET_EXTENSION
        // Le widget ne doit jamais déconnecter l'utilisateur (session partagée App Group).
        return
        #else
        // Hors ligne (mode avion, etc.) : ne jamais invalider la session locale.
        guard NetworkConnectionState.isConnected else { return }

        clearSessionUnderLock()
        UserDefaults.standard.removeObject(forKey: "auth_user_id")
        UserDefaults.standard.removeObject(forKey: "auth_email")
        Task { @MainActor in
            AuthStore.shared.handleSessionInvalidated()
        }
        #endif
    }

    /// Connexion/récupération : aucune écriture ne peut concurrencer celle du widget.
    private func commitNewAuthSession(accessToken: String, refreshToken: String?, expiresAt: Date?) async throws {
        sessionGeneration += 1
        let generation = sessionGeneration
        guard let refreshLockURL,
              let lock = await SupabaseRefreshFileLock.acquire(at: refreshLockURL) else {
            throw SupabaseError.authError("La session est en cours de mise à jour. Réessayez dans quelques instants.")
        }
        defer { lock.release() }
        guard generation == sessionGeneration else { throw CancellationError() }
        persistSession(accessToken: accessToken, refreshToken: refreshToken, expiresAt: expiresAt)
    }

    private func persistSession(accessToken: String, refreshToken: String?, expiresAt: Date?) {
        sessionGeneration += 1
        locallySignedOut = false
        UserDefaults.standard.removeObject(forKey: "auth_local_sign_out_pending")
        rejectedRefreshToken = nil
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.accessTokenExpiresAt = expiresAt
        for defaults in [UserDefaults.standard, Self.sessionDefaults] {
            defaults.set(accessToken, forKey: accessTokenKey)
            if let refreshToken {
                defaults.set(refreshToken, forKey: refreshTokenKey)
            } else {
                defaults.removeObject(forKey: refreshTokenKey)
            }
            if let expiresAt {
                defaults.set(expiresAt.timeIntervalSince1970, forKey: accessTokenExpiryKey)
            } else {
                defaults.removeObject(forKey: accessTokenExpiryKey)
            }
        }
        // Publier la rotation avant de relâcher le verrou interprocessus.
        Self.sessionDefaults.synchronize()
    }

    private static func parseExpiryDate(from json: [String: Any]) -> Date? {
        if let expiresAt = json["expires_at"] as? TimeInterval {
            return Date(timeIntervalSince1970: expiresAt)
        }
        if let expiresAtInt = json["expires_at"] as? Int {
            return Date(timeIntervalSince1970: TimeInterval(expiresAtInt))
        }
        if let expiresIn = json["expires_in"] as? TimeInterval {
            // Expiration réelle : la marge proactive est gérée par isTokenExpiredOrExpiringSoon.
            return Date().addingTimeInterval(max(0, expiresIn))
        }
        if let expiresInInt = json["expires_in"] as? Int {
            return Date().addingTimeInterval(max(0, TimeInterval(expiresInInt)))
        }
        return nil
    }

    private static func readStoredExpiry() -> Date? {
        let key = "auth_access_token_expires_at"
        let ts = sessionDefaults.double(forKey: key)
        let fallback = UserDefaults.standard.double(forKey: key)
        let value = ts > 0 ? ts : fallback
        guard value > 0 else { return nil }
        return Date(timeIntervalSince1970: value)
    }

    private func validate(_ response: URLResponse, data: Data? = nil) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            if let data, let body = String(data: data, encoding: .utf8) {
                print("❌ HTTP \(http.statusCode): \(body)")
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    // Les erreurs PostgREST (ex. une contrainte « network_id ») ne sont
                    // pas des erreurs de connexion ni de création de compte.
                    if http.url?.path.hasPrefix("/auth/v1/") == true {
                        let code = json["error_code"] as? String ?? json["code"] as? String
                        let isRefresh = URLComponents(url: http.url!, resolvingAgainstBaseURL: false)?.queryItems?
                            .contains { $0.name == "grant_type" && $0.value == "refresh_token" } == true
                        if isRefresh {
                            if let code {
                                throw SupabaseError.apiError(statusCode: http.statusCode, code: code,
                                                             message: Self.extractRawAuthErrorMessage(from: json), details: nil)
                            }
                            throw SupabaseError.httpError(http.statusCode)
                        }
                        if code?.hasPrefix("refresh_token_") == true || code == "session_not_found" || code == "session_expired" {
                            throw SupabaseError.apiError(statusCode: http.statusCode, code: code,
                                                         message: Self.extractRawAuthErrorMessage(from: json), details: nil)
                        }
                        if let raw = Self.extractRawAuthErrorMessage(from: json) {
                            throw SupabaseError.authError(
                                Self.userFacingAuthErrorMessage(raw, errorCode: json["error_code"] as? String)
                            )
                        }
                    } else {
                        throw SupabaseError.apiError(
                            statusCode: http.statusCode,
                            code: json["code"] as? String ?? json["error_code"] as? String,
                            message: Self.extractRawAuthErrorMessage(from: json),
                            details: json["details"] as? String
                        )
                    }
                }
            }
            throw SupabaseError.httpError(http.statusCode)
        }
    }

    private static func extractRawAuthErrorMessage(from json: [String: Any]) -> String? {
        let candidates = [
            json["msg"] as? String,
            json["error_description"] as? String,
            json["message"] as? String,
            json["error"] as? String,
        ]
        return candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    private static func userFacingAuthErrorMessage(_ raw: String, errorCode: String?) -> String {
        let lower = raw.lowercased()
        let code = errorCode?.lowercased()

        if lower.contains("invalid login credentials") || code == "invalid_credentials" {
            return "Email ou mot de passe incorrect."
        }
        if lower.contains("unable to validate email") || (lower.contains("email") && lower.contains("invalid format")) {
            return "Adresse email invalide."
        }
        if lower.contains("already registered")
            || lower.contains("already exists")
            || lower.contains("user already")
            || lower.contains("duplicate") {
            return "Un compte existe déjà avec cette adresse email."
        }
        if lower.contains("password") && (lower.contains("at least") || lower.contains("6 character") || lower.contains("too short")) {
            return "Le mot de passe doit contenir au moins 6 caractères."
        }
        if lower.contains("email not confirmed") || lower.contains("confirm your email") {
            return "Veuillez confirmer votre adresse email avant de vous connecter."
        }
        if lower.contains("signup is disabled") || lower.contains("signups not allowed") {
            return "Les inscriptions sont temporairement désactivées."
        }
        if code == "over_email_send_rate_limit" || lower.contains("over_email_send_rate_limit") {
            return "Limite d'envoi d'emails atteinte. Attendez environ 1 heure avant de redemander un code."
        }
        if lower.contains("rate limit") || lower.contains("too many requests") {
            return "Trop de tentatives. Veuillez réessayer dans quelques minutes."
        }
        if lower.contains("otp") || lower.contains("token") {
            if lower.contains("expired") {
                return "Le code a expiré. Demandez un nouveau code."
            }
            if lower.contains("invalid") || code == "otp_expired" {
                return "Code incorrect ou expiré. Vérifiez le code reçu par email."
            }
        }
        if code == "validation_failed" {
            if lower.contains("email") {
                return "Adresse email invalide."
            }
            if lower.contains("password") {
                return "Mot de passe invalide."
            }
        }
        if lower.contains("network") || lower.contains("connection") {
            return "Problème de connexion. Vérifiez votre réseau et réessayez."
        }

        return raw
    }
}


// MARK: - Cross-process refresh exclusion

/// The descriptor stays open across awaits. Unlike a UserDefaults lease, flock is
/// atomic, cannot expire while a request is running, and is released on process exit.
private final class SupabaseRefreshFileLock: @unchecked Sendable {
    private var descriptor: Int32
    private init(descriptor: Int32) { self.descriptor = descriptor }

    static func acquire(at url: URL, timeout: TimeInterval? = 8) async -> SupabaseRefreshFileLock? {
        let descriptor = Darwin.open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { return nil }
        let deadline = timeout.map { ProcessInfo.processInfo.systemUptime + max(0, $0) } ?? .infinity
        while !Task.isCancelled {
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
                return SupabaseRefreshFileLock(descriptor: descriptor)
            }
            guard errno == EWOULDBLOCK || errno == EAGAIN,
                  ProcessInfo.processInfo.systemUptime < deadline else { break }
            do { try await Task.sleep(nanoseconds: 50_000_000) }
            catch { break }
        }
        Darwin.close(descriptor)
        return nil
    }

    func release() {
        guard descriptor >= 0 else { return }
        flock(descriptor, LOCK_UN)
        Darwin.close(descriptor)
        descriptor = -1
    }

    deinit { release() }
}

// MARK: - Errors

enum SupabaseError: LocalizedError {
    case httpError(Int)
    /// Réponse serveur conservée pour le diagnostic ; le texte brut n'est pas affiché à l'utilisateur.
    case apiError(statusCode: Int, code: String?, message: String?, details: String?)
    case authError(String)
    case decodingError(String)

    var httpStatusCode: Int? {
        switch self {
        case .httpError(let status), .apiError(let status, _, _, _): return status
        case .authError, .decodingError: return nil
        }
    }

    var errorDescription: String? {
        switch self {
        case .httpError(let status): return Self.apiErrorDescription(statusCode: status, code: nil)
        case .apiError(let status, let code, _, _):
            return Self.apiErrorDescription(statusCode: status, code: code)
        case .authError(let msg): return msg
        case .decodingError(let msg): return msg.hasPrefix("Erreur") ? msg : "Erreur de données: \(msg)"
        }
    }

    private static func apiErrorDescription(statusCode: Int, code: String?) -> String {
        let code = code?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let message: String
        if statusCode == 401 || ["PGRST301", "PGRST302", "PGRST303", "REFRESH_TOKEN_ALREADY_USED", "REFRESH_TOKEN_NOT_FOUND", "SESSION_NOT_FOUND", "SESSION_EXPIRED"].contains(code ?? "") {
            message = "Votre session a expiré. Reconnectez-vous puis réessayez."
        } else if statusCode == 403 || code == "42501" {
            message = "Vous n’avez pas les droits nécessaires pour effectuer cette action."
        } else if code == "23503" {
            message = "Les données liées à cette action sont introuvables ou encore utilisées. Actualisez les données puis réessayez."
        } else if statusCode == 409 || code == "23505" {
            message = "Cette opération entre en conflit avec les données actuelles. Actualisez les données puis réessayez."
        } else if code == "23502" || code == "23514" || code?.hasPrefix("22") == true {
            message = "Les données envoyées sont incomplètes ou invalides. Actualisez les données puis réessayez."
        } else if statusCode == 404 {
            message = "Les données demandées sont introuvables. Actualisez les données puis réessayez."
        } else if statusCode == 429 {
            message = "Trop de requêtes. Réessayez dans quelques instants."
        } else if (500...599).contains(statusCode) {
            message = "Le serveur est temporairement indisponible. Réessayez dans quelques instants."
        } else {
            message = "Le serveur n’a pas pu traiter cette demande."
        }

        // Seul un identifiant court est exposé, jamais les détails SQL ou les valeurs de la requête.
        let safeCode = code.flatMap { value -> String? in
            guard !value.isEmpty, value.count <= 32,
                  value.unicodeScalars.allSatisfy({
                      (65...90).contains(Int($0.value)) || (48...57).contains(Int($0.value)) || $0.value == 95
                  }) else { return nil }
            return value
        }
        let reference = safeCode.map { "HTTP \(statusCode), \($0)" } ?? "HTTP \(statusCode)"
        return "\(message) (\(reference))"
    }
}

// MARK: - Auth models

struct AuthUser {
    let id: String
    let email: String?
}

// Profil complet depuis la table `users`
struct UserProfile: Decodable {
    let id: String
    let email: String
    let firstName: String?
    let lastName: String?
    let avatarUrl: String?
    let modtools: Int?
    /// Date d'expiration de l'abonnement CONNECT+. nil = pas d'abonnement.
    let connectPlusExpiresAt: Date?

    init(
        id: String,
        email: String,
        firstName: String?,
        lastName: String?,
        avatarUrl: String?,
        modtools: Int?,
        connectPlusExpiresAt: Date?
    ) {
        self.id = id
        self.email = email
        self.firstName = firstName
        self.lastName = lastName
        self.avatarUrl = avatarUrl
        self.modtools = modtools
        self.connectPlusExpiresAt = connectPlusExpiresAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        email = try container.decodeIfPresent(String.self, forKey: .email) ?? ""
        firstName = try container.decodeIfPresent(String.self, forKey: .firstName)
        lastName = try container.decodeIfPresent(String.self, forKey: .lastName)
        avatarUrl = try container.decodeIfPresent(String.self, forKey: .avatarUrl)
        modtools = try container.decodeIfPresent(Int.self, forKey: .modtools)
        connectPlusExpiresAt = try container.decodeIfPresent(Date.self, forKey: .connectPlusExpiresAt)
    }

    private enum CodingKeys: String, CodingKey {
        case id, email, firstName, lastName, avatarUrl, modtools, connectPlusExpiresAt
    }

    /// true si l'abonnement CONNECT+ est actif en ce moment
    var isConnectPlus: Bool {
        guard let exp = connectPlusExpiresAt else { return false }
        return exp > Date()
    }

    var displayName: String {
        let parts = [firstName, lastName].compactMap { $0?.isEmpty == false ? $0 : nil }
        return parts.isEmpty ? (email.components(separatedBy: "@").first ?? email) : parts.joined(separator: " ")
    }

    /// Affichage public : « Prénom N. » (initiale du nom uniquement).
    var publicDisplayName: String {
        let first = firstName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lastInitial = lastName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .first
            .map { String($0).uppercased() }
        if !first.isEmpty, let lastInitial {
            return "\(first) \(lastInitial)."
        }
        if !first.isEmpty { return first }
        return email.components(separatedBy: "@").first ?? "Utilisateur"
    }

    var publicLastInitial: String? {
        lastName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .first
            .map { String($0).uppercased() }
    }

    var initials: String {
        let f = firstName?.first.map(String.init) ?? ""
        let l = lastName?.first.map(String.init) ?? ""
        return (f + l).isEmpty ? email.prefix(2).uppercased() : (f + l).uppercased()
    }

    var avatarURL: URL? {
        guard let avatarUrl, !avatarUrl.isEmpty else { return nil }
        if avatarUrl.hasPrefix("http://") || avatarUrl.hasPrefix("https://") {
            return URL(string: avatarUrl)
        }
        return URL(string: Config.supabaseURL + "/storage/v1/object/public/user-avatars/\(avatarUrl)")
    }
}

// MARK: - Map stop model

struct MapStopItem: Identifiable {
    var id: String { "\(stopId)-\(stopSequence)" }
    let stopId: String
    let stopName: String
    let city: String?
    let stopLat: Double
    let stopLon: Double
    let stopSequence: Int
    /// Published stop metadata must not infer a municipality from the stop name.
    var cityIsExplicit: Bool? = nil

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: stopLat, longitude: stopLon)
    }
}

// MARK: - Array safe subscript

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

// MARK: - JSON Decoder

enum SupabaseDateParser {
    /// PostgREST renvoie souvent des timestamps avec microsecondes ; `.iso8601` seul échoue.
    static func parse(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: trimmed) { return date }

        let internet = ISO8601DateFormatter()
        internet.formatOptions = [.withInternetDateTime]
        if let date = internet.date(from: trimmed) { return date }

        if trimmed.hasSuffix("Z"), let withoutZ = internet.date(from: String(trimmed.dropLast()) + "+00:00") {
            return withoutZ
        }

        return ISO8601DateFormatter().date(from: trimmed)
    }
}

extension JSONDecoder {
    static let supabase: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                throw DecodingError.valueNotFound(
                    Date.self,
                    DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Unexpected null date")
                )
            }
            let text = try container.decode(String.self)
            guard let date = SupabaseDateParser.parse(text) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Invalid ISO8601 date: \(text)"
                )
            }
            return date
        }
        return d
    }()
}

/// Identité stricte réservée aux favoris : aucun suffixe/composant GTFS arbitraire.
enum FavoriteTripRealtimeIdentity {
    static func raw(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    static func normalized(_ value: String) -> String {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        let kinds = ["trip", "datedvehiclejourney", "vehiclejourney", "stoppoint", "stopplace", "line", "route"]
        guard parts.count == 4, !parts[0].isEmpty, !parts[2].isEmpty,
              kinds.contains(parts[1].lowercased()), parts[3].uppercased() == "LOC" else { return value }
        return parts[2]
    }

    static func matches(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs = raw(lhs), let rhs = raw(rhs) else { return false }
        if lhs == rhs { return true }
        let a = normalized(lhs), b = normalized(rhs)
        if a != lhs, b != rhs, lhs.split(separator: ":").first != rhs.split(separator: ":").first { return false }
        return a == b
    }

    static func uniqueKey(for identifier: String, among keys: [String]) -> String? {
        if keys.contains(identifier) { return identifier }
        let aliases = keys.filter { matches($0, identifier) }
        return aliases.count == 1 ? aliases.first : nil
    }
}

struct TripRealtimeSnapshot {
    let tripDelayMinutes: Int?
    let delayByStopId: [String: Int]
    let delayByStopSequence: [Int: Int]
    /// Arrêts GTFS-RT `scheduleRelationship` SKIPPED / CANCELED (non desservis).
    var skippedByStopId: [String: Bool] = [:]
    var skippedByStopSequence: [Int: Bool] = [:]
    /// TripDescriptor `scheduleRelationship` CANCELED / DELETED (toute la course).
    var tripCanceled: Bool = false
    /// Heure mesurée par la source, jamais l’heure de récupération du client.
    var observedAt: Date? = nil
    var sourceName: String? = nil
    /// Optional provider expiry. Older feed adapters retain their existing
    /// policy; IDFM forecasts must disappear when the publication expires.
    var expiresAt: Date? = nil
    /// Distinct station arrival predictions (a dwell can have another delay).
    var arrivalDelayByStopId: [String: Int] = [:]
    var arrivalDelayByStopSequence: [Int: Int] = [:]

    func isFresh(at now: Date = Date()) -> Bool {
        guard let expiresAt else { return true }
        guard let observedAt else { return false }
        return observedAt <= now && expiresAt > now
    }

    func arrivalOnlyDelayMinutes(stopId: String?, stopSequence: Int?, strictIdentifiers: Bool = false) -> Int? {
        if let stopSequence, let delay = arrivalDelayByStopSequence[stopSequence] { return delay }
        if let stopId {
            if let delay = arrivalDelayByStopId[stopId] { return delay }
            if strictIdentifiers, let key = FavoriteTripRealtimeIdentity.uniqueKey(for: stopId, among: Array(arrivalDelayByStopId.keys)) {
                return arrivalDelayByStopId[key]
            }
        }
        // Existing feeds historically supplied one event delay. IDFM's exact
        // adapter deliberately leaves an absent arrival prediction unknown.
        guard sourceName != "IDFM GTFS-RT" else { return nil }
        return stopOnlyDelayMinutes(stopId: stopId, stopSequence: stopSequence, strictIdentifiers: strictIdentifiers)
    }

    func isStopSkipped(stopId: String?, stopSequence: Int?, strictIdentifiers: Bool = false) -> Bool {
        if tripCanceled { return true }
        if let stopSequence, skippedByStopSequence[stopSequence] == true {
            return true
        }
        guard let stopId, !stopId.isEmpty else { return false }
        if skippedByStopId[stopId] == true { return true }
        if strictIdentifiers {
            guard let key = FavoriteTripRealtimeIdentity.uniqueKey(for: stopId, among: Array(skippedByStopId.keys)) else { return false }
            return skippedByStopId[key] == true
        }
        for (key, flagged) in skippedByStopId where flagged {
            if key == stopId || key.hasSuffix(stopId) || stopId.hasSuffix(key) {
                return true
            }
        }
        return false
    }

    /// Retard propre à CET arrêt, **sans** repli sur `tripDelayMinutes`.
    /// Réservé au plafond horaire d'ancrage : un retard trip global (souvent
    /// hérité d'un seul arrêt en anomalie) recalerait à tort un bus déjà plus
    /// loin sur son trajet.
    func stopOnlyDelayMinutes(stopId: String?, stopSequence: Int?, strictIdentifiers: Bool = false) -> Int? {
        if let stopSequence, let d = delayByStopSequence[stopSequence] { return d }
        guard let stopId, !stopId.isEmpty else { return nil }
        if let d = delayByStopId[stopId] { return d }
        if strictIdentifiers {
            guard let key = FavoriteTripRealtimeIdentity.uniqueKey(for: stopId, among: Array(delayByStopId.keys)) else { return nil }
            return delayByStopId[key]
        }
        return delayByStopId.first { key, _ in
            key == stopId || key.hasSuffix(stopId) || stopId.hasSuffix(key)
                || key.hasSuffix(":\(stopId)") || stopId.hasSuffix(":\(key)")
        }?.value
    }

    /// Corrige les retards par arrêt incohérents (ex. un seul +31 min alors que
    /// les suivants sont à +1) qui inversent l'horaire effectif et bloquent
    /// l'icône bus via le plafond horaire d'ancrage.
    func sanitized(with scheduledStopTimes: [StopTimeEntry]) -> TripRealtimeSnapshot {
        var bySeq = delayByStopSequence
        var byId = delayByStopId
        let trip = TripRealtimeDelaySanitizer.sanitize(
            delayByStopSequence: &bySeq,
            delayByStopId: &byId,
            scheduledStopTimes: scheduledStopTimes,
            tripDelayMinutes: tripDelayMinutes,
            skippedStopSequences: Set(skippedByStopSequence.compactMap { $0.value ? $0.key : nil }),
            skippedStopIds: Set(skippedByStopId.compactMap { $0.value ? $0.key : nil })
        )
        return TripRealtimeSnapshot(
            tripDelayMinutes: trip,
            delayByStopId: byId,
            delayByStopSequence: bySeq,
            skippedByStopId: skippedByStopId,
            skippedByStopSequence: skippedByStopSequence,
            tripCanceled: tripCanceled,
            observedAt: observedAt,
            sourceName: sourceName,
            expiresAt: expiresAt,
            arrivalDelayByStopId: arrivalDelayByStopId,
            arrivalDelayByStopSequence: arrivalDelayByStopSequence
        )
    }
}

/// Détecte les pics de retard API aberrants (travaux / Expected fantôme) qui
/// cassent la monotonie horaire le long du trajet.
enum TripRealtimeDelaySanitizer {
    /// Écart min (minutes) au-dessus des voisins pour qu'un pic soit suspect.
    private static let spikeThresholdMinutes = 10
    /// Tolérance d'inversion horaire effective (secondes).
    private static let inversionTolerance: TimeInterval = 60

    private struct ScheduleRow {
        let seq: Int?
        let stopId: String?
        let scheduled: Date
    }

    /// Mutate les maps de retard pour supprimer les anomalies, et renvoie un
    /// `tripDelayMinutes` cohérent (médiane des retards restants si besoin).
    @discardableResult
    static func sanitize(
        delayByStopSequence: inout [Int: Int],
        delayByStopId: inout [String: Int],
        scheduledStopTimes: [StopTimeEntry],
        tripDelayMinutes: Int?,
        skippedStopSequences: Set<Int> = [],
        skippedStopIds: Set<String> = []
    ) -> Int? {
        let ref = Date()
        let rows: [ScheduleRow] = scheduledStopTimes.compactMap { st in
            guard let dep = st.departureDate(referenceDate: ref) else { return nil }
            return ScheduleRow(seq: st.stopSequence, stopId: st.stopId, scheduled: dep)
        }
        return sanitize(
            delayByStopSequence: &delayByStopSequence,
            delayByStopId: &delayByStopId,
            schedule: rows,
            tripDelayMinutes: tripDelayMinutes,
            skippedStopSequences: skippedStopSequences,
            skippedStopIds: skippedStopIds
        )
    }

    /// Variante pour les panneaux carte (`VehicleStopRow`).
    @discardableResult
    static func sanitize(
        delayByStopSequence: inout [Int: Int],
        delayByStopId: inout [String: Int],
        vehicleStops: [VehicleStopRow],
        tripDelayMinutes: Int?,
        skippedStopSequences: Set<Int> = [],
        skippedStopIds: Set<String> = []
    ) -> Int? {
        let ref = Date()
        let rows: [ScheduleRow] = vehicleStops.compactMap { stop in
            guard let dep = stop.scheduledDepartureDate(referenceDate: ref) else { return nil }
            return ScheduleRow(seq: stop.sequence, stopId: stop.stopId, scheduled: dep)
        }
        return sanitize(
            delayByStopSequence: &delayByStopSequence,
            delayByStopId: &delayByStopId,
            schedule: rows,
            tripDelayMinutes: tripDelayMinutes,
            skippedStopSequences: skippedStopSequences,
            skippedStopIds: skippedStopIds
        )
    }

    @discardableResult
    private static func sanitize(
        delayByStopSequence: inout [Int: Int],
        delayByStopId: inout [String: Int],
        schedule: [ScheduleRow],
        tripDelayMinutes: Int?,
        skippedStopSequences: Set<Int>,
        skippedStopIds: Set<String>
    ) -> Int? {
        guard schedule.count >= 2,
              !delayByStopSequence.isEmpty || !delayByStopId.isEmpty
        else { return tripDelayMinutes }

        struct Row {
            let seq: Int?
            let stopId: String?
            let scheduled: Date
            var delay: Int
            var hasExplicitDelay: Bool
            var propagated: Bool
            let skipped: Bool
        }

        var rows: [Row] = []
        rows.reserveCapacity(schedule.count)
        for item in schedule {
            var explicit: Int?
            if let seq = item.seq, let d = delayByStopSequence[seq] {
                explicit = d
            } else if let sid = item.stopId {
                if let d = delayByStopId[sid] {
                    explicit = d
                } else if let match = delayByStopId.first(where: { key, _ in
                    key == sid || key.hasSuffix(sid) || sid.hasSuffix(key)
                        || key.hasSuffix(":\(sid)") || sid.hasSuffix(":\(key)")
                }) {
                    explicit = match.value
                }
            }
            var skipped = false
            if let seq = item.seq, skippedStopSequences.contains(seq) {
                skipped = true
            } else if let sid = item.stopId, skippedStopIds.contains(sid) {
                skipped = true
            }
            rows.append(Row(
                seq: item.seq,
                stopId: item.stopId,
                scheduled: item.scheduled,
                delay: explicit ?? tripDelayMinutes ?? 0,
                hasExplicitDelay: explicit != nil,
                propagated: false,
                skipped: skipped
            ))
        }
        guard rows.count >= 2 else { return tripDelayMinutes }

        let now = Date()

        func effective(_ index: Int) -> Date {
            rows[index].scheduled.addingTimeInterval(Double(rows[index].delay * 60))
        }

        func write(_ delay: Int, to index: Int, propagated: Bool) {
            guard rows[index].delay != delay else { return }
            if let seq = rows[index].seq {
                delayByStopSequence[seq] = delay
            }
            if let sid = rows[index].stopId, !sid.isEmpty {
                delayByStopId[sid] = delay
                for key in Array(delayByStopId.keys) where key != sid
                    && (key.hasSuffix(sid) || sid.hasSuffix(key)
                        || key.hasSuffix(":\(sid)") || sid.hasSuffix(":\(key)")) {
                    delayByStopId[key] = delay
                }
            }
            rows[index].delay = delay
            rows[index].hasExplicitDelay = true
            if propagated {
                rows[index].propagated = true
            }
        }

        for i in 0..<rows.count {
            guard rows[i].hasExplicitDelay, !rows[i].skipped else { continue }

            // 1) Pic isolé vs voisins (±10 min au-dessus du max voisin) : Expected
            //    fantôme (travaux) → moyenne des voisins. Un retard déjà propagé
            //    depuis un arrêt amont confirmé n'est pas un pic.
            if !rows[i].propagated, i > 0, i < rows.count - 1 {
                let prev = rows[i - 1].delay
                let next = rows[i + 1].delay
                let neighborMax = max(prev, next)
                let trip = tripDelayMinutes ?? neighborMax
                if rows[i].delay > neighborMax + spikeThresholdMinutes,
                   rows[i].delay > trip + spikeThresholdMinutes {
                    write(Int((Double(prev + next) / 2.0).rounded()), to: i, propagated: false)
                    continue
                }
            }

            // 2) Inversion : horaire effectif de i après celui d'un arrêt suivant.
            //    L'opérateur propage le retard de l'avant vers l'arrière de la
            //    course : l'amont passe à +18 min quand l'aval annonce encore +6
            //    (valeur périmée). Écraser l'amont — ancien comportement — figeait
            //    toute la course sur la valeur la plus périmée. On ne le fait donc
            //    plus que pour un vrai pic fantôme : gros écart, encore à venir,
            //    et contredit par un aval crédible. Sinon on relève l'aval.
            let lookAhead = min(i + 4, rows.count)
            for j in (i + 1)..<lookAhead where !rows[j].skipped {
                guard effective(i) > effective(j).addingTimeInterval(inversionTolerance)
                else { continue }
                // Heure de l'aval déjà passée (impossible : le bus est en amont)
                // ou heure de l'amont déjà atteinte → l'amont dit vrai.
                let staleAhead = effective(j) < now.addingTimeInterval(-inversionTolerance)
                let reached = effective(i) <= now.addingTimeInterval(inversionTolerance)
                let phantomSpike = rows[i].delay > rows[j].delay + spikeThresholdMinutes
                if staleAhead || reached || !phantomSpike {
                    let lifted = (effective(i).timeIntervalSince(rows[j].scheduled) / 60)
                        .rounded(.up)
                    write(max(rows[j].delay, Int(lifted)), to: j, propagated: true)
                } else {
                    write(rows[j].delay, to: i, propagated: false)
                    break
                }
            }
        }

        // 3) Balayage final : heures effectives non décroissantes
        //    (21:37 puis 21:25 interdit — aligné bus-connect / RN).
        if rows.count >= 2 {
            for i in 0..<(rows.count - 1) {
                guard !rows[i].skipped, !rows[i + 1].skipped else { continue }
                guard effective(i) > effective(i + 1).addingTimeInterval(inversionTolerance)
                else { continue }
                let lifted = (effective(i).timeIntervalSince(rows[i + 1].scheduled) / 60)
                    .rounded(.up)
                write(max(rows[i + 1].delay, Int(lifted)), to: i + 1, propagated: true)
            }
        }

        let explicitDelays = rows.compactMap { $0.hasExplicitDelay ? $0.delay : nil }
        guard let tripDelayMinutes, !explicitDelays.isEmpty else {
            return tripDelayMinutes
        }
        let sorted = explicitDelays.sorted()
        let median = sorted[sorted.count / 2]
        if tripDelayMinutes > median + spikeThresholdMinutes {
            return median
        }
        return tripDelayMinutes
    }
}

// MARK: - Realtime vehicle feeds (SIRI-VM / GTFS-RT)

// MARK: - HTTP response cache (RT feeds)

/// Cache les réponses HTTP des feeds RT (SIRI/GTFS-RT) avec déduplication
/// des requêtes concurrentes — un seul appel réseau même si 15 trips
/// demandent le même endpoint simultanément (même pattern que bus-connect).
private actor RTDataCache {
    static let shared = RTDataCache()
    private init() {}

    private struct Entry { let data: Data; let response: URLResponse; let ts: Date }
    private var cache: [String: Entry] = [:]
    private var pending: [String: Task<(Data, URLResponse)?, Never>] = [:]
    private let ttl: TimeInterval = 15  // 15 s — couvre toute la durée d'un chargement

    func fetch(url: URL, accept: String) async -> (Data, URLResponse)? {
        let key = url.absoluteString

        // 1. Cache valide ?
        if let e = cache[key], Date().timeIntervalSince(e.ts) < ttl {
            return (e.data, e.response)
        }

        // 2. Requête déjà en cours pour cette URL → on attend le même Task
        if let existing = pending[key] {
            return await existing.value
        }

        // 3. Nouvelle requête
        let task = Task<(Data, URLResponse)?, Never> {
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.setValue(accept, forHTTPHeaderField: "Accept")
            request.setValue("TUM/1.0", forHTTPHeaderField: "User-Agent")
            let isProxy = url.host?.contains("onrender.com") == true || url.host?.contains("localhost") == true
            request.timeoutInterval = isProxy ? 25 : 15
            return try? await URLSession.shared.data(for: request)
        }
        pending[key] = task
        let result = await task.value
        pending.removeValue(forKey: key)

        // Mise en cache si succès
        if let (data, response) = result {
            cache[key] = Entry(data: data, response: response, ts: Date())
        }
        return result
    }

    func invalidateAll() {
        cache.removeAll()
        pending.values.forEach { $0.cancel() }
        pending.removeAll()
    }
}

/// Cache de configuration réseau pour éviter de refaire le même fetch Supabase
/// pour chaque trip dans une même session (TTL 60 s).
private actor RealtimeConfigCache {
    struct Entry<T> { let value: T; let ts: Date }
    var vehicleConfigs:  [String: Entry<NetworkVehicleRealtimeConfig>]  = [:]
    var scheduleConfigs: [String: Entry<NetworkScheduleRealtimeConfig>] = [:]
    private let ttl: TimeInterval = 60

    func vehicleConfig(for id: String) -> NetworkVehicleRealtimeConfig? {
        guard let e = vehicleConfigs[id], Date().timeIntervalSince(e.ts) < ttl else { return nil }
        return e.value
    }
    func scheduleConfig(for id: String) -> NetworkScheduleRealtimeConfig? {
        guard let e = scheduleConfigs[id], Date().timeIntervalSince(e.ts) < ttl else { return nil }
        return e.value
    }
    func set(vehicle config: NetworkVehicleRealtimeConfig, for id: String) {
        vehicleConfigs[id] = Entry(value: config, ts: Date())
    }
    func set(schedule config: NetworkScheduleRealtimeConfig, for id: String) {
        scheduleConfigs[id] = Entry(value: config, ts: Date())
    }

    func invalidateAll() {
        vehicleConfigs.removeAll()
        scheduleConfigs.removeAll()
    }
}
private let realtimeConfigCache = RealtimeConfigCache()

enum VehicleRealtimeService {
    static func fetchVehiclePositions(networkId: String, subnetworkName: String? = nil, strictIdentifiers: Bool = false) async -> [ActiveVehiclePosition] {
        let preserveIdentifiers: Bool
        do {
            let published = try await GTFSAppSource.resolve(networkId: networkId)
            preserveIdentifiers = strictIdentifiers || published
        } catch { return [] }
        guard let config = await fetchConfig(networkId: networkId) else { return [] }
        guard let endpoint = resolveEndpoint(config: config, subnetworkName: subnetworkName) else { return [] }

        switch endpoint.type {
        case .siriVM:
            return await fetchSiriVM(endpoint: endpoint, preserveIdentifiers: preserveIdentifiers)
        case .gtfsRT:
            return await fetchGtfsRT(endpoint: endpoint, preserveIdentifiers: preserveIdentifiers)
        }
    }

    static func fetchTripRealtime(
        networkId: String,
        routeId: String,
        tripId: String?,
        subnetworkName: String? = nil,
        scheduledStopTimes: [StopTimeEntry] = [],
        serviceDate: Date? = nil,
        serviceTimeZone: String? = nil
    ) async -> TripRealtimeSnapshot? {
        if IDFMTransportSource.matches(networkId) {
            do {
                if try await GTFSAppSource.resolve(networkId: networkId) {
                    guard let tripId else { return nil }
                    return await IDFMPublishedGTFSRealtime.shared.snapshots(networkId: networkId, routeId: routeId,
                        scheduledStopTimesByTripId: [tripId: scheduledStopTimes],
                        serviceDate: serviceDate, serviceTimeZone: serviceTimeZone)[tripId]
                }
            } catch { return nil }
        }
        guard let config = await fetchRealtimeConfig(networkId: networkId) else {
            print("🔴 fetchTripRealtime: no config for network=\(networkId)")
            return nil
        }
        guard let endpoint = resolveRealtimeEndpoint(config: config, subnetworkName: subnetworkName) else {
            print("🔴 fetchTripRealtime: no endpoint resolved for network=\(networkId) (hasSiri=\(config.hasSiriApi ?? false), hasGtfsRt=\(config.hasGtfsRtApi ?? false), siriUrl=\(config.siriApiUrl ?? "nil"), gtfsRtUrl=\(config.gtfsRtUrl ?? "nil"))")
            return nil
        }
        print("🟢 fetchTripRealtime: endpoint type=\(endpoint.type) url=\(endpoint.url.prefix(80)) for trip=\(tripId ?? "nil")")

        switch endpoint.type {
        case .gtfsRT:
            guard let url = buildURL(base: endpoint.url, params: endpoint.params, proxyEndpoint: .gtfsRT) else { return nil }
            guard let (data, _) = await fetchData(url: url, accept: "application/json, application/x-protobuf, application/octet-stream") else { return nil }

            if let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return parseTripRealtimeFromJSON(payload: payload, routeId: routeId, tripId: tripId, scheduledStopTimes: scheduledStopTimes)
            }

            let updates = GTFSRTProtobufParser.parseTripUpdates(data: data)
            return buildRealtimeSnapshot(from: updates, routeId: routeId, tripId: tripId, scheduledStopTimes: scheduledStopTimes)
        case .siri:
            guard let url = buildURL(base: endpoint.url, params: endpoint.params, proxyEndpoint: .siri) else {
                print("🔴 SIRI: buildURL failed for \(endpoint.url)")
                return nil
            }
            print("🔵 SIRI: fetching \(url.absoluteString.prefix(120))...")
            guard let (rawData, _) = await fetchData(url: url, accept: "application/xml, text/xml, application/json, application/zip") else {
                print("🔴 SIRI: fetchData returned nil")
                return nil
            }
            let data = unzipIfNeeded(rawData)
            let xml: String
            if let utf8 = String(data: data, encoding: .utf8), !utf8.isEmpty {
                xml = utf8
            } else if let latin1 = String(data: data, encoding: .isoLatin1), !latin1.isEmpty {
                xml = latin1
                print("🟡 SIRI: decoded as ISO-8859-1 (\(data.count) bytes)")
            } else {
                print("🔴 SIRI: could not decode response (\(data.count) bytes)")
                return nil
            }
            print("🔵 SIRI: got \(data.count) bytes, first 500 chars:\n\(String(xml.prefix(500)))")
            let etUpdates = SIRIEstimatedTimetableParser.parse(xml: xml)
            if !etUpdates.isEmpty {
                print("🔵 SIRI ET: \(etUpdates.count) updates, tripIds: \(etUpdates.compactMap { $0.trip?.tripID }.prefix(5))")
                let snapshot = buildRealtimeSnapshot(from: etUpdates, routeId: routeId, tripId: tripId, scheduledStopTimes: scheduledStopTimes)
                print("🔵 SIRI ET snapshot: \(snapshot != nil ? "OK" : "nil") for tripId=\(tripId ?? "nil")")
                return snapshot
            }
            print("🔵 SIRI: no ET data, parsing SM...")
            let smUpdates = SIRIStopMonitoringParser.parse(xml: xml)
            print("🔵 SIRI SM: \(smUpdates.count) updates, tripIds: \(smUpdates.compactMap { $0.trip?.tripID }.prefix(5))")
            let snapshot = buildRealtimeSnapshot(from: smUpdates, routeId: routeId, tripId: tripId, scheduledStopTimes: scheduledStopTimes)
            print("🔵 SIRI SM snapshot: \(snapshot != nil ? "OK" : "nil") for tripId=\(tripId ?? "nil")")
            return snapshot
        case .siriVM:
            return nil
        }
    }

    /// Fetch le feed SIRI/GTFS-RT UNE SEULE FOIS et retourne les snapshots
    /// pour TOUS les trips trouvés dans la réponse.
    /// Remplace N appels à fetchTripRealtime par 1 seul appel réseau.
    ///
    /// `scheduledStopTimesByTripId` permet de calculer les retards à partir des
    /// heures prédites (SIRI / GTFS-RT sans champ `delay` explicite), comme
    /// `fetchTripRealtime` le fait pour TimetableView.
    static func fetchAllTripSnapshots(
        networkId: String,
        subnetworkName: String? = nil,
        scheduledStopTimesByTripId: [String: [StopTimeEntry]] = [:],
        serviceDate: Date? = nil,
        strictIdentifiers: Bool = false,
        serviceTimeZone: String? = nil,
        routeId: String? = nil
    ) async -> [String: TripRealtimeSnapshot] {
        if IDFMTransportSource.matches(networkId) {
            do {
                if try await GTFSAppSource.resolve(networkId: networkId) {
                    return await IDFMPublishedGTFSRealtime.shared.snapshots(networkId: networkId, routeId: routeId,
                        scheduledStopTimesByTripId: scheduledStopTimesByTripId,
                        serviceDate: serviceDate, serviceTimeZone: serviceTimeZone)
                }
            } catch { return [:] }
        }
        guard let config = await fetchRealtimeConfig(networkId: networkId) else { return [:] }
        guard let endpoint = resolveRealtimeEndpoint(config: config, subnetworkName: subnetworkName) else { return [:] }

        var updates: [TripUpdateMessage] = []

        switch endpoint.type {
        case .gtfsRT:
            guard let url = buildURL(base: endpoint.url, params: endpoint.params, proxyEndpoint: .gtfsRT) else { return [:] }
            guard let (data, _) = await fetchData(url: url, accept: "application/json, application/x-protobuf, application/octet-stream") else { return [:] }
            if let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                updates = parseTripUpdatesFromJSONPayload(payload, preserveIdentifiers: strictIdentifiers)
            } else {
                updates = GTFSRTProtobufParser.parseTripUpdates(data: data)
            }

        case .siri:
            guard let url = buildURL(base: endpoint.url, params: endpoint.params, proxyEndpoint: .siri) else { return [:] }
            guard let (rawData, _) = await fetchData(url: url, accept: "application/xml, text/xml, application/json, application/zip") else { return [:] }
            let data = unzipIfNeeded(rawData)
            let xml: String
            if let utf8 = String(data: data, encoding: .utf8), !utf8.isEmpty { xml = utf8 }
            else if let latin1 = String(data: data, encoding: .isoLatin1), !latin1.isEmpty { xml = latin1 }
            else { return [:] }
            let etUpdates = SIRIEstimatedTimetableParser.parse(xml: xml, preserveIdentifiers: strictIdentifiers)
            updates = etUpdates.isEmpty ? SIRIStopMonitoringParser.parse(xml: xml, preserveIdentifiers: strictIdentifiers) : etUpdates

        case .siriVM:
            return [:]
        }

        guard !updates.isEmpty else { return [:] }

        // Grouper les updates par tripId (O(M)) puis construire un snapshot par trip (O(M))
        var grouped: [String: [TripUpdateMessage]] = [:]
        for update in updates {
            let identity = strictIdentifiers ? FavoriteTripRealtimeIdentity.raw(update.trip?.tripID) : shortId(update.trip?.tripID)
            guard let tid = identity, !tid.isEmpty else { continue }
            grouped[tid, default: []].append(update)
        }

        var result: [String: TripRealtimeSnapshot] = [:]
        result.reserveCapacity(grouped.count)
        for (tid, tripUpdates) in grouped {
            let routeId = (strictIdentifiers ? FavoriteTripRealtimeIdentity.raw(tripUpdates.first?.trip?.routeID) : shortId(tripUpdates.first?.trip?.routeID)) ?? ""
            let scheduled = serviceTimeZone != nil ? (scheduledStopTimesByTripId[tid] ?? [])
                : scheduledStopTimes(for: tid, in: scheduledStopTimesByTripId, strictIdentifiers: strictIdentifiers)
            guard var snapshot = buildRealtimeSnapshot(
                from: tripUpdates,
                routeId: routeId,
                tripId: tid,
                scheduledStopTimes: scheduled,
                referenceDate: serviceDate ?? Date(),
                strictIdentifiers: strictIdentifiers,
                serviceTimeZone: serviceTimeZone
            ) else { continue }
            snapshot.sourceName = endpoint.type == .gtfsRT ? "GTFS-RT" : "SIRI"
            result[tid] = snapshot
        }
        return result
    }

    private static func scheduledStopTimes(for tripId: String, in map: [String: [StopTimeEntry]], strictIdentifiers: Bool = false) -> [StopTimeEntry] {
        if let times = map[tripId], !times.isEmpty { return times }
        if strictIdentifiers {
            guard let key = FavoriteTripRealtimeIdentity.uniqueKey(for: tripId, among: Array(map.keys)) else { return [] }
            return map[key] ?? []
        }
        if let match = map.first(where: { tripId.hasSuffix($0.key) || $0.key.hasSuffix(tripId) }) {
            return match.value
        }
        return []
    }

    // MARK: - Positions véhicule APPROXIMATIVES (réseaux sans API véhicule)

    /// Indique si le réseau dispose d'une API de position véhicule (GPS temps réel).
    /// Quand elle renvoie `false`, on peut afficher des positions *approximatives*
    /// calculées depuis les horaires temps réel (trip updates GTFS-RT / SIRI).
    /// Miroir de la détection `hasVehicleApi` de bus-connect.
    static func hasVehicleApi(networkId: String, subnetworkName: String? = nil) async -> Bool {
        guard let config = await fetchConfig(networkId: networkId) else { return false }
        return resolveEndpoint(config: config, subnetworkName: subnetworkName) != nil
    }

    /// Calcule des positions véhicule **approximatives** pour une ligne, à partir
    /// des trip updates temps réel (GTFS-RT / SIRI) quand le réseau n'expose PAS
    /// d'API véhicule (GPS). On interpole la position le long du tracé GTFS entre
    /// les deux arrêts encadrant l'instant courant.
    ///
    /// ⚠️ À n'utiliser **que** si `hasVehicleApi == false` : sinon les positions
    /// réelles font foi et l'approximation introduirait des doublons/erreurs.
    /// Portage de `calculateApproximatePosition` / `loadApproximatePositions`
    /// de bus-connect (`src/pages/Horaires/map.js`).
    static func fetchApproximateVehiclePositions(
        networkId: String,
        routeId: String,
        subnetworkName: String? = nil,
        maxTrips: Int = 40
    ) async -> [ActiveVehiclePosition] {
        let published: Bool
        do { published = try await GTFSAppSource.resolve(networkId: networkId) }
        catch { return [] }
        #if !WIDGET_EXTENSION
        if published && IDFMTransportSource.matches(networkId) {
            return (try? await publishedIDFMApproximatePositions(routeId: routeId, maxTrips: maxTrips)) ?? []
        }
        #endif
        guard let config = await fetchRealtimeConfig(networkId: networkId) else { return [] }
        guard let endpoint = resolveRealtimeEndpoint(config: config, subnetworkName: subnetworkName) else { return [] }

        let updates = await fetchTripUpdateMessages(endpoint: endpoint, preserveIdentifiers: published)
        guard !updates.isEmpty else { return [] }

        if published {
            #if !WIDGET_EXTENSION
            return (try? await publishedApproximatePositions(networkId: networkId, routeId: routeId,
                updates: updates, maxTrips: maxTrips, now: Date())) ?? []
            #else
            // Widgets display stop departures and never draw vehicle positions.
            return []
            #endif
        }
        let wantedRoute = routeId.trimmingCharacters(in: .whitespacesAndNewlines)

        // Grouper les stop_time_update par trip, pour les trips de la ligne voulue.
        var byTrip: [String: [StopTimeUpdateMessage]] = [:]
        var order: [String] = []
        for upd in updates {
            guard let tid = shortId(upd.trip?.tripID), !tid.isEmpty else { continue }
            // Astrobus / ATOUMOD : feed shortId ≠ route_id GTFS complet.
            guard SupabaseService.routeIdsMatch(upd.trip?.routeID, wantedRoute) else { continue }
            if byTrip[tid] == nil { order.append(tid) }
            byTrip[tid, default: []].append(contentsOf: upd.stopTimeUpdates)
        }
        guard !byTrip.isEmpty else { return [] }

        let now = Date()
        let nowTs = now.timeIntervalSince1970

        // Calcul en parallèle (chaque trip déclenche des fetch stop_times / shape mis en cache).
        return await withTaskGroup(of: ActiveVehiclePosition?.self) { group in
            for tid in order.prefix(maxTrips) {
                guard let stopUpdates = byTrip[tid] else { continue }
                group.addTask {
                    await approximatePosition(
                        networkId: networkId,
                        routeId: wantedRoute,
                        tripId: tid,
                        stopUpdates: stopUpdates,
                        now: now,
                        nowTs: nowTs
                    )
                }
            }
            var results: [ActiveVehiclePosition] = []
            for await item in group {
                if let item { results.append(item) }
            }
            return results
        }
    }

    #if !WIDGET_EXTENSION
    /// IDFM's line-scoped public forecast transport needs no legacy Supabase
    /// endpoint configuration. Supabase is queried only for dated manual changes.
    private static func publishedIDFMApproximatePositions(routeId: String, maxTrips: Int) async throws -> [ActiveVehiclePosition] {
        typealias Positions = IDFMPublishedGTFSPositions
        let batch = try await Positions.shared.courses(routeId: routeId, maxTrips: maxTrips)
        guard !batch.courses.isEmpty else { return [] }
        let groups = Dictionary(grouping: batch.courses) { GTFSAppSource.serviceDateString(on: $0.serviceDate) }
        let service = GTFSAppDataService.shared
        var prepared: [(Positions.Course, Positions.ManualChanges, [[CLLocationCoordinate2D]])] = []
        for day in groups.keys.sorted() {
            try Task.checkCancellation()
            let base = ["network_id": "eq.IDFM"]
            async let cancellations: [CancelledTrip] = publishedManualRows("cancelled_trips", query: base.merging(["cancellation_date": "eq.\(day)"]) { _, new in new }, select: "trip_id,reason")
            async let delays: [DelayedTrip] = publishedManualRows("delayed_trips", query: base.merging(["delay_date": "eq.\(day)"]) { _, new in new }, select: "trip_id,delay_minutes,reason")
            async let skips: [ManualStopSuppression] = publishedManualRows("manual_stop_suppressions", query: base.merging(["date_from": "lte.\(day)", "date_to": "gte.\(day)"]) { _, new in new }, select: "id,network_id,trip_id,stop_id,stop_sequence,date_from,date_to,reason,description,affected_stops_names")
            let endpointQuery = base.merging(["effective_date": "eq.\(day)", "is_active": "eq.true"]) { _, new in new }
            async let termini: [PublishedApproxEndpoint] = publishedManualRows("exceptional_terminus", query: endpointQuery, select: "trip_id,exceptional_terminus_stop_id")
            async let departures: [PublishedApproxEndpoint] = publishedManualRows("exceptional_departures", query: endpointQuery, select: "trip_id,exceptional_departure_stop_id")
            let (cancelled, delayed, suppressed, ends, starts) = try await (cancellations, delays, skips, termini, departures)
            for course in groups[day]! {
                let manual = Positions.ManualChanges(cancelled: cancelled.contains { $0.tripId == course.tripId },
                    delayMinutes: delayed.first { $0.tripId == course.tripId }?.delayMinutes,
                    suppressed: suppressed.filter { $0.tripId == course.tripId }.map { Positions.Suppression(stopId: $0.stopId, sequence: $0.stopSequence) },
                    departureStopId: starts.first { $0.tripId == course.tripId }?.exceptionalDepartureStopId,
                    terminusStopId: ends.first { $0.tripId == course.tripId }?.exceptionalTerminusStopId)
                // Future, finished, cancelled or contradictory courses do not
                // trigger shape requests or create stationary phantom vehicles.
                guard Positions.progress(course: course, manual: manual, at: Date()) != nil else { continue }
                let shapes = try await service.tripShapes(networkId: "IDFM", tripId: course.tripId)
                prepared.append((course, manual, shapes))
            }
        }
        try Task.checkCancellation()
        guard try await service.manifest(networkId: "IDFM").version == batch.version else { return [] }
        let now = Date()
        return prepared.compactMap { course, manual, shapes in
            guard let progress = Positions.progress(course: course, manual: manual, at: now) else { return nil }
            return Positions.vehicle(progress: progress, shapes: shapes, tripId: course.tripId, routeId: routeId)
        }
    }

    private struct PublishedApproxTrip {
        let id: String
        let date: Date
        let stops: [StopTimeEntry]
    }
    private struct PublishedApproxEndpoint: Decodable {
        let tripId: String
        let exceptionalTerminusStopId: String?
        let exceptionalDepartureStopId: String?
    }

    /// Managed feeds use the versioned service cache and exact, dated identities.
    /// Manual data is read once per service day, not once per vehicle.
    private static func publishedApproximatePositions(
        networkId: String, routeId: String, updates: [TripUpdateMessage], maxTrips: Int, now: Date
    ) async throws -> [ActiveVehiclePosition] {
        let service = GTFSAppDataService.shared
        let manifest = try await service.manifest(networkId: networkId)
        let fresh = updates.filter { update in
            guard update.trip?.routeID == routeId, let stamp = update.timestamp else { return false }
            let age = now.timeIntervalSince1970 - Double(stamp)
            return age >= 0 && age < 120
        }
        let ids = Array(Set(fresh.compactMap { $0.trip?.tripID }.filter { !$0.isEmpty })).sorted()
        var candidates: [PublishedApproxTrip] = []
        // Details and calendars are version-cached. Keep the small RT shortlist bounded.
        for id in ids.prefix(max(0, min(maxTrips, 40))) {
            guard !fresh.contains(where: { $0.trip?.tripID == id && $0.trip?.canceled == true }),
                  let trip = try await service.lookupTrip(networkId: networkId, tripId: id), trip.routeId == routeId else { continue }
            let stops = try await service.tripStopTimes(networkId: networkId, tripId: id)
            guard let date = try await PublishedGTFSMapRealtime.serviceDate(networkId: networkId, tripId: id, stops: stops, now: now) else { continue }
            candidates.append(PublishedApproxTrip(id: id, date: date, stops: stops))
        }
        var result: [ActiveVehiclePosition] = []
        let groups = Dictionary(grouping: candidates) { GTFSAppSource.serviceDateString(on: $0.date) }
        for (day, trips) in groups {
            let base = ["network_id": "eq.\(networkId)"]
            async let cancellations: [CancelledTrip] = publishedManualRows("cancelled_trips", query: base.merging(["cancellation_date": "eq.\(day)"]) { _, new in new }, select: "trip_id,reason")
            async let delays: [DelayedTrip] = publishedManualRows("delayed_trips", query: base.merging(["delay_date": "eq.\(day)"]) { _, new in new }, select: "trip_id,delay_minutes,reason")
            async let skips: [ManualStopSuppression] = publishedManualRows("manual_stop_suppressions", query: base.merging(["date_from": "lte.\(day)", "date_to": "gte.\(day)"]) { _, new in new }, select: "id,network_id,trip_id,stop_id,stop_sequence,date_from,date_to,reason,description,affected_stops_names")
            let endpointQuery = base.merging(["effective_date": "eq.\(day)", "is_active": "eq.true"]) { _, new in new }
            async let termini: [PublishedApproxEndpoint] = publishedManualRows("exceptional_terminus", query: endpointQuery, select: "trip_id,exceptional_terminus_stop_id")
            async let departures: [PublishedApproxEndpoint] = publishedManualRows("exceptional_departures", query: endpointQuery, select: "trip_id,exceptional_departure_stop_id")
            let (cancelled, delayed, suppressed, ends, starts) = try await (cancellations, delays, skips, termini, departures)
            for trip in trips {
                guard !cancelled.contains(where: { $0.tripId == trip.id }) else { continue }
                let manualDelay = delayed.first { $0.tripId == trip.id }?.delayMinutes
                let realtime = buildRealtimeSnapshot(from: fresh.filter { $0.trip?.tripID == trip.id }, routeId: routeId, tripId: trip.id,
                    scheduledStopTimes: trip.stops, referenceDate: trip.date, strictIdentifiers: true,
                    serviceTimeZone: manifest.timezone)
                guard realtime?.tripCanceled != true else { continue }
                let timeline = publishedApproximateTimeline(stops: trip.stops, date: trip.date, timezone: manifest.timezone,
                    manualDelay: manualDelay, suppressions: suppressed.filter { $0.tripId == trip.id }, realtime: realtime,
                    departureStopId: starts.first { $0.tripId == trip.id }?.exceptionalDepartureStopId,
                    terminusStopId: ends.first { $0.tripId == trip.id }?.exceptionalTerminusStopId)
                guard timeline.count >= 2, let first = timeline.first, now.timeIntervalSince1970 >= first.t else { continue }
                let nowTs = now.timeIntervalSince1970
                if let index = (0..<(timeline.count - 1)).first(where: { nowTs >= timeline[$0].t && nowTs < timeline[$0 + 1].t }) {
                    let from = timeline[index], to = timeline[index + 1]
                    guard let aLat = from.stop.lat, let aLon = from.stop.lon, let bLat = to.stop.lat, let bLon = to.stop.lon else { continue }
                    let shape = try await service.tripShapes(networkId: networkId, tripId: trip.id).first ?? []
                    let progress = (nowTs - from.t) / (to.t - from.t)
                    let (coord, bearing) = interpolatePosition(shape: shape,
                        from: CLLocationCoordinate2D(latitude: aLat, longitude: aLon),
                        to: CLLocationCoordinate2D(latitude: bLat, longitude: bLon), progress: progress)
                    result.append(makeApproxVehicle(networkId: networkId, routeId: routeId, tripId: trip.id,
                        coord: coord, bearing: bearing, anchor: to.stop, atStop: false, now: now))
                } else if let last = timeline.last, nowTs >= last.t, nowTs - last.t <= 600,
                          let lat = last.stop.lat, let lon = last.stop.lon {
                    result.append(makeApproxVehicle(networkId: networkId, routeId: routeId, tripId: trip.id,
                        coord: CLLocationCoordinate2D(latitude: lat, longitude: lon), bearing: nil,
                        anchor: last.stop, atStop: true, now: now))
                }
            }
        }
        guard try await service.manifest(networkId: networkId).version == manifest.version else { return [] }
        return result
    }

    private static func publishedManualRows<T: Decodable>(_ table: String, query: [String: String], select: String) async throws -> [T] {
        var result: [T] = []
        while result.count < 10_000 {
            let page: [T] = try await SupabaseService.shared.fetchPublicTransitDisruptions(from: table, query: query, select: select, order: "id.asc", limit: 1000, offset: result.count)
            result += page
            if page.count < 1000 { return result }
        }
        throw GTFSAppDataError.excessiveData
    }

    private static func publishedApproximateTimeline(
        stops: [StopTimeEntry], date: Date, timezone: String, manualDelay: Int?,
        suppressions: [ManualStopSuppression], realtime: TripRealtimeSnapshot?,
        departureStopId: String?, terminusStopId: String?
    ) -> [(stop: VehicleStopRow, t: TimeInterval)] {
        func endpointIndex(_ id: String?) -> Int? {
            guard let id else { return nil }
            let matches = stops.indices.filter { stops[$0].stopId == id }
            return matches.count == 1 ? matches[0] : nil
        }
        let start = endpointIndex(departureStopId), end = endpointIndex(terminusStopId)
        // An exceptional endpoint on a loop without an occurrence is ambiguous.
        if (departureStopId != nil && start == nil) || (terminusStopId != nil && end == nil) { return [] }
        var result: [(stop: VehicleStopRow, t: TimeInterval)] = []
        for (index, stop) in stops.enumerated() {
            guard index >= (start ?? 0), index <= (end ?? stops.count - 1),
                  let id = stop.stopId, let sequence = stop.stopSequence,
                  let rawTime = stop.departureTime ?? stop.arrivalTime,
                  let scheduled = GTFSAppSource.dateFromGTFS(rawTime, on: date, timeZone: timezone) else { continue }
            let repeated = stops.filter { $0.stopId == id }.count > 1
            let skipped = suppressions.contains { $0.stopId == id && ($0.stopSequence == nil || $0.stopSequence == sequence) }
                || realtime?.skippedByStopSequence[sequence] == true
                || (!repeated && realtime?.skippedByStopId[id] == true)
            guard !skipped else { continue }
            let delay = manualDelay ?? realtime?.delayByStopSequence[sequence]
                ?? (repeated ? nil : realtime?.delayByStopId[id]) ?? realtime?.tripDelayMinutes ?? 0
            let row = VehicleStopRow(sequence: sequence, stopId: id, stopName: stop.stops?.stopName ?? id,
                stopDesc: stop.stops?.stopDesc, city: stop.stops?.city, lat: stop.stops?.stopLat,
                lon: stop.stops?.stopLon, scheduledTime: rawTime)
            result.append((row, scheduled.addingTimeInterval(Double(delay) * 60).timeIntervalSince1970))
        }
        return result
    }

    #endif

    /// Récupère les `TripUpdateMessage` bruts depuis un endpoint horaires temps réel.
    private static func fetchTripUpdateMessages(endpoint: RealtimeEndpoint, preserveIdentifiers: Bool = false) async -> [TripUpdateMessage] {
        switch endpoint.type {
        case .gtfsRT:
            guard let url = buildURL(base: endpoint.url, params: endpoint.params, proxyEndpoint: .gtfsRT) else { return [] }
            guard let (data, _) = await fetchData(url: url, accept: "application/json, application/x-protobuf, application/octet-stream") else { return [] }
            if let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return parseTripUpdatesFromJSONPayload(payload, preserveIdentifiers: preserveIdentifiers)
            }
            return GTFSRTProtobufParser.parseTripUpdates(data: data)
        case .siri:
            guard let url = buildURL(base: endpoint.url, params: endpoint.params, proxyEndpoint: .siri) else { return [] }
            guard let (rawData, _) = await fetchData(url: url, accept: "application/xml, text/xml, application/json, application/zip") else { return [] }
            let data = unzipIfNeeded(rawData)
            let xml: String
            if let utf8 = String(data: data, encoding: .utf8), !utf8.isEmpty { xml = utf8 }
            else if let latin1 = String(data: data, encoding: .isoLatin1), !latin1.isEmpty { xml = latin1 }
            else { return [] }
            let et = SIRIEstimatedTimetableParser.parse(xml: xml, preserveIdentifiers: preserveIdentifiers)
            return et.isEmpty ? SIRIStopMonitoringParser.parse(xml: xml, preserveIdentifiers: preserveIdentifiers) : et
        case .siriVM:
            return []
        }
    }

    /// Calcule la position approximative d'UN trip (ou `nil` si pas en circulation).
    private static func approximatePosition(
        networkId: String,
        routeId: String,
        tripId: String,
        stopUpdates: [StopTimeUpdateMessage],
        now: Date,
        nowTs: TimeInterval
    ) async -> ActiveVehiclePosition? {
        // 1. Arrêts ordonnés du trip (coords + horaires théoriques), avec cache.
        let key = "\(networkId)|\(tripId)"
        let stops: [VehicleStopRow]
        if let cached = await ApproxGeometryCache.shared.stops(for: key) {
            stops = cached
        } else {
            let fetched = await SupabaseService.shared.fetchTripStopTimes(
                networkId: networkId, tripId: tripId, routeId: routeId
            )
            if !fetched.isEmpty { await ApproxGeometryCache.shared.setStops(fetched, for: key) }
            stops = fetched
        }
        guard stops.count >= 2 else { return nil }

        // 2. Heures prédites / retards depuis le flux temps réel.
        var predictedByStop: [String: Int] = [:]
        var delayByStop: [String: Int] = [:]
        var delayBySeq: [Int: Int] = [:]
        var firstDelay: Int?
        for u in stopUpdates {
            if u.skipped { continue }
            if let p = u.predictedTime, p > 1_000_000_000, let sid = u.stopID, !sid.isEmpty {
                predictedByStop[sid] = p
            }
            if let d = u.delay {
                if firstDelay == nil, d != 0 { firstDelay = d }
                if let sid = u.stopID, !sid.isEmpty { delayByStop[sid] = d }
                if let seq = u.stopSequence { delayBySeq[seq] = d }
            }
        }
        let tripDelay = firstDelay ?? 0

        // 3. Heure "effective" (unix) par arrêt : prédite si dispo, sinon théorique + retard.
        func effectiveTime(_ stop: VehicleStopRow) -> TimeInterval? {
            if let sid = stop.stopId, let p = predictedByStop[sid] { return TimeInterval(p) }
            guard let scheduled = stop.scheduledDepartureDate(referenceDate: now)?.timeIntervalSince1970 else { return nil }
            let delaySec: Int
            if let sid = stop.stopId, let d = delayByStop[sid] { delaySec = d }
            else if let d = delayBySeq[stop.sequence] { delaySec = d }
            else { delaySec = tripDelay }
            return scheduled + TimeInterval(delaySec)
        }

        var timeline: [(stop: VehicleStopRow, t: TimeInterval)] = []
        for s in stops {
            guard let t = effectiveTime(s) else { continue }
            timeline.append((s, t))
        }
        guard timeline.count >= 2 else { return nil }

        // 4. Le trajet a-t-il commencé ?
        guard let firstT = timeline.first?.t, nowTs >= firstT else { return nil }

        // 5. Segment courant.
        var segmentIndex: Int?
        for i in 0..<(timeline.count - 1) where nowTs >= timeline[i].t && nowTs < timeline[i + 1].t {
            segmentIndex = i
            break
        }

        // 6. Après le dernier arrêt connu → terminus (≤10 min) sinon trajet terminé.
        guard let i = segmentIndex else {
            guard let last = timeline.last, nowTs >= last.t, nowTs - last.t <= 600,
                  let lat = last.stop.lat, let lon = last.stop.lon else { return nil }
            return makeApproxVehicle(
                networkId: networkId, routeId: routeId, tripId: tripId,
                coord: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                bearing: nil, anchor: last.stop, atStop: true, now: now
            )
        }

        let fromStop = timeline[i].stop
        let toStop = timeline[i + 1].stop
        guard let fLat = fromStop.lat, let fLon = fromStop.lon,
              let tLat = toStop.lat, let tLon = toStop.lon else { return nil }
        let fromC = CLLocationCoordinate2D(latitude: fLat, longitude: fLon)
        let toC = CLLocationCoordinate2D(latitude: tLat, longitude: tLon)

        let total = timeline[i + 1].t - timeline[i].t
        let progress = total > 0 ? max(0, min(1, (nowTs - timeline[i].t) / total)) : 0

        // 7. Géométrie : sous-portion du tracé GTFS si dispo, sinon segment droit.
        let shape = await tripShape(networkId: networkId, routeId: routeId, tripId: tripId)
        let (coord, bearing) = interpolatePosition(shape: shape, from: fromC, to: toC, progress: progress)

        return makeApproxVehicle(
            networkId: networkId, routeId: routeId, tripId: tripId,
            coord: coord, bearing: bearing, anchor: toStop, atStop: false, now: now
        )
    }

    private static func makeApproxVehicle(
        networkId: String,
        routeId: String,
        tripId: String,
        coord: CLLocationCoordinate2D,
        bearing: Double?,
        anchor: VehicleStopRow?,
        atStop: Bool,
        now: Date
    ) -> ActiveVehiclePosition {
        ActiveVehiclePosition(
            vehicleId: "approx_\(tripId)",
            vehicleLabel: nil,
            networkId: networkId,
            routeId: routeId,
            tripId: tripId,
            directionId: nil,
            stopId: anchor?.stopId,
            stopSequence: anchor?.sequence,
            currentStatus: atStop ? "STOPPED_AT" : "IN_TRANSIT_TO",
            latitude: coord.latitude,
            longitude: coord.longitude,
            lat: nil,
            lon: nil,
            bearing: bearing,
            speed: nil,
            timestamp: String(Int(now.timeIntervalSince1970)),
            isApproximate: true
        )
    }

    private static func tripShape(networkId: String, routeId: String, tripId: String) async -> [CLLocationCoordinate2D] {
        let key = "\(networkId)|\(tripId)"
        if let cached = await ApproxGeometryCache.shared.shape(for: key) { return cached }
        let shapes = await SupabaseService.shared.fetchTripShape(
            networkId: networkId, tripId: tripId, routeId: routeId
        )
        let flat = shapes.first ?? []
        await ApproxGeometryCache.shared.setShape(flat, for: key)
        return flat
    }

    /// Interpole une position le long du tracé entre deux arrêts (fraction `progress`).
    private static func interpolatePosition(
        shape: [CLLocationCoordinate2D],
        from: CLLocationCoordinate2D,
        to: CLLocationCoordinate2D,
        progress: Double
    ) -> (CLLocationCoordinate2D, Double?) {
        var path: [CLLocationCoordinate2D] = [from, to]
        if shape.count >= 2 {
            let a = nearestIndex(on: shape, to: from)
            let b = nearestIndex(on: shape, to: to)
            if a != b {
                let lo = min(a, b), hi = max(a, b)
                var sub = Array(shape[lo...hi])
                if a > b { sub.reverse() }
                path = sub
            }
        }
        guard path.count >= 2 else { return (from, nil) }

        var segLengths: [Double] = []
        var total = 0.0
        for k in 0..<(path.count - 1) {
            let d = distanceMeters(path[k], path[k + 1])
            segLengths.append(d)
            total += d
        }
        guard total > 0 else { return (path[0], nil) }

        let target = total * max(0, min(1, progress))
        var acc = 0.0
        for k in 0..<segLengths.count {
            if acc + segLengths[k] >= target {
                let f = segLengths[k] > 0 ? (target - acc) / segLengths[k] : 0
                let p0 = path[k], p1 = path[k + 1]
                let lat = p0.latitude + (p1.latitude - p0.latitude) * f
                let lon = p0.longitude + (p1.longitude - p0.longitude) * f
                let bearing = bearingBetween(
                    fromLat: p0.latitude, fromLon: p0.longitude,
                    toLat: p1.latitude, toLon: p1.longitude
                )
                return (CLLocationCoordinate2D(latitude: lat, longitude: lon), bearing)
            }
            acc += segLengths[k]
        }
        let last = path[path.count - 1], prev = path[path.count - 2]
        let bearing = bearingBetween(
            fromLat: prev.latitude, fromLon: prev.longitude,
            toLat: last.latitude, toLon: last.longitude
        )
        return (last, bearing)
    }

    private static func nearestIndex(on coords: [CLLocationCoordinate2D], to target: CLLocationCoordinate2D) -> Int {
        var best = 0
        var bestDist = Double.greatestFiniteMagnitude
        for (i, c) in coords.enumerated() {
            let dLat = c.latitude - target.latitude
            let dLon = c.longitude - target.longitude
            let d = dLat * dLat + dLon * dLon
            if d < bestDist { bestDist = d; best = i }
        }
        return best
    }

    private static func distanceMeters(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }

    /// Cap (0-360°) entre deux coordonnées — local pour éviter une dépendance à
    /// `BearingUtils` (défini côté app, indisponible dans l'extension widget).
    private static func bearingBetween(
        fromLat: Double, fromLon: Double, toLat: Double, toLon: Double
    ) -> Double {
        let lat1 = fromLat * .pi / 180
        let lat2 = toLat * .pi / 180
        let dLon = (toLon - fromLon) * .pi / 180
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let deg = atan2(y, x) * 180 / .pi
        return (deg + 360).truncatingRemainder(dividingBy: 360)
    }

    private static func fetchConfig(networkId: String) async -> NetworkVehicleRealtimeConfig? {
        if let cached = await realtimeConfigCache.vehicleConfig(for: networkId) { return cached }
        let rows: [NetworkVehicleRealtimeConfig] = (try? await SupabaseService.shared.fetch(
            from: "networks",
            query: ["network_id": "eq.\(networkId)"],
            select: "has_gtfs_rt_vp_api,has_siri_vm_api,vp_gtfs_rt_url,vp_siri_vm_url,vp_params,vp_requires_api_key,subnetworks",
            limit: 1
        )) ?? []
        if let config = rows.first { await realtimeConfigCache.set(vehicle: config, for: networkId) }
        return rows.first
    }

    private static func fetchRealtimeConfig(networkId: String) async -> NetworkScheduleRealtimeConfig? {
        if let cached = await realtimeConfigCache.scheduleConfig(for: networkId) { return cached }
        let rows: [NetworkScheduleRealtimeConfig] = (try? await SupabaseService.shared.fetch(
            from: "networks",
            query: ["network_id": "eq.\(networkId)"],
            select: "has_siri_api,has_gtfs_rt_api,has_gtfs_rt_vp_api,gtfs_rt_url,gtfs_rt_params,siri_api_url,siri_api_params,vp_gtfs_rt_url,vp_params,requires_api_key,subnetworks",
            limit: 1
        )) ?? []
        if let config = rows.first { await realtimeConfigCache.set(schedule: config, for: networkId) }
        return rows.first
    }

    private static func resolveEndpoint(config: NetworkVehicleRealtimeConfig, subnetworkName: String?) -> VehicleEndpoint? {
        if
            let subnetworkName,
            let subnetworks = config.subnetworks,
            let subnetwork = subnetworks.first(where: { $0.name == subnetworkName }),
            let vehiclePosition = subnetwork.vehiclePosition,
            let endpoint = VehicleEndpoint(config: vehiclePosition)
        {
            return endpoint
        }

        let proxy = config.vpRequiresApiKey == true
        if config.hasGtfsRtVpApi == true, let url = config.vpGtfsRtUrl, !url.isEmpty {
            return VehicleEndpoint(type: .gtfsRT, url: url, params: config.vpParams?.stringDictionary ?? [:], requiresProxy: proxy)
        }

        if config.hasSiriVmApi == true, let url = config.vpSiriVmUrl, !url.isEmpty {
            return VehicleEndpoint(type: .siriVM, url: url, params: config.vpParams?.stringDictionary ?? [:], requiresProxy: proxy)
        }

        return nil
    }

    private static func resolveRealtimeEndpoint(config: NetworkScheduleRealtimeConfig, subnetworkName: String?) -> RealtimeEndpoint? {
        // 1) Config réel du sous-réseau si présente
        if
            let subnetworkName,
            let subnetworks = config.subnetworks,
            let subnetwork = subnetworks.first(where: { $0.name == subnetworkName }),
            let realtime = subnetwork.realtime,
            let endpoint = RealtimeEndpoint(config: realtime)
        {
            return endpoint
        }

        // 2) Config GLOBALE sur la ligne `networks` (équivalent bus-connect: colonnes
        //    `gtfs_rt_url`, `gtfs_rt_params`, `siri_api_url`, `siri_api_params`).
        //    Priorité : GTFS-RT puis SIRI, comme fait `fetchRealtimeData` dans bus-connect.
        let proxy = config.requiresApiKey == true
        if config.hasGtfsRtApi == true, let url = config.gtfsRtUrl, !url.isEmpty {
            return RealtimeEndpoint(
                type: .gtfsRT,
                url: url,
                params: config.gtfsRtParams?.stringDictionary ?? [:],
                requiresProxy: proxy
            )
        }
        if config.hasSiriApi == true, let url = config.siriApiUrl, !url.isEmpty {
            return RealtimeEndpoint(
                type: .siri,
                url: url,
                params: config.siriApiParams?.stringDictionary ?? [:],
                requiresProxy: proxy
            )
        }

        // 3) Fallback "feed unifié" : certains réseaux publient un seul GTFS-RT
        //    qui contient à la fois VehiclePositions ET TripUpdates. Dans ce cas
        //    seul `vp_gtfs_rt_url` est rempli — on l'essaie quand même pour les
        //    TripUpdates.
        if let url = config.vpGtfsRtUrl, !url.isEmpty,
           (config.hasGtfsRtApi == true || config.hasGtfsRtVpApi == true) {
            return RealtimeEndpoint(
                type: .gtfsRT,
                url: url,
                params: config.vpParams?.stringDictionary ?? [:]
            )
        }

        // 4) Dernier fallback : reprendre n'importe quelle config realtime trouvée
        //    dans les sous-réseaux (utile si le réseau n'a que `has_*_api` activé
        //    mais que l'URL est définie sur l'un des sous-réseaux).
        let candidates = config.subnetworks?.compactMap(\.realtime) ?? []

        if config.hasGtfsRtApi == true {
            if let firstGtfs = candidates.first(where: { $0.type?.lowercased() == "gtfs-rt" }),
               let endpoint = RealtimeEndpoint(config: firstGtfs) {
                return endpoint
            }
        }

        if config.hasSiriApi == true {
            if let firstSiri = candidates.first(where: { $0.type?.lowercased() == "siri" }),
               let endpoint = RealtimeEndpoint(config: firstSiri) {
                return endpoint
            }
        }

        return nil
    }

    private static func fetchSiriVM(endpoint: VehicleEndpoint, preserveIdentifiers: Bool = false) async -> [ActiveVehiclePosition] {
        guard let url = buildURL(base: endpoint.url, params: endpoint.params, proxyEndpoint: .siriVM) else { return [] }
        guard let (data, _) = await fetchData(url: url, accept: "application/xml, text/xml, application/json, application/zip") else { return [] }

        let xmlData = unzipIfNeeded(data)
        let xml: String
        if let utf8 = String(data: xmlData, encoding: .utf8), !utf8.isEmpty {
            xml = utf8
        } else if let latin1 = String(data: xmlData, encoding: .isoLatin1), !latin1.isEmpty {
            xml = latin1
        } else {
            return []
        }
        return SIRIVehicleParser.parse(xml: xml, preserveIdentifiers: preserveIdentifiers)
    }

    private static func fetchGtfsRT(endpoint: VehicleEndpoint, preserveIdentifiers: Bool = false) async -> [ActiveVehiclePosition] {
        guard let url = buildURL(base: endpoint.url, params: endpoint.params, proxyEndpoint: .gtfsRTVP) else { return [] }
        guard let (rawData, _) = await fetchData(url: url, accept: "application/json, application/x-protobuf, application/octet-stream") else { return [] }
        let data = unzipIfNeeded(rawData)
        if let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let parsed = parseGtfsRtJson(payload: payload, preserveIdentifiers: preserveIdentifiers)
            if !parsed.isEmpty { return parsed }
        }
        return parseGtfsRtProtobuf(data: data, preserveIdentifiers: preserveIdentifiers)
    }

    /// Extrait le premier fichier d'une archive ZIP (signature PK\x03\x04).
    /// Supporte stored (method 0) et deflate (method 8).
    private static func extractFirstZipEntry(data: Data) -> Data? {
        guard data.count > 30,
              data[data.startIndex] == 0x50,
              data[data.startIndex + 1] == 0x4B,
              data[data.startIndex + 2] == 0x03,
              data[data.startIndex + 3] == 0x04 else {
            return nil
        }

        let s = data.startIndex
        let method = UInt16(data[s + 8]) | (UInt16(data[s + 9]) << 8)
        let compSize = Int(UInt32(data[s + 18]) | (UInt32(data[s + 19]) << 8) | (UInt32(data[s + 20]) << 16) | (UInt32(data[s + 21]) << 24))
        let uncompSize = Int(UInt32(data[s + 22]) | (UInt32(data[s + 23]) << 8) | (UInt32(data[s + 24]) << 16) | (UInt32(data[s + 25]) << 24))
        let nameLen = Int(UInt16(data[s + 26]) | (UInt16(data[s + 27]) << 8))
        let extraLen = Int(UInt16(data[s + 28]) | (UInt16(data[s + 29]) << 8))

        let headerSize = 30 + nameLen + extraLen
        guard data.count >= headerSize + compSize else { return nil }

        let payload = data[(s + headerSize)..<(s + headerSize + compSize)]

        if method == 0 { return Data(payload) }
        guard method == 8 else { return nil }

        let destSize = max(uncompSize, compSize * 4)
        let source = Array(payload)
        var dest = [UInt8](repeating: 0, count: destSize)
        let decoded = compression_decode_buffer(&dest, destSize, source, source.count, nil, COMPRESSION_ZLIB)
        guard decoded > 0 else { return nil }
        return Data(dest.prefix(decoded))
    }

    /// Détecte si les données sont un ZIP et les décompresse si nécessaire.
    private static func unzipIfNeeded(_ data: Data) -> Data {
        if data.count > 4,
           data[data.startIndex] == 0x50,
           data[data.startIndex + 1] == 0x4B,
           let extracted = extractFirstZipEntry(data: data) {
            print("📦 Unzipped \(data.count) → \(extracted.count) bytes")
            return extracted
        }
        return data
    }

    private static func fetchData(url: URL, accept: String) async -> (Data, URLResponse)? {
        await RTDataCache.shared.fetch(url: url, accept: accept)
    }

    private enum ProxyEndpoint: String {
        case siri = "/siri/stop-monitoring"
        case siriVM = "/siri/vehicle-monitoring"
        case gtfsRT = "/gtfs-rt/trip-updates"
        case gtfsRTVP = "/gtfs-rt/vehicle-positions"
        case generic = "/proxy"
    }

    /// Domaines qui nécessitent le proxy (auth headers, CORS, rate limiting).
    /// Miroir de PROXY_DOMAINS dans bus-connect/src/services/realtime.js.
    private static let proxyDomains: Set<String> = [
        "ara-api.enroute.mobi",
        "pysae.com",
        "api.pysae.com",
        "bustohm.fr",
        "api.bustohm.fr",
        "gtfs.bustohm.fr",
        "realtime.bustohm.fr",
        "api.bibus.fr",
        "gtfs.bibus.fr",
        "realtime.bibus.fr",
        "bus-tracker.fr",
        "gtfs.bus-tracker.fr",
        "api.bus-tracker.fr",
        "api.keolis.com",
        "gtfs.keolis.com",
        "realtime.keolis.com",
        "api.transdev.com",
        "gtfs.transdev.com",
        "realtime.transdev.com",
        "api.ratp.fr",
        "gtfs.ratp.fr",
        "realtime.ratp.fr",
        "api.star.fr",
        "gtfs.star.fr",
        "realtime.star.fr",
        "api.tisseo.fr",
        "gtfs.tisseo.fr",
        "realtime.tisseo.fr",
        "api.sncf.com",
        "gtfs.sncf.com",
        "realtime.sncf.com",
        "ilevia.fr",
        "api.ilevia.fr",
        "media.ilevia.fr",
    ]

    private static func needsProxy(url: String) -> Bool {
        guard let host = URLComponents(string: url)?.host?.lowercased() else { return false }
        return proxyDomains.contains(where: { host.contains($0) })
    }

    private static func buildURL(base: String, params: [String: String], proxyEndpoint: ProxyEndpoint? = nil) -> URL? {
        guard var directComponents = URLComponents(string: base) else { return nil }
        var queryItems = directComponents.queryItems ?? []
        for (key, value) in params {
            queryItems.append(URLQueryItem(name: key, value: value))
        }
        directComponents.queryItems = queryItems.isEmpty ? nil : queryItems
        guard let directURL = directComponents.url else { return nil }

        // Ne proxier que les domaines qui le nécessitent (comme bus-connect)
        guard let endpoint = proxyEndpoint, needsProxy(url: base) else {
            return directURL
        }

        guard var proxyComponents = URLComponents(string: Config.proxyURL + endpoint.rawValue) else {
            return directURL
        }
        proxyComponents.queryItems = [
            URLQueryItem(name: "url", value: directURL.absoluteString)
        ]
        return proxyComponents.url ?? directURL
    }

    private static func parseGtfsRtJson(payload: [String: Any], preserveIdentifiers: Bool = false) -> [ActiveVehiclePosition] {
        func identify(_ value: String?) -> String? {
            preserveIdentifiers ? FavoriteTripRealtimeIdentity.raw(value) : shortId(value)
        }

        let entities = gtfsRtEntityObjects(from: payload)
        var results: [ActiveVehiclePosition] = []
        results.reserveCapacity(entities.count)

        for entity in entities {
            guard let vehicle = entity["vehicle"] as? [String: Any] else { continue }
            guard let position = vehicle["position"] as? [String: Any] else { continue }

            let lat = jsonDouble(position["latitude"] ?? position["lat"])
            let lon = jsonDouble(position["longitude"] ?? position["lon"] ?? position["lng"])
            guard let lat, let lon else { continue }

            let trip = (vehicle["trip"] as? [String: Any]) ?? [:]
            let vehicleInfo = vehicle["vehicle"] as? [String: Any]
            let vehicleIdRaw = (vehicleInfo?["id"] as? String)
                ?? parseGtfsRtStringId(vehicleInfo?["id"])
                ?? (entity["id"] as? String)
            let vehicleId = identify(vehicleIdRaw)
            let tripId = identify(
                (trip["tripId"] as? String) ?? (trip["trip_id"] as? String)
            )
            let routeId = identify(
                (trip["routeId"] as? String) ?? (trip["route_id"] as? String)
            )
            let directionId: Int? = {
                let raw = trip["directionId"] ?? trip["direction_id"]
                if let n = jsonInt(raw) { return n }
                return nil
            }()
            let stopSequence: Int? = {
                let raw = vehicle["currentStopSequence"] ?? vehicle["current_stop_sequence"]
                if let n = jsonInt(raw) { return n }
                return nil
            }()
            let timestamp: String? = {
                let raw = vehicle["timestamp"]
                let text: String?
                if let s = raw as? String { text = s }
                else if let n = jsonInt(raw) { text = String(n) }
                else { text = nil }
                return ActiveVehiclePosition.dateFromRealtimeTimestamp(text) == nil ? nil : text
            }()

            let row = ActiveVehiclePosition(
                vehicleId: vehicleId,
                vehicleLabel: vehicleInfo?["label"] as? String,
                networkId: nil,
                routeId: routeId,
                tripId: tripId,
                directionId: directionId,
                stopId: identify(
                    Self.parseGtfsRtStringId(vehicle["stopId"] ?? vehicle["stop_id"])
                ),
                stopSequence: stopSequence,
                currentStatus: Self.parseGtfsRtCurrentStatus(
                    vehicle["currentStatus"]
                        ?? vehicle["current_status"]
                        ?? vehicle["CurrentStatus"]
                ),
                latitude: lat,
                longitude: lon,
                lat: nil,
                lon: nil,
                bearing: jsonDouble(position["bearing"]),
                speed: jsonDouble(position["speed"]),
                timestamp: timestamp
            )
            results.append(row)
        }

        return results
    }

    private static func gtfsRtEntityObjects(from payload: [String: Any]) -> [[String: Any]] {
        if let entities = payload["entity"] as? [[String: Any]] { return entities }
        if let entities = payload["entities"] as? [[String: Any]] { return entities }
        if let entity = payload["entity"] as? [String: Any] { return [entity] }
        if let feed = payload["feed"] as? [String: Any] {
            if let entities = feed["entity"] as? [[String: Any]] { return entities }
            if let entities = feed["entities"] as? [[String: Any]] { return entities }
            if let entity = feed["entity"] as? [String: Any] { return [entity] }
        }
        return []
    }

    private static func jsonDouble(_ raw: Any?) -> Double? {
        if let d = raw as? Double { return d }
        if let n = raw as? NSNumber { return n.doubleValue }
        if let s = raw as? String { return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func jsonInt(_ raw: Any?) -> Int? {
        if let n = raw as? Int { return n }
        if let n = raw as? NSNumber { return n.intValue }
        if let d = raw as? Double { return Int(d) }
        if let s = raw as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    /// `currentStatus` JSON : chaîne (`STOPPED_AT` / `IN_TRANSIT_TO`) ou enum 0/1/2.
    /// Champ absent → `nil` (ne pas inventer `STOPPED_AT`).
    private static func parseGtfsRtCurrentStatus(_ raw: Any?) -> String? {
        if let s = raw as? String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if t.isEmpty { return nil }
            if let n = Int(t) { return mapCurrentStatusCode(n) }
            if t.contains("STOPPED") { return "STOPPED_AT" }
            if t.contains("IN_TRANSIT") { return "IN_TRANSIT_TO" }
            if t.contains("INCOMING") { return "INCOMING_AT" }
            return t
        }
        if let n = jsonInt(raw) { return mapCurrentStatusCode(n) }
        return nil
    }

    private static func mapCurrentStatusCode(_ code: Int) -> String? {
        switch code {
        case 0: return "INCOMING_AT"
        case 1: return "STOPPED_AT"
        case 2: return "IN_TRANSIT_TO"
        default: return nil
        }
    }

    private static func parseGtfsRtStringId(_ raw: Any?) -> String? {
        if let s = raw as? String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        if let n = raw as? Int { return String(n) }
        if let n = raw as? Double { return String(Int(n)) }
        if let n = raw as? NSNumber { return n.stringValue }
        return nil
    }

    private static func parseTripUpdatesFromJSONPayload(_ payload: [String: Any], preserveIdentifiers: Bool = false) -> [TripUpdateMessage] {
        func identify(_ value: String?) -> String? {
            preserveIdentifiers ? FavoriteTripRealtimeIdentity.raw(value) : shortId(value)
        }
        let entities: [[String: Any]]
        if let rootEntities = payload["entity"] as? [[String: Any]] {
            entities = rootEntities
        } else if
            let feed = payload["feed"] as? [String: Any],
            let rootEntities = feed["entity"] as? [[String: Any]] {
            entities = rootEntities
        } else {
            entities = []
        }
        guard !entities.isEmpty else { return [] }

        let feed = (payload["feed"] as? [String: Any]) ?? payload
        let header = feed["header"] as? [String: Any]
        let feedTimestamp = intValue(header?["timestamp"])
        var updates: [TripUpdateMessage] = []
        updates.reserveCapacity(entities.count)
        for entity in entities {
            let tripUpdate = (entity["tripUpdate"] as? [String: Any]) ?? (entity["trip_update"] as? [String: Any])
            guard let tripUpdate else { continue }

            let trip = tripUpdate["trip"] as? [String: Any]
            updates.append(TripUpdateMessage(
                trip: TripDescriptor(
                    tripID: identify((trip?["tripId"] as? String) ?? (trip?["trip_id"] as? String)),
                    routeID: identify((trip?["routeId"] as? String) ?? (trip?["route_id"] as? String)),
                    directionID: (trip?["directionId"] as? Int) ?? (trip?["direction_id"] as? Int),
                    canceled: isTripDescriptorCanceled(
                        trip?["scheduleRelationship"] ?? trip?["schedule_relationship"]
                    )
                ),
                stopTimeUpdates: parseStopTimeUpdatesJSON(tripUpdate: tripUpdate, preserveIdentifiers: preserveIdentifiers),
                timestamp: intValue(tripUpdate["timestamp"]) ?? feedTimestamp
            ))
        }
        return updates
    }

    private static func parseTripRealtimeFromJSON(payload: [String: Any], routeId: String, tripId: String?, scheduledStopTimes: [StopTimeEntry] = []) -> TripRealtimeSnapshot? {
        let updates = parseTripUpdatesFromJSONPayload(payload)
        guard !updates.isEmpty else { return nil }
        return buildRealtimeSnapshot(from: updates, routeId: routeId, tripId: tripId, scheduledStopTimes: scheduledStopTimes)
    }

    private static func parseStopTimeUpdatesJSON(tripUpdate: [String: Any], preserveIdentifiers: Bool = false) -> [StopTimeUpdateMessage] {
        let updates = (tripUpdate["stopTimeUpdate"] as? [[String: Any]]) ?? (tripUpdate["stop_time_update"] as? [[String: Any]]) ?? []
        return updates.compactMap { item in
            let rawStopId = (item["stopId"] as? String) ?? (item["stop_id"] as? String)
            let stopId = preserveIdentifiers ? FavoriteTripRealtimeIdentity.raw(rawStopId) : shortId(rawStopId)
            let stopSequence = intValue(item["stopSequence"] ?? item["stop_sequence"])
            guard stopId != nil || stopSequence != nil else { return nil }
            let departure = item["departure"] as? [String: Any]
            let arrival = item["arrival"] as? [String: Any]
            let skipped = isStopTimeScheduleSkipped(
                item["scheduleRelationship"] ?? item["schedule_relationship"]
            )

            let explicitDelay: Int? = {
                for event in [departure, arrival] {
                    guard let ev = event else { continue }
                    // Présence réelle de la clé (pas un défaut protobuf 0 injecté
                    // par un proxy JSON) — Palm Bus n'envoie que `time`.
                    guard ev["delay"] != nil else { continue }
                    return intValue(ev["delay"])
                }
                return nil
            }()
            let predTime: Int? = {
                for event in [departure, arrival] {
                    guard let ev = event else { continue }
                    if let t = intValue(ev["time"]) { return t }
                }
                return nil
            }()

            // `delay: 0` + `time` = souvent un défaut protobuf, pas « à l'heure ».
            // Laisser `nil` pour recalculer depuis l'heure prédite (Palm Bus…).
            let delay: Int? = {
                if let explicitDelay {
                    if explicitDelay == 0, predTime != nil { return nil }
                    return explicitDelay
                }
                return !preserveIdentifiers && predTime == nil ? 0 : nil
            }()
            return StopTimeUpdateMessage(
                stopSequence: stopSequence,
                stopID: stopId,
                delay: delay,
                predictedTime: predTime,
                skipped: skipped
            )
        }
    }

    private static func intValue(_ raw: Any?) -> Int? {
        guard let raw else { return nil }
        if let n = raw as? Int { return n }
        if let n = raw as? Double { return Int(n) }
        if let n = raw as? NSNumber { return n.intValue }
        if let s = raw as? String {
            if let n = Int(s) { return n }
            if let n = Double(s) { return Int(n) }
        }
        return nil
    }

    /// GTFS-RT StopTimeUpdate : SKIPPED (1). Certains feeds JSON envoient aussi `CANCELED`.
    private static func isStopTimeScheduleSkipped(_ raw: Any?) -> Bool {
        guard let raw else { return false }
        if let n = raw as? Int { return n == 1 || n == 3 }
        if let n = raw as? Double { return Int(n) == 1 || Int(n) == 3 }
        if let n = raw as? NSNumber {
            let v = n.intValue
            return v == 1 || v == 3
        }
        if let s = raw as? String {
            let u = s.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            return u == "SKIPPED" || u == "CANCELED" || u == "CANCELLED" || u == "1" || u == "3"
        }
        return false
    }

    /// TripDescriptor.ScheduleRelationship : CANCELED=3, DELETED=7.
    private static func isTripDescriptorCanceled(_ raw: Any?) -> Bool {
        guard let raw else { return false }
        if let n = raw as? Int { return n == 3 || n == 7 }
        if let n = raw as? Double { return Int(n) == 3 || Int(n) == 7 }
        if let n = raw as? NSNumber {
            let v = n.intValue
            return v == 3 || v == 7
        }
        if let s = raw as? String {
            let u = s.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            return u == "CANCELED" || u == "CANCELLED" || u == "DELETED" || u == "3" || u == "7"
        }
        return false
    }

    /// Retard en secondes = `predicted` − horaire théorique, avec alignement
    /// ±1 jour (comme bus-connect React) quand le feed n'a pas de `start_date`.
    private static func delaySecondsFromPredicted(predicted: Int, scheduled: TimeInterval) -> Int? {
        let predictedTi = TimeInterval(predicted)
        var best = Int(round(predictedTi - scheduled))
        for dayOffset in [-1, 1] {
            let candidate = Int(round(predictedTi - (scheduled + TimeInterval(dayOffset * 86_400))))
            if abs(candidate) < abs(best) { best = candidate }
        }
        // Garde-fou : écart > 2 h = mauvaismatch d'arrêt / jour, ignorer.
        guard abs(best) < 7_200 else { return nil }
        return best
    }

    /// PALMBUS (et feeds similaires) recopient l'horloge du feed sur **tous**
    /// les arrêts restants au lieu d'ETA distinctes. `predicted − théorique`
    /// donne alors −25 min sur le 1er arrêt, −6 min sur le suivant, etc.
    private static func predictedTimesAreRepeatedPlaceholder(
        _ updates: [StopTimeUpdateMessage],
        feedTimestamp: Int?
    ) -> Bool {
        let times = updates.compactMap(\.predictedTime).filter { $0 > 1_000_000_000 }
        guard times.count >= 2 else { return false }
        let span = times.max()! - times.min()!
        if span <= 2 { return true }
        let now = Int(Date().timeIntervalSince1970)
        let clustered = times.filter { time in
            abs(time - now) <= 45 || feedTimestamp.map { abs(time - $0) <= 45 } == true
        }
        return clustered.count >= 3
    }

    /// Construit un snapshot temps réel STRICTEMENT pour le `tripId` demandé.
    ///
    /// Fusionne TOUS les `TripUpdateMessage` qui matchent le `tripId` (pas
    /// seulement le premier). C'est indispensable pour SIRI Stop Monitoring où
    /// chaque `MonitoredStopVisit` génère un message séparé avec un seul arrêt.
    /// Pour GTFS-RT, un seul message contient déjà tous les arrêts → la fusion
    /// est un no-op.
    ///
    /// Sans match exact → `nil` (pas de fallback sur un autre trip de la route).
    private static func buildRealtimeSnapshot(from updates: [TripUpdateMessage], routeId: String, tripId: String?, scheduledStopTimes: [StopTimeEntry] = [], referenceDate: Date = Date(), strictIdentifiers: Bool = false, serviceTimeZone: String? = nil) -> TripRealtimeSnapshot? {
        guard !updates.isEmpty else { return nil }
        let normalizedTripId = strictIdentifiers ? FavoriteTripRealtimeIdentity.raw(tripId) : shortId(tripId)
        guard let normalizedTripId, !normalizedTripId.isEmpty else { return nil }

        let matching = updates.filter {
            guard let updateTrip = $0.trip?.tripID, !updateTrip.isEmpty else { return false }
            if serviceTimeZone != nil { return updateTrip == tripId }
            if strictIdentifiers { return FavoriteTripRealtimeIdentity.matches(updateTrip, tripId) }
            if shortId(updateTrip) == normalizedTripId { return true }
            if let tripId, SupabaseService.tripIdsMatch(updateTrip, tripId) { return true }
            if let shortWanted = shortId(tripId), shortId(updateTrip) == shortWanted { return true }
            return false
        }
        guard !matching.isEmpty else { return nil }

        func scheduledDate(_ stop: StopTimeEntry) -> Date? {
            if let serviceTimeZone {
                guard let time = stop.departureTime ?? stop.arrivalTime else { return nil }
                return GTFSAppSource.dateFromGTFS(time, on: referenceDate, timeZone: serviceTimeZone)
            }
            return stop.departureDate(referenceDate: referenceDate)
        }
        let scheduledBySeq: [Int: TimeInterval] = {
            var map: [Int: TimeInterval] = [:]
            for st in scheduledStopTimes {
                guard let seq = st.stopSequence, let date = scheduledDate(st) else { continue }
                map[seq] = date.timeIntervalSince1970
            }
            return map
        }()
        let scheduledByStopId: [String: TimeInterval] = {
            var map: [String: TimeInterval] = [:]
            for st in scheduledStopTimes {
                guard let sid = st.stopId, let date = scheduledDate(st) else { continue }
                map[sid] = date.timeIntervalSince1970
            }
            return map
        }()

        var byStopId: [String: Int] = [:]
        var bySequence: [Int: Int] = [:]
        var skippedByStopId: [String: Bool] = [:]
        var skippedBySequence: [Int: Bool] = [:]
        var firstNonZeroDelay: Int?
        let tripCanceled = matching.contains { $0.trip?.canceled == true }
        if tripCanceled {
            for st in scheduledStopTimes {
                if let stopId = st.stopId, !stopId.isEmpty {
                    skippedByStopId[stopId] = true
                }
                if let sequence = st.stopSequence {
                    skippedBySequence[sequence] = true
                }
            }
        }
        for message in matching {
            let ignoreFlatPredicted = predictedTimesAreRepeatedPlaceholder(
                message.stopTimeUpdates,
                feedTimestamp: message.timestamp
            )
            for update in message.stopTimeUpdates {
                var resolvedSequence = update.stopSequence
                if strictIdentifiers, !scheduledStopTimes.isEmpty, let stopId = update.stopID {
                    let matches = scheduledStopTimes.filter {
                        serviceTimeZone != nil ? $0.stopId == stopId : FavoriteTripRealtimeIdentity.matches($0.stopId, stopId)
                    }
                    let candidates = matches.count == 1 ? matches : matches.filter { $0.stopSequence == update.stopSequence }
                    guard candidates.count == 1 else { continue }
                    resolvedSequence = candidates.first?.stopSequence
                }
                if update.skipped {
                    if let stopId = update.stopID, !stopId.isEmpty {
                        skippedByStopId[stopId] = true
                    }
                    if let sequence = resolvedSequence {
                        skippedBySequence[sequence] = true
                    }
                    continue
                }

                // Palm Bus / GTFS-RT time-only : prioriser l'heure prédite vs
                // théorique. Un `delay: 0` (défaut protobuf / proxy JSON) ne doit
                // PAS masquer un retard réel porté par `time` — sinon toute la
                // timeline reste verte « à l'heure » (comportement React OK).
                // Sauf ETA « maintenant » recopiée sur toute la queue → -25 / -6.
                var delay: Int? = nil
                if !ignoreFlatPredicted,
                   let predicted = update.predictedTime, predicted > 1_000_000_000 {
                    var scheduled: TimeInterval?
                    if let seq = resolvedSequence { scheduled = scheduledBySeq[seq] }
                    if scheduled == nil, let sid = update.stopID {
                        scheduled = scheduledByStopId[sid]
                        if scheduled == nil, serviceTimeZone == nil {
                            // Match flou (ATOUMOD / SIRI) — `tripIdsMatch` gère les composants.
                            if strictIdentifiers {
                                if let key = FavoriteTripRealtimeIdentity.uniqueKey(for: sid, among: Array(scheduledByStopId.keys)) { scheduled = scheduledByStopId[key] }
                            } else {
                                scheduled = scheduledByStopId.first { key, _ in SupabaseService.tripIdsMatch(key, sid) }?.value
                            }
                        }
                    }
                    if let scheduled,
                       let diff = delaySecondsFromPredicted(predicted: predicted, scheduled: scheduled) {
                        delay = diff
                    }
                }
                if delay == nil {
                    delay = update.delay
                }

                // Ne pas coercer `nil` → 0 : un arrêt SIRI RecordedCall sans Expected/Actual
                // finissait à 0 et bloquait le retard trip sur le 1er arrêt passé (Corolis).
                guard let d = delay else { continue }
                if firstNonZeroDelay == nil, d != 0 { firstNonZeroDelay = d }
                if let stopId = update.stopID, !stopId.isEmpty { byStopId[stopId] = d }
                if let sequence = resolvedSequence { bySequence[sequence] = d }
                // Astrobus : séquences RT (24/26) ≠ séquences GTFS (19/20).
                // Recoller le retard sur la séquence BDD via stop_id.
                if !strictIdentifiers, let sid = update.stopID, !sid.isEmpty {
                    if let st = scheduledStopTimes.first(where: {
                        guard let dbSid = $0.stopId else { return false }
                        return strictIdentifiers ? FavoriteTripRealtimeIdentity.matches(dbSid, sid) : SupabaseService.tripIdsMatch(dbSid, sid)
                    }), let dbSeq = st.stopSequence {
                        bySequence[dbSeq] = d
                    }
                }
            }
        }

        if byStopId.isEmpty, bySequence.isEmpty, skippedByStopId.isEmpty, skippedBySequence.isEmpty, !tripCanceled {
            return nil
        }
        // `firstNonZero` seul → nil quand toute la course est à l'heure (délais 0).
        // Or le 1er/dernier arrêt Corolis est souvent absent du feed (RecordedCall
        // sans Expected) : sans tripDelay=0, le repli ne peint pas le vert « à l'heure ».
        let tripDelay: Int? = {
            if let firstNonZeroDelay {
                return Int(round(Double(firstNonZeroDelay) / 60.0))
            }
            if !byStopId.isEmpty || !bySequence.isEmpty {
                return 0
            }
            return nil
        }()
        var stopDelayByIdMin = byStopId.mapValues { Int(round(Double($0) / 60.0)) }
        var stopDelayBySeqMin = bySequence.mapValues { Int(round(Double($0) / 60.0)) }
        // Palm Bus / GTFS-RT : le feed ne pousse souvent que les arrêts *restants*.
        // Sans interpolation, les arrêts déjà passés n'ont aucune mesure → timeline
        // iOS les forçait à 0 (vert) alors que React (`interpolateMissingDelays`)
        // propageait le retard depuis le 1er point connu.
        if !strictIdentifiers {
            interpolateMissingStopDelays(
                delayBySequence: &stopDelayBySeqMin,
                delayByStopId: &stopDelayByIdMin,
                scheduledStopTimes: scheduledStopTimes
            )
        }
        let snapshot = TripRealtimeSnapshot(
            tripDelayMinutes: tripDelay,
            delayByStopId: stopDelayByIdMin,
            delayByStopSequence: stopDelayBySeqMin,
            skippedByStopId: skippedByStopId,
            skippedByStopSequence: skippedBySequence,
            tripCanceled: tripCanceled,
            observedAt: matching.allSatisfy({ $0.timestamp != nil })
                ? matching.compactMap(\.timestamp).min().map { Date(timeIntervalSince1970: Double($0)) }
                : nil
        )
        // Les favoris exigent une mesure à leur arrêt ; ne pas propager le retard
        // d’un autre arrêt ni réintroduire le matching de suffixes du mode historique.
        return strictIdentifiers ? snapshot : snapshot.sanitized(with: scheduledStopTimes)
    }

    /// Propage les retards sur les arrêts absents du feed (aligné bus-connect
    /// `interpolateMissingDelays`) — indispensable quand GTFS-RT n'envoie que
    /// la queue de course (Palm Bus, etc.).
    private static func interpolateMissingStopDelays(
        delayBySequence: inout [Int: Int],
        delayByStopId: inout [String: Int],
        scheduledStopTimes: [StopTimeEntry]
    ) {
        guard !scheduledStopTimes.isEmpty else { return }

        struct Row {
            let seq: Int
            let stopId: String?
            let depMins: Int
        }

        let rows: [Row] = scheduledStopTimes.compactMap { st in
            guard let seq = st.stopSequence else { return nil }
            let raw = st.departureTime ?? st.arrivalTime ?? ""
            let parts = raw.split(separator: ":").compactMap { Int($0) }
            guard parts.count >= 2 else { return nil }
            return Row(seq: seq, stopId: st.stopId, depMins: parts[0] * 60 + parts[1])
        }
        .sorted { $0.seq < $1.seq }
        guard !rows.isEmpty else { return }

        var known = delayBySequence
        for row in rows {
            if known[row.seq] == nil, let sid = row.stopId, let d = delayByStopId[sid] {
                known[row.seq] = d
            }
        }
        let knownSeqs = known.keys.sorted()
        guard !knownSeqs.isEmpty else { return }

        func depMins(of seq: Int) -> Int {
            rows.first(where: { $0.seq == seq })?.depMins ?? seq
        }

        for row in rows {
            if known[row.seq] != nil { continue }
            let prev = knownSeqs.last(where: { $0 < row.seq })
            let next = knownSeqs.first(where: { $0 > row.seq })
            let value: Int?
            if let prev, let next, let pd = known[prev], let nd = known[next] {
                let total = depMins(of: next) - depMins(of: prev)
                if total > 0 {
                    let ratio = Double(row.depMins - depMins(of: prev)) / Double(total)
                    value = Int(round(Double(pd) + (Double(nd) - Double(pd)) * ratio))
                } else {
                    let ratio = Double(row.seq - prev) / Double(next - prev)
                    value = Int(round(Double(pd) + (Double(nd) - Double(pd)) * ratio))
                }
            } else if let prev, let pd = known[prev] {
                let gap = row.seq - prev
                let reduction = min(Double(gap) * 0.5, abs(Double(pd)) * 0.3)
                value = pd >= 0
                    ? max(0, Int(round(Double(pd) - reduction)))
                    : min(0, Int(round(Double(pd) + reduction)))
            } else if let next, let nd = known[next] {
                // Arrêts *avant* le 1er point du feed (cas Palm Bus typique).
                let gap = next - row.seq
                let reduction = min(Double(gap) * 0.5, abs(Double(nd)) * 0.3)
                value = nd >= 0
                    ? max(0, Int(round(Double(nd) - reduction)))
                    : min(0, Int(round(Double(nd) + reduction)))
            } else {
                value = nil
            }
            guard let value else { continue }
            delayBySequence[row.seq] = value
            if let sid = row.stopId, !sid.isEmpty {
                delayByStopId[sid] = value
            }
        }
    }

    private static func parseGtfsRtProtobuf(data: Data, preserveIdentifiers: Bool = false) -> [ActiveVehiclePosition] {
        func identify(_ value: String?) -> String? {
            preserveIdentifiers ? FavoriteTripRealtimeIdentity.raw(value) : shortId(value)
        }

        guard let feed = GTFSRTProtobufParser.parseFeedMessage(data: data) else { return [] }
        var results: [ActiveVehiclePosition] = []
        results.reserveCapacity(feed.entities.count)

        for entity in feed.entities {
            guard let vehicle = entity.vehicle else { continue }
            guard let position = vehicle.position else { continue }

            let row = ActiveVehiclePosition(
                vehicleId: identify(vehicle.descriptor?.id ?? entity.id),
                vehicleLabel: vehicle.descriptor?.label,
                networkId: nil,
                routeId: identify(vehicle.trip?.routeID),
                tripId: identify(vehicle.trip?.tripID),
                directionId: vehicle.trip?.directionID,
                stopId: identify(vehicle.stopID),
                stopSequence: vehicle.currentStopSequence,
                currentStatus: vehicle.currentStatus,
                latitude: position.latitude,
                longitude: position.longitude,
                lat: nil,
                lon: nil,
                bearing: position.bearing,
                speed: position.speed,
                timestamp: vehicle.timestamp.flatMap { value in
                    value >= 1_000_000_000 ? String(value) : nil
                }
            )
            results.append(row)
        }
        return results
    }

    /// Extrait l'ID métier d'un identifiant SIRI/GTFS potentiellement préfixé.
    ///
    /// Format SIRI FR courant : `OPERATOR:ObjectType:ID:LOC` (4+ segments)
    /// → on veut `ID` (avant-dernier), pas `LOC`.
    /// Format GTFS-RT courant : `agency:tripId` (2 segments) → on veut `tripId` (dernier).
    /// IDs avec horloge embarquée (Lignes d'Azur) → inchangés (voir `normalizedTripId`).
    /// Pas de `:` → retour tel quel.
    private static func shortId(_ value: String?) -> String? {
        SupabaseService.normalizedTripId(value)
    }
}

/// Cache mémoire des données géométriques (arrêts + tracés) utilisées pour le
/// calcul des positions véhicule approximatives. Évite de refrapper la BDD à
/// chaque rafraîchissement (le flux temps réel change, pas la géométrie du trip).
private actor ApproxGeometryCache {
    static let shared = ApproxGeometryCache()
    private var stopTimes: [String: [VehicleStopRow]] = [:]
    private var shapes: [String: [CLLocationCoordinate2D]] = [:]

    func stops(for key: String) -> [VehicleStopRow]? { stopTimes[key] }
    func setStops(_ value: [VehicleStopRow], for key: String) { stopTimes[key] = value }
    func shape(for key: String) -> [CLLocationCoordinate2D]? { shapes[key] }
    func setShape(_ value: [CLLocationCoordinate2D], for key: String) { shapes[key] = value }
}

private struct NetworkVehicleRealtimeConfig: Decodable {
    let hasGtfsRtVpApi: Bool?
    let hasSiriVmApi: Bool?
    let vpGtfsRtUrl: String?
    let vpSiriVmUrl: String?
    let vpParams: [String: JSONValue]?
    let vpRequiresApiKey: Bool?
    let subnetworks: [SubnetworkVehicleConfig]?
}

private struct NetworkScheduleRealtimeConfig: Decodable {
    let hasSiriApi: Bool?
    let hasGtfsRtApi: Bool?
    let hasGtfsRtVpApi: Bool?
    let gtfsRtUrl: String?
    let gtfsRtParams: [String: JSONValue]?
    let siriApiUrl: String?
    let siriApiParams: [String: JSONValue]?
    let vpGtfsRtUrl: String?
    let vpParams: [String: JSONValue]?
    let requiresApiKey: Bool?
    let subnetworks: [SubnetworkScheduleConfig]?
}

private struct SubnetworkVehicleConfig: Decodable {
    let name: String?
    let vehiclePosition: VehiclePositionConfig?
}

private struct SubnetworkScheduleConfig: Decodable {
    let name: String?
    let realtime: RealtimeConfig?
}

private struct VehiclePositionConfig: Decodable {
    let type: String?
    let url: String?
    let params: [String: JSONValue]?
    let requiresApiKey: Bool?
}

private struct RealtimeConfig: Decodable {
    let type: String?
    let url: String?
    let params: [String: JSONValue]?
    let requiresApiKey: Bool?
}

private struct VehicleEndpoint {
    enum SourceType {
        case siriVM
        case gtfsRT
    }

    let type: SourceType
    let url: String
    let params: [String: String]
    let requiresProxy: Bool

    init(type: SourceType, url: String, params: [String: String], requiresProxy: Bool = false) {
        self.type = type
        self.url = url
        self.params = params
        self.requiresProxy = requiresProxy
    }

    init?(config: VehiclePositionConfig) {
        guard let rawType = config.type?.lowercased() else { return nil }
        guard let url = config.url, !url.isEmpty else { return nil }

        switch rawType {
        case "siri-vm":
            self.type = .siriVM
        case "gtfs-rt":
            self.type = .gtfsRT
        default:
            return nil
        }

        self.url = url
        self.params = config.params?.stringDictionary ?? [:]
        self.requiresProxy = config.requiresApiKey == true
    }
}

private struct RealtimeEndpoint {
    enum SourceType {
        case siri
        case gtfsRT
        case siriVM
    }

    let type: SourceType
    let url: String
    let params: [String: String]
    let requiresProxy: Bool

    init(type: SourceType, url: String, params: [String: String], requiresProxy: Bool = false) {
        self.type = type
        self.url = url
        self.params = params
        self.requiresProxy = requiresProxy
    }

    init?(config: RealtimeConfig) {
        guard let rawType = config.type?.lowercased() else { return nil }
        guard let url = config.url, !url.isEmpty else { return nil }
        switch rawType {
        case "siri":
            self.type = .siri
        case "gtfs-rt":
            self.type = .gtfsRT
        case "siri-vm":
            self.type = .siriVM
        default:
            return nil
        }
        self.url = url
        self.params = config.params?.stringDictionary ?? [:]
        self.requiresProxy = config.requiresApiKey == true
    }
}

private enum JSONValue: Decodable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null; return }
        if let value = try? container.decode(Bool.self) { self = .bool(value); return }
        if let value = try? container.decode(Double.self) { self = .number(value); return }
        if let value = try? container.decode(String.self) { self = .string(value); return }
        if let value = try? container.decode([String: JSONValue].self) { self = .object(value); return }
        if let value = try? container.decode([JSONValue].self) { self = .array(value); return }
        self = .null
    }

    var stringValue: String? {
        switch self {
        case .string(let value): return value
        case .number(let value):
            if value.rounded() == value {
                return String(Int(value))
            }
            return String(value)
        case .bool(let value): return value ? "true" : "false"
        default: return nil
        }
    }
}

private extension Dictionary where Key == String, Value == JSONValue {
    var stringDictionary: [String: String] {
        var output: [String: String] = [:]
        for (key, value) in self {
            if let stringValue = value.stringValue {
                output[key] = stringValue
            }
        }
        return output
    }
}

private enum SIRIVehicleParser {
    static func parse(xml: String, preserveIdentifiers: Bool = false) -> [ActiveVehiclePosition] {
        let parser = XMLParser(data: Data(xml.utf8))
        let delegate = Delegate()
        delegate.preserveIdentifiers = preserveIdentifiers
        parser.delegate = delegate
        parser.parse()
        return delegate.results
    }

    final class Delegate: NSObject, XMLParserDelegate {
        var preserveIdentifiers = false
        var results: [ActiveVehiclePosition] = []

        private var currentText = ""
        private var inVehicleActivity = false
        private var current = TempSIRIVehicle()

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String : String] = [:]) {
            currentText = ""
            if elementName == "VehicleActivity" {
                inVehicleActivity = true
                current = TempSIRIVehicle()
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            currentText += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            if inVehicleActivity, !text.isEmpty {
                switch elementName {
                case "VehicleRef": current.vehicleRef = text
                case "LineRef": current.lineRef = text
                case "DatedVehicleJourneyRef": current.tripRef = text
                case "Latitude": current.latitude = Double(text)
                case "Longitude": current.longitude = Double(text)
                case "Bearing": current.bearing = Double(text)
                case "RecordedAtTime": current.recordedAt = text
                case "StopPointRef": current.stopPointRef = text
                case "VehicleAtStop": current.vehicleAtStop = text
                default: break
                }
            }

            if elementName == "VehicleActivity", inVehicleActivity {
                inVehicleActivity = false
                if let row = current.toModel(preserveIdentifiers: preserveIdentifiers) {
                    results.append(row)
                }
            }

            currentText = ""
        }
    }
}

private enum SIRIStopMonitoringParser {
    static func parse(xml: String, preserveIdentifiers: Bool = false) -> [TripUpdateMessage] {
        let parser = XMLParser(data: Data(xml.utf8))
        let delegate = Delegate()
        delegate.preserveIdentifiers = preserveIdentifiers
        parser.delegate = delegate
        parser.parse()
        return delegate.tripUpdates
    }

    final class Delegate: NSObject, XMLParserDelegate {
        var tripUpdates: [TripUpdateMessage] = []
        var preserveIdentifiers = false

        private var currentText = ""
        private var inVisit = false
        private var current = TempSIRIStopVisit()

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String : String] = [:]) {
            currentText = ""
            if elementName == "MonitoredStopVisit" {
                inVisit = true
                current = TempSIRIStopVisit()
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            currentText += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            if inVisit, !text.isEmpty {
                switch elementName {
                case "RecordedAtTime": current.recordedAt = text
                case "LineRef": current.lineRef = text
                case "DatedVehicleJourneyRef": current.tripRef = text
                case "StopPointRef": current.stopRef = text
                case "Order", "VisitNumber": current.order = Int(text)
                case "AimedDepartureTime": current.aimedDeparture = text
                case "ExpectedDepartureTime": current.expectedDeparture = text
                case "ActualDepartureTime": current.actualDeparture = text
                case "AimedArrivalTime": current.aimedArrival = text
                case "ExpectedArrivalTime": current.expectedArrival = text
                case "ActualArrivalTime": current.actualArrival = text
                case "DepartureStatus": current.departureStatus = text
                case "ArrivalStatus": current.arrivalStatus = text
                default: break
                }
            }

            if elementName == "MonitoredStopVisit", inVisit {
                inVisit = false
                if let update = current.toTripUpdate(preserveIdentifiers: preserveIdentifiers) {
                    tripUpdates.append(update)
                }
            }

            currentText = ""
        }
    }
}

// MARK: - SIRI Estimated Timetable parser

private enum SIRIEstimatedTimetableParser {
    static func parse(xml: String, preserveIdentifiers: Bool = false) -> [TripUpdateMessage] {
        let parser = XMLParser(data: Data(xml.utf8))
        let delegate = Delegate()
        delegate.preserveIdentifiers = preserveIdentifiers
        parser.delegate = delegate
        parser.parse()
        return delegate.tripUpdates
    }

    final class Delegate: NSObject, XMLParserDelegate {
        var tripUpdates: [TripUpdateMessage] = []
        var preserveIdentifiers = false

        private var currentText = ""
        private var inJourney = false
        private var inCall = false
        private var currentLineRef: String?
        private var currentTripRef: String?
        private var currentDirectionRef: String?
        private var currentJourneyCanceled = false
        private var frameRecordedAt: Date?
        private var journeyRecordedAt: Date?
        private var calls: [TempSIRIEstimatedCall] = []
        private var currentCall = TempSIRIEstimatedCall()

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String : String] = [:]) {
            currentText = ""
            if elementName == "EstimatedVehicleJourney" {
                inJourney = true
                currentLineRef = nil
                currentTripRef = nil
                currentDirectionRef = nil
                currentJourneyCanceled = false
                journeyRecordedAt = frameRecordedAt
                calls = []
            } else if inJourney, elementName == "EstimatedCall" || elementName == "RecordedCall" {
                inCall = true
                currentCall = TempSIRIEstimatedCall()
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            currentText += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            if elementName == "RecordedAtTime", !inCall {
                let stamp = SupabaseDateParser.parse(text)
                if inJourney { journeyRecordedAt = stamp } else { frameRecordedAt = stamp }
            }
            if elementName == "EstimatedJourneyVersionFrame" { frameRecordedAt = nil }
            guard inJourney else { currentText = ""; return }

            if inCall, !text.isEmpty {
                switch elementName {
                case "StopPointRef": currentCall.stopRef = text
                case "Order", "VisitNumber": currentCall.order = Int(text)
                case "AimedDepartureTime": currentCall.aimedDeparture = text
                case "ExpectedDepartureTime": currentCall.expectedDeparture = text
                case "ActualDepartureTime": currentCall.actualDeparture = text
                case "AimedArrivalTime": currentCall.aimedArrival = text
                case "ExpectedArrivalTime": currentCall.expectedArrival = text
                case "ActualArrivalTime": currentCall.actualArrival = text
                case "DepartureStatus": currentCall.departureStatus = text
                case "ArrivalStatus": currentCall.arrivalStatus = text
                default: break
                }
            } else if !inCall, !text.isEmpty {
                switch elementName {
                case "LineRef": currentLineRef = text
                case "DatedVehicleJourneyRef", "EstimatedVehicleJourneyCode": currentTripRef = text
                case "DirectionRef": currentDirectionRef = text
                case "Cancellation":
                    let lower = text.lowercased()
                    if lower == "true" || lower == "1" { currentJourneyCanceled = true }
                case "Progress":
                    let lower = text.lowercased()
                    if lower == "cancelled" || lower == "canceled" {
                        currentJourneyCanceled = true
                    }
                default: break
                }
            }

            if elementName == "EstimatedCall" || elementName == "RecordedCall" {
                inCall = false
                calls.append(currentCall)
            }

            if elementName == "EstimatedVehicleJourney" {
                inJourney = false
                let trip = TripDescriptor(
                    tripID: shortId(currentTripRef),
                    routeID: shortId(currentLineRef),
                    directionID: currentDirectionRef.flatMap { Int($0) },
                    canceled: currentJourneyCanceled
                )
                let stopUpdates: [StopTimeUpdateMessage] = calls.compactMap { call in
                    let stopID = shortId(call.stopRef)
                    let delaySec = call.computeDelaySeconds()
                    let skipped = call.isCancelledStop
                    guard stopID != nil || delaySec != nil || skipped else { return nil }
                    return StopTimeUpdateMessage(
                        stopSequence: call.order,
                        stopID: stopID,
                        delay: delaySec,
                        predictedTime: nil,
                        skipped: skipped
                    )
                }
                if !stopUpdates.isEmpty || trip.tripID != nil {
                    tripUpdates.append(TripUpdateMessage(trip: trip, stopTimeUpdates: stopUpdates, timestamp: journeyRecordedAt.map { Int($0.timeIntervalSince1970) }))
                }
            }

            currentText = ""
        }

        private func shortId(_ value: String?) -> String? {
            preserveIdentifiers ? FavoriteTripRealtimeIdentity.raw(value) : SupabaseService.normalizedTripId(value)
        }
    }
}

private struct TempSIRIEstimatedCall {
    var stopRef: String?
    var order: Int?
    var aimedDeparture: String?
    var expectedDeparture: String?
    var actualDeparture: String?
    var aimedArrival: String?
    var expectedArrival: String?
    var actualArrival: String?
    var departureStatus: String?
    var arrivalStatus: String?

    var isCancelledStop: Bool {
        departureStatus?.lowercased() == "cancelled" || arrivalStatus?.lowercased() == "cancelled"
    }

    private var isExplicitlyOnTime: Bool {
        let statuses = [departureStatus, arrivalStatus].compactMap { $0?.lowercased() }
        return statuses.contains(where: { $0 == "ontime" || $0 == "on_time" })
    }

    func computeDelaySeconds() -> Int? {
        if isCancelledStop { return nil }
        let aimed = parseDate(aimedDeparture) ?? parseDate(aimedArrival)
        // RecordedCall : Actual ; EstimatedCall : Expected (repli Actual si présent).
        let observed = parseDate(expectedDeparture)
            ?? parseDate(actualDeparture)
            ?? parseDate(expectedArrival)
            ?? parseDate(actualArrival)
        if let aimed, let observed {
            return Int(round(observed.timeIntervalSince(aimed)))
        }
        // Corolis / SIRI : RecordedCall (1er/dernier) souvent sans Expected/Actual
        // mais avec DepartureStatus/ArrivalStatus = onTime.
        if isExplicitlyOnTime { return 0 }
        return nil
    }

    private func parseDate(_ text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: text) { return date }
        let fallback = ISO8601DateFormatter()
        fallback.formatOptions = [.withInternetDateTime]
        return fallback.date(from: text)
    }
}

private struct TempSIRIVehicle {
    var vehicleRef: String?
    var lineRef: String?
    var tripRef: String?
    var latitude: Double?
    var longitude: Double?
    var bearing: Double?
    var recordedAt: String?
    var stopPointRef: String?
    var vehicleAtStop: String?

    func toModel(preserveIdentifiers: Bool = false) -> ActiveVehiclePosition? {
        guard let latitude, let longitude else { return nil }
        func identify(_ value: String?) -> String? {
            preserveIdentifiers ? FavoriteTripRealtimeIdentity.raw(value) : shortId(value)
        }
        let shortVehicle = identify(vehicleRef)
        let shortRoute = identify(lineRef)
        let shortTrip = identify(tripRef)
        let shortStop = identify(stopPointRef)
        let currentStatus: String? = {
            let raw = vehicleAtStop?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            if raw == "true" || raw == "1" || raw == "yes" { return "STOPPED_AT" }
            if raw == "false" || raw == "0" || raw == "no" { return "IN_TRANSIT_TO" }
            return nil
        }()

        return ActiveVehiclePosition(
            vehicleId: shortVehicle,
            vehicleLabel: nil,
            networkId: nil,
            routeId: shortRoute,
            tripId: shortTrip,
            directionId: nil,
            stopId: shortStop,
            stopSequence: nil,
            currentStatus: currentStatus,
            latitude: latitude,
            longitude: longitude,
            lat: nil,
            lon: nil,
            bearing: bearing,
            speed: nil,
            timestamp: recordedAt
        )
    }

    private func shortId(_ value: String?) -> String? {
        SupabaseService.normalizedTripId(value)
    }
}

private struct TempSIRIStopVisit {
    var recordedAt: String?
    var lineRef: String?
    var tripRef: String?
    var stopRef: String?
    var order: Int?
    var aimedDeparture: String?
    var expectedDeparture: String?
    var actualDeparture: String?
    var aimedArrival: String?
    var expectedArrival: String?
    var actualArrival: String?
    var departureStatus: String?
    var arrivalStatus: String?

    private var isCancelledStop: Bool {
        departureStatus?.lowercased() == "cancelled" || arrivalStatus?.lowercased() == "cancelled"
    }

    private var isExplicitlyOnTime: Bool {
        let statuses = [departureStatus, arrivalStatus].compactMap { $0?.lowercased() }
        return statuses.contains(where: { $0 == "ontime" || $0 == "on_time" })
    }

    func toTripUpdate(preserveIdentifiers: Bool = false) -> TripUpdateMessage? {
        func identify(_ value: String?) -> String? {
            preserveIdentifiers ? FavoriteTripRealtimeIdentity.raw(value) : siriShortId(value)
        }
        let trip = TripDescriptor(
            tripID: identify(tripRef),
            routeID: identify(lineRef),
            directionID: nil
        )
        let stopID = identify(stopRef)
        let delaySec = computeDelaySeconds()
        let skipped = isCancelledStop
        guard stopID != nil || delaySec != nil || skipped || trip.tripID != nil || trip.routeID != nil else { return nil }
        let stopUpdate = StopTimeUpdateMessage(
            stopSequence: order,
            stopID: stopID,
            delay: delaySec,
            predictedTime: nil,
            skipped: skipped
        )
        return TripUpdateMessage(trip: trip, stopTimeUpdates: [stopUpdate], timestamp: recordedAt.flatMap { SupabaseDateParser.parse($0) }.map { Int($0.timeIntervalSince1970) })
    }

    private func computeDelaySeconds() -> Int? {
        if isCancelledStop { return nil }
        let aimed = parseDate(aimedDeparture) ?? parseDate(aimedArrival)
        let observed = parseDate(expectedDeparture)
            ?? parseDate(actualDeparture)
            ?? parseDate(expectedArrival)
            ?? parseDate(actualArrival)
        if let aimed, let observed {
            return Int(round(observed.timeIntervalSince(aimed)))
        }
        if isExplicitlyOnTime { return 0 }
        return nil
    }

    private func parseDate(_ text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: text) { return date }
        let fallback = ISO8601DateFormatter()
        fallback.formatOptions = [.withInternetDateTime]
        return fallback.date(from: text)
    }

    private func siriShortId(_ value: String?) -> String? {
        SupabaseService.normalizedTripId(value)
    }
}

// MARK: - Minimal GTFS-RT protobuf parser (VehiclePosition subset)

private enum GTFSRTProtobufParser {
    static func parseFeedMessage(data: Data) -> FeedMessage? {
        var reader = ProtobufReader(data: data)
        var entities: [FeedEntity] = []
        var feedTimestamp: Int?

        while let key = reader.readVarint() {
            let field = Int(key >> 3)
            let wire = Int(key & 0x7)
            switch (field, wire) {
            case (1, 2): // FeedHeader.timestamp
                if let header = reader.readLengthDelimited() {
                    var fields = ProtobufReader(data: header)
                    while let key = fields.readVarint() {
                        let wire = Int(key & 0x7)
                        if Int(key >> 3) == 3, wire == 0 {
                            feedTimestamp = fields.readVarint().map(Int.init)
                        } else if !fields.skipField(wireType: wire) { break }
                    }
                }
            case (2, 2): // repeated FeedEntity entity
                if let messageData = reader.readLengthDelimited(),
                   let entity = parseFeedEntity(data: messageData) {
                    entities.append(entity)
                }
            default:
                if !reader.skipField(wireType: wire) { return nil }
            }
        }

        return FeedMessage(entities: entities, timestamp: feedTimestamp)
    }

    static func parseTripUpdates(data: Data) -> [TripUpdateMessage] {
        guard let feed = parseFeedMessage(data: data) else { return [] }
        return feed.entities.compactMap(\.tripUpdate).map { update in
            var copy = update
            if copy.timestamp == nil { copy.timestamp = feed.timestamp }
            return copy
        }
    }

    private static func parseFeedEntity(data: Data) -> FeedEntity? {
        var reader = ProtobufReader(data: data)
        var id: String?
        var vehicle: VehiclePositionMessage?
        var tripUpdate: TripUpdateMessage?

        while let key = reader.readVarint() {
            let field = Int(key >> 3)
            let wire = Int(key & 0x7)
            switch (field, wire) {
            case (1, 2): // id
                id = reader.readString()
            case (3, 2): // trip_update
                if let payload = reader.readLengthDelimited() {
                    tripUpdate = parseTripUpdateMessage(data: payload)
                }
            case (4, 2): // vehicle
                if let payload = reader.readLengthDelimited() {
                    vehicle = parseVehiclePositionMessage(data: payload)
                }
            default:
                if !reader.skipField(wireType: wire) { return nil }
            }
        }

        if id == nil, vehicle == nil, tripUpdate == nil { return nil }
        return FeedEntity(id: id, tripUpdate: tripUpdate, vehicle: vehicle)
    }

    private static func parseTripUpdateMessage(data: Data) -> TripUpdateMessage? {
        var reader = ProtobufReader(data: data)
        var trip: TripDescriptor?
        var updates: [StopTimeUpdateMessage] = []
        var timestamp: Int?

        while let key = reader.readVarint() {
            let field = Int(key >> 3)
            let wire = Int(key & 0x7)
            switch (field, wire) {
            case (1, 2): // trip descriptor
                if let payload = reader.readLengthDelimited() {
                    trip = parseTripDescriptor(data: payload)
                }
            case (2, 2): // repeated stop_time_update
                if let payload = reader.readLengthDelimited(),
                   let stopUpdate = parseStopTimeUpdate(data: payload) {
                    updates.append(stopUpdate)
                }
            case (4, 0): // timestamp
                if let value = reader.readVarint() { timestamp = Int(value) }
            default:
                if !reader.skipField(wireType: wire) { return nil }
            }
        }

        if trip == nil, updates.isEmpty { return nil }
        return TripUpdateMessage(trip: trip, stopTimeUpdates: updates, timestamp: timestamp)
    }

    private static func parseStopTimeUpdate(data: Data) -> StopTimeUpdateMessage? {
        var reader = ProtobufReader(data: data)
        var stopSequence: Int?
        var stopID: String?
        var arrivalEvent: (delay: Int?, time: Int?) = (nil, nil)
        var departureEvent: (delay: Int?, time: Int?) = (nil, nil)
        var skipped = false

        while let key = reader.readVarint() {
            let field = Int(key >> 3)
            let wire = Int(key & 0x7)
            switch (field, wire) {
            case (1, 0):
                if let value = reader.readVarint() { stopSequence = Int(value) }
            case (2, 2):
                if let payload = reader.readLengthDelimited() { arrivalEvent = parseStopTimeEvent(data: payload) }
            case (3, 2):
                if let payload = reader.readLengthDelimited() { departureEvent = parseStopTimeEvent(data: payload) }
            case (4, 2):
                stopID = reader.readString()
            case (5, 0):
                // ScheduleRelationship: SKIPPED=1 ; certains feeds utilisent 3 (CANCELED).
                if let value = reader.readVarint() {
                    skipped = value == 1 || value == 3
                }
            default:
                if !reader.skipField(wireType: wire) { return nil }
            }
        }

        let delay = departureEvent.delay ?? arrivalEvent.delay
        let predTime = departureEvent.time ?? arrivalEvent.time
        if stopSequence == nil, stopID == nil, delay == nil, predTime == nil, !skipped { return nil }
        return StopTimeUpdateMessage(
            stopSequence: stopSequence,
            stopID: stopID,
            delay: delay,
            predictedTime: predTime,
            skipped: skipped
        )
    }

    /// Parse un StopTimeEvent protobuf : field 1 = delay (int32), field 2 = time (int64), field 3 = uncertainty.
    private static func parseStopTimeEvent(data: Data) -> (delay: Int?, time: Int?) {
        var reader = ProtobufReader(data: data)
        var delay: Int?
        var time: Int?
        while let key = reader.readVarint() {
            let field = Int(key >> 3)
            let wire = Int(key & 0x7)
            switch (field, wire) {
            case (1, 0):
                if let raw = reader.readVarint() { delay = decodeSignedInt32(raw) }
            case (2, 0):
                if let raw = reader.readVarint() { time = Int(raw) }
            default:
                if !reader.skipField(wireType: wire) { return (delay, time) }
            }
        }
        return (delay, time)
    }

    private static func decodeSignedInt32(_ raw: UInt64) -> Int {
        let lower = UInt32(truncatingIfNeeded: raw)
        return Int(Int32(bitPattern: lower))
    }

    private static func parseVehiclePositionMessage(data: Data) -> VehiclePositionMessage? {
        var reader = ProtobufReader(data: data)
        var trip: TripDescriptor?
        var position: PositionDescriptor?
        var currentStopSequence: Int?
        var currentStatus: String?
        var timestamp: Int?
        var stopID: String?
        var vehicleDescriptor: VehicleDescriptor?

        while let key = reader.readVarint() {
            let field = Int(key >> 3)
            let wire = Int(key & 0x7)
            switch (field, wire) {
            case (1, 2): // trip
                if let payload = reader.readLengthDelimited() {
                    trip = parseTripDescriptor(data: payload)
                }
            case (2, 2):
                // Officiel : VehicleDescriptor. Bibus / STAR : Position.
                if let payload = reader.readLengthDelimited() {
                    if let pos = parsePosition(data: payload) {
                        position = pos
                    } else if let desc = parseVehicleDescriptor(data: payload) {
                        vehicleDescriptor = desc
                    }
                }
            case (3, 2): // Position (spec officielle)
                if let payload = reader.readLengthDelimited(),
                   let pos = parsePosition(data: payload) {
                    position = pos
                }
            case (3, 0), (4, 0): // current_stop_sequence
                if let value = reader.readVarint() {
                    currentStopSequence = Int(value)
                }
            case (5, 0):
                // Officiel : current_status (0–2). Bibus / STAR : timestamp unix
                // (Bibus envoie 0 → pas une heure).
                if let value = reader.readVarint() {
                    applyStatusOrTimestamp(
                        Int(value),
                        currentStatus: &currentStatus,
                        timestamp: &timestamp
                    )
                }
            case (6, 0): // timestamp officiel
                if let value = reader.readVarint(), Int(value) >= 1_000_000_000 {
                    timestamp = Int(value)
                }
            case (7, 2), (11, 2): // stop_id (Bibus/STAR = 7, spec = 11)
                stopID = reader.readString()
            case (8, 2): // VehicleDescriptor (Bibus / STAR)
                if let payload = reader.readLengthDelimited() {
                    if let desc = parseVehicleDescriptor(data: payload) {
                        vehicleDescriptor = desc
                    }
                }
            default:
                if !reader.skipField(wireType: wire) { return nil }
            }
        }

        if trip == nil, position == nil, vehicleDescriptor == nil, stopID == nil, currentStopSequence == nil {
            return nil
        }

        return VehiclePositionMessage(
            trip: trip,
            position: position,
            currentStopSequence: currentStopSequence,
            currentStatus: currentStatus,
            timestamp: timestamp,
            stopID: stopID,
            descriptor: vehicleDescriptor
        )
    }

    private static func parseTripDescriptor(data: Data) -> TripDescriptor? {
        var reader = ProtobufReader(data: data)
        var tripID: String?
        var routeID: String?
        var directionID: Int?
        var canceled = false

        while let key = reader.readVarint() {
            let field = Int(key >> 3)
            let wire = Int(key & 0x7)
            switch (field, wire) {
            case (1, 2): tripID = reader.readString()
            case (4, 0):
                // ScheduleRelationship: CANCELED=3, DELETED=7.
                if let value = reader.readVarint() {
                    canceled = value == 3 || value == 7
                }
            case (5, 2): routeID = reader.readString()
            case (6, 0):
                if let value = reader.readVarint() {
                    directionID = Int(value)
                }
            default:
                if !reader.skipField(wireType: wire) { return nil }
            }
        }

        if tripID == nil, routeID == nil, directionID == nil, !canceled { return nil }
        return TripDescriptor(tripID: tripID, routeID: routeID, directionID: directionID, canceled: canceled)
    }

    private static func parsePosition(data: Data) -> PositionDescriptor? {
        var reader = ProtobufReader(data: data)
        var latitude: Double?
        var longitude: Double?
        var bearing: Double?
        var speed: Double?

        while let key = reader.readVarint() {
            let field = Int(key >> 3)
            let wire = Int(key & 0x7)
            switch (field, wire) {
            case (1, 5): latitude = reader.readFloat32().map(Double.init)
            case (2, 5): longitude = reader.readFloat32().map(Double.init)
            case (3, 5): bearing = reader.readFloat32().map(Double.init)
            case (4, 5): speed = reader.readFloat32().map(Double.init)
            default:
                if !reader.skipField(wireType: wire) { return nil }
            }
        }

        if latitude == nil || longitude == nil { return nil }
        return PositionDescriptor(latitude: latitude!, longitude: longitude!, bearing: bearing, speed: speed)
    }

    private static func parseVehicleDescriptor(data: Data) -> VehicleDescriptor? {
        var reader = ProtobufReader(data: data)
        var id: String?
        var label: String?

        while let key = reader.readVarint() {
            let field = Int(key >> 3)
            let wire = Int(key & 0x7)
            switch (field, wire) {
            case (1, 2): id = reader.readString()
            case (2, 2): label = reader.readString()
            default:
                if !reader.skipField(wireType: wire) { return nil }
            }
        }

        if id == nil, label == nil { return nil }
        return VehicleDescriptor(id: id, label: label)
    }

    private static func applyStatusOrTimestamp(
        _ value: Int,
        currentStatus: inout String?,
        timestamp: inout Int?
    ) {
        if value >= 1_000_000_000 {
            timestamp = value
            return
        }
        // 1 = STOPPED_AT, 2 = IN_TRANSIT_TO. 0 = souvent un timestamp absent (Bibus),
        // pas INCOMING_AT.
        if (1...2).contains(value), let mapped = optionalCurrentStatus(value) {
            currentStatus = mapped
        }
    }

    private static func optionalCurrentStatus(_ status: Int) -> String? {
        switch status {
        case 0: return "INCOMING_AT"
        case 1: return "STOPPED_AT"
        case 2: return "IN_TRANSIT_TO"
        default: return nil
        }
    }

    private static func mapCurrentStatus(_ status: Int) -> String {
        switch status {
        case 0: return "INCOMING_AT"
        case 1: return "STOPPED_AT"
        case 2: return "IN_TRANSIT_TO"
        default: return "UNKNOWN"
        }
    }
}

private struct FeedMessage {
    let entities: [FeedEntity]
    var timestamp: Int? = nil
}

private struct FeedEntity {
    let id: String?
    let tripUpdate: TripUpdateMessage?
    let vehicle: VehiclePositionMessage?
}

private struct TripUpdateMessage {
    let trip: TripDescriptor?
    let stopTimeUpdates: [StopTimeUpdateMessage]
    /// `TripUpdate.timestamp` (unix). Sert à détecter les ETA « maintenant »
    /// recopiées sur toute la queue (PALMBUS).
    var timestamp: Int? = nil
}

private struct StopTimeUpdateMessage {
    let stopSequence: Int?
    let stopID: String?
    let delay: Int?
    /// Timestamp unix prédit (secondes depuis epoch). Certains feeds fournissent
    /// `time` sans `delay` — on calcule alors le retard vs l'horaire prévu.
    let predictedTime: Int?
    /// `scheduleRelationship` SKIPPED / CANCELED → arrêt non desservi.
    var skipped: Bool = false
}

private struct VehiclePositionMessage {
    let trip: TripDescriptor?
    let position: PositionDescriptor?
    let currentStopSequence: Int?
    let currentStatus: String?
    let timestamp: Int?
    let stopID: String?
    let descriptor: VehicleDescriptor?
}

private struct TripDescriptor {
    let tripID: String?
    let routeID: String?
    let directionID: Int?
    var canceled: Bool = false
}

private struct PositionDescriptor {
    let latitude: Double
    let longitude: Double
    let bearing: Double?
    let speed: Double?
}

private struct VehicleDescriptor {
    let id: String?
    let label: String?
}

private struct ProtobufReader {
    let data: Data
    var index: Int = 0

    var isAtEnd: Bool { index >= data.count }

    mutating func readVarint() -> UInt64? {
        guard !isAtEnd else { return nil }
        var result: UInt64 = 0
        var shift: UInt64 = 0

        while shift < 64 {
            guard index < data.count else { return nil }
            let byte = data[index]
            index += 1

            result |= UInt64(byte & 0x7F) << shift
            if (byte & 0x80) == 0 {
                return result
            }
            shift += 7
        }
        return nil
    }

    mutating func readLengthDelimited() -> Data? {
        guard let length = readVarint() else { return nil }
        let intLength = Int(length)
        guard intLength >= 0, index + intLength <= data.count else { return nil }
        let sub = data.subdata(in: index..<(index + intLength))
        index += intLength
        return sub
    }

    mutating func readString() -> String? {
        guard let bytes = readLengthDelimited() else { return nil }
        return String(data: bytes, encoding: .utf8)
    }

    mutating func readFloat32() -> Float? {
        guard index + 4 <= data.count else { return nil }
        let b0 = UInt32(data[index])
        let b1 = UInt32(data[index + 1]) << 8
        let b2 = UInt32(data[index + 2]) << 16
        let b3 = UInt32(data[index + 3]) << 24
        index += 4
        return Float(bitPattern: b0 | b1 | b2 | b3)
    }

    mutating func skipField(wireType: Int) -> Bool {
        switch wireType {
        case 0: // varint
            return readVarint() != nil
        case 1: // 64-bit
            guard index + 8 <= data.count else { return false }
            index += 8
            return true
        case 2: // length-delimited
            guard let length = readVarint() else { return false }
            let intLength = Int(length)
            guard intLength >= 0, index + intLength <= data.count else { return false }
            index += intLength
            return true
        case 5: // 32-bit
            guard index + 4 <= data.count else { return false }
            index += 4
            return true
        default:
            return false
        }
    }
}

// MARK: - Contests: reuse the shared session without logging private response bodies
#if !WIDGET_EXTENSION
extension SupabaseService {
    /// Pin a private request to the initiating account even if auth changes during an await.
    /// Existing refresh serialization and persisted credentials remain the single authority.
    func contestAuthenticatedRequest(_ request: URLRequest, expectedUserID: String, session: URLSession = .shared) async throws -> Data {
        guard Self.contestAccountID(in: userJwt) == expectedUserID else {
            throw ContestError.authenticationRequired
        }
        if isTokenExpiredOrExpiringSoon { _ = await refreshAccessTokenIfPossible() }
        try Task.checkCancellation()
        guard Self.contestAccountID(in: userJwt) == expectedUserID, let token = userJwt else {
            throw ContestError.sessionChanged
        }
        var pinnedRequest = request
        pinnedRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        var (data, response) = try await session.data(for: pinnedRequest)
        try Task.checkCancellation()
        guard Self.contestAccountID(in: userJwt) == expectedUserID else { throw ContestError.sessionChanged }
        if (response as? HTTPURLResponse)?.statusCode == 401 {
            let refreshed = await refreshAccessTokenIfPossible(rejectedAccessToken: token)
            try Task.checkCancellation()
            guard refreshed, Self.contestAccountID(in: userJwt) == expectedUserID, let retryToken = userJwt else {
                throw ContestError.authenticationRequired
            }
            pinnedRequest.setValue("Bearer \(retryToken)", forHTTPHeaderField: "Authorization")
            (data, response) = try await session.data(for: pinnedRequest)
            try Task.checkCancellation()
            guard Self.contestAccountID(in: userJwt) == expectedUserID else { throw ContestError.sessionChanged }
        }
        try ContestHTTP.validate(response, data: data)
        return data
    }

    /// Local identity guard only. Supabase verifies the JWT signature and all enrollment rules.
    private static func contestAccountID(in token: String?) -> String? {
        guard let token else { return nil }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["is_anonymous"] as? Bool != true,
              json["role"] as? String == "authenticated",
              let id = json["sub"] as? String, ContestInvitation.validID(id) else { return nil }
        return id.lowercased()
    }
}
#endif
