import Foundation

struct Color {
    static let blue = Color()
    static let white = Color()
    init() {}
    init?(hex: String) {}
    func darken(by value: Double) -> Color { self }
    var readableTextColor: Color { self }
}
struct StopTimeEntry {}

// EXTRACTED_MODELS
// EXTRACTED_DETAILS

@MainActor
final class SupabaseService {
    static let shared = SupabaseService()
    var rows: [String: FavoriteTrip] = [:]
    var requests: [[String]] = []
    var failureForTrip: String?

    func fetchFavoriteTripForTrip(userId: String, networkId: String, tripId: String) async throws -> FavoriteTrip? {
        requests.append([userId, networkId, tripId])
        if failureForTrip == tripId { throw URLError(.notConnectedToInternet) }
        return rows[tripId]
    }
    func reset() { rows = [:]; requests = []; failureForTrip = nil }
}

// PRODUCTION_PERSISTENCE

@MainActor private enum Checks { static var count = 0 }
@MainActor private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    Checks.count += 1
    precondition(condition(), message)
}
private func favorite(_ changes: [String: Any] = [:]) throws -> FavoriteTrip {
    var row: [String: Any] = [
        "network_id": "N", "trip_id": "canonical", "route_id": "R", "route_short_name": "7",
        "route_color": "112233", "route_text_color": "ffffff", "trip_headsign": "Gare",
        "departure_stop_id": "board", "departure_stop_name": "Départ",
        "arrival_stop_id": "end", "arrival_stop_name": "Arrivée", "direction_id": 1,
        "cityway_vjourney_id": 123, "scheduled_departure_time": "25:05:00",
        "scheduled_arrival_time": "25:45:00", "created_at": 100,
    ]
    row.merge(changes) { _, value in value }
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode(FavoriteTrip.self, from: JSONSerialization.data(withJSONObject: row))
}
@MainActor private func conflict(_ original: FavoriteTrip?, _ latest: FavoriteTrip?, _ desired: FavoriteTrip) {
    do {
        _ = try FavoriteTripCreationPersistence.decision(original: original, latest: latest, desired: desired)
        preconditionFailure("Expected changedElsewhere")
    } catch FavoriteTripCreationPersistence.Error.changedElsewhere {
        require(true, "A changed or deleted favorite is not overwritten")
    } catch { preconditionFailure("Unexpected \(error)") }
}

@main
struct FavoriteTripCreationPersistenceRegressionTests {
    @MainActor static func main() async throws {
        let original = try favorite()
        let desired = try favorite(["departure_stop_id": "new-board", "scheduled_departure_time": "25:15:00"])
        let details = FavoriteTripCreationDetails(tripId: "canonical", directionId: 1, citywayVjourneyId: 123, stopTimes: [])
        let service = SupabaseService.shared

        if case .insert = try FavoriteTripCreationPersistence.decision(original: nil, latest: nil, desired: desired) {
            require(true, "A new favorite is inserted only when still absent")
        } else { preconditionFailure("Expected insert") }
        if case .replace(let value) = try FavoriteTripCreationPersistence.decision(original: original, latest: original, desired: desired) {
            require(value == original, "Replace keeps the exact original identity for atomic PATCH")
        } else { preconditionFailure("Expected replace") }
        for baseline in [nil, original] as [FavoriteTrip?] {
            if case .alreadySaved = try FavoriteTripCreationPersistence.decision(original: baseline, latest: desired, desired: desired) {
                require(true, "A lost INSERT or PATCH response is recognized on retry")
            } else { preconditionFailure("Expected alreadySaved") }
        }
        let dated = try favorite(["created_at": 999])
        if case .alreadySaved = try FavoriteTripCreationPersistence.decision(original: nil, latest: dated, desired: original) {
            require(true, "Creation timestamp does not change the intended settings")
        } else { preconditionFailure("Expected alreadySaved") }
        var explicitLegacy = original
        explicitLegacy.alertPreferences = .legacyDefaults
        if case .alreadySaved = try FavoriteTripCreationPersistence.decision(original: nil, latest: original, desired: explicitLegacy) {
            require(true, "NULL and explicit legacy preferences have the same effective state")
        } else { preconditionFailure("Expected alreadySaved") }
        var normalizedDays = explicitLegacy
        normalizedDays.alertPreferences?.weekdays = [7, 6, 5, 4, 3, 2, 1, 1]
        if case .alreadySaved = try FavoriteTripCreationPersistence.decision(original: nil, latest: normalizedDays, desired: explicitLegacy) {
            require(true, "Weekday order and duplicate entries do not invent a conflict")
        } else { preconditionFailure("Expected alreadySaved") }
        var newDefaults = original
        newDefaults.alertPreferences = FavoriteTripAlertPreferences()
        conflict(nil, original, newDefaults)
        conflict(nil, original, desired)
        conflict(original, nil, desired)
        conflict(original, try favorite(["arrival_stop_id": "other-end"]), desired)
        conflict(original, original, try favorite(["trip_id": "other-course"]))
        conflict(original, original, try favorite(["network_id": "other-network"]))
        var paused = original
        paused.alertPreferences = FavoriteTripAlertPreferences(weekdays: [])
        conflict(original, paused, desired)
        var changedAlerts = original
        changedAlerts.alertPreferences = FavoriteTripAlertPreferences(approaching: false, liveStarted: false)
        conflict(original, changedAlerts, desired)
        for field in ["route_id", "route_short_name", "route_color", "route_text_color", "trip_headsign",
                      "departure_stop_name", "arrival_stop_name", "scheduled_departure_time", "scheduled_arrival_time"] {
            conflict(original, try favorite([field: "changed"]), desired)
        }
        conflict(original, try favorite(["direction_id": 0]), desired)
        conflict(original, try favorite(["cityway_vjourney_id": 999]), desired)

        service.reset()
        let none = try await FavoriteTripCreationPersistence.findExisting(userId: "U", networkId: "N", routeId: "R", details: details)
        require(none == nil && service.requests == [["U", "N", "canonical"], ["U", "N", "123"]],
                "Lookup is scoped to the captured account/network and checks canonical before exact alias")
        service.reset()
        service.rows = ["canonical": original]
        let canonical = try await FavoriteTripCreationPersistence.findExisting(userId: "U", networkId: "N", routeId: "R", details: details)
        require(canonical == original && service.requests.count == 2, "Canonical favorite still checks for an ambiguous historical alias")
        service.reset()
        let historical = try favorite(["trip_id": "123"])
        service.rows = ["123": historical]
        let found = try await FavoriteTripCreationPersistence.findExisting(userId: "U", networkId: "N", routeId: "R", details: details)
        require(found == historical && found?.tripId == "123", "A historical alias preserves its original ID for atomic replacement")
        if case .replace(let value) = try FavoriteTripCreationPersistence.decision(
            original: historical, latest: historical,
            desired: try favorite(["trip_id": "123", "departure_stop_id": "new-board"])
        ) { require(value.tripId == "123", "The policy never migrates a historical ID implicitly") }
        else { preconditionFailure("Expected alias replace") }

        for extra in [["canonical": original, "123": historical],
                      ["canonical": try favorite(["route_id": NSNull()])],
                      ["123": try favorite(["trip_id": "123", "route_id": "other-route"])],
                      ["canonical": try favorite(["network_id": "other-network"])],
                      ["canonical": try favorite(["trip_id": "unexpected"])]] {
            service.reset()
            service.rows = extra
            do {
                _ = try await FavoriteTripCreationPersistence.findExisting(userId: "U", networkId: "N", routeId: "R", details: details)
                preconditionFailure("Expected ambiguousExisting")
            } catch FavoriteTripCreationPersistence.Error.ambiguousExisting {
                require(true, "Unknown or conflicting identities cannot become an arbitrary replacement or new insert")
            }
        }
        for identifier in ["canonical", "123"] {
            service.reset()
            service.rows = ["canonical": original]
            service.failureForTrip = identifier
            do {
                _ = try await FavoriteTripCreationPersistence.findExisting(userId: "U", networkId: "N", routeId: "R", details: details)
                preconditionFailure("Expected transport failure")
            } catch is URLError {
                require(service.requests.count == (identifier == "canonical" ? 1 : 2),
                        "Failed lookups never turn into absence or skip alias safety")
            }
        }
        for value in [FavoriteTripCreationDetails(tripId: "canonical", directionId: 1, citywayVjourneyId: nil, stopTimes: []),
                      FavoriteTripCreationDetails(tripId: "123", directionId: 1, citywayVjourneyId: 123, stopTimes: [])] {
            service.reset()
            _ = try await FavoriteTripCreationPersistence.findExisting(userId: "U", networkId: "N", routeId: "R", details: value)
            require(service.requests.count == 1, "No redundant request when no distinct alias exists")
        }
        print("Favorite trip creation persistence: \(Checks.count) checks passed")
    }
}
