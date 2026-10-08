import Foundation
import UserNotifications

// MARK: - Missed Push Catch-Up
//
// Téléphone éteint / push APNs perdu → la ligne est dans `user_notifications`
// (inbox) mais aucune bannière OS. Au sync inbox, on rejoue en local les
// non-lues récentes jamais affichées.

enum MissedPushCatchUp {
    private static let surfacedKey = "os_notif_surfaced_ids_v1"
    private static let legacyReceiptsKey = "os_notif_legacy_push_receipts_v1"
    private static let maxAge: TimeInterval = 24 * 60 * 60
    private static let minAge: TimeInterval = 60
    private static let maxCount = 3
    private static let legacyReceiptLifetime: TimeInterval = 5 * 60

    private struct LegacyPushReceipt: Codable {
        let type: String
        let tripId: String?
        let bannerAlertId: Int?
        let inboxId: String?
        let networkId: String?
        let routeId: String?
        let title: String?
        let body: String?
        let sentAt: Date?
        let receivedAt: Date
        let observedAt: Date?
        var notificationId: String?
    }

    @MainActor private static var displayingIds = Set<String>()

    private static let catchUpTypes: Set<String> = [
        "line_disruption",
        "network_banner_alert",
        "trip_delay",
        "trip_cancellation",
        "bus_approaching",
        "trip_live_started",
        "ticket_reply",
        "ticket_resolved",
        "ticket_closed",
        "ticket_admin_new",
        "ticket_admin_reply",
    ]

    // MARK: - Surfaced tracking

    static func markSurfaced(_ keys: String?...) {
        insertSurfaced(keys.compactMap { $0 })
    }

    static func markSurfacedFromPushUserInfo(
        _ userInfo: [AnyHashable: Any],
        receivedAt: Date = Date()
    ) {
        let type = nonempty(userInfo["type"] as? String)
        let isBanner = type == "network_banner_alert"
        if let notificationId = nonempty(userInfo["notification_id"] as? String) {
            if !isBanner {
                insertSurfaced(["notif:\(notificationId)"])
                return
            }
            // Une alerte republiée conserve son ID d’inbox : la date identifie
            // la publication reçue, sans masquer une republication ultérieure.
            if let createdAt = userInfo["notification_created_at"] as? String,
               let key = bannerEventKey(id: notificationId, createdAt: createdAt) {
                insertSurfaced([key])
                return
            }
        }
        if let externalId = nonempty(userInfo["external_disruption_id"] as? String) {
            insertSurfaced(["ext:\(externalId)"])
            return
        }
        if let disruptionId = nonempty(userInfo["disruption_id"] as? String),
           let source = nonempty(userInfo["source"] as? String) {
            insertSurfaced(["ext:\(source):\(disruptionId)"])
            return
        }

        // Les anciens push donnent un trajet ou un alert_id, sans événement
        // précis. Associer ce reçu une seule fois à une publication de l’inbox.
        let tripId = nonempty(userInfo["trip_id"] as? String)
        let bannerAlertId = integer(userInfo["alert_id"]) ?? integer(userInfo["banner_alert_id"])
        let inboxId = nonempty(userInfo["notification_id"] as? String)
        guard let type, tripId != nil || (isBanner && (bannerAlertId != nil || inboxId != nil)) else { return }
        let aps = userInfo["aps"] as? [String: Any]
        let alert = aps?["alert"] as? [String: Any]
        let now = Date()
        let receipt = LegacyPushReceipt(
            type: type,
            tripId: tripId,
            bannerAlertId: isBanner ? bannerAlertId : nil,
            inboxId: isBanner ? inboxId : nil,
            networkId: nonempty(userInfo["network_id"] as? String),
            routeId: nonempty(userInfo["route_id"] as? String),
            title: nonempty(alert?["title"] as? String),
            body: nonempty(alert?["body"] as? String) ?? nonempty(aps?["alert"] as? String),
            sentAt: pushSentAt(userInfo["sent_at"]),
            receivedAt: receivedAt,
            observedAt: now
        )
        var receipts = loadLegacyReceipts(now: now)
        // Un même push peut passer par didReceive puis willPresent.
        guard !receipts.contains(where: {
            $0.type == receipt.type && $0.tripId == receipt.tripId
                && $0.bannerAlertId == receipt.bannerAlertId && $0.inboxId == receipt.inboxId
                && $0.networkId == receipt.networkId && $0.routeId == receipt.routeId
                && $0.title == receipt.title && $0.body == receipt.body
                && $0.sentAt == receipt.sentAt
        }) else { return }
        receipts.append(receipt)
        saveLegacyReceipts(receipts)
    }

    private static var scheduledTask: Task<Void, Never>?

    // MARK: - Catch-up

    /// À appeler après `syncInbox` (foreground / login / wake content-available).
    /// Court délai pour laisser la bannière APNs native arriver avant un replay local.
    static func scheduleAfterSync(rows: [SupabaseService.UserNotificationRow]) {
        let snapshot = rows
        scheduledTask?.cancel()
        scheduledTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            await runCatchUp(rows: snapshot)
        }
    }

    @MainActor
    static func runCatchUp(rows: [SupabaseService.UserNotificationRow]) async {
        let center = UNUserNotificationCenter.current()
        // iOS peut afficher le push sans exécuter de callback dans l’app.
        // Le centre système constitue alors la preuve de réception disponible.
        let delivered = await withCheckedContinuation { (continuation: CheckedContinuation<[UNNotification], Never>) in
            center.getDeliveredNotifications { continuation.resume(returning: $0) }
        }
        for notification in delivered {
            let content = notification.request.content
            var userInfo = content.userInfo
            if userInfo["aps"] == nil {
                userInfo["aps"] = ["alert": ["title": content.title, "body": content.body]]
            }
            markSurfacedFromPushUserInfo(userInfo, receivedAt: notification.date)
        }
        let now = Date()
        associateLegacyReceipts(with: rows, now: now)
        let candidates = rows
            .filter { shouldCatchUp($0, now: now) }
            .filter { !isSurfaced($0) }

        guard !candidates.isEmpty else { return }

        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized
            || settings.authorizationStatus == .provisional
            || settings.authorizationStatus == .ephemeral else { return }

        var shown = 0
        for row in candidates {
            guard shown < maxCount else { break }
            // Le push natif peut arriver pendant l’attente des réglages système
            // ou de la bannière précédente. Relire les reçus avant chaque replay.
            associateLegacyReceipts(with: rows, now: Date())
            guard !isSurfaced(row), displayingIds.insert(row.id).inserted else { continue }
            defer { displayingIds.remove(row.id) }
            do {
                try await displayLocal(row)
                insertSurfaced(surfaceKeys(for: row))
                shown += 1
            } catch {
                print("⚠️ MissedPushCatchUp display error: \(error.localizedDescription)")
            }
        }
        if shown > 0 {
            print("📣 MissedPushCatchUp: \(shown) bannière(s) locale(s)")
        }
    }

    // MARK: - Private

    private static func shouldCatchUp(
        _ row: SupabaseService.UserNotificationRow,
        now: Date
    ) -> Bool {
        guard !row.isRead else { return false }
        guard let type = row.type, catchUpTypes.contains(type) else { return false }
        guard let created = parseDate(row.createdAt) else { return false }
        let age = now.timeIntervalSince(created)
        let usefulAge: TimeInterval = (type == "bus_approaching" || type == "trip_live_started") ? 5 * 60 : maxAge
        return age >= minAge && age <= usefulAge
    }

    private static func surfaceKeys(for row: SupabaseService.UserNotificationRow) -> [String] {
        if row.type == "network_banner_alert",
           let key = bannerEventKey(id: row.id, createdAt: row.createdAt) {
            return [key]
        }
        var keys = ["notif:\(row.id)"]
        if let ext = nonempty(row.externalDisruptionId) {
            keys.append("ext:\(ext)")
        }
        return keys
    }

    private static func isSurfaced(_ row: SupabaseService.UserNotificationRow) -> Bool {
        let surfaced = loadSurfaced()
        return surfaceKeys(for: row).contains(where: { surfaced.contains($0) })
    }

    private static func associateLegacyReceipts(
        with rows: [SupabaseService.UserNotificationRow],
        now: Date
    ) {
        var receipts = loadLegacyReceipts(now: now)
        var changed = false
        for index in receipts.indices where receipts[index].notificationId == nil {
            let receipt = receipts[index]
            let matchingRows = rows.compactMap { row -> (SupabaseService.UserNotificationRow, TimeInterval)? in
                guard row.type == receipt.type,
                      receipt.tripId == nil || row.tripId == receipt.tripId,
                      receipt.bannerAlertId == nil || row.bannerAlertId == receipt.bannerAlertId,
                      receipt.inboxId == nil || row.id == receipt.inboxId,
                      receipt.networkId == nil || receipt.networkId == row.networkId
                        || (receipt.type == "network_banner_alert"
                            && canonicalNetwork(receipt.networkId) == canonicalNetwork(row.networkId)),
                      receipt.routeId == nil || receipt.routeId == row.routeId,
                      receipt.title == nil || receipt.title == nonempty(row.title),
                      receipt.body == nil || receipt.body == nonempty(row.body),
                      let created = parseDate(row.createdAt) else { return nil }
                let distance = receipt.receivedAt.timeIntervalSince(created)
                // L’ancien sent_at est créé juste avant l’insertion de l’inbox.
                // Une publication plus récente ne doit pas absorber ce reçu.
                if receipt.type == "network_banner_alert", let sentAt = receipt.sentAt,
                   abs(sentAt.timeIntervalSince(created)) > 30 { return nil }
                // Le contenu exact permet aussi d’identifier un push retardé.
                // Sans contenu, limiter le rapprochement aux événements récents.
                let window = receipt.title != nil || receipt.body != nil ? maxAge : legacyReceiptLifetime
                guard distance >= -30, distance <= window else { return nil }
                return (row, abs(distance))
            }
            guard let match = matchingRows.min(by: { $0.1 < $1.1 })?.0 else { continue }
            insertSurfaced(surfaceKeys(for: match))
            receipts[index].notificationId = match.id
            changed = true
        }
        if changed { saveLegacyReceipts(receipts) }
    }

    private static func loadLegacyReceipts(now: Date) -> [LegacyPushReceipt] {
        guard let data = UserDefaults.standard.data(forKey: legacyReceiptsKey),
              let receipts = try? JSONDecoder().decode([LegacyPushReceipt].self, from: data) else { return [] }
        return receipts.filter {
            let age = now.timeIntervalSince($0.observedAt ?? $0.receivedAt)
            return age >= -30 && age <= legacyReceiptLifetime
        }
    }

    private static func saveLegacyReceipts(_ receipts: [LegacyPushReceipt]) {
        guard let data = try? JSONEncoder().encode(Array(receipts.suffix(50))) else { return }
        UserDefaults.standard.set(data, forKey: legacyReceiptsKey)
    }

    private static func nonempty(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private static func integer(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let value = value as? String { return Int(value) }
        return nil
    }

    private static func canonicalNetwork(_ value: String?) -> String? {
        nonempty(value)?.split(separator: ":", maxSplits: 1).first.map(String.init)
    }

    private static func pushSentAt(_ value: Any?) -> Date? {
        let milliseconds: Double?
        if let value = value as? String {
            if let date = parseDate(value) { return date }
            milliseconds = Double(value)
        } else {
            milliseconds = (value as? NSNumber)?.doubleValue
        }
        guard let milliseconds, milliseconds.isFinite, milliseconds > 0 else { return nil }
        return Date(timeIntervalSince1970: milliseconds / 1_000)
    }

    private static func bannerEventKey(id: String, createdAt: String) -> String? {
        guard let date = parseDate(createdAt) else { return nil }
        return "notif:\(id):\(Int64((date.timeIntervalSince1970 * 1_000).rounded()))"
    }

    private static func displayLocal(_ row: SupabaseService.UserNotificationRow) async throws {
        let content = UNMutableNotificationContent()
        let title = row.title.trimmingCharacters(in: .whitespacesAndNewlines)
        content.title = title.isEmpty ? "Bus Connect" : title
        content.body = row.body
        content.sound = .default

        var userInfo: [String: String] = [
            "type": row.type ?? "",
            "notification_id": row.id,
            "catch_up": "1",
        ]
        if let networkId = row.networkId { userInfo["network_id"] = networkId }
        if let routeId = row.routeId { userInfo["route_id"] = routeId }
        if let tripId = row.tripId { userInfo["trip_id"] = tripId }
        if row.type == "network_banner_alert" {
            userInfo["notification_created_at"] = row.createdAt
            if let alertId = row.bannerAlertId { userInfo["alert_id"] = String(alertId) }
        }
        if let ext = row.externalDisruptionId, ext.contains(":") {
            let parts = ext.split(separator: ":", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                userInfo["source"] = parts[0]
                userInfo["disruption_id"] = parts[1]
            }
        }
        content.userInfo = userInfo

        let request = UNNotificationRequest(
            identifier: "catchup:\(row.id)",
            content: content,
            trigger: nil
        )
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            UNUserNotificationCenter.current().add(request) { error in
                if let error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume()
                }
            }
        }
    }

    private static func parseDate(_ raw: String) -> Date? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: raw) { return d }
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: raw) { return d }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSSSS"
        if let d = df.date(from: raw) { return d }
        df.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return df.date(from: raw)
    }

    private static func loadSurfaced() -> Set<String> {
        guard let data = UserDefaults.standard.array(forKey: surfacedKey) as? [String] else {
            return []
        }
        // Ignorer les anciennes clés trip/banner : elles désignaient un trajet
        // récurrent, pas l’événement d’une journée. Garder les IDs précis existants.
        return Set(data.filter { $0.hasPrefix("notif:") || $0.hasPrefix("ext:") })
    }

    private static func saveSurfaced(_ set: Set<String>) {
        var list = Array(set)
        if list.count > 300 {
            list = Array(list.suffix(300))
        }
        UserDefaults.standard.set(list, forKey: surfacedKey)
    }

    private static func insertSurfaced(_ keys: [String]) {
        var set = loadSurfaced()
        var changed = false
        for key in keys {
            let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !k.isEmpty else { continue }
            if set.insert(k).inserted { changed = true }
        }
        if changed { saveSurfaced(set) }
    }
}
