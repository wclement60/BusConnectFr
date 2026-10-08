import Foundation
import UIKit

// MARK: - In-App Notification Store
//
// Sauvegarde les notifications reçues (push APNs ou locales) dans UserDefaults
// pour les afficher dans l'inbox in-app (cloche).
// Chaque notification est marquée "lue" quand l'utilisateur ouvre l'inbox.

struct InAppNotification: Identifiable, Codable {
    let id: String
    let supabaseId: String?  // ID côté Supabase pour déduplication fiable
    let title: String
    let body: String
    let type: String?
    let networkId: String?
    let routeId: String?
    let tripId: String?
    let stopId: String?
    let ticketId: Int?
    let ticketNumber: String?
    let bannerAlertId: Int?
    let receivedAt: Date
    var isRead: Bool

    init(id: String = UUID().uuidString,
         supabaseId: String? = nil,
         title: String,
         body: String,
         type: String? = nil,
         networkId: String? = nil,
         routeId: String? = nil,
         tripId: String? = nil,
         stopId: String? = nil,
         ticketId: Int? = nil,
         ticketNumber: String? = nil,
         bannerAlertId: Int? = nil,
         receivedAt: Date = Date(),
         isRead: Bool = false) {
        self.id = id
        self.supabaseId = supabaseId
        self.title = title
        self.body = body
        self.type = type
        self.networkId = networkId
        self.routeId = routeId
        self.tripId = tripId
        self.stopId = stopId
        self.ticketId = ticketId
        self.ticketNumber = ticketNumber
        self.bannerAlertId = bannerAlertId
        self.receivedAt = receivedAt
        self.isRead = isRead
    }
}

@MainActor
final class InAppNotificationStore: ObservableObject {
    static let shared = InAppNotificationStore()

    @Published var notifications: [InAppNotification] = [] {
        didSet { UIApplication.shared.applicationIconBadgeNumber = unreadCount }
    }

    var unreadCount: Int { notifications.filter { !$0.isRead }.count }

    /// Texte le plus long connu localement pour un titre (push tronqué vs inbox complète).
    func bestBody(matchingTitle title: String) -> String? {
        notifications
            .filter { $0.title == title }
            .map(\.body)
            .max(by: { $0.count < $1.count })
    }

    private let key = "in_app_notifications_v1"
    private let maxStored = 50

    private init() {
        load()
        UIApplication.shared.applicationIconBadgeNumber = unreadCount
    }

    // MARK: - Ajouter

    func add(
        supabaseId: String? = nil,
        title: String,
        body: String,
        type: String? = nil,
        networkId: String? = nil,
        routeId: String? = nil,
        tripId: String? = nil,
        stopId: String? = nil,
        ticketId: Int? = nil,
        ticketNumber: String? = nil,
        bannerAlertId: Int? = nil
    ) {
        // Déduplication / upgrade : garde le texte le plus long (évite version push tronquée)
        if let sid = supabaseId,
           let idx = notifications.firstIndex(where: { $0.supabaseId == sid }) {
            if body.count > notifications[idx].body.count {
                var updated = notifications[idx]
                updated = InAppNotification(
                    id: updated.id,
                    supabaseId: sid,
                    title: title,
                    body: body,
                    type: type ?? updated.type,
                    networkId: networkId ?? updated.networkId,
                    routeId: routeId ?? updated.routeId,
                    tripId: tripId ?? updated.tripId,
                    stopId: stopId ?? updated.stopId,
                    ticketId: ticketId ?? updated.ticketId,
                    ticketNumber: ticketNumber ?? updated.ticketNumber,
                    bannerAlertId: bannerAlertId ?? updated.bannerAlertId,
                    receivedAt: updated.receivedAt,
                    isRead: updated.isRead
                )
                notifications[idx] = updated
                save()
            }
            return
        }
        if let idx = notifications.firstIndex(where: { $0.title == title && $0.supabaseId == nil }) {
            if body.count >= notifications[idx].body.count {
                notifications.remove(at: idx)
            } else {
                return
            }
        }

        let notif = InAppNotification(
            supabaseId: supabaseId,
            title: title,
            body: body,
            type: type,
            networkId: networkId,
            routeId: routeId,
            tripId: tripId,
            stopId: stopId,
            ticketId: ticketId,
            ticketNumber: ticketNumber,
            bannerAlertId: bannerAlertId
        )
        notifications.insert(notif, at: 0)
        // Limite à 50 notifications
        if notifications.count > maxStored {
            notifications = Array(notifications.prefix(maxStored))
        }
        save()
    }

    // MARK: - Marquer comme lues

    func markAllRead() {
        guard unreadCount > 0 else { return }
        notifications = notifications.map {
            var n = $0; n.isRead = true; return n
        }
        save()
    }

    func markRead(_ id: String) {
        guard let idx = notifications.firstIndex(where: { $0.id == id }) else { return }
        notifications[idx].isRead = true
        save()
    }

    // MARK: - Supprimer

    func delete(_ id: String) {
        if let supabaseId = notifications.first(where: { $0.id == id })?.supabaseId {
            Task { try? await SupabaseService.shared.deleteNotification(supabaseId: supabaseId) }
        }
        notifications.removeAll { $0.id == id }
        save()
    }

    func deleteAll() {
        if let userId = AuthStore.shared.currentUser?.id {
            Task { try? await SupabaseService.shared.deleteAllNotifications(userId: userId) }
        }
        clearLocal()
    }

    /// Vide l'inbox localement (mémoire + UserDefaults) sans toucher à la DB.
    /// Appelé au logout pour éviter que les notifs du compte précédent soient visibles.
    func clearLocal() {
        notifications = []
        save()
    }

    // MARK: - Persistance

    private func save() {
        if let data = try? JSONEncoder().encode(notifications) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([InAppNotification].self, from: data)
        else { return }
        notifications = decoded
    }
}
