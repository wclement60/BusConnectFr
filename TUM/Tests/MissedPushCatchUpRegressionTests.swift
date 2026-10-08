// Run with run_missed_push_catchup_tests.py. The real catch-up implementation
// executes against in-memory notification-center and UserDefaults substitutes.
import Foundation

private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    precondition(condition(), message)
}

final class UserDefaults {
    static let standard = UserDefaults()
    var values: [String: Any] = [:]
    func set(_ value: Any?, forKey key: String) { values[key] = value }
    func array(forKey key: String) -> [Any]? { values[key] as? [Any] }
    func data(forKey key: String) -> Data? { values[key] as? Data }
}

enum SupabaseService {
    struct UserNotificationRow {
        let id: String
        let title: String
        let body: String
        let type: String?
        let networkId: String?
        let routeId: String?
        let tripId: String?
        let ticketId: String? = nil
        let ticketNumber: String? = nil
        let bannerAlertId: Int?
        let externalDisruptionId: String?
        let isRead: Bool = false
        let createdAt: String
    }
}

enum UNAuthorizationStatus { case denied, authorized, provisional, ephemeral }
struct UNNotificationSettings { let authorizationStatus: UNAuthorizationStatus }
struct UNNotificationSound { static let `default` = UNNotificationSound() }
final class UNMutableNotificationContent {
    var title = ""
    var body = ""
    var sound: UNNotificationSound?
    var userInfo: [AnyHashable: Any] = [:]
}
struct UNNotificationRequest {
    let identifier: String
    let content: UNMutableNotificationContent
    let trigger: Any?
}
struct UNNotification {
    let request: UNNotificationRequest
    let date: Date
}

final class UNUserNotificationCenter {
    enum Failure: Error { case unavailable }
    static let instance = UNUserNotificationCenter()
    static func current() -> UNUserNotificationCenter { instance }
    var requests: [UNNotificationRequest] = []
    var delivered: [UNNotification] = []
    var onSettings: (() -> Void)?
    var failuresRemaining = 0
    var holdRequests = false
    var heldCompletion: ((Error?) -> Void)?

    func getDeliveredNotifications(completionHandler: @escaping ([UNNotification]) -> Void) {
        completionHandler(delivered)
    }

    func notificationSettings() async -> UNNotificationSettings {
        onSettings?()
        onSettings = nil
        return .init(authorizationStatus: .authorized)
    }

    func add(_ request: UNNotificationRequest, withCompletionHandler completion: @escaping (Error?) -> Void) {
        if failuresRemaining > 0 {
            failuresRemaining -= 1
            completion(Failure.unavailable)
            return
        }
        requests.append(request)
        if holdRequests {
            heldCompletion = completion
        } else {
            completion(nil)
        }
    }

    func reset() {
        requests = []
        delivered = []
        onSettings = nil
        failuresRemaining = 0
        holdRequests = false
        heldCompletion = nil
        UserDefaults.standard.values = [:]
    }
}

@main
struct MissedPushCatchUpRegressionTests {
    private static let surfacedKey = "os_notif_surfaced_ids_v1"
    private static let legacyKey = "os_notif_legacy_push_receipts_v1"

    @MainActor
    static func main() async throws {
        let center = UNUserNotificationCenter.current()
        UserDefaults.standard.set(["trip:bus_approaching:trip-a", "notif:yesterday"], forKey: surfacedKey)
        await MissedPushCatchUp.runCatchUp(rows: [row("today")])
        require(ids(center) == ["catchup:today"],
                "A previous day's trip alias must not suppress a different inbox event")
        await MissedPushCatchUp.runCatchUp(rows: [row("today")])
        require(center.requests.count == 1, "The exact locally surfaced inbox ID must not replay")
        let savedKeys = UserDefaults.standard.array(forKey: surfacedKey) as! [String]
        require(!savedKeys.contains { $0.hasPrefix("trip:") }, "Broad trip aliases must no longer persist")

        center.reset()
        MissedPushCatchUp.markSurfacedFromPushUserInfo([
            "notification_id": "received", "type": "bus_approaching", "trip_id": "trip-a",
            "source": "feed", "disruption_id": "event-a"
        ])
        await MissedPushCatchUp.runCatchUp(rows: [row("received"), row("another", externalId: "feed:event-a")])
        require(ids(center) == ["catchup:another"],
                "A strong push ID must suppress only its notification, without creating broad aliases")

        center.reset()
        MissedPushCatchUp.markSurfacedFromPushUserInfo(["source": "feed", "disruption_id": "event-a"])
        await MissedPushCatchUp.runCatchUp(rows: [row("external-a", externalId: "feed:event-a"),
                                                 row("external-b", externalId: "feed:event-b")])
        require(ids(center) == ["catchup:external-b"], "Legacy external event IDs must still match the inbox")

        center.reset()
        let legacy: [AnyHashable: Any] = [
            "type": "bus_approaching", "trip_id": "trip-a", "network_id": "network-a", "route_id": "route-a"
        ]
        MissedPushCatchUp.markSurfacedFromPushUserInfo(legacy)
        await MissedPushCatchUp.runCatchUp(rows: [row("older", age: 180), row("just-received", age: 120)])
        require(ids(center) == ["catchup:older"],
                "An old-format push must suppress its closest recent event, not all rows sharing the trip")
        MissedPushCatchUp.markSurfacedFromPushUserInfo(legacy)
        await MissedPushCatchUp.runCatchUp(rows: [row("just-received", age: 120), row("later-event", age: 90)])
        require(ids(center) == ["catchup:older", "catchup:later-event"],
                "A consumed receipt must not be rebound to another event on a later sync/callback")

        center.reset()
        MissedPushCatchUp.markSurfacedFromPushUserInfo(legacy)
        var expired = try JSONSerialization.jsonObject(with: UserDefaults.standard.data(forKey: legacyKey)!)
            as! [[String: Any]]
        expired[0]["receivedAt"] = Date().addingTimeInterval(-301).timeIntervalSinceReferenceDate
        expired[0]["observedAt"] = expired[0]["receivedAt"]
        UserDefaults.standard.set(try JSONSerialization.data(withJSONObject: expired), forKey: legacyKey)
        await MissedPushCatchUp.runCatchUp(rows: [row("after-expiry")])
        require(ids(center) == ["catchup:after-expiry"], "Expired legacy receipts must not suppress future events")

        center.reset()
        var delayedLegacy = legacy
        delayedLegacy["aps"] = ["alert": ["title": "Bus approaching", "body": "The delayed event"]]
        MissedPushCatchUp.markSurfacedFromPushUserInfo(delayedLegacy)
        await MissedPushCatchUp.runCatchUp(rows: [row("delayed", age: 600, body: "The delayed event"),
                                                 row("different-event", body: "Another event")])
        require(ids(center) == ["catchup:different-event"],
                "Exact legacy payload content must recognize a delayed push without hiding another event")

        center.reset()
        let firstBanner = bannerRow("network-banner", age: 240)
        var legacyBanner = bannerPush(for: firstBanner)
        legacyBanner["network_id"] = "KO2:agency"
        MissedPushCatchUp.markSurfacedFromPushUserInfo(legacyBanner)
        MissedPushCatchUp.markSurfacedFromPushUserInfo([
            "type": "trip_delay", "notification_id": "new-delay", "trip_id": "trip-a"
        ])
        await MissedPushCatchUp.runCatchUp(rows: [firstBanner])
        require(center.requests.isEmpty,
                "A new delay must not replay a network banner already received four minutes earlier")
        await MissedPushCatchUp.runCatchUp(rows: [firstBanner, bannerRow("different-banner", alertId: 8)])
        require(ids(center) == ["catchup:different-banner"],
                "Recognizing one banner must preserve catch-up for another genuinely missed alert")
        require(center.requests.first?.content.userInfo["alert_id"] as? String == "8",
                "Local banner catch-up must retain its alert destination")
        require(center.requests.first?.content.userInfo["notification_created_at"] != nil,
                "Local banner payloads must identify the exact publication")

        center.reset()
        var preciseBanner = legacyBanner
        preciseBanner["notification_id"] = firstBanner.id
        preciseBanner["notification_created_at"] = firstBanner.createdAt
        MissedPushCatchUp.markSurfacedFromPushUserInfo(preciseBanner)
        await MissedPushCatchUp.runCatchUp(rows: [firstBanner])
        require(center.requests.isEmpty, "An exact banner event receipt must prevent replay")
        let republished = bannerRow(firstBanner.id, age: 90)
        await MissedPushCatchUp.runCatchUp(rows: [republished])
        require(ids(center) == ["catchup:network-banner"],
                "A later republication reusing an inbox ID must remain eligible for catch-up")

        center.reset()
        MissedPushCatchUp.markSurfacedFromPushUserInfo(legacyBanner)
        await MissedPushCatchUp.runCatchUp(rows: [republished])
        require(ids(center) == ["catchup:network-banner"],
                "An old banner sent_at must not suppress an unseen later republication with identical text")

        center.reset()
        let deliveredBanner = bannerRow("delivered-banner", age: 600)
        let deliveredAt = Date().addingTimeInterval(-590)
        center.delivered = [deliveredNotification(bannerPush(for: deliveredBanner), at: deliveredAt)]
        await MissedPushCatchUp.runCatchUp(rows: [deliveredBanner])
        require(center.requests.isEmpty,
                "A banner already present in the system center must not replay even without any app callback")
        center.delivered = []
        await MissedPushCatchUp.runCatchUp(rows: [deliveredBanner])
        require(center.requests.isEmpty, "A reconciled system receipt must persist after the OS banner is dismissed")

        center.reset()
        var bannerWithoutSentAt = bannerPush(for: deliveredBanner)
        bannerWithoutSentAt.removeValue(forKey: "sent_at")
        center.delivered = [deliveredNotification(bannerWithoutSentAt, at: deliveredAt)]
        await MissedPushCatchUp.runCatchUp(rows: [bannerRow(deliveredBanner.id, age: 90)])
        require(ids(center) == ["catchup:delivered-banner"],
                "Delivered OS receipts must use their original date, not the current sync time")

        center.reset()
        center.delivered = [deliveredNotification(["notification_id": "trip-in-system"], at: deliveredAt)]
        await MissedPushCatchUp.runCatchUp(rows: [row("trip-in-system"), row("truly-missed-trip")])
        require(ids(center) == ["catchup:truly-missed-trip"],
                "System reconciliation must recognize trip IDs while preserving missed trip notifications")

        center.reset()
        center.onSettings = {
            MissedPushCatchUp.markSurfacedFromPushUserInfo(["notification_id": "native-during-await"])
        }
        await MissedPushCatchUp.runCatchUp(rows: [row("native-during-await")])
        require(center.requests.isEmpty, "A native push received while awaiting settings must not replay")

        center.reset()
        center.holdRequests = true
        let first = Task { await MissedPushCatchUp.runCatchUp(rows: [row("concurrent")]) }
        await eventually { center.heldCompletion != nil }
        await MissedPushCatchUp.runCatchUp(rows: [row("concurrent")])
        require(center.requests.count == 1, "Overlapping inbox syncs must schedule one banner per notification")
        center.holdRequests = false
        center.heldCompletion?(nil)
        center.heldCompletion = nil
        await first.value

        center.reset()
        center.failuresRemaining = 1
        await MissedPushCatchUp.runCatchUp(rows: [row("retry")])
        require(center.requests.isEmpty, "Failed scheduling must not be recorded as surfaced")
        await MissedPushCatchUp.runCatchUp(rows: [row("retry")])
        require(ids(center) == ["catchup:retry"], "A failed local notification must be eligible on the next sync")

        center.reset()
        let fourRows = (1...4).map { row("limit-\($0)") }
        await MissedPushCatchUp.runCatchUp(rows: fourRows)
        require(center.requests.count == 3, "Catch-up must retain its three-banner limit")
        await MissedPushCatchUp.runCatchUp(rows: fourRows)
        require(center.requests.count == 4, "A later sync must recover the remaining distinct event")
        center.reset()
        await MissedPushCatchUp.runCatchUp(rows: [row("old-approach", age: 601),
                                                row("old-live", age: 601, type: "trip_live_started"),
                                                row("fresh-live", age: 90, type: "trip_live_started")])
        require(ids(center) == ["catchup:fresh-live"], "Only recent live estimates should resurface; old ETAs remain inbox-only")
        await MissedPushCatchUp.runCatchUp(rows: [row("fresh-live", age: 90, type: "trip_live_started")])
        require(center.requests.count == 1, "Live-start catchup must also deduplicate its event")
        print("MissedPushCatchUp regression checks passed (event identity, network banners, system receipts, async races, retries).")
    }

    private static func row(
        _ id: String,
        age: TimeInterval = 120,
        externalId: String? = nil,
        body: String = "Bus due soon",
        type: String = "bus_approaching"
    ) -> SupabaseService.UserNotificationRow {
        .init(id: id, title: "Bus approaching", body: body, type: type,
              networkId: "network-a", routeId: "route-a", tripId: "trip-a",
              bannerAlertId: nil,
              externalDisruptionId: externalId,
              createdAt: ISO8601DateFormatter().string(from: Date().addingTimeInterval(-age)))
    }

    private static func bannerRow(
        _ id: String,
        age: TimeInterval = 120,
        alertId: Int = 7
    ) -> SupabaseService.UserNotificationRow {
        .init(id: id, title: "Network alert", body: "Girouette unavailable", type: "network_banner_alert",
              networkId: "KO2", routeId: nil, tripId: nil, bannerAlertId: alertId,
              externalDisruptionId: nil,
              createdAt: ISO8601DateFormatter().string(from: Date().addingTimeInterval(-age)))
    }

    private static func bannerPush(for row: SupabaseService.UserNotificationRow) -> [AnyHashable: Any] {
        let created = ISO8601DateFormatter().date(from: row.createdAt)!
        return [
            "type": "network_banner_alert", "network_id": row.networkId!,
            "alert_id": String(row.bannerAlertId!),
            "sent_at": String(Int64(created.timeIntervalSince1970 * 1_000)),
            "aps": ["alert": ["title": row.title, "body": row.body]]
        ]
    }

    private static func deliveredNotification(
        _ userInfo: [AnyHashable: Any],
        at date: Date
    ) -> UNNotification {
        let content = UNMutableNotificationContent()
        content.userInfo = userInfo
        return .init(request: .init(identifier: UUID().uuidString, content: content, trigger: nil), date: date)
    }

    private static func ids(_ center: UNUserNotificationCenter) -> [String] {
        center.requests.map(\.identifier)
    }

    @MainActor
    private static func eventually(_ condition: () -> Bool) async {
        for _ in 0..<10_000 {
            if condition() { return }
            await Task.yield()
        }
        preconditionFailure("An expected notification-center operation did not start")
    }
}
