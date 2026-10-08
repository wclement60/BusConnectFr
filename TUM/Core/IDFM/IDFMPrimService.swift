import Foundation

enum IDFMPrimError: LocalizedError {
    case invalidIdentity, unavailable(Int), invalidResponse, expired

    var errorDescription: String? {
        switch self {
        case .invalidIdentity: return "Le temps réel n’est pas disponible pour cet arrêt."
        case .unavailable: return "Les prochains passages sont momentanément indisponibles."
        case .invalidResponse: return "Les prévisions reçues ne peuvent pas être utilisées."
        case .expired: return "Les prévisions reçues ne sont plus à jour."
        }
    }
}

enum IDFMPrimIdentity {
    static func lineRef(routeId: String) -> String? {
        guard routeId.hasPrefix("IDFM:") else { return nil }
        let code = String(routeId.dropFirst(5))
        guard code.first == "C", digits(String(code.dropFirst())) else { return nil }
        return "STIF:Line::\(code):"
    }

    static func routeId(lineRef: String) -> String? {
        let prefix = "STIF:Line::"
        guard lineRef.hasPrefix(prefix), lineRef.hasSuffix(":") else { return nil }
        let code = String(lineRef.dropFirst(prefix.count).dropLast())
        let route = "IDFM:\(code)"
        return Self.lineRef(routeId: route) == lineRef ? route : nil
    }

    static func quayRef(citywayStopCode: String?) -> String? {
        guard let code = citywayStopCode, code.hasPrefix("IDFM:") else { return nil }
        let id = String(code.dropFirst(5))
        return digits(id) ? "STIF:StopPoint:Q:\(id):" : nil
    }

    /// Cityway publishes RER stops as official monomodal stop places, while
    /// metro/bus stops normally carry official quay codes. Neither is LogicalId.
    static func stopRef(citywayStopCode: String?) -> String? {
        if let quay = quayRef(citywayStopCode: citywayStopCode) { return quay }
        let prefix = "IDFM:monomodalStopPlace:"
        guard let code = citywayStopCode, code.hasPrefix(prefix) else { return nil }
        let id = String(code.dropFirst(prefix.count))
        return digits(id) ? "STIF:StopArea:SP:\(id):" : nil
    }

    static func isStopRef(_ ref: String) -> Bool {
        for prefix in ["STIF:StopPoint:Q:", "STIF:StopArea:SP:"] where ref.hasPrefix(prefix) && ref.hasSuffix(":") {
            return digits(String(ref.dropFirst(prefix.count).dropLast()))
        }
        return false
    }

    private static func digits(_ value: String) -> Bool {
        !value.isEmpty && value.allSatisfy { $0.isASCII && $0.isNumber }
    }
}

enum IDFMPrimDisplay {
    /// The badge compares the two displayed minute values. Keep the complete
    /// dates so a passage after midnight retains the correct day and sign.
    static func delayMinutes(scheduled: Date, expected: Date) -> Int {
        Int(floor(expected.timeIntervalSince1970 / 60)
            - floor(scheduled.timeIntervalSince1970 / 60))
    }
}

enum IDFMRealtimeSource: String, Sendable { case prim, transit, idfmGTFS }

struct IDFMPrimCall: Identifiable, Hashable, Sendable {
    let id: String
    let journeyRef: String
    let lineRef: String
    let stopRef: String
    let stopName: String
    let destination: String
    var destinationRef: String? = nil
    var directionRef: String? = nil
    var sourceRecordedAt: Date? = nil
    var aimedArrival: Date? = nil
    var aimedDeparture: Date? = nil
    var expectedArrival: Date? = nil
    var expectedDeparture: Date? = nil
    var actualArrival: Date? = nil
    var actualDeparture: Date? = nil
    var monitored: Bool? = nil
    var arrivalStatus: String? = nil
    var departureStatus: String? = nil
    var isCancelled: Bool? = nil
    var vehicleAtStop: Bool? = nil
    var order: Int? = nil
    var monitoringRef: String? = nil
    var aimedQuayRef: String? = nil
    var expectedQuayRef: String? = nil
    var arrivalPlatform: String? = nil
    var departurePlatform: String? = nil
    var source: IDFMRealtimeSource = .prim
    /// These dates retain the original response's validity when providers are
    /// merged. Collection time is never the vehicle's observation timestamp.
    var collectionFetchedAt: Date? = nil
    var collectionExpiresAt: Date? = nil
    /// Aggregate publication time and the trip's declared operating day.
    /// Neither field is a GPS or vehicle observation timestamp.
    var feedTimestamp: Date? = nil
    var serviceDay: String? = nil
    /// One explicit preceding event may anchor an active aggregate course.
    /// This is a published event time, never a position observation.
    var isPriorAnchor: Bool = false

    var hasRealtimeInformation: Bool {
        monitored != false && (expectedArrival != nil || expectedDeparture != nil
            || isCancelled == true || vehicleAtStop == true)
    }

    /// Only for selecting the newest copy within its provider. Collection
    /// timestamps must never be presented as a vehicle observation date.
    var realtimeFreshnessDate: Date? {
        source == .prim ? sourceRecordedAt : collectionFetchedAt
    }

    var realtimeValidUntil: Date? {
        switch source {
        case .prim:
            guard let recorded = sourceRecordedAt else { return nil }
            return [recorded.addingTimeInterval(120), collectionExpiresAt,
                    collectionFetchedAt?.addingTimeInterval(120)].compactMap { $0 }.min()
        case .transit:
            guard let fetched = collectionFetchedAt, let expires = collectionExpiresAt else { return nil }
            return min(expires, fetched.addingTimeInterval(60))
        case .idfmGTFS:
            guard let fetched = collectionFetchedAt, let expires = collectionExpiresAt,
                  let feed = feedTimestamp else { return nil }
            return min(expires, fetched.addingTimeInterval(60), feed.addingTimeInterval(120))
        }
    }

    func isFreshRealtime(at now: Date) -> Bool {
        guard hasRealtimeInformation else { return false }
        switch source {
        case .prim:
            guard let recorded = sourceRecordedAt, recorded <= now else { return false }
            if let fetched = collectionFetchedAt {
                guard fetched.timeIntervalSince(now) <= 1,
                      now.timeIntervalSince(fetched) <= 120 else { return false }
            }
            if let expires = collectionExpiresAt {
                guard expires > now,
                      collectionFetchedAt.map({ expires >= $0 }) ?? true else { return false }
            }
            return now.timeIntervalSince(recorded) <= 120
        case .transit:
            guard monitored == true,
                  let fetched = collectionFetchedAt, let expires = collectionExpiresAt,
                  fetched.timeIntervalSince(now) <= 1, now.timeIntervalSince(fetched) <= 60,
                  expires > now, expires > fetched, expires.timeIntervalSince(fetched) <= 60,
                  let expected = expectedDeparture ?? expectedArrival else { return false }
            let offset = expected.timeIntervalSince(now)
            return offset.isFinite && offset >= -120 && offset <= 7200
        case .idfmGTFS:
            guard monitored == true, serviceDay != nil,
                  let fetched = collectionFetchedAt, let expires = collectionExpiresAt,
                  let feed = feedTimestamp, feed <= now, now.timeIntervalSince(feed) <= 120,
                  fetched.timeIntervalSince(now) <= 1, now.timeIntervalSince(fetched) <= 60,
                  expires > now, expires > fetched, expires.timeIntervalSince(fetched) <= 60,
                  expires <= feed.addingTimeInterval(120),
                  let expected = expectedDeparture ?? expectedArrival else { return false }
            let offset = expected.timeIntervalSince(now)
            return offset.isFinite && (isPriorAnchor
                ? offset >= -7200 && offset <= 0
                : offset >= -120 && offset <= 7200)
        }
    }

    /// A changed platform remains explicit. Prefer the published planned platform
    /// when comparing against a theoretical course, never a nearby stop name.
    var matchingStopRefs: Set<String> {
        var refs: Set<String> = [stopRef]
        if let quay = aimedQuayRef ?? expectedQuayRef { refs.insert(quay) }
        return refs
    }
}

struct IDFMPrimSnapshot: Sendable {
    /// An explicit GTFS-RT SKIPPED status has no required prediction time. Keep
    /// it apart from calls so it cannot invent a forecast or vehicle position.
    struct GTFSSkippedStop: Hashable, Sendable {
        let id: String
        let journeyRef: String
        let lineRef: String
        let stopRef: String
        let serviceDay: String
        let order: Int
        let fetchedAt: Date
        let feedTimestamp: Date
        let expiresAt: Date

        func isFresh(at now: Date) -> Bool {
            fetchedAt.timeIntervalSince(now) <= 1 && now.timeIntervalSince(fetchedAt) <= 60
                && feedTimestamp <= now && now.timeIntervalSince(feedTimestamp) <= 120
                && expiresAt > now && expiresAt > fetchedAt && expiresAt.timeIntervalSince(fetchedAt) <= 60
                && expiresAt <= feedTimestamp.addingTimeInterval(120)
        }
    }
    struct OfficialJourneyIdentity: Hashable, Sendable {
        let routeId: String
        let tripId: Int
        let direction: Int
        let serviceDay: String
        let journeyRef: String

        static func serviceDay(for date: Date) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "Europe/Paris")!
            formatter.dateFormat = "yyyy-MM-dd"
            return formatter.string(from: date)
        }
    }

    let calls: [IDFMPrimCall]
    let fetchedAt: Date
    let expiresAt: Date
    var gtfsSkippedStops: [GTFSSkippedStop] = []
    var requestedStopRef: String? = nil
    var resolvedStopRefs: Set<String> = []
    var officialJourneyIdentities: Set<OfficialJourneyIdentity> = []
    /// Explicit past producer events for course layout only. They never enter
    /// freshCalls, matching, delay badges or vehicle-position calculations.
    var gtfsHistory: [IDFMPrimCall] = []

    func isFresh(at now: Date = Date()) -> Bool {
        // Proxy and device clocks can differ by a fraction of a second. This
        // allowance only concerns collection time: source dates and expiry
        // remain strict, and no timestamp is advanced or rewritten.
        fetchedAt.timeIntervalSince(now) <= 1 && expiresAt > now && expiresAt >= fetchedAt
            && now.timeIntervalSince(fetchedAt) <= 120
    }

    func freshCalls(at now: Date = Date()) -> [IDFMPrimCall] {
        guard isFresh(at: now) else { return [] }
        return calls.filter { $0.isFreshRealtime(at: now) }
    }
}

/// PRIM credentials stay on the Bus Connect proxy. This client only reads
/// public prediction snapshots; there is no Supabase transport or account write.
actor IDFMPrimService {
    static let shared = IDFMPrimService()
    typealias Loader = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    typealias StopResolver = @Sendable (String) async -> IDFMStopMetadata?

    private let endpoint: URL
    private let loader: Loader
    private let stopResolver: StopResolver
    private let now: @Sendable () -> Date
    private var cache: [String: IDFMPrimSnapshot] = [:]
    private var inFlight: [String: Task<IDFMPrimSnapshot, Error>] = [:]

    init(endpoint: URL = URL(string: "https://bus-connect-idfm-api.vercel.app/api/idfm/realtime")!,
         now: @escaping @Sendable () -> Date = { Date() },
         stopResolver: @escaping StopResolver = { await IDFMTransportService.shared.primStopMetadata(id: $0) },
         loader: @escaping Loader = { request in
             let (data, response) = try await URLSession.shared.data(for: request)
             guard let http = response as? HTTPURLResponse else { throw IDFMPrimError.invalidResponse }
             return (data, http)
         }) {
        self.endpoint = endpoint
        self.loader = loader
        self.stopResolver = stopResolver
        self.now = now
    }

    func stopSnapshot(citywayStopId: String, routeId: String? = nil) async throws -> IDFMPrimSnapshot {
        guard !citywayStopId.isEmpty, citywayStopId.allSatisfy({ $0.isASCII && $0.isNumber }),
              let id = Int(citywayStopId), id > 0,
              let metadata = await stopResolver(citywayStopId), metadata.stopId == String(id) else {
            throw IDFMPrimError.invalidIdentity
        }
        // SNCF next departures use the officially published stop area, not
        // Cityway.logicalId or an invented conversion of the physical integer.
        let stopRef = metadata.transportMode == 4 ? metadata.primStopAreaRef : (metadata.primQuayRef ?? metadata.primStopAreaRef)
        guard let stopRef, IDFMPrimIdentity.isStopRef(stopRef) else { throw IDFMPrimError.invalidIdentity }
        var lineRef: String?
        if let routeId {
            guard let resolved = IDFMPrimIdentity.lineRef(routeId: routeId) else { throw IDFMPrimError.invalidIdentity }
            lineRef = resolved
        }
        var query = [URLQueryItem(name: "mode", value: "stop"), URLQueryItem(name: "stopRef", value: stopRef)]
        if let lineRef { query.append(URLQueryItem(name: "lineRef", value: lineRef)) }
        let response = try await fetch(query: query)
        let knownRefs = Set([stopRef, metadata.primQuayRef].compactMap { $0 })
        let calls = response.calls.filter { call in
            guard lineRef == nil || call.lineRef == lineRef else { return false }
            if knownRefs.contains(call.stopRef) { return true }
            // A station-level delivery can legitimately describe several quays.
            // Its explicit MonitoringRef proves that they belong to this query.
            return stopRef.hasPrefix("STIF:StopArea:SP:") && call.monitoringRef == stopRef
        }
        return IDFMPrimSnapshot(calls: calls, fetchedAt: response.fetchedAt, expiresAt: response.expiresAt,
                                requestedStopRef: stopRef, resolvedStopRefs: knownRefs.union(calls.map(\.stopRef)))
    }

    func lineSnapshot(routeId: String) async throws -> IDFMPrimSnapshot {
        guard let lineRef = IDFMPrimIdentity.lineRef(routeId: routeId) else { throw IDFMPrimError.invalidIdentity }
        let response = try await fetch(query: [URLQueryItem(name: "mode", value: "line"), URLQueryItem(name: "lineRef", value: lineRef)])
        let calls = response.calls.filter { $0.lineRef == lineRef }
        return IDFMPrimSnapshot(calls: calls, fetchedAt: response.fetchedAt, expiresAt: response.expiresAt,
                                resolvedStopRefs: Set(calls.map(\.stopRef)))
    }

    private func fetch(query: [URLQueryItem]) async throws -> IDFMPrimSnapshot {
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = query
        guard let url = components.url else { throw IDFMPrimError.invalidIdentity }
        let key = url.absoluteString
        let date = now()
        if let value = cache[key], value.isFresh(at: date), date.timeIntervalSince(value.fetchedAt) < 30 { return value }
        if let task = inFlight[key] {
            let previous = cache[key]
            do {
                let value = try await task.value
                try Task.checkCancellation()
                guard value.isFresh(at: now()) else { throw IDFMPrimError.expired }
                return value
            } catch {
                try Task.checkCancellation()
                if let retained = Self.retainedAfterFailure(previous, error: error, at: now()) { return retained }
                throw error
            }
        }
        let loader = loader
        let clock = now
        let task = Task<IDFMPrimSnapshot, Error> {
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await loader(request)
            guard response.statusCode == 200 else { throw IDFMPrimError.unavailable(response.statusCode) }
            if let age = response.value(forHTTPHeaderField: "Age").flatMap(Double.init), age > 120 {
                throw IDFMPrimError.expired
            }
            return try IDFMPrimParser.snapshot(data: data, now: clock())
        }
        inFlight[key] = task
        do {
            let result = try await task.value
            inFlight[key] = nil
            guard result.isFresh(at: now()) else { throw IDFMPrimError.expired }
            cache[key] = result
            if cache.count > 64, let oldest = cache.min(by: { $0.value.fetchedAt < $1.value.fetchedAt })?.key {
                cache[oldest] = nil
            }
            try Task.checkCancellation()
            return result
        } catch {
            inFlight[key] = nil
            try Task.checkCancellation()
            if let retained = Self.retainedAfterFailure(cache[key], error: error, at: now()) { return retained }
            cache[key] = nil
            throw error
        }
    }

    private static func retainedAfterFailure(_ previous: IDFMPrimSnapshot?, error: Error,
                                             at now: Date) -> IDFMPrimSnapshot? {
        let transient: Bool
        if let error = error as? URLError { transient = error.code != .cancelled }
        else if case let IDFMPrimError.unavailable(status) = error { transient = status == 429 || status >= 500 }
        else { transient = false }
        guard transient, let previous, previous.isFresh(at: now) else { return nil }
        return previous
    }
}

enum IDFMPrimParser {
    static func snapshot(data: Data, now: Date) throws -> IDFMPrimSnapshot {
        guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let fetched = date(envelope["fetchedAt"]), let expires = date(envelope["expiresAt"]),
              let siri = envelope["siri"] as? [String: Any] else { throw IDFMPrimError.invalidResponse }
        let boundedCalls = try calls(siri: siri).map { value in
            var call = value
            call.collectionFetchedAt = fetched
            call.collectionExpiresAt = expires
            return call
        }
        let snapshot = IDFMPrimSnapshot(calls: boundedCalls, fetchedAt: fetched, expiresAt: expires)
        guard snapshot.isFresh(at: now) else { throw IDFMPrimError.expired }
        return snapshot
    }

    static func calls(siri: [String: Any]) throws -> [IDFMPrimCall] {
        guard let root = siri["Siri"] as? [String: Any],
              let service = root["ServiceDelivery"] as? [String: Any],
              service["StopMonitoringDelivery"] != nil || service["EstimatedTimetableDelivery"] != nil,
              flag(service["Status"]) != false else { throw IDFMPrimError.invalidResponse }
        var hasDelivery = false
        for key in ["StopMonitoringDelivery", "EstimatedTimetableDelivery"] {
            guard let value = service[key], !(value is NSNull) else { continue }
            guard value is [[String: Any]] || value is [String: Any] else { throw IDFMPrimError.invalidResponse }
            hasDelivery = true
        }
        guard hasDelivery else { throw IDFMPrimError.invalidResponse }
        var parsed: [IDFMPrimCall] = []
        for delivery in objects(service["StopMonitoringDelivery"]) {
            guard flag(delivery["Status"]) != false, delivery["ErrorCondition"] == nil || delivery["ErrorCondition"] is NSNull else { throw IDFMPrimError.invalidResponse }
            for visit in objects(delivery["MonitoredStopVisit"]) {
                guard let journey = visit["MonitoredVehicleJourney"] as? [String: Any],
                      let call = journey["MonitoredCall"] as? [String: Any] else { continue }
                if let value = makeCall(call, journey: journey, recordedAt: date(visit["RecordedAtTime"]),
                                        monitoringRef: text(visit["MonitoringRef"]), itemId: text(visit["ItemIdentifier"])) {
                    parsed.append(value)
                }
            }
            // MonitoredStopVisitCancellation means withdrawal after passing the
            // stop; treating it as a cancelled trip would create false alerts.
        }
        for delivery in objects(service["EstimatedTimetableDelivery"]) {
            guard flag(delivery["Status"]) != false, delivery["ErrorCondition"] == nil || delivery["ErrorCondition"] is NSNull else { throw IDFMPrimError.invalidResponse }
            for frame in objects(delivery["EstimatedJourneyVersionFrame"]) {
                for journey in objects(frame["EstimatedVehicleJourney"]) {
                    let recorded = date(journey["RecordedAtTime"]) ?? date(frame["RecordedAtTime"])
                    let container = journey["EstimatedCalls"] as? [String: Any] ?? [:]
                    for call in objects(container["EstimatedCall"]) {
                        if let value = makeCall(call, journey: journey, recordedAt: recorded, monitoringRef: nil, itemId: nil) {
                            parsed.append(value)
                        }
                    }
                }
            }
        }
        // Equal duplicate deliveries are harmless; conflicting equal-age copies
        // are ambiguous and must not arbitrarily override each other.
        var byId: [String: IDFMPrimCall] = [:]
        var ambiguous = Set<String>()
        for call in parsed {
            guard !ambiguous.contains(call.id) else { continue }
            if let previous = byId[call.id], previous != call {
                let old = previous.sourceRecordedAt ?? .distantPast
                let new = call.sourceRecordedAt ?? .distantPast
                if old == new { byId[call.id] = nil; ambiguous.insert(call.id) }
                else if new > old { byId[call.id] = call }
            } else { byId[call.id] = call }
        }
        return byId.values.sorted { $0.id < $1.id }
    }

    private static func makeCall(_ call: [String: Any], journey: [String: Any], recordedAt: Date?,
                                 monitoringRef: String?, itemId: String?) -> IDFMPrimCall? {
        let framed = journey["FramedVehicleJourneyRef"] as? [String: Any] ?? [:]
        guard let line = text(journey["LineRef"]), IDFMPrimIdentity.routeId(lineRef: line) != nil,
              let journeyRef = text(framed["DatedVehicleJourneyRef"]) ?? text(journey["DatedVehicleJourneyRef"]),
              let stopRef = text(call["StopPointRef"]) ?? monitoringRef, IDFMPrimIdentity.isStopRef(stopRef) else { return nil }
        let arrival = call["ArrivalStopAssignment"] as? [String: Any] ?? [:]
        let departure = call["DepartureStopAssignment"] as? [String: Any] ?? [:]
        let aimedArrival = date(call["AimedArrivalTime"])
        let aimedDeparture = date(call["AimedDepartureTime"])
        let order = integer(call["Order"])
        let identity = itemId ?? [journeyRef, line, stopRef, order.map(String.init) ?? "",
                                  text(call["AimedDepartureTime"]) ?? text(call["AimedArrivalTime"]) ?? ""].joined(separator: "|")
        let arrivalStatus = text(call["ArrivalStatus"])
        let departureStatus = text(call["DepartureStatus"])
        let cancellationFlags = [flag(call["Cancellation"]), flag(journey["Cancellation"])].compactMap { $0 }
        var cancelled: Bool? = cancellationFlags.isEmpty ? nil : cancellationFlags.contains(true)
        if [arrivalStatus, departureStatus].compactMap({ $0 }).contains(where: { normalizedStatus($0) == "cancelled" }) {
            cancelled = true
        } else if cancelled == nil,
                  [arrivalStatus, departureStatus].compactMap({ $0 }).contains(where: { ["ontime", "early", "delayed", "arrived", "departed"].contains(normalizedStatus($0)) }) {
            cancelled = false
        }
        return IDFMPrimCall(
            id: identity, journeyRef: journeyRef, lineRef: line, stopRef: stopRef,
            stopName: text(call["StopPointName"]) ?? "",
            destination: text(call["DestinationDisplay"]) ?? text(journey["DestinationName"]) ?? "",
            destinationRef: text(journey["DestinationRef"]), directionRef: text(journey["DirectionRef"]),
            sourceRecordedAt: date(call["RecordedAtTime"]) ?? recordedAt ?? date(journey["RecordedAtTime"]),
            aimedArrival: aimedArrival, aimedDeparture: aimedDeparture,
            expectedArrival: date(call["ExpectedArrivalTime"]), expectedDeparture: date(call["ExpectedDepartureTime"]),
            actualArrival: date(call["ActualArrivalTime"]), actualDeparture: date(call["ActualDepartureTime"]),
            monitored: flag(call["Monitored"]) ?? flag(journey["Monitored"]), arrivalStatus: arrivalStatus, departureStatus: departureStatus,
            isCancelled: cancelled, vehicleAtStop: flag(call["VehicleAtStop"]), order: order, monitoringRef: monitoringRef,
            aimedQuayRef: text(departure["AimedQuayRef"]) ?? text(arrival["AimedQuayRef"]),
            expectedQuayRef: text(departure["ExpectedQuayRef"]) ?? text(arrival["ExpectedQuayRef"]),
            arrivalPlatform: text(call["ArrivalPlatformName"]), departurePlatform: text(call["DeparturePlatformName"])
        )
    }

    static func date(_ raw: Any?) -> Date? {
        guard let string = raw as? String else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: string) ?? ISO8601DateFormatter().date(from: string)
    }

    private static func objects(_ raw: Any?) -> [[String: Any]] {
        if let objects = raw as? [[String: Any]] { return objects }
        if let object = raw as? [String: Any] { return [object] }
        return []
    }

    private static func text(_ raw: Any?) -> String? {
        if let string = raw as? String {
            let value = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }
        if let object = raw as? [String: Any] { return text(object["value"]) }
        if let array = raw as? [Any] { return array.compactMap(text).first }
        return nil
    }

    private static func integer(_ raw: Any?) -> Int? {
        if let value = raw as? Int, value > 0 { return value }
        if let value = raw as? String, let parsed = Int(value), parsed > 0 { return parsed }
        return nil
    }

    private static func flag(_ raw: Any?) -> Bool? {
        if let value = raw as? Bool { return value }
        if let value = raw as? String {
            switch value.lowercased() { case "true", "1": return true; case "false", "0": return false; default: return nil }
        }
        return nil
    }

    private static func normalizedStatus(_ raw: String) -> String {
        raw.lowercased().replacingOccurrences(of: "_", with: "")
    }
}

/// Next departures at one official stop, independent from any theoretical
/// course. Metro predictions need no invented aimed time or journey mapping.
enum IDFMPrimNextPassages {
    static func calls(snapshot: IDFMPrimSnapshot?, routeId: String, citywayStopCode: String?,
                      at now: Date, limit: Int = 3) -> [IDFMPrimCall] {
        guard limit > 0, let snapshot,
              let line = IDFMPrimIdentity.lineRef(routeId: routeId),
              let stop = IDFMPrimIdentity.stopRef(citywayStopCode: citywayStopCode) else { return [] }
        let fresh = Set(snapshot.freshCalls(at: now))
        guard !fresh.isEmpty else { return [] }
        let relevant = snapshot.calls.filter { call in
            call.lineRef == line && call.matchingStopRefs.contains(stop)
        }
        // The latest observation wins only when it is unambiguous. Conflicting
        // equal-age copies must not arbitrarily choose a time or cancellation.
        let unique = Dictionary(grouping: relevant, by: \.id).values.compactMap { copies -> IDFMPrimCall? in
            guard let newest = copies.compactMap(\.realtimeFreshnessDate).max() else { return nil }
            let latest = Set(copies.filter { $0.realtimeFreshnessDate == newest })
            return latest.count == 1 ? latest.first : nil
        }
        let upcoming = unique.filter { call in
            // Deduplicate before eligibility: a newer unmonitored, expired or
            // already-passed copy must not revive an older live prediction.
            guard fresh.contains(call), let expected = call.expectedDeparture ?? call.expectedArrival else { return false }
            return expected.timeIntervalSince1970.isFinite && expected >= now
        }
        return Array(upcoming.sorted { lhs, rhs in
            let left = lhs.expectedDeparture ?? lhs.expectedArrival!
            let right = rhs.expectedDeparture ?? rhs.expectedArrival!
            if left != right { return left < right }
            if lhs.destination != rhs.destination { return lhs.destination < rhs.destination }
            return lhs.id < rhs.id
        }.prefix(limit))
    }
}

#if !WIDGET_EXTENSION
struct IDFMPrimMatchedJourney {
    let tripId: Int
    let direction: Int
    let journeyRef: String
    let callsByStopOrder: [Int: IDFMPrimCall]
}

enum IDFMPrimMatcher {
    /// Cityway's IDFM timetable drops seconds (05:14:00), whereas PRIM keeps
    /// the aimed event (05:14:10). Compare that published minute, never the
    /// nearest prediction. A timetable retaining seconds still requires them.
    static func matchesAimedTime(_ aimed: Date, scheduled: Date) -> Bool {
        let timestamp = scheduled.timeIntervalSince1970
        if abs(timestamp.truncatingRemainder(dividingBy: 60)) < 0.001 {
            return floor(aimed.timeIntervalSince1970 / 60) == floor(timestamp / 60)
        }
        return abs(aimed.timeIntervalSince(scheduled)) < 1
    }

    /// Only a unique multi-stop signature may connect PRIM's opaque course ref
    /// to a Cityway integer. Expected times, names, and nearest-time heuristics
    /// never select a scheduled journey or a repeated visit on a loop.
    static func matches(snapshot: IDFMPrimSnapshot, routeId: String, schedules: [CitywayLineSchedule],
                        stopRefsByCitywayId: [Int: Set<String>] = [:], at now: Date = Date()) -> [IDFMPrimMatchedJourney] {
        guard let lineRef = IDFMPrimIdentity.lineRef(routeId: routeId) else { return [] }
        let calls = snapshot.freshCalls(at: now).filter { $0.lineRef == lineRef }
        let journeys = Dictionary(grouping: calls, by: \.journeyRef)
        // Resolve each schedule's official references once, rather than
        // reparsing every stop code for every call of every candidate course.
        let indexed = schedules.map { schedule -> (CitywayLineSchedule, [String: [CitywayScheduleStop]]) in
            var byRef: [String: [CitywayScheduleStop]] = [:]
            for stop in schedule.stops {
                var refs = stopRefsByCitywayId[stop.id] ?? []
                if let ref = IDFMPrimIdentity.stopRef(citywayStopCode: stop.code) { refs.insert(ref) }
                for ref in refs { byRef[ref, default: []].append(stop) }
            }
            return (schedule, byRef)
        }
        var matches: [IDFMPrimMatchedJourney] = []
        for (journeyRef, calls) in journeys {
            let official = snapshot.officialJourneyIdentities.filter {
                $0.routeId == routeId && $0.journeyRef == journeyRef
            }
            if !official.isEmpty {
                var candidates: [IDFMPrimMatchedJourney] = []
                for identity in official {
                    for (schedule, byRef) in indexed where schedule.direction == identity.direction {
                        guard let trip = schedule.trips.first(where: { $0.id == identity.tripId }),
                              IDFMPrimSnapshot.OfficialJourneyIdentity.serviceDay(for: trip.firstDate) == identity.serviceDay else { continue }
                        var byOrder: [Int: Set<IDFMPrimCall>] = [:]
                        for call in calls where call.source == .transit || call.source == .idfmGTFS {
                            if call.source == .idfmGTFS {
                                guard call.serviceDay == identity.serviceDay,
                                      call.journeyRef.hasPrefix("gtfs:IDFM:") else { continue }
                            }
                            var orders = Set<Int>()
                            let occurrences = call.matchingStopRefs.flatMap { byRef[$0] ?? [] }
                                .filter { orders.insert($0.order).inserted }
                            let served = occurrences.filter { stop in
                                guard let cell = schedule.cell(stop: stop, tripId: trip.id),
                                      let datedEvent = call.aimedDeparture ?? call.aimedArrival
                                        ?? call.expectedDeparture ?? call.expectedArrival else { return false }
                                let scheduled = call.aimedDeparture == nil ? cell.arrivalDate ?? cell.date : cell.date
                                // Operator codes may recur on another service
                                // day. This half-day bound only rejects a dated
                                // occurrence of the wrong day; it never selects
                                // a course by its nearest clock value.
                                return abs(datedEvent.timeIntervalSince(scheduled)) < 12 * 3600
                            }
                            let exact: [CitywayScheduleStop]
                            if occurrences.count == 1 {
                                // The provider's official course code proves
                                // identity independently of differing static
                                // timetable versions. Its quay must still be
                                // served exactly once by this course.
                                exact = served
                            } else {
                                // On a loop, an official course code cannot
                                // choose which repeated stop visit this is.
                                exact = served.filter { stop in
                                    guard let cell = schedule.cell(stop: stop, tripId: trip.id),
                                          call.aimedDeparture != nil || call.aimedArrival != nil else { return false }
                                    if let departure = call.aimedDeparture, !matchesAimedTime(departure, scheduled: cell.date) { return false }
                                    if let arrival = call.aimedArrival {
                                        if let scheduledArrival = cell.arrivalDate {
                                            if !matchesAimedTime(arrival, scheduled: scheduledArrival) { return false }
                                        } else if call.aimedDeparture == nil, !matchesAimedTime(arrival, scheduled: cell.date) { return false }
                                    }
                                    return true
                                }
                            }
                            guard exact.count == 1, let stop = exact.first else { continue }
                            byOrder[stop.order, default: []].insert(call)
                        }
                        let mapping = byOrder.compactMapValues { $0.count == 1 ? $0.first : nil }
                        if !mapping.isEmpty {
                            candidates.append(IDFMPrimMatchedJourney(tripId: trip.id, direction: schedule.direction,
                                journeyRef: journeyRef, callsByStopOrder: mapping))
                        }
                    }
                }
                if candidates.count == 1 { matches.append(candidates[0]) }
                continue
            }
            // Aggregated producer estimates are usable only with the exact
            // original course code. Their recalculated clocks are not proof
            // that an otherwise unidentified Cityway course is the same one.
            guard !calls.contains(where: { $0.source == .idfmGTFS }) else { continue }
            let aimed = calls.filter { $0.aimedArrival != nil || $0.aimedDeparture != nil }
            guard Set(aimed.map(\.stopRef)).count >= 2 else { continue }
            var candidates: [IDFMPrimMatchedJourney] = []
            for (schedule, byRef) in indexed {
                let referencedStops = aimed.map { call -> (IDFMPrimCall, [CitywayScheduleStop]) in
                    var orders = Set<Int>()
                    let stops = call.matchingStopRefs.flatMap { byRef[$0] ?? [] }
                        .filter { orders.insert($0.order).inserted }
                    return (call, stops)
                }
                for trip in schedule.trips {
                    var mapping: [Int: IDFMPrimCall] = [:]
                    var incompatible = false
                    for (call, stops) in referencedStops {
                        let relevant = stops.filter { schedule.cell(stop: $0, tripId: trip.id) != nil }
                        guard !relevant.isEmpty else { continue }
                        let exact = relevant.filter { stop in
                            guard let cell = schedule.cell(stop: stop, tripId: trip.id) else { return false }
                            if let departure = call.aimedDeparture, !matchesAimedTime(departure, scheduled: cell.date) { return false }
                            if let arrival = call.aimedArrival {
                                // A single departure row does not publish a
                                // separate arrival; do not invent one to compare.
                                if let scheduledArrival = cell.arrivalDate {
                                    if !matchesAimedTime(arrival, scheduled: scheduledArrival) { return false }
                                } else if call.aimedDeparture == nil, !matchesAimedTime(arrival, scheduled: cell.date) { return false }
                            }
                            return true
                        }
                        guard exact.count == 1, let stop = exact.first,
                              mapping[stop.order] == nil || mapping[stop.order] == call else { incompatible = true; break }
                        mapping[stop.order] = call
                    }
                    guard !incompatible, Set(mapping.values.map(\.stopRef)).count >= 2 else { continue }
                    // The aimed signature identifies the course first. Other
                    // calls from that exact PRIM journey may omit aimed clocks;
                    // retain their forecasts only when the official stop has
                    // one occurrence in the whole schedule. A missing cell on
                    // another loop visit is not evidence for choosing this one.
                    var additionalCalls: [Int: Set<IDFMPrimCall>] = [:]
                    for call in calls where call.aimedArrival == nil && call.aimedDeparture == nil {
                        var orders = Set<Int>()
                        let stops = call.matchingStopRefs.flatMap { byRef[$0] ?? [] }
                            .filter { orders.insert($0.order).inserted }
                        guard stops.count == 1, let stop = stops.first,
                              mapping[stop.order] == nil,
                              schedule.cell(stop: stop, tripId: trip.id) != nil else { continue }
                        additionalCalls[stop.order, default: []].insert(call)
                    }
                    for (order, copies) in additionalCalls where copies.count == 1 {
                        // Conflicting copies or multiple unanchored visits at
                        // one stop cannot override the identified aimed calls.
                        mapping[order] = copies.first
                    }
                    candidates.append(IDFMPrimMatchedJourney(tripId: trip.id, direction: schedule.direction,
                                                             journeyRef: journeyRef, callsByStopOrder: mapping))
                }
            }
            if candidates.count == 1 { matches.append(candidates[0]) }
        }
        // Two live courses cannot both own the same scheduled course.
        let byScheduled = Dictionary(grouping: matches) { "\($0.direction)|\($0.tripId)" }
        return matches.filter { byScheduled["\($0.direction)|\($0.tripId)"]?.count == 1 }
            .sorted { $0.direction == $1.direction ? $0.tripId < $1.tripId : $0.direction < $1.direction }
    }
}
#endif
