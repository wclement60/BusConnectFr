import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Raison pour laquelle le widget ne doit pas afficher les horaires.
enum WidgetAccessDenial: String, Codable {
    case notAuthenticated
    case notConnectPlus

    var title: String {
        switch self {
        case .notAuthenticated:
            return "Connectez-vous dans l'app"
        case .notConnectPlus:
            return "Réservé aux membres CONNECT+"
        }
    }

    var subtitle: String {
        switch self {
        case .notAuthenticated:
            return "Le widget nécessite un compte connecté"
        case .notConnectPlus:
            return "Abonnez-vous dans l'app pour l'activer"
        }
    }

    var shortTitle: String {
        switch self {
        case .notAuthenticated:
            return "Connexion requise"
        case .notConnectPlus:
            return "CONNECT+ requis"
        }
    }
}

/// Miroir App Group de l'auth / CONNECT+ pour le processus widget.
enum WidgetAccessGate {
    private static var defaults: UserDefaults? {
        UserDefaults(suiteName: AppGroupConstants.suiteName)
    }

    /// Écrit l'état depuis l'app et recharge le widget si nécessaire.
    static func sync(isAuthenticated: Bool, hasConnectPlus: Bool) {
        let defaults = defaults
        let previousAuth = defaults?.object(forKey: AppGroupConstants.widgetIsAuthenticatedKey) as? Bool
        let previousPlus = defaults?.object(forKey: AppGroupConstants.widgetHasConnectPlusKey) as? Bool

        defaults?.set(isAuthenticated, forKey: AppGroupConstants.widgetIsAuthenticatedKey)
        defaults?.set(hasConnectPlus && isAuthenticated, forKey: AppGroupConstants.widgetHasConnectPlusKey)

        let changed = previousAuth != isAuthenticated
            || previousPlus != (hasConnectPlus && isAuthenticated)
        if changed {
            reloadWidget()
        }
    }

    /// `nil` = accès autorisé.
    static func currentDenial() -> WidgetAccessDenial? {
        let defaults = defaults
        let isAuthenticated = defaults?.bool(forKey: AppGroupConstants.widgetIsAuthenticatedKey) ?? false
        guard isAuthenticated else { return .notAuthenticated }

        let hasConnectPlus = defaults?.bool(forKey: AppGroupConstants.widgetHasConnectPlusKey) ?? false
        guard hasConnectPlus else { return .notConnectPlus }

        return nil
    }

    static func reloadWidget() {
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadTimelines(ofKind: "FavoriteStopWidgetV2")
        #endif
    }
}
