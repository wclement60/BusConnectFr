import Foundation

enum Config {
    static let supabaseURL = "https://feemilcayxlszizvedii.supabase.co"
    static let supabaseAnonKey = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImZlZW1pbGNheXhsc3ppenZlZGlpIiwicm9sZSI6ImFub24iLCJpYXQiOjE3NDUxNDkwNzcsImV4cCI6MjA2MDcyNTA3N30.vJ7r2kI7ba_wMqsGNhJ5PNI5O5RL3cBY7hDh8uqHF2A"
    static let proxyURL = "https://api-peeb.onrender.com/api"
    static let oneSignalAppID = "7995646a-b9ad-4c8e-b08b-a3b89f20747c"
    

    /// Base des donnees SNCF (bucket Storage public `sncf-data`, regenere chaque jour).
    /// Voir scripts/sncf/ pour le pipeline de generation.
    static let sncfDataBaseURL = supabaseURL + "/storage/v1/object/public/sncf-data"

    /// Horaires bus pre-calcules (bucket Storage public `bus-data`).
    /// Voir scripts/bus/ — pilote STAR, extension progressive.
    static let busDataBaseURL = supabaseURL + "/storage/v1/object/public/bus-data"

    /// Pilote Storage bus (STAR). `false` = pause : horaires Postgres + menu Profil masque.
    static let busStoragePilotEnabled = false
    static let busStoragePilotNetworks: Set<String> = busStoragePilotEnabled ? ["STAR"] : []

    /// Published timetable service. Network activation is controlled by admin.
    /// Debug builds may explicitly select a development server.
    static let gtfsServiceURL: String? = {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if environment["BUSCONNECT_GTFS_ENABLED"] == "0" { return nil }
        if let address = environment["BUSCONNECT_GTFS_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !address.isEmpty { return address }
        return "https://gtfs.busconnect.fr"
        #else
        return "https://gtfs.busconnect.fr"
        #endif
    }()

    /// GA4 — même propriété que bus-connect web (`react-ga4`).
    /// Firebase envoie vers cette propriété une fois `GoogleService-Info.plist` configuré.
    static let ga4MeasurementID = "G-3XW783VZ82"

    /// AdMob actif (App Open, interstitiel, bannières — sauf abonnés CONNECT+).
    static let adsEnabled = true

    #if DEBUG
    /// Simule un utilisateur EEE pour tester le formulaire UMP en développement.
    static let umpDebugEEA = false
    #endif

    /// ID application AdMob (Console Google → Apps).
    static let admobAppID = "ca-app-pub-4806202949834621~5177812238"

    /// Annonce à l'ouverture (App Open).
    static let admobAppOpenAdUnitID: String = {
        #if DEBUG
        return "ca-app-pub-3940256099942544/5575463023"
        #else
        return "ca-app-pub-4806202949834621/2223479865"
        #endif
    }()

    /// Interstitiel (liste lignes).
    static let admobInterstitialAdUnitID: String = {
        #if DEBUG
        return "ca-app-pub-3940256099942544/4411468910"
        #else
        return "ca-app-pub-4806202949834621/6714676640"
        #endif
    }()

    /// Bannière accueil.
    static let admobHomeBannerAdUnitID: String = {
        #if DEBUG
        return "ca-app-pub-3940256099942544/2934735716"
        #else
        return "ca-app-pub-4806202949834621/2308455361"
        #endif
    }()

    /// Bannière liste des lignes (LinesView).
    static let admobLinesBannerAdUnitID: String = {
        #if DEBUG
        return "ca-app-pub-3940256099942544/2934735716"
        #else
        return "ca-app-pub-4806202949834621/2308455361"
        #endif
    }()
}
