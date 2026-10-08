import Foundation
import SwiftUI

/// Sections et entrées du menu admin (aligné sur bus-connect Admin.js).
enum AdminDestination: String, Hashable, Identifiable {
    case dashboard
    case gestionGTFS
    case gtfsAutoUpdate
    case gtfsCalendar
    case operators
    case userReports
    case priorityAlerts
    case alertReseau
    case infoModals
    case specialModals
    case alertesConditionnelles
    case kidnappingAlerts
    case mouvementSocial
    case mouvementSocialEvents
    case tripCancellation
    case stopSuppressions
    case exceptionalTerminus
    case exceptionalDeparture
    case specialSchedule
    case stopCities
    case trafficInfo
    case infoImageGenerator
    case vehicles
    case vehicleMonitoring
    case linesManagement
    case users
    case onlineUsers
    case permissions
    case supportTickets
    case survey

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard: return "Tableau de bord"
        case .gestionGTFS: return "Gestion GTFS"
        case .gtfsAutoUpdate: return "MAJ Auto GTFS"
        case .gtfsCalendar: return "Calendrier GTFS"
        case .operators: return "Opérateurs"
        case .userReports: return "Signalements usagers"
        case .priorityAlerts: return "Alertes prioritaires"
        case .alertReseau: return "Alerte réseau (bandeau)"
        case .infoModals: return "Modals d'information"
        case .specialModals: return "Modales spéciales"
        case .alertesConditionnelles: return "Alertes conditionnelles"
        case .kidnappingAlerts: return "Alertes enlèvement"
        case .mouvementSocial: return "Mouvement Social"
        case .mouvementSocialEvents: return "Événements MS"
        case .tripCancellation: return "Suppression voyages"
        case .stopSuppressions: return "Suppression arrêts"
        case .exceptionalTerminus: return "Terminus exceptionnels"
        case .exceptionalDeparture: return "Nouveaux départs"
        case .specialSchedule: return "Horaires spéciaux"
        case .stopCities: return "Villes des arrêts"
        case .trafficInfo: return "Info trafic"
        case .infoImageGenerator: return "Générateur images"
        case .vehicles: return "Véhicules"
        case .vehicleMonitoring: return "Surveillance véhicules"
        case .linesManagement: return "Gestion des lignes"
        case .users: return "Membres"
        case .onlineUsers: return "Utilisateurs en ligne"
        case .permissions: return "Permissions"
        case .supportTickets: return "Tickets support"
        case .survey: return "Résultats sondage"
        }
    }

    var icon: String {
        switch self {
        case .dashboard: return "house.fill"
        case .gestionGTFS: return "externaldrive.fill"
        case .gtfsAutoUpdate: return "arrow.triangle.2.circlepath"
        case .gtfsCalendar: return "calendar"
        case .operators: return "truck.box.fill"
        case .userReports: return "megaphone.fill"
        case .priorityAlerts: return "bell.fill"
        case .alertReseau: return "speaker.wave.2.fill"
        case .infoModals: return "rectangle.on.rectangle.angled"
        case .specialModals: return "bolt.horizontal.circle.fill"
        case .alertesConditionnelles: return "exclamationmark.triangle.fill"
        case .kidnappingAlerts: return "figure.and.child.holdinghands"
        case .mouvementSocial: return "burst.fill"
        case .mouvementSocialEvents: return "calendar.badge.minus"
        case .tripCancellation: return "nosign"
        case .stopSuppressions: return "mappin.slash"
        case .exceptionalTerminus: return "mappin.and.ellipse"
        case .exceptionalDeparture: return "bus.fill"
        case .specialSchedule: return "calendar.badge.clock"
        case .stopCities: return "building.2.fill"
        case .trafficInfo: return "info.circle.fill"
        case .infoImageGenerator: return "photo.fill"
        case .vehicles: return "bus.doubledecker.fill"
        case .vehicleMonitoring: return "eye.fill"
        case .linesManagement: return "list.bullet.rectangle.fill"
        case .users: return "person.3.fill"
        case .onlineUsers: return "person.crop.circle.badge.checkmark"
        case .permissions: return "shield.fill"
        case .supportTickets: return "ticket.fill"
        case .survey: return "chart.bar.fill"
        }
    }

    var permission: String? {
        switch self {
        case .dashboard: return nil
        case .gestionGTFS, .gtfsAutoUpdate: return "admin.gtfs.manage"
        case .gtfsCalendar, .operators: return "admin.gtfs.view"
        case .userReports: return "admin.reports.view"
        case .priorityAlerts: return "admin.alerts.manage"
        case .alertReseau: return "admin.network_alerts.manage"
        case .infoModals, .specialModals: return "admin.modals.manage"
        case .alertesConditionnelles: return "manage_alertes_conditionnelles"
        case .kidnappingAlerts: return "admin.kidnapping.view"
        case .mouvementSocial: return "admin.mouvement_social.view"
        case .mouvementSocialEvents: return "admin.events.view"
        case .tripCancellation: return "admin.trips.manage"
        case .stopSuppressions, .stopCities: return "admin.stops.manage"
        case .exceptionalTerminus: return "admin.terminus.manage"
        case .exceptionalDeparture: return "admin.departures.manage"
        case .specialSchedule: return "admin.schedules.manage"
        case .trafficInfo: return "admin.traffic.view"
        case .infoImageGenerator: return "admin.info_images.manage"
        case .vehicles: return "admin.vehicles.manage"
        case .vehicleMonitoring: return "admin.vehicles.monitoring"
        case .linesManagement: return "admin.lines.manage"
        case .users: return "admin.users.view"
        case .onlineUsers: return "admin.presence.view"
        case .permissions: return "admin.roles.manage"
        case .supportTickets: return "admin.support.view"
        case .survey: return "admin.survey.view"
        }
    }

    /// Écrans encore portés depuis le web (voir `AdminPlaceholderView` dans AdminHomeView).
    var isAvailableInNativeApp: Bool {
        switch self {
        case .gestionGTFS, .trafficInfo: return false
        default: return true
        }
    }

    private static let comingSoonDescription =
        "Cette section sera disponible prochainement dans l'app native."

    var description: String {
        if !isAvailableInNativeApp {
            return Self.comingSoonDescription
        }
        switch self {
        case .dashboard:
            return "Vue d'ensemble et raccourcis vers les outils d'administration."
        case .gtfsAutoUpdate:
            return "Configurez les mises à jour automatiques GTFS."
        case .gtfsCalendar:
            return "Suivi des dates d'expiration des données GTFS par réseau."
        case .operators:
            return "Informations sur les réseaux et leurs dernières importations GTFS."
        case .userReports:
            return "Consultez et gérez les signalements de la communauté."
        case .priorityAlerts:
            return "Publiez et gérez les alertes prioritaires sur les réseaux."
        case .alertReseau:
            return "Bandeau d'alerte affiché en haut de l'application."
        case .infoModals:
            return "Modals d'information affichés aux usagers."
        case .specialModals:
            return "Modales intégrées (Facebook…) déclenchables pour tous en un bouton."
        case .alertesConditionnelles:
            return "Alertes déclenchées selon des conditions sur le réseau."
        case .kidnappingAlerts:
            return "Alertes enlèvement d'enfant diffusées sur l'application."
        case .mouvementSocial:
            return "Pages et contenus liés au mouvement social."
        case .mouvementSocialEvents:
            return "Événements et perturbations du mouvement social."
        case .tripCancellation:
            return "Supprimez ou rétablissez des voyages sur une période."
        case .stopSuppressions:
            return "Supprimez des arrêts sur des trajets pour une période donnée."
        case .exceptionalTerminus:
            return "Définissez des terminus exceptionnels sur les lignes."
        case .exceptionalDeparture:
            return "Ajoutez des départs exceptionnels sur les trajets."
        case .specialSchedule:
            return "Horaires spéciaux et déviations temporaires."
        case .stopCities:
            return "Associez les arrêts à leur ville pour l'affichage."
        case .infoImageGenerator:
            return "Créez des visuels 1080×1080 pour vos perturbations et infos trafic."
        case .vehicles:
            return "Gérez les fiches véhicules par réseau (marque, modèle, type)."
        case .vehicleMonitoring:
            return "Suivez les véhicules en circulation, l'historique et la ponctualité."
        case .linesManagement:
            return "Gérez les lignes : nom, couleurs, statut d'activation."
        case .users:
            return "Gérez les utilisateurs de la plateforme."
        case .onlineUsers:
            return "Utilisateurs connectés à l'app native en temps réel."
        case .permissions:
            return "Rôles, permissions et accès à l'administration."
        case .supportTickets:
            return "Gérez les demandes de support des usagers."
        case .survey:
            return "Consultez les réponses au sondage utilisateurs."
        case .gestionGTFS, .trafficInfo:
            return Self.comingSoonDescription
        }
    }
}

struct AdminMenuGroup: Identifiable {
    let id: String
    let title: String
    let items: [AdminDestination]
}

enum AdminMenuCatalog {
    static let groups: [AdminMenuGroup] = [
        AdminMenuGroup(id: "general", title: "Général", items: [.dashboard]),
        AdminMenuGroup(id: "gtfs", title: "Données & GTFS", items: [
            .gestionGTFS, .gtfsAutoUpdate, .gtfsCalendar, .operators
        ]),
        AdminMenuGroup(id: "alerts", title: "Signalements & Alertes", items: [
            .userReports, .priorityAlerts, .alertReseau, .infoModals, .specialModals,
            .alertesConditionnelles, .kidnappingAlerts, .mouvementSocial, .mouvementSocialEvents
        ]),
        AdminMenuGroup(id: "trips", title: "Gestion des trajets", items: [
            .tripCancellation, .stopSuppressions, .exceptionalTerminus,
            .exceptionalDeparture, .specialSchedule, .stopCities
        ]),
        AdminMenuGroup(id: "communication", title: "Communication", items: [
            .trafficInfo, .infoImageGenerator
        ]),
        AdminMenuGroup(id: "vehicles", title: "Véhicules & Lignes", items: [
            .vehicles, .vehicleMonitoring, .linesManagement
        ]),
        AdminMenuGroup(id: "users", title: "Utilisateurs", items: [
            .users, .onlineUsers, .permissions, .supportTickets
        ]),
        AdminMenuGroup(id: "stats", title: "Statistiques", items: [.survey]),
    ]

    /// Cartes « Toutes les fonctionnalités » sur le tableau de bord (Admin.js `allActionCards`).
    static let dashboardActionCards: [AdminDestination] = [
        .userReports, .gestionGTFS, .gtfsAutoUpdate, .priorityAlerts, .alertReseau, .infoModals,
        .specialModals, .alertesConditionnelles, .kidnappingAlerts, .mouvementSocial, .tripCancellation,
        .stopSuppressions, .exceptionalTerminus, .exceptionalDeparture, .specialSchedule,
        .gtfsCalendar, .stopCities, .trafficInfo, .vehicles, .vehicleMonitoring,
        .linesManagement, .operators, .users, .onlineUsers, .permissions, .supportTickets,
        .infoImageGenerator, .survey
    ]

    /// Groupes du menu latéral (sans répéter le tableau de bord à la racine).
    static var menuGroups: [AdminMenuGroup] {
        groups.filter { $0.id != "general" }
    }

    /// Couleur d’accent par section du menu latéral.
    static func groupAccent(for groupId: String) -> Color {
        switch groupId {
        case "home", "general": return .indigo
        case "gtfs": return .blue
        case "alerts": return .red
        case "trips": return .teal
        case "communication": return .purple
        case "vehicles": return .green
        case "users": return .pink
        case "stats": return .cyan
        default: return .indigo
        }
    }

    static func groupGradient(for groupId: String) -> LinearGradient {
        let pair: (Color, Color) = switch groupId {
        case "home", "general": (.indigo, .blue)
        case "gtfs": (.blue, .cyan)
        case "alerts": (.red, .orange)
        case "trips": (.teal, .mint)
        case "communication": (.purple, .pink)
        case "vehicles": (.green, Color(red: 0.2, green: 0.75, blue: 0.45))
        case "users": (.pink, .purple)
        case "stats": (.cyan, .blue)
        default: (.indigo, .blue)
        }
        return LinearGradient(colors: [pair.0, pair.1], startPoint: .leading, endPoint: .trailing)
    }
}

extension AdminMenuGroup {
    var accentColor: Color { AdminMenuCatalog.groupAccent(for: id) }
    var accentGradient: LinearGradient { AdminMenuCatalog.groupGradient(for: id) }
}

extension AdminDestination {
    /// Dégradé d’icône pour les cartes du tableau de bord.
    var dashboardGradient: LinearGradient {
        let pair: (Color, Color) = {
            switch self {
            case .userReports: return (Color.orange, Color(red: 1, green: 0.75, blue: 0))
            case .gestionGTFS: return (Color.blue, Color.cyan)
            case .gtfsAutoUpdate: return (Color.purple, Color.pink)
            case .priorityAlerts: return (Color.red, Color.pink)
            case .alertReseau: return (Color.orange, Color.yellow)
            case .infoModals: return (Color.purple, Color.indigo)
            case .specialModals: return (Color(red: 24 / 255, green: 119 / 255, blue: 242 / 255), Color.indigo)
            case .alertesConditionnelles: return (Color.yellow, Color.orange)
            case .kidnappingAlerts: return (Color(red: 0.8, green: 0.1, blue: 0.1), Color.red)
            case .mouvementSocial: return (Color.pink, Color.red)
            case .tripCancellation: return (Color.red, Color.pink)
            case .stopSuppressions: return (Color.gray, Color(red: 0.35, green: 0.4, blue: 0.45))
            case .exceptionalTerminus: return (Color.green, Color(red: 0.2, green: 0.7, blue: 0.4))
            case .exceptionalDeparture: return (Color.teal, Color.cyan)
            case .specialSchedule: return (Color.indigo, Color.purple)
            case .gtfsCalendar: return (Color.blue.opacity(0.85), Color.indigo)
            case .stopCities: return (Color(red: 0.2, green: 0.75, blue: 0.5), Color.teal)
            case .trafficInfo: return (Color.orange, Color.orange.opacity(0.7))
            case .vehicles: return (Color.green, Color(red: 0.2, green: 0.75, blue: 0.45))
            case .vehicleMonitoring: return (Color.cyan, Color.blue)
            case .linesManagement: return (Color.blue, Color.indigo)
            case .operators: return (Color.indigo, Color.blue)
            case .users: return (Color.purple, Color(red: 0.5, green: 0.3, blue: 0.9))
            case .onlineUsers: return (Color.green.opacity(0.85), Color(red: 0.2, green: 0.8, blue: 0.5))
            case .permissions: return (Color.gray, Color(red: 0.45, green: 0.48, blue: 0.52))
            case .supportTickets: return (Color.pink, Color.red.opacity(0.85))
            case .infoImageGenerator: return (Color.orange, Color.red)
            case .survey: return (Color.cyan, Color.blue)
            default: return (Color.indigo, Color.blue)
            }
        }()
        return LinearGradient(colors: [pair.0, pair.1], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}
