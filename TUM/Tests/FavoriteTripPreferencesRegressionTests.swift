// run_favorite_trip_preferences_tests.py extracts the actual model and persistence.
import Foundation

struct Color {
    static let blue = Color()
    static let white = Color()
    init() {}
    init?(hex: String) {}
    func darken(by value: Double) -> Color { self }
    var readableTextColor: Color { self }
}

// EXTRACTED_MODELS
// EXTRACTED_ERRORS

private enum Config { static let supabaseAnonKey = "test-anon-key" }
// EXTRACTED_DECODER

private final class SupabaseService {
    private let baseURL = "https://example.invalid/rest/v1"
    var responses: [(Int, String)] = []
    var requests: [URLRequest] = []
    var transportError: Error?

    private func performRequest(_ request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        if let transportError { throw transportError }
        precondition(!responses.isEmpty, "Unexpected extra request")
        let (status, text) = responses.removeFirst()
        let response = HTTPURLResponse(url: request.url!, statusCode: status,
                                       httpVersion: nil, headerFields: nil)!
        return (Data(text.utf8), response)
    }

    // EXTRACTED_SERVICE
}

private enum Checks { static var count = 0 }
private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    Checks.count += 1
    precondition(condition(), message)
}
private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
private func responseData(_ value: String) -> Data { Data(value.utf8) }
private func object(_ data: Data) throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: data) as! [String: Any]
}
private let legacyRow = #"{"network_id":"network&test","trip_id":"trip#1","route_id":"route","departure_stop_id":"stop+a","arrival_stop_id":"stop&b"}"#
private let legacyModel = String(legacyRow.dropLast()) + #", "departure_stop_name": "Départ", "arrival_stop_name": "Arrivée"}"#
private func favorite() throws -> FavoriteTrip {
    try JSONDecoder.supabase.decode(FavoriteTrip.self, from: responseData(legacyModel))
}
private func save(_ service: SupabaseService, preferences: FavoriteTripAlertPreferences?, existing: FavoriteTrip? = nil) async throws {
    try await service.addFavoriteTrip(
        userId: "user", networkId: "network&test", tripId: "trip#1", routeId: "route",
        routeShortName: "A", routeColor: nil, routeTextColor: nil, tripHeadsign: "Terminus",
        departureStopId: "new+a", departureStopName: "Départ", arrivalStopId: "new&b",
        arrivalStopName: "Arrivée", directionId: 1, citywayVjourneyId: 123,
        scheduledDepartureTime: "25:15:00", scheduledArrivalTime: "25:30:00",
        alertPreferences: preferences, replacing: existing
    )
}

@main
struct FavoriteTripPreferencesRegressionTests {
    static func main() async throws {
        let selected = FavoriteTripAlertPreferences(
            weekdays: [5, 1, 1, 0, 8], approaching: false, liveStarted: true,
            delay: false, cancellation: true, leadMinutes: 10, stopsBefore: 4
        )
        require(selected.weekdays == [1, 5], "Days are valid, distinct and ordered")
        let encoded = try JSONEncoder().encode(selected)
        let json = try object(encoded)
        require(json["live_started"] as? Bool == true && json["liveStarted"] == nil,
                "Write the backend snake_case contract")
        require(json["lead_minutes"] as? Int == 10 && json["stops_before"] as? Int == 4,
                "Persist exact lead and stop choices")
        let direct = try JSONDecoder().decode(FavoriteTripAlertPreferences.self, from: encoded)
        let supabase = try JSONDecoder.supabase.decode(FavoriteTripAlertPreferences.self, from: encoded)
        require(direct == selected && supabase == selected, "Round-trip both decoding strategies")
        let partial = try JSONDecoder().decode(FavoriteTripAlertPreferences.self, from: responseData("{}"))
        require(!partial.liveStarted, "Sparse persisted preferences follow the server's opt-in default for GPS-start alerts")
        let sanitized = FavoriteTripAlertPreferences(leadMinutes: 99, stopsBefore: -1)
        require(sanitized.leadMinutes == 30 && sanitized.stopsBefore == 1, "Thresholds remain within backend bounds")
        require(selected.runsOnSelectedWeekday(date("2026-09-27T22:15:00Z")),
                "Sunday UTC after midnight Paris belongs to selected Monday")
        require(!selected.runsOnSelectedWeekday(date("2026-09-27T21:15:00Z")),
                "Sunday Paris remains unselected")
        require(!FavoriteTripAlertPreferences(weekdays: []).runsOnSelectedWeekday(Date()),
                "An empty calendar suspends display and alerts")
        let old = try favorite()
        require(old.alertPreferences == nil && old.effectiveAlertPreferences.weekdays == Array(1...7),
                "Old saved trips keep their daily schedule")
        require(!old.effectiveAlertPreferences.liveStarted && FavoriteTripAlertPreferences().liveStarted,
                "New GPS-start alerts are not silently activated on old trips")
        let nullRow = legacyModel.dropLast() + #", "alert_preferences": null}"#
        let oldNull = try JSONDecoder.supabase.decode(FavoriteTrip.self, from: responseData(String(nullRow)))
        require(oldNull.alertPreferences == nil, "NULL is a legacy favorite")

        let withoutConnectPlus = selected.availableAlerts(hasConnectPlus: false)
        require(!withoutConnectPlus.approaching && !withoutConnectPlus.liveStarted,
                "Both CONNECT+ alerts are off without access, including an existing saved selection")
        require(withoutConnectPlus.weekdays == selected.weekdays && withoutConnectPlus.delay == selected.delay
                && withoutConnectPlus.cancellation == selected.cancellation
                && withoutConnectPlus.leadMinutes == selected.leadMinutes && withoutConnectPlus.stopsBefore == selected.stopsBefore,
                "Gating keeps the calendar, free alerts and thresholds unchanged")
        require(selected.liveStarted && selected.availableAlerts(hasConnectPlus: true) == selected,
                "Reading a locked selection does not mutate the saved favorite or a subscriber's choices")
        let freeDefaults = FavoriteTripAlertPreferences().availableAlerts(hasConnectPlus: false)
        require(!freeDefaults.approaching && !freeDefaults.liveStarted && freeDefaults.delay && freeDefaults.cancellation,
                "New favorites default both paid alerts off while retaining available alerts")
        let premiumOnly = FavoriteTripAlertPreferences(delay: false, cancellation: false)
        require(!premiumOnly.availableAlerts(hasConnectPlus: false).hasEnabledAlerts
                && premiumOnly.availableAlerts(hasConnectPlus: true).hasEnabledAlerts,
                "The master switch counts effective alerts after access expires")
        let freePayload = try object(JSONEncoder().encode(freeDefaults))
        require(freePayload["approaching"] as? Bool == false && freePayload["live_started"] as? Bool == false,
                "Saving the displayed free selection persists OFF for both paid alerts")

        for timestamp in ["2026-09-25T12:14:53.123456+00:00", "2026-09-25T12:14:53.123Z",
                          "2026-09-25T12:14:53Z", "2026-09-25T14:14:53.123456+02:00"] {
            let service = SupabaseService()
            var row = try object(responseData(legacyRow))
            row["created_at"] = timestamp
            row["alert_preferences"] = [
                "weekdays": [1, 2, 3, 4, 5], "approaching": true, "live_started": false,
                "delay": true, "cancellation": true, "lead_minutes": 5, "stops_before": 3,
            ] as [String: Any]
            service.responses = [(200, String(data: try JSONSerialization.data(withJSONObject: [row]), encoding: .utf8)!)]
            let trips = try await service.fetchFavoriteTrips(userId: "user")
            require(trips.count == 1 && trips[0].createdAt != nil, "Actual PostgREST timestamps decode: \(timestamp)")
            require(trips[0].effectiveAlertPreferences.runsOnSelectedWeekday(date("2026-09-25T12:00:00Z")),
                    "Persisted Monday–Friday preferences include Friday 25 September")
            require(!trips[0].effectiveAlertPreferences.liveStarted && service.requests.count == 1,
                    "Nested snake_case choices survive the real decoder without retries")
        }
        do {
            let service = SupabaseService()
            let row = String(legacyRow.dropLast()) + #", "created_at": null, "alert_preferences": null}"#
            service.responses = [(200, "[" + row + "]")]
            let trips = try await service.fetchFavoriteTrips(userId: "user")
            require(trips.count == 1 && trips[0].createdAt == nil && trips[0].alertPreferences == nil,
                    "NULL optional metadata never discards an old favorite")
        }
        for cancellation in [CancellationError() as Error, URLError(.cancelled)] {
            let service = SupabaseService()
            service.transportError = cancellation
            do {
                _ = try await service.fetchFavoriteTrips(userId: "user")
                preconditionFailure("A cancelled fetch must propagate cancellation")
            } catch {
                require(error is CancellationError || (error as? URLError)?.code == .cancelled,
                        "Cancellation remains distinguishable from a fetch failure by the caller")
            }
            require(service.requests.count == 1, "Cancellation never triggers schema fallback or a second request")
        }
        do {
            let service = SupabaseService()
            let row = String(legacyRow.dropLast()) + #", "created_at": "not-a-timestamp"}"#
            service.responses = [(200, "[" + row + "]")]
            do {
                _ = try await service.fetchFavoriteTrips(userId: "user")
                preconditionFailure("Malformed server metadata must not be silently hidden")
            } catch is DecodingError {}
            require(service.requests.count == 1, "A real decoding failure is not treated as a missing column")
        }

        do {
            let service = SupabaseService()
            service.responses = [(400, #"{"code":"42703","message":"column favorite_trips.alert_preferences does not exist"}"#),
                                 (200, "[" + legacyRow + "]")]
            let trips = try await service.fetchFavoriteTrips(userId: "user")
            require(trips.count == 1 && trips[0].departureStopName == "stop+a", "Preserve old rows and name fallback")
            require(service.requests.count == 2, "Missing column triggers one compatibility retry")
            let secondSelect = URLComponents(url: service.requests[1].url!, resolvingAgainstBaseURL: false)!
                .queryItems!.first { $0.name == "select" }!.value!
            require(!secondSelect.contains("alert_preferences") && secondSelect.contains("cityway_vjourney_id"),
                    "Remove only the genuinely unavailable column")
        }
        do {
            let service = SupabaseService()
            service.transportError = URLError(.notConnectedToInternet)
            do { _ = try await service.fetchFavoriteTrips(userId: "user"); preconditionFailure("Should fail") }
            catch is URLError {}
            require(service.requests.count == 1, "Offline reads never masquerade as a legacy schema")
        }
        do {
            let service = SupabaseService()
            service.responses = [(200, #"[{"trip_id":"trip#1"}]"#)]
            try await save(service, preferences: selected, existing: old)
            let request = service.requests[0]
            require(request.httpMethod == "PATCH" && service.requests.count == 1, "Editing is one atomic PATCH")
            let query = Dictionary(uniqueKeysWithValues: URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
                .queryItems!.map { ($0.name, $0.value!) })
            require(query["user_id"] == "eq.user" && query["network_id"] == "eq.network&test"
                    && query["trip_id"] == "eq.trip#1" && query["departure_stop_id"] == "eq.stop+a"
                    && query["arrival_stop_id"] == "eq.stop&b", "Scope to exact original identity with escaped IDs")
            let body = try object(request.httpBody!)
            require(body["departure_stop_id"] as? String == "new+a", "PATCH updates the selected segment")
            require((body["alert_preferences"] as? [String: Any])?["weekdays"] as? [Int] == [1, 5],
                    "PATCH persists chosen days with the segment")
        }
        do {
            let service = SupabaseService()
            service.responses = [(400, #"{"code":"PGRST204","message":"Could not find the 'alert_preferences' column of 'favorite_trips' in the schema cache"}"#)]
            do { try await save(service, preferences: selected, existing: old); preconditionFailure("Should fail") }
            catch FavoriteTripSaveError.alertPreferencesUnavailable {}
            require(service.requests.count == 1 && service.requests[0].httpMethod == "PATCH",
                    "Migration failure never deletes the old favorite or drops requested settings")
        }
        do {
            let service = SupabaseService()
            service.responses = [(403, #"{"code":"42501","message":"permission denied for favorite_trips"}"#)]
            do { try await save(service, preferences: selected); preconditionFailure("Should fail") }
            catch let error as SupabaseError { require(error.httpStatusCode == 403, "RLS errors remain visible") }
            require(service.requests.count == 1, "Permission failures are never retried with downgraded preferences")
        }
        do {
            let service = SupabaseService()
            service.responses = [(400, #"{"code":"PGRST204","message":"Could not find the 'cityway_vjourney_id' column of 'favorite_trips' in the schema cache"}"#),
                                 (201, "")]
            try await save(service, preferences: selected)
            let body = try object(service.requests[1].httpBody!)
            require(body["cityway_vjourney_id"] == nil, "Old Cityway schema remains supported")
            require((body["alert_preferences"] as? [String: Any])?["weekdays"] as? [Int] == [1, 5],
                    "Cityway compatibility does not erase the calendar")
            require(body["scheduled_departure_time"] as? String == "25:15:00",
                    "Other supported context is preserved")
        }
        do {
            let service = SupabaseService()
            service.responses = [(200, "[]")]
            do {
                try await service.updateFavoriteTripAlertPreferences(userId: "user", trip: old, preferences: selected)
                preconditionFailure("Should fail")
            } catch FavoriteTripSaveError.favoriteNoLongerExists {}
            require(service.requests.count == 1, "A vanished favorite cannot report a successful settings save")
        }
        do {
            let service = SupabaseService()
            service.responses = [(200, #"[{"trip_id":"trip#1"}]"#)]
            var configured = old
            configured.alertPreferences = selected
            try await save(service, preferences: nil, existing: configured)
            let body = try object(service.requests[0].httpBody!)
            require((body["alert_preferences"] as? [String: Any])?["weekdays"] as? [Int] == [1, 5],
                    "Older callers changing stops preserve saved preferences")
        }
        print("FavoriteTripPreferencesRegressionTests: \(Checks.count) checks passed")
    }
}
