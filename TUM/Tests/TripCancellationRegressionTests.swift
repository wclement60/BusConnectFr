// The actual cancellation action, payload, row model and errors are extracted by
// run_trip_cancellation_tests.py. No request, widget refresh or data mutation occurs.
import Foundation

// EXTRACTED_MODELS
// EXTRACTED_ERRORS

private final class WidgetCenter {
    static let shared = WidgetCenter()
    var reloadCount = 0
    func reloadAllTimelines() { reloadCount += 1 }
}

private final class SupabaseService {
    static let shared = SupabaseService()
    struct Read {
        let table: String
        let query: [String: String]
        let select: String
        let limit: Int
    }
    var insertError: Error?
    var fetchError: Error?
    var fetchJSON = "[]"
    var writes: [(table: String, values: [String: String])] = []
    var reads: [Read] = []

    func insert<T: Encodable>(into table: String, values: T) async throws {
        let data = try JSONEncoder().encode(values)
        let payload = try JSONDecoder().decode([String: String].self, from: data)
        writes.append((table, payload))
        if let insertError { throw insertError }
    }

    func fetch<T: Decodable>(from table: String, query: [String: String],
                             select: String, limit: Int) async throws -> [T] {
        reads.append(.init(table: table, query: query, select: select, limit: limit))
        if let fetchError { throw fetchError }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode([T].self, from: Data(fetchJSON.utf8))
    }
}

private enum TripAdminAPI {
    // EXTRACTED_CANCELLATION
}

private enum Checks { static var count = 0 }

private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    Checks.count += 1
    precondition(condition(), message)
}

@main struct TripCancellationRegressionTests {
    static let duplicate = SupabaseError.apiError(
        statusCode: 409, code: "23505",
        message: "duplicate key on cancelled_trips_network_id_trip_id_cancellation_date_key",
        details: "Existing cancellation"
    )

    static func reset(insertError: Error? = nil, fetchJSON: String = "[]", fetchError: Error? = nil) {
        let service = SupabaseService.shared
        service.insertError = insertError
        service.fetchError = fetchError
        service.fetchJSON = fetchJSON
        service.writes = []
        service.reads = []
        WidgetCenter.shared.reloadCount = 0
    }

    static func cancel(networkId: String = "OISE", tripId: String = "24142",
                       date: String = "2026-09-15") async -> Error? {
        do {
            try await TripAdminAPI.markTripCancelled(
                networkId: networkId, tripId: tripId, date: date, reason: "Absence conducteur"
            )
            return nil
        } catch { return error }
    }

    static func requireSameAPIError(_ actual: Error?, _ expected: SupabaseError, _ message: String) {
        guard let actual = actual as? SupabaseError,
              case .apiError(let status, let code, let raw, let details) = actual,
              case .apiError(let expectedStatus, let expectedCode, let expectedRaw, let expectedDetails) = expected else {
            preconditionFailure(message)
        }
        require(status == expectedStatus && code == expectedCode && raw == expectedRaw && details == expectedDetails,
                message)
    }

    static func main() async {
        let service = SupabaseService.shared

        reset()
        let firstError = await cancel()
        require(firstError == nil, "A new cancellation succeeds")
        require(service.writes.count == 1 && service.writes[0].table == "cancelled_trips",
                "A cancellation performs exactly one write to the intended table")
        require(service.writes[0].values == [
            "network_id": "OISE", "trip_id": "24142", "cancellation_date": "2026-09-15",
            "reason": "Absence conducteur",
        ], "The write preserves the selected network, trip, day and reason")
        require(service.reads.isEmpty, "A successful insertion needs no recovery read")
        require(WidgetCenter.shared.reloadCount == 1, "A successful cancellation refreshes widgets")

        // Confirm exact scoping even when another network or day reuses the same trip id.
        for (network, date) in [("OISE", "2026-09-15"), ("OTHER", "2026-09-15"), ("OISE", "2026-09-16")] {
            reset(insertError: duplicate, fetchJSON: #"[{"trip_id":"24142"}]"#)
            let result = await cancel(networkId: network, date: date)
            require(result == nil, "A confirmed existing cancellation is an idempotent success")
            require(service.writes.count == 1, "Duplicate recovery never rewrites the reason or resends the insertion")
            require(service.reads.count == 1, "Duplicate recovery reads the existing cancellation once")
            require(service.reads[0].table == "cancelled_trips", "Recovery only reads cancellations")
            require(service.reads[0].query == [
                "network_id": "eq.\(network)", "trip_id": "eq.24142", "cancellation_date": "eq.\(date)",
            ], "A cancellation for another network, trip or day cannot satisfy the recovery query")
            require(service.reads[0].select == "trip_id" && service.reads[0].limit == 1,
                    "Recovery asks only for the identity needed to confirm success")
            require(WidgetCenter.shared.reloadCount == 1, "Confirmed duplicates refresh the displayed widget status")
        }

        for json in ["[]", #"[{"trip_id":"different-trip"}]"#, #"[{"unexpected":"missing trip id"}]"#] {
            reset(insertError: duplicate, fetchJSON: json)
            let result = await cancel()
            requireSameAPIError(result, duplicate, "Absent, mismatched or unreadable records preserve the original duplicate error")
            require(service.reads.count == 1 && service.writes.count == 1, "Failed confirmation makes no further writes")
            require(WidgetCenter.shared.reloadCount == 0, "Unconfirmed cancellations do not report success through widgets")
        }

        reset(insertError: duplicate, fetchError: URLError(.timedOut))
        let readFailure = await cancel()
        requireSameAPIError(readFailure, duplicate, "Recovery read failures retain the original server rejection")
        require(WidgetCenter.shared.reloadCount == 0, "An unreadable status is not claimed as successful")

        for failure in [
            SupabaseError.apiError(statusCode: 409, code: "23503", message: "foreign key on network_id", details: "Missing trip"),
            SupabaseError.apiError(statusCode: 403, code: "42501", message: "permission denied", details: nil),
            SupabaseError.apiError(statusCode: 409, code: nil, message: "Unknown conflict", details: nil),
            SupabaseError.apiError(statusCode: 503, code: "SERVER_ERROR", message: "server unavailable", details: nil),
        ] {
            reset(insertError: failure, fetchJSON: #"[{"trip_id":"24142"}]"#)
            let result = await cancel()
            requireSameAPIError(result, failure, "Only SQLSTATE 23505 permits duplicate recovery")
            require(service.reads.isEmpty && service.writes.count == 1, "Other server failures are not hidden by a status lookup")
            require(WidgetCenter.shared.reloadCount == 0, "Rejected writes do not refresh widgets as a success")
        }

        reset(insertError: URLError(.notConnectedToInternet), fetchJSON: #"[{"trip_id":"24142"}]"#)
        let transportError = await cancel()
        require((transportError as? URLError)?.code == .notConnectedToInternet, "A real transport failure remains unchanged")
        require(service.reads.isEmpty && service.writes.count == 1, "Transport failures do not silently become duplicate recoveries")
        require(WidgetCenter.shared.reloadCount == 0, "A transport failure does not report success")

        print("TripCancellationRegressionTests: \(Checks.count) checks passed")
    }
}
