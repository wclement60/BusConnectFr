import Foundation

// MARK: - Catalog

struct WhatsNewItem: Identifiable, Equatable {
    let id: String
    let icon: String
    let title: String
    let detail: String
}

struct WhatsNewRelease: Identifiable, Equatable {
    var id: String { version }
    let version: String
    let headline: String
    let items: [WhatsNewItem]
}

enum WhatsNewCatalog {
    /// Notes de version (plus récentes en premier).
    static let releases: [WhatsNewRelease] = [
        WhatsNewRelease(
            version: "5.11",
            headline: "Correction de plusieurs bugs",
            items: []
        ),
        WhatsNewRelease(
            version: "5.10",
            headline: "Widgets, nouveau design horaires / carte, signalements et temps réel",
            items: [
                WhatsNewItem(
                    id: "widgets",
                    icon: "rectangle.grid.2x2.fill",
                    title: "Correction sur les widgets",
                    detail: "Les widgets ont été corrigés pour un affichage plus fiable."
                ),
                WhatsNewItem(
                    id: "schedule-map",
                    icon: "map.fill",
                    title: "Nouveau design horaires / carte",
                    detail: "L’affichage des horaires et de la carte a été retravaillé."
                ),
                WhatsNewItem(
                    id: "reports",
                    icon: "exclamationmark.bubble.fill",
                    title: "Signalement ouvert à tous",
                    detail: "Les signalements sont désormais accessibles à tout le monde."
                ),
                WhatsNewItem(
                    id: "realtime",
                    icon: "antenna.radiowaves.left.and.right",
                    title: "Temps réel et stabilité",
                    detail: "Amélioration du temps réel et de la stabilité."
                ),
            ]
        ),
        WhatsNewRelease(
            version: "5.09",
            headline: "Lignes — département de l’Oise — correction et amélioration d’un bug sur les lignes du réseau.",
            items: []
        ),
        WhatsNewRelease(
            version: "5.08",
            headline: "Corrections et amélioration des performances, notamment sur le réseau du département de l’Oise.",
            items: []
        ),
        WhatsNewRelease(
            version: "5.07",
            headline: "Réseaux enrichis, alertes en direct et compatibilité élargie",
            items: [
                WhatsNewItem(
                    id: "timetables",
                    icon: "doc.text.fill",
                    title: "Fiches horaires Ilévia & Amétis",
                    detail: "Consultez les fiches horaires officielles directement dans l’app pour les réseaux Ilévia et Amétis."
                ),
                WhatsNewItem(
                    id: "push",
                    icon: "bell.badge.fill",
                    title: "Notifications en temps réel",
                    detail: "Alertes automatiques pour les réseaux de l’Oise, Amétis et Ilévia dès qu’une perturbation est détectée."
                ),
                WhatsNewItem(
                    id: "traffic",
                    icon: "exclamationmark.triangle.fill",
                    title: "Info trafic Amétis & Ilévia",
                    detail: "Suivez l’info trafic Amétis et Ilévia au même endroit que vos autres réseaux."
                ),
                WhatsNewItem(
                    id: "design",
                    icon: "paintbrush.fill",
                    title: "Design affiné",
                    detail: "Quelques retouches d’interface pour une lecture plus claire au quotidien."
                ),
                WhatsNewItem(
                    id: "ios",
                    icon: "iphone",
                    title: "iOS 18 & versions étendues",
                    detail: "Correction pour iOS 18, et prise en charge des versions iOS inférieures à 26 qui n’étaient pas proposées auparavant."
                ),
            ]
        ),
    ]

    static var latest: WhatsNewRelease? { releases.first }

    static func release(for version: String) -> WhatsNewRelease? {
        releases.first { $0.version == version }
    }

    /// Release à afficher pour la version installée (exacte, sinon la plus récente ≤ version).
    static func releaseMatchingInstalledVersion() -> WhatsNewRelease? {
        let installed = AppVersion.display
        if let exact = release(for: installed) { return exact }
        return releases.first {
            AppVersion.compare($0.version, installed) != .orderedDescending
        }
    }
}

// MARK: - Persistence

enum WhatsNewStore {
    /// Clé bumpée pour réafficher la modale après un redesign / nouveau contenu.
    private static let seenVersionKey = "whatsNewSeenVersion.flat2"

    static var shouldShow: Bool {
        // Premier lancement : l’onboarding suffit ; on évite deux modales d’affilée.
        guard !HomeOnboardingStore.shouldShow else { return false }
        guard WhatsNewCatalog.releaseMatchingInstalledVersion() != nil else { return false }
        let seen = UserDefaults.standard.string(forKey: seenVersionKey)
        return seen != AppVersion.display
    }

    static func markSeen() {
        UserDefaults.standard.set(AppVersion.display, forKey: seenVersionKey)
    }

    static func resetSeen() {
        UserDefaults.standard.removeObject(forKey: seenVersionKey)
        UserDefaults.standard.removeObject(forKey: "whatsNewSeenVersion")
    }
}

extension Notification.Name {
    static let showWhatsNew = Notification.Name("com.tum.showWhatsNew")
}
