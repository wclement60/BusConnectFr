import Foundation
import StoreKit
import Combine
import UIKit

// MARK: - ConnectPlusStore

/// Gère l'abonnement mensuel CONNECT+ (0,99 €) via StoreKit 2.
/// - iOS : achat in-app Apple Pay
/// - Android : futur (même colonne `connect_plus_expires_at` dans Supabase)
///
/// Usage :
///   ConnectPlusStore.shared.purchase()           → déclenche le flux d'achat
///   ConnectPlusStore.shared.hasConnectPlusAccess   → fonctionnalités débloquées (compte)
///   ConnectPlusStore.shared.isActive               → abonnement Apple détecté sur l'appareil
@MainActor
final class ConnectPlusStore: ObservableObject {

    static let shared = ConnectPlusStore()

    // Identifiant à enregistrer dans App Store Connect
    static let productID = "com.peeb.connectplus.monthly"
    static let fallbackSubscriptionPrice = "0,99 €"
    private static let euroLocale = Locale(identifier: "fr_FR")
    private static let linkedUserIdKey = "connect_plus_linked_user_id"

    /// Prix CONNECT+ affiché en euros (marché français), quel que soit le storefront du testeur.
    var subscriptionPriceLabel: String {
        guard let product else { return Self.fallbackSubscriptionPrice }
        return product.price.formatted(
            .currency(code: "EUR")
            .locale(Self.euroLocale)
        )
    }

    // MARK: Published state

    @Published private(set) var product: Product? = nil
    @Published private(set) var purchaseState: PurchaseState = .idle
    @Published private(set) var isActive: Bool = false
    /// Date de fin de la période en cours (StoreKit ou profil Supabase).
    @Published private(set) var expiresAt: Date?
    /// Début de la période en cours (achat StoreKit ou 1er octroi / extension admin).
    @Published private(set) var periodStartAt: Date?
    /// false si l'utilisateur a désactivé le renouvellement automatique chez Apple.
    @Published private(set) var willAutoRenew: Bool = true
    /// true si un abonnement Apple actif est détecté (distinct d'un accès admin).
    @Published private(set) var hasStoreKitSubscription: Bool = false
    /// Passe à true après le premier `refreshStatus()` (évite de couper le mode sombre trop tôt au lancement).
    @Published private(set) var hasCompletedInitialRefresh = false
    /// Fonctionnalités CONNECT+ actives sur le compte connecté (publie les changements pour l'UI / pubs).
    @Published private(set) var hasConnectPlusAccess = false
    /// Abo Apple détecté mais déjà lié à un autre compte BusConnect (serveur).
    @Published private(set) var isLinkedToAnotherAccount = false

    enum PurchaseState: Equatable {
        case idle
        case loading
        case purchasing
        case success
        case failed(String)
        case cancelled
    }

    // MARK: Private

    private var transactionListener: Task<Void, Never>?
    private var authObservation: AnyCancellable?
    /// `originalID` StoreKit de l'abonnement actif (token de liaison serveur).
    private var currentOriginalTransactionId: String?

    private init() {
        refreshConnectPlusAccessFromAuth()
        authObservation = Publishers.CombineLatest(
            AuthStore.shared.$isAuthenticated,
            AuthStore.shared.$profile
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] isAuthenticated, profile in
            guard let self else { return }
            self.refreshConnectPlusAccessFromAuth()
            // Profil dispo après le 1er refreshStatus : retenter la sync renouvellement.
            if isAuthenticated, profile != nil {
                Task { await self.refreshStatus() }
            }
        }

        transactionListener = listenForTransactions()
        Task {
            await loadProduct()
            await refreshStatus()
            // StoreKit met parfois les renouvellements à jour avec un léger décalage.
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await refreshStatus()
        }
    }

    deinit { transactionListener?.cancel() }

    // MARK: - Public API

    func purchase() async {
        guard let product else {
            purchaseState = .failed("Produit indisponible")
            return
        }
        purchaseState = .purchasing
        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                let transaction = try checkVerified(verification)
                let expiry = subscriptionExpiry(from: transaction)
                let token = String(transaction.originalID)
                currentOriginalTransactionId = token
                guard await ensureSubscriptionBinding(
                    purchaseToken: token,
                    mode: .purchase,
                    reportConflictToUI: true
                ) else {
                    if case .failed = purchaseState { } else {
                        purchaseState = .failed("Impossible de lier l'abonnement à ce compte")
                    }
                    return
                }
                await activateOnServer(expiresAt: expiry, linkToCurrentUser: true)
                await transaction.finish()
                purchaseState = .success
                await refreshStatus()
            case .userCancelled:
                purchaseState = .cancelled
            case .pending:
                purchaseState = .idle
            @unknown default:
                purchaseState = .idle
            }
        } catch {
            purchaseState = .failed(error.localizedDescription)
        }
    }

    func restorePurchases() async {
        guard let userId = AuthStore.shared.currentUser?.id else {
            purchaseState = .failed("Connectez-vous pour restaurer l'abonnement")
            return
        }
        if let conflict = linkedAccountConflict(for: userId) {
            purchaseState = .failed(conflict)
            return
        }

        purchaseState = .loading
        do {
            try await AppStore.sync()
            await refreshStatus()
            guard hasStoreKitSubscription,
                  let expiry = expiresAt,
                  let token = currentOriginalTransactionId else {
                purchaseState = .idle
                return
            }
            guard await ensureSubscriptionBinding(
                purchaseToken: token,
                mode: .restore,
                reportConflictToUI: true
            ) else {
                if case .failed = purchaseState { } else {
                    purchaseState = .failed(Self.foreignAccountMessage)
                }
                return
            }
            await activateOnServer(expiresAt: expiry, linkToCurrentUser: true)
            purchaseState = .success
            await refreshStatus()
        } catch {
            purchaseState = .failed(error.localizedDescription)
        }
    }

    /// Ouvre la feuille Apple pour gérer / annuler le renouvellement automatique.
    @discardableResult
    func showManageSubscriptions() async -> Bool {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return false }

        do {
            try await AppStore.showManageSubscriptions(in: scene)
            await refreshStatus()
            if let userId = AuthStore.shared.currentUser?.id {
                await AuthStore.shared.loadProfile(userId: userId)
            }
            return true
        } catch {
            print("⚠️ ConnectPlusStore: showManageSubscriptions:", error)
            return false
        }
    }

    var canUseDarkMode: Bool {
        hasConnectPlusAccess
    }

    /// Abonnement Apple détecté mais pas actif sur ce compte (souvent lié à un autre).
    var hasUnlinkedStoreKitSubscription: Bool {
        guard AuthStore.shared.isAuthenticated else { return false }
        return hasStoreKitSubscription && !hasConnectPlusAccess
    }

    /// Accès actif accordé côté serveur sans abonnement Apple détecté (ex. admin).
    var isManualAccess: Bool {
        guard !hasStoreKitSubscription else { return false }
        guard let exp = AuthStore.shared.profile?.connectPlusExpiresAt else { return false }
        return exp > Date()
    }

    // MARK: - Internal

    private static func connectPlusCacheKey(userId: String) -> String {
        "connect_plus_expires_at_cache_\(userId)"
    }

    private func cacheConnectPlusExpiry(userId: String, expiresAt: Date?) {
        let key = Self.connectPlusCacheKey(userId: userId)
        if let expiresAt, expiresAt > Date() {
            UserDefaults.standard.set(expiresAt.timeIntervalSince1970, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    private func cachedConnectPlusActive(userId: String) -> Bool {
        let key = Self.connectPlusCacheKey(userId: userId)
        guard let timestamp = UserDefaults.standard.object(forKey: key) as? TimeInterval else {
            return false
        }
        return Date(timeIntervalSince1970: timestamp) > Date()
    }

    /// Synchronise l'accès CONNECT+ depuis AuthStore / StoreKit (appelable après chargement profil).
    func syncAccessFromAuthState() {
        refreshConnectPlusAccessFromAuth()
    }

    private func refreshConnectPlusAccessFromAuth() {
        let isAuthenticated = AuthStore.shared.isAuthenticated
        let userId = AuthStore.shared.currentUser?.id
        let profile = AuthStore.shared.profile

        if let userId, let profile {
            cacheConnectPlusExpiry(userId: userId, expiresAt: profile.connectPlusExpiresAt)
        }

        let fromProfile = isAuthenticated && (profile?.isConnectPlus == true)
        let fromCache = isAuthenticated
            && profile == nil
            && (userId.map { cachedConnectPlusActive(userId: $0) } ?? false)
        // Abo Apple actif sur cet appareil + ce compte (pas un autre) :
        // accès immédiat, même si la date serveur n'a pas encore été prolongée.
        let fromLinkedSubscription = isAuthenticated
            && hasStoreKitSubscription
            && !isLinkedToAnotherAccount
            && {
                guard let userId else { return false }
                if let linked = linkedUserId { return linked == userId }
                return profile?.connectPlusExpiresAt != nil
            }()
        let newValue = fromProfile || fromCache || fromLinkedSubscription

        if newValue != hasConnectPlusAccess {
            hasConnectPlusAccess = newValue
            if newValue {
                AppOpenAdManager.shared.clearPreloadedAds()
                InterstitialAdManager.shared.clearPreloadedAds()
            } else {
                AppOpenAdManager.shared.loadAd()
                InterstitialAdManager.shared.loadAd()
            }
            NotificationCenter.default.post(name: .adConsentDidChange, object: nil)
        }

        WidgetAccessGate.sync(isAuthenticated: isAuthenticated, hasConnectPlus: newValue)
    }

    private func loadProduct() async {
        purchaseState = .loading
        do {
            let products = try await Product.products(for: [Self.productID])
            product = products.first
            purchaseState = .idle
        } catch {
            purchaseState = .failed("Impossible de charger l'offre")
        }
    }

    func refreshStatus() async {
        defer { hasCompletedInitialRefresh = true }

        if product == nil {
            await loadProduct()
        }

        var active = false
        var expiry: Date?
        var storeKitActive = false
        var autoRenew = true
        var storeKitPeriodStart: Date?
        var originalTransactionId: String?

        if let entitlement = await collectActiveStoreKitEntitlement() {
            active = true
            storeKitActive = true
            expiry = entitlement.expiry
            storeKitPeriodStart = entitlement.periodStart
            originalTransactionId = entitlement.originalTransactionId
            autoRenew = entitlement.willAutoRenew
        }

        currentOriginalTransactionId = originalTransactionId

        if expiry == nil,
           let profileExpiry = AuthStore.shared.profile?.connectPlusExpiresAt,
           profileExpiry > Date() {
            expiry = profileExpiry
            active = true
        }

        isActive = active
        expiresAt = expiry
        willAutoRenew = storeKitActive ? autoRenew : true
        hasStoreKitSubscription = storeKitActive

        if let userId = AuthStore.shared.currentUser?.id, let expiry, expiry > Date() {
            ConnectPlusPeriodTracker.sync(
                userId: userId,
                expiresAt: expiry,
                storeKitPeriodStart: storeKitPeriodStart
            )
            periodStartAt = ConnectPlusPeriodTracker.periodStart(userId: userId)
        } else {
            if let userId = AuthStore.shared.currentUser?.id {
                ConnectPlusPeriodTracker.sync(userId: userId, expiresAt: nil, storeKitPeriodStart: nil)
            }
            periodStartAt = nil
        }

        migrateLinkedUserIfNeeded()

        // Renouvellement Apple → compte, sans toucher à « Restaurer les achats ».
        if storeKitActive,
           let expiry,
           expiry > Date(),
           AuthStore.shared.isAuthenticated,
           needsServerExpirySync(storeKitExpiry: expiry) {
            await syncStoreKitSubscriptionToCurrentAccount(expiresAt: expiry)
        }

        refreshConnectPlusAccessFromAuth()
    }

    private struct StoreKitEntitlement {
        var expiry: Date
        var periodStart: Date?
        var originalTransactionId: String
        var willAutoRenew: Bool
    }

    /// Snapshot StoreKit 2 (entitlements + dernière transaction + statut d'abonnement).
    private func collectActiveStoreKitEntitlement() async -> StoreKitEntitlement? {
        var best: StoreKitEntitlement?

        func consider(_ transaction: Transaction, autoRenew: Bool? = nil) {
            guard transaction.productID == Self.productID,
                  transaction.revocationDate == nil else { return }
            let exp = subscriptionExpiry(from: transaction)
            guard exp > Date() else { return }
            if let current = best, exp <= current.expiry {
                if let autoRenew {
                    best = StoreKitEntitlement(
                        expiry: current.expiry,
                        periodStart: current.periodStart,
                        originalTransactionId: current.originalTransactionId,
                        willAutoRenew: autoRenew
                    )
                }
                return
            }
            best = StoreKitEntitlement(
                expiry: exp,
                periodStart: transaction.purchaseDate,
                originalTransactionId: String(transaction.originalID),
                willAutoRenew: autoRenew ?? best?.willAutoRenew ?? true
            )
        }

        for await result in Transaction.currentEntitlements {
            if case .verified(let transaction) = result {
                consider(transaction)
            }
        }

        if let latest = await Transaction.latest(for: Self.productID),
           case .verified(let transaction) = latest {
            consider(transaction)
        }

        if let product, let subscription = product.subscription {
            do {
                let statuses = try await subscription.status
                for status in statuses {
                    switch status.state {
                    case .subscribed, .inGracePeriod, .inBillingRetryPeriod:
                        var autoRenew = true
                        if case .verified(let renewalInfo) = status.renewalInfo {
                            autoRenew = renewalInfo.willAutoRenew
                        }
                        if case .verified(let transaction) = status.transaction {
                            consider(transaction, autoRenew: autoRenew)
                        }
                    default:
                        break
                    }
                }
            } catch {
                print("⚠️ ConnectPlusStore: subscription.status:", error)
            }
        }

        return best
    }

    private func listenForTransactions() -> Task<Void, Never> {
        Task(priority: .background) { [weak self] in
            for await result in Transaction.updates {
                guard let self else { return }
                do {
                    let transaction = try self.checkVerified(result)
                    if transaction.productID == Self.productID {
                        await transaction.finish()
                        await self.refreshStatus()
                    }
                } catch {
                    // Transaction non vérifiée : ignorer
                }
            }
        }
    }

    private func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .unverified: throw ConnectPlusError.unverifiedTransaction
        case .verified(let safe): return safe
        }
    }

    /// Date de fin de la période Apple en cours (sans marge artificielle).
    private func subscriptionExpiry(from transaction: Transaction) -> Date {
        if let exp = transaction.expirationDate {
            return exp
        }
        let start = transaction.purchaseDate ?? Date()
        return Calendar.current.date(byAdding: .month, value: 1, to: start)
            ?? start.addingTimeInterval(ConnectPlusPeriod.oneDay * 30)
    }

    // MARK: - Subscription ↔ account link

    private var linkedUserId: String? {
        UserDefaults.standard.string(forKey: Self.linkedUserIdKey)
    }

    private func setLinkedUserId(_ userId: String) {
        UserDefaults.standard.set(userId, forKey: Self.linkedUserIdKey)
    }

    private func linkedAccountConflict(for userId: String) -> String? {
        guard let linked = linkedUserId, linked != userId else { return nil }
        return "Cet abonnement Apple est déjà lié à un autre compte BusConnect."
    }

    private static let foreignAccountMessage =
        "Cet abonnement Apple est déjà lié à un autre compte BusConnect."

    /// true si la date App Store doit être poussée vers `connect_plus_expires_at`.
    private func needsServerExpirySync(storeKitExpiry: Date) -> Bool {
        guard let serverExpiry = AuthStore.shared.profile?.connectPlusExpiresAt else {
            return true
        }
        // Tolérance 1 h : renouvellement, ou correction d'une ancienne marge +24 h.
        return abs(storeKitExpiry.timeIntervalSince(serverExpiry)) > 60 * 60
    }

    private enum SubscriptionBindingStatus: String {
        case free, owned, other, unknown
    }

    private enum SubscriptionBindingMode {
        /// Nouvel achat : lie le token Apple à ce compte.
        case purchase
        /// Restauration : uniquement si ce compte est déjà propriétaire / avait CONNECT+.
        case restore
        /// Renouvellement auto : étend le compte d'origine, sans 1ʳᵉ revendication.
        case auto
    }

    private func fetchSubscriptionBindingStatus(purchaseToken: String) async -> SubscriptionBindingStatus {
        guard let raw = await SupabaseService.shared.rpcStringIfAvailable(
            "connect_plus_subscription_status",
            params: ["p_purchase_token": purchaseToken]
        ) else {
            return .unknown
        }
        return SubscriptionBindingStatus(rawValue: raw.lowercased()) ?? .unknown
    }

    /// Vérifie que l'abo Apple appartient au compte connecté (pas un autre).
    @discardableResult
    private func ensureSubscriptionBinding(
        purchaseToken: String,
        mode: SubscriptionBindingMode,
        reportConflictToUI: Bool
    ) async -> Bool {
        guard let userId = AuthStore.shared.currentUser?.id else { return false }

        if let conflict = linkedAccountConflict(for: userId) {
            isLinkedToAnotherAccount = true
            if reportConflictToUI { purchaseState = .failed(conflict) }
            return false
        }

        let status = await fetchSubscriptionBindingStatus(purchaseToken: purchaseToken)
        switch status {
        case .owned:
            isLinkedToAnotherAccount = false
            return true

        case .other:
            isLinkedToAnotherAccount = true
            if reportConflictToUI {
                purchaseState = .failed(Self.foreignAccountMessage)
            }
            return false

        case .free:
            isLinkedToAnotherAccount = false
            guard canClaimFreeSubscription(mode: mode, userId: userId) else {
                if reportConflictToUI {
                    purchaseState = .failed(Self.foreignAccountMessage)
                }
                return false
            }
            let registered = await registerSubscriptionOnServer(
                userId: userId,
                purchaseToken: purchaseToken,
                reportConflictToUI: reportConflictToUI
            )
            if isLinkedToAnotherAccount { return false }
            // Renouvellement : ne pas bloquer l'activation si le register a juste échoué réseau.
            return registered || mode == .auto

        case .unknown:
            // RPC pas encore déployée : fallback local strict.
            isLinkedToAnotherAccount = linkedUserId != nil && linkedUserId != userId
            if isLinkedToAnotherAccount {
                if reportConflictToUI { purchaseState = .failed(Self.foreignAccountMessage) }
                return false
            }
            if linkedUserId == userId || mode == .purchase {
                _ = await registerSubscriptionOnServer(
                    userId: userId,
                    purchaseToken: purchaseToken,
                    reportConflictToUI: false
                )
                return true
            }
            guard canClaimFreeSubscription(mode: mode, userId: userId) else { return false }
            _ = await registerSubscriptionOnServer(
                userId: userId,
                purchaseToken: purchaseToken,
                reportConflictToUI: reportConflictToUI
            )
            return !isLinkedToAnotherAccount
        }
    }

    /// Un token Apple « libre » ne peut être revendiqué que par l'acheteur (achat)
    /// ou le compte qui avait déjà CONNECT+ (renouvellement auto / restore).
    private func canClaimFreeSubscription(mode: SubscriptionBindingMode, userId: String) -> Bool {
        switch mode {
        case .purchase:
            return true
        case .auto, .restore:
            if linkedUserId == userId { return true }
            // Compte qui a déjà eu CONNECT+ (même expiré) = compte d'origine → OK après update.
            return AuthStore.shared.profile?.connectPlusExpiresAt != nil
        }
    }

    @discardableResult
    private func registerSubscriptionOnServer(
        userId: String,
        purchaseToken: String,
        reportConflictToUI: Bool
    ) async -> Bool {
        do {
            try await SupabaseService.shared.rpcVoid(
                "register_connect_plus_subscription",
                params: [
                    "p_user_id": userId,
                    "p_purchase_token": purchaseToken,
                    "p_platform": "ios",
                    "p_product_id": Self.productID
                ]
            )
            isLinkedToAnotherAccount = false
            return true
        } catch {
            let message = "\(error)".lowercased()
            if message.contains("already linked") || message.contains("another account") {
                isLinkedToAnotherAccount = true
                if reportConflictToUI {
                    purchaseState = .failed(Self.foreignAccountMessage)
                }
                return false
            }
            // Migration pas encore appliquée / erreur réseau : ne bloque pas l'achat local.
            let rpcMissing = message.contains("pgrst202")
                || message.contains("404")
                || message.contains("could not find")
            print("⚠️ ConnectPlusStore: register_connect_plus_subscription:", error)
            return rpcMissing
        }
    }

    /// Sync silencieuse : active seulement si ce compte est le propriétaire serveur
    /// (ou lien local d'origine sur cet appareil).
    private func syncStoreKitSubscriptionToCurrentAccount(expiresAt: Date) async {
        guard let token = currentOriginalTransactionId else { return }
        guard await ensureSubscriptionBinding(
            purchaseToken: token,
            mode: .auto,
            reportConflictToUI: false
        ) else { return }
        await activateOnServer(
            expiresAt: expiresAt,
            linkToCurrentUser: true,
            reportConflictToUI: false
        )
    }

    private func migrateLinkedUserIfNeeded() {
        guard linkedUserId == nil,
              let userId = AuthStore.shared.currentUser?.id else { return }
        let hadConnectPlus = AuthStore.shared.profile?.connectPlusExpiresAt != nil
        // Compte d'origine (CONNECT+ déjà connu serveur) + abo Apple sur l'appareil.
        guard hadConnectPlus, hasStoreKitSubscription, !isLinkedToAnotherAccount else { return }
        setLinkedUserId(userId)
    }

    // MARK: - Supabase

    /// Appelle le RPC `activate_connect_plus` pour mettre à jour la colonne
    /// `connect_plus_expires_at` côté serveur.
    private func activateOnServer(
        expiresAt: Date,
        linkToCurrentUser: Bool,
        reportConflictToUI: Bool = true
    ) async {
        guard let userId = AuthStore.shared.currentUser?.id else { return }
        if let conflict = linkedAccountConflict(for: userId) {
            if reportConflictToUI {
                purchaseState = .failed(conflict)
            }
            return
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let payload: [String: Any] = [
            "p_user_id": userId,
            "p_expires_at": formatter.string(from: expiresAt)
        ]
        var lastError: Error?
        for attempt in 0..<2 {
            do {
                try await SupabaseService.shared.rpcVoid(
                    "activate_connect_plus",
                    params: payload
                )
                if linkToCurrentUser {
                    setLinkedUserId(userId)
                }
                isLinkedToAnotherAccount = false
                await AuthStore.shared.loadProfile(userId: userId)
                return
            } catch {
                lastError = error
                if attempt == 0 {
                    try? await Task.sleep(nanoseconds: 800_000_000)
                }
            }
        }
        if let lastError {
            print("⚠️ ConnectPlusStore: impossible de synchroniser avec Supabase:", lastError)
        }
    }
}

// MARK: - Errors

private enum ConnectPlusError: Error {
    case unverifiedTransaction
}
