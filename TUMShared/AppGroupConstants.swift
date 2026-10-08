import Foundation

enum AppGroupConstants {
    static let suiteName = "group.com.bustum.app"
    static let favoritesKey = "favorite_stops_v2"
    /// Map `network_id` → `logo_url` (partagée app ↔ widget).
    static let networkLogoURLsKey = "network_logo_urls_v1"
    /// Miroir auth pour le widget (écrit par l'app).
    static let widgetIsAuthenticatedKey = "widget_is_authenticated"
    /// Miroir accès CONNECT+ pour le widget (écrit par l'app).
    static let widgetHasConnectPlusKey = "widget_has_connect_plus"
    /// Intent Live Activity : l’app doit arrêter le GPS admin.
    static let adminTripLiveGpsDisconnectKey = "admin_trip_live_gps_disconnect"
    static let adminTripLiveGpsDisconnectDarwin = "com.bustum.app.adminTripLiveGpsDisconnect"
}
