import Foundation
import UserNotifications
import OneSignalFramework
import Combine

struct PendingRoute: Identifiable, Hashable {
    let id = UUID()
    let routeId: String
    let networkId: String
    let tripId: String?
}

struct WidgetStopLink: Identifiable, Hashable {
    let id = UUID()
    let stopId: String
    let stopName: String
    let city: String?
    let networkId: String
}

struct PendingNetworkBanner: Identifiable, Hashable {
    let id = UUID()
    let networkId: String
    let alertId: Int
}

/// Détail affiché en modal quand l'utilisateur tape une push iOS.
struct PushNotificationDetail: Identifiable, Equatable {
    let id = UUID()
    let title: String
    var body: String
    let type: String?
    let disruptionId: String?
    let source: String?
    let networkId: String?
}

enum NotificationNavigation: Equatable {
    case alert(id: String)
    case timetable(stopId: String, networkId: String)
    case line(routeId: String, networkId: String, tripId: String?)
    case networkBanner(networkId: String, alertId: Int)
    case ticket(ticketId: Int, ticketNumber: String)
    case adminSupportTicket(ticketId: Int, ticketNumber: String)
    case home
}

final class NotificationRouter: NSObject, ObservableObject, OSNotificationClickListener, UNUserNotificationCenterDelegate {
    static let shared = NotificationRouter()
    private override init() {}

    @Published var pendingNavigation: NotificationNavigation? = nil
    @Published var pendingPushDetail: PushNotificationDetail? = nil
    @Published var selectedTab: Int = 0
    @Published var pendingTicket: (ticketId: Int, ticketNumber: String)? = nil
    @Published var pendingAdminTicket: (ticketId: Int, ticketNumber: String)? = nil
    @Published var shouldOpenAdmin = false
    @Published var shouldOpenAlerts = false
    @Published var pendingRoute: PendingRoute? = nil
    @Published var pendingWidgetStop: WidgetStopLink? = nil
    @Published var pendingNetworkBanner: PendingNetworkBanner? = nil

    /// Types pour lesquels un tap push ouvre une modal (pas de deep-link).
    private static let modalDetailTypes: Set<String> = [
        "line_disruption",
        "trip_cancellation",
        "trip_delay",
        "network_banner_alert",
        "bus_approaching",
        "trip_live_started",
    ]

    // MARK: - OneSignal (push distant)

    func onClick(event: OSNotificationClickEvent) {
        let data = event.notification.additionalData ?? [:]
        let title = event.notification.title ?? ""
        let body = event.notification.body ?? ""
        DispatchQueue.main.async {
            self.handlePushTap(userInfo: data, title: title, body: body)
        }
    }

    // MARK: - UNUserNotificationCenter (notifications locales)

    /// Afficher la notification même si l'app est au premier plan.
    /// L'inbox est alimentée par syncInbox uniquement (évite les doublons).
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let userInfo = notification.request.content.userInfo
        if Self.isOneSignalPayload(userInfo) {
            OneSignal.Notifications.willPresentNotification(payload: userInfo) { notif in
                if notif != nil {
                    completionHandler([.banner, .list, .sound, .badge])
                } else {
                    completionHandler([])
                }
            }
            return
        }
        if AdminTripLiveGpsStore.isLiveGpsNotification(notification.request) {
            completionHandler([.banner, .list])
            return
        }
        MissedPushCatchUp.markSurfacedFromPushUserInfo(userInfo)
        Task { await AppDelegate.syncInbox() }
        completionHandler([.banner, .list, .sound, .badge])
    }

    /// Tap sur une notification locale/push : modal détail (alertes) ou navigation (tickets).
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let content = response.notification.request.content
        if Self.isOneSignalPayload(content.userInfo) {
            OneSignal.Notifications.didReceiveNotificationResponse(response)
            completionHandler()
            return
        }
        if AdminTripLiveGpsStore.isLiveGpsNotification(response.notification.request) {
            Task {
                await AdminTripLiveGpsStore.handleNotificationResponse(response)
                completionHandler()
            }
            return
        }
        MissedPushCatchUp.markSurfacedFromPushUserInfo(
            content.userInfo, receivedAt: response.notification.date
        )
        DispatchQueue.main.async {
            self.handlePushTap(
                userInfo: content.userInfo,
                title: content.title,
                body: content.body
            )
        }
        completionHandler()
    }

    private static func isOneSignalPayload(_ userInfo: [AnyHashable: Any]) -> Bool {
        userInfo["os_data"] != nil
            || userInfo["custom"] != nil
            || userInfo["onesignal_data"] != nil
    }

    /// Cold start depuis launchOptions remote notification.
    @MainActor
    func queuePushDetailFromLaunch(userInfo: [AnyHashable: Any]) {
        let aps = userInfo["aps"] as? [String: Any]
        let alert = aps?["alert"] as? [String: Any]
        let title = alert?["title"] as? String ?? ""
        let body = alert?["body"] as? String ?? ""
        handlePushTap(userInfo: userInfo, title: title, body: body)
    }

    @MainActor
    private func handlePushTap(userInfo: [AnyHashable: Any], title: String, body: String) {
        Task { await AppDelegate.syncInbox() }

        let type = userInfo["type"] as? String
        if Self.shouldShowDetailModal(type: type), !title.isEmpty || !body.isEmpty {
            let disruptionId = userInfo["disruption_id"] as? String
            let source = userInfo["source"] as? String
            let networkId = userInfo["network_id"] as? String
            // Préfère le texte inbox local (souvent plus long que l'aperçu push)
            let localBody = InAppNotificationStore.shared.bestBody(matchingTitle: title) ?? body
            pendingPushDetail = PushNotificationDetail(
                title: title.isEmpty ? "Notification" : title,
                body: localBody,
                type: type,
                disruptionId: disruptionId,
                source: source,
                networkId: networkId
            )
            pendingNavigation = nil
            return
        }

        pendingNavigation = Self.parseNavigation(from: userInfo)
    }

    static func shouldShowDetailModal(type: String?) -> Bool {
        guard let type else { return false }
        return modalDetailTypes.contains(type)
    }

    // MARK: - Navigation

    @MainActor
    func handle(_ navigation: NotificationNavigation) {
        switch navigation {
        case .alert:
            selectedTab = 0
            shouldOpenAlerts = true
        case .line(let routeId, let networkId, let tripId):
            selectedTab = 0
            pendingRoute = PendingRoute(routeId: routeId, networkId: networkId, tripId: tripId)
        case .timetable(let stopId, let networkId):
            selectedTab = 0
            pendingRoute = PendingRoute(routeId: stopId, networkId: networkId, tripId: nil)
        case .networkBanner(let networkId, let alertId):
            selectedTab = 0
            pendingNetworkBanner = PendingNetworkBanner(networkId: networkId, alertId: alertId)
        case .ticket(let id, let number):
            selectedTab = 2
            pendingTicket = (ticketId: id, ticketNumber: number)
        case .adminSupportTicket(let id, let number):
            pendingAdminTicket = (ticketId: id, ticketNumber: number)
            shouldOpenAdmin = true
        case .home:
            selectedTab = 0
        }
        pendingNavigation = nil
    }

    private static func parseNavigation(from data: [AnyHashable: Any]) -> NotificationNavigation {
        let notifType = data["type"] as? String

        if notifType == "network_banner_alert",
           let networkId = data["network_id"] as? String {
            let alertId = parseAlertId(from: data)
            if alertId > 0 {
                return .networkBanner(networkId: networkId, alertId: alertId)
            }
        }

        if let alertId = data["alert_id"] as? String {
            return .alert(id: alertId)
        }

        if notifType == "bus_approaching" || notifType == "trip_live_started" || notifType == "line_disruption",
           let routeId = data["route_id"] as? String, !routeId.isEmpty,
           let networkId = data["network_id"] as? String {
            let tripId = data["trip_id"] as? String
            return .line(routeId: routeId, networkId: networkId, tripId: tripId)
        }
        if notifType == "ticket_admin_new" || notifType == "ticket_admin_reply",
           let ticketIdStr = data["ticket_id"] as? String,
           let ticketId = Int(ticketIdStr),
           let ticketNumber = data["ticket_number"] as? String {
            return .adminSupportTicket(ticketId: ticketId, ticketNumber: ticketNumber)
        }
        if notifType == "ticket_reply" || notifType == "ticket_resolved",
           let ticketIdStr = data["ticket_id"] as? String,
           let ticketId = Int(ticketIdStr),
           let ticketNumber = data["ticket_number"] as? String {
            return .ticket(ticketId: ticketId, ticketNumber: ticketNumber)
        }
        if let stopId = data["stop_id"] as? String,
           let networkId = data["network_id"] as? String {
            return .timetable(stopId: stopId, networkId: networkId)
        }
        if let routeId = data["route_id"] as? String,
           let networkId = data["network_id"] as? String {
            let tripId = data["trip_id"] as? String
            return .line(routeId: routeId, networkId: networkId, tripId: tripId)
        }
        return .home
    }

    private static func parseAlertId(from data: [AnyHashable: Any]) -> Int {
        if let value = data["alert_id"] as? String, let parsed = Int(value) {
            return parsed
        }
        if let value = data["alert_id"] as? Int {
            return value
        }
        return 0
    }
}
