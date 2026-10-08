import Foundation
import UserNotifications
import UIKit

// MARK: - Trip Cancellation Notifier
//
// Surveille les annulations de trajets et envoie une notification locale
// **immédiatement** via Supabase Realtime (WebSocket) dès qu'un admin insère
// une ligne dans `cancelled_trips`.
//
// Logique de correspondance :
//   1. Récupère le route_id du trip annulé depuis la table `trips`
//   2. Vérifie que l'utilisateur a cette ligne dans `favorite_lines`
//   3. Récupère premier et dernier arrêt du trip depuis `stop_times`
//   4. Envoie la notification locale
//
// Architecture :
//  - Supabase Realtime (INSERT sur `cancelled_trips`) → notification directe (~1s)
//  - Polling de secours toutes les 2 min si WebSocket down
//  - Clés de déduplication incluant la date → reset auto J+1
@MainActor
final class TripCancellationNotifier {
    static let shared = TripCancellationNotifier()

    private let seenKey = "seen_trip_cancellation_ids_v1"
    private var seenIds: Set<String>

    private var realtimeClient: SupabaseRealtimeClient?
    private var fallbackPollTask: Task<Void, Never>?

    private init() {
        let stored = UserDefaults.standard.stringArray(forKey: seenKey) ?? []
        let today = DateFormatter.shortDate.string(from: Date())
        seenIds = Set(stored.filter { $0.contains(today) })
        persistSeen()
    }

    // MARK: - Lifecycle

    func start() {
        requestPermission()
        startRealtime()
        startFallbackPolling()

        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.checkCancellations()
                self?.startRealtime()
            }
        }
    }

    func stop() {
        realtimeClient?.disconnect()
        realtimeClient = nil
        fallbackPollTask?.cancel()
        fallbackPollTask = nil
    }

    // MARK: - Realtime WebSocket

    private func startRealtime() {
        guard realtimeClient == nil else { return }
        let client = SupabaseRealtimeClient(table: "cancelled_trips") { [weak self] event in
            Task { @MainActor [weak self] in
                await self?.handleRealtimeInsert(event.record)
            }
        }
        self.realtimeClient = client
        client.connect()
    }

    /// Appelé ~1 seconde après que l'admin insère une annulation.
    private func handleRealtimeInsert(_ record: [String: Any]) async {
        guard let userId = AuthStore.shared.currentUser?.id else { return }
        guard let tripId = record["trip_id"] as? String,
              let networkId = record["network_id"] as? String else { return }

        let reason = record["reason"] as? String
        let today = DateFormatter.shortDate.string(from: Date())
        let notifId = "\(networkId)-\(tripId)-\(today)"
        guard !seenIds.contains(notifId) else { return }

        await processAndNotify(
            userId: userId,
            tripId: tripId,
            networkId: networkId,
            reason: reason,
            notifId: notifId
        )
    }

    // MARK: - Fallback polling (toutes les 2 min)

    private func startFallbackPolling() {
        guard fallbackPollTask == nil else { return }
        fallbackPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2 * 60 * 1_000_000_000)
                guard !Task.isCancelled else { break }
                await self?.checkCancellations()
            }
        }
    }

    func checkCancellations() async {
        guard let userId = AuthStore.shared.currentUser?.id else { return }
        let today = DateFormatter.shortDate.string(from: Date())

        // Récupère toutes les annulations du jour pour les réseaux favoris de l'utilisateur
        let favoriteLineIds = await fetchAllFavoriteLinesByNetwork(userId: userId)
        guard !favoriteLineIds.isEmpty else { return }

        let networkIds = Array(favoriteLineIds.keys)
        for networkId in networkIds {
            let cancelled: [CancelledTrip] = (try? await SupabaseService.shared.fetch(
                from: "cancelled_trips",
                query: [
                    "network_id": "eq.\(networkId)",
                    "cancellation_date": "eq.\(today)"
                ],
                select: "trip_id,reason"
            )) ?? []

            for cancelledTrip in cancelled {
                let notifId = "\(networkId)-\(cancelledTrip.tripId)-\(today)"
                guard !seenIds.contains(notifId) else { continue }
                await processAndNotify(
                    userId: userId,
                    tripId: cancelledTrip.tripId,
                    networkId: networkId,
                    reason: cancelledTrip.reason,
                    notifId: notifId
                )
            }
        }
    }

    // MARK: - Core logic

    /// Vérifie que le trip annulé correspond à une ligne favorite, puis notifie.
    private func processAndNotify(
        userId: String,
        tripId: String,
        networkId: String,
        reason: String?,
        notifId: String
    ) async {
        guard NotificationPreferencesStore.shared.tripCancelled else { return }

        // 1. Récupère le route_id du trip depuis la table `trips`
        guard let routeId = await fetchRouteId(networkId: networkId, tripId: tripId) else {
            print("⚠️ Annulation ignorée : route introuvable pour trip \(tripId) / \(networkId)")
            return
        }

        // 2. Vérifie que l'utilisateur a cette ligne en favori
        let favLineIds = (try? await SupabaseService.shared.fetchFavoriteLineIds(userId: userId, networkId: networkId)) ?? []
        guard favLineIds.contains(routeId) else {
            print("ℹ️ Annulation trip \(tripId) : ligne \(routeId) non favorite pour cet utilisateur")
            return
        }

        // 3. Récupère les infos du trip (premier arrêt, dernier arrêt, heure de départ)
        let endpoints = await fetchTripEndpoints(networkId: networkId, tripId: tripId)

        // 4. Récupère nom réseau + nom ligne
        let networkNames = await fetchNetworkNames(ids: [networkId])
        let routeShortName = await fetchRouteShortName(networkId: networkId, routeId: routeId)

        let networkName = networkNames[networkId] ?? networkId
        let lineName = routeShortName ?? routeId
        let title = "\(networkName) - Ligne \(lineName)"

        let timeStr = endpoints?.departureTime ?? "--:--"
        let fromStop = endpoints?.firstStopName ?? "?"
        let toStop = endpoints?.lastStopName ?? "?"
        let reasonStr = (reason?.isEmpty == false) ? reason! : "raison non précisée"
        let body = "Le départ de \(timeStr) \(fromStop) VERS \(toStop) est supprimé en raison de : \"\(reasonStr)\""

        scheduleNotification(id: notifId, title: title, body: body, networkId: networkId, routeId: routeId)
        markSeen(notifId)
    }

    // MARK: - Fetchers

    private struct TripEndpoints {
        let departureTime: String?
        let firstStopName: String?
        let lastStopName: String?
    }

    private func fetchRouteId(networkId: String, tripId: String) async -> String? {
        struct TripRow: Decodable { let routeId: String }
        let rows: [TripRow] = (try? await SupabaseService.shared.fetch(
            from: "trips",
            query: ["network_id": "eq.\(networkId)", "trip_id": "eq.\(tripId)"],
            select: "route_id",
            limit: 1
        )) ?? []
        return rows.first?.routeId
    }

    private func fetchTripEndpoints(networkId: String, tripId: String) async -> TripEndpoints? {
        struct StopRow: Decodable {
            let stopSequence: Int
            let departureTime: String?
            let stops: StopEmbed?
            struct StopEmbed: Decodable { let stopName: String? }
        }
        let rows: [StopRow] = (try? await SupabaseService.shared.fetch(
            from: "stop_times",
            query: ["network_id": "eq.\(networkId)", "trip_id": "eq.\(tripId)"],
            select: "stop_sequence,departure_time,stops(stop_name)",
            order: "stop_sequence"
        )) ?? []
        guard !rows.isEmpty else { return nil }

        let first = rows.first!
        let last = rows.last!
        let rawTime = first.departureTime ?? ""
        let parts = rawTime.split(separator: ":").compactMap { Int($0) }
        let timeStr = parts.count >= 2
            ? String(format: "%02d:%02d", parts[0] % 24, parts[1])
            : nil

        return TripEndpoints(
            departureTime: timeStr,
            firstStopName: first.stops?.stopName,
            lastStopName: last.stops?.stopName
        )
    }

    private func fetchRouteShortName(networkId: String, routeId: String) async -> String? {
        struct RouteRow: Decodable { let routeShortName: String? }
        let rows: [RouteRow] = (try? await SupabaseService.shared.fetch(
            from: "routes",
            query: ["network_id": "eq.\(networkId)", "route_id": "eq.\(routeId)"],
            select: "route_short_name",
            limit: 1
        )) ?? []
        return rows.first?.routeShortName
    }

    private func fetchNetworkNames(ids: [String]) async -> [String: String] {
        struct NetworkRow: Decodable {
            let networkId: String
            let networkName: String
        }
        guard !ids.isEmpty else { return [:] }
        let csvIds = ids.joined(separator: ",")
        let rows: [NetworkRow] = (try? await SupabaseService.shared.fetch(
            from: "networks",
            query: ["network_id": "in.(\(csvIds))"],
            select: "network_id,network_name"
        )) ?? []
        return Dictionary(uniqueKeysWithValues: rows.map { ($0.networkId, $0.networkName) })
    }

    /// Retourne un dict [networkId: [routeId]] des lignes favorites de l'utilisateur.
    private func fetchAllFavoriteLinesByNetwork(userId: String) async -> [String: [String]] {
        struct FavLineRow: Decodable {
            let networkId: String
            let lineId: String
        }
        let rows: [FavLineRow] = (try? await SupabaseService.shared.fetch(
            from: "favorite_lines",
            query: ["user_id": "eq.\(userId)"],
            select: "network_id,line_id"
        )) ?? []
        var result: [String: [String]] = [:]
        for row in rows {
            result[row.networkId, default: []].append(row.lineId)
        }
        return result
    }

    // MARK: - Notification

    private func scheduleNotification(
        id: String,
        title: String,
        body: String,
        networkId: String,
        routeId: String
    ) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = [
            "type": "trip_cancellation",
            "network_id": networkId,
            "route_id": routeId
        ]
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                print("❌ Erreur notification : \(error.localizedDescription)")
            } else {
                print("🔔 Notification envoyée : \(title) — \(body)")
            }
        }
    }

    private func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            print("🔔 Notifications locales : \(granted ? "accordées" : "refusées")")
        }
    }

    private func markSeen(_ id: String) {
        seenIds.insert(id)
        persistSeen()
    }

    private func persistSeen() {
        UserDefaults.standard.set(Array(seenIds), forKey: seenKey)
    }
}
