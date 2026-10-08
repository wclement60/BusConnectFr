import Foundation

enum IDFMTransitError: LocalizedError {
    case unavailable(Int, retryAfter: TimeInterval)

    var errorDescription: String? { "Les prévisions Transit sont momentanément indisponibles." }
}

struct IDFMTransitStop: Encodable, Hashable, Sendable {
    let ref: String
    let latitude: Double
    let longitude: Double

    var isValid: Bool {
        IDFMPrimIdentity.isStopRef(ref) && latitude.isFinite && longitude.isFinite
            && (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }
}

/// Calls only the Bus Connect proxy. The provider credential is never included
/// in the app, URL, request body, logs or favourites.
actor IDFMTransitService {
    static let shared = IDFMTransitService()
    typealias Loader = IDFMPrimService.Loader

    private struct Request: Encodable {
        let routeId: String
        let stops: [IDFMTransitStop]
    }

    private let endpoint: URL
    private let loader: Loader
    private let now: @Sendable () -> Date
    private var cache: [String: IDFMPrimSnapshot] = [:]
    private var inFlight: [String: Task<IDFMPrimSnapshot, Error>] = [:]
    private var retryAt: Date?
    private var retryByRequest: [String: Date] = [:]

    init(endpoint: URL = URL(string: "https://bus-connect-idfm-api.vercel.app/api/idfm/transit")!,
         now: @escaping @Sendable () -> Date = { Date() },
         loader: @escaping Loader = { request in
             let (data, response) = try await URLSession.shared.data(for: request)
             guard let http = response as? HTTPURLResponse else { throw IDFMPrimError.invalidResponse }
             return (data, http)
         }) {
        self.endpoint = endpoint
        self.now = now
        self.loader = loader
    }

    func lineSnapshot(routeId: String, stops: [IDFMTransitStop]) async throws -> IDFMPrimSnapshot {
        guard IDFMPrimIdentity.lineRef(routeId: routeId) != nil,
              !stops.isEmpty, stops.count <= 100, stops.allSatisfy(\.isValid),
              Set(stops.map(\.ref)).count == stops.count else { throw IDFMPrimError.invalidIdentity }
        let key = routeId + "|" + stops.map(\.ref).sorted().joined(separator: "|")
        let date = now()
        if let cached = cache[key], cached.isFresh(at: date),
           date.timeIntervalSince(cached.fetchedAt) < 45 { return cached }
        if let task = inFlight[key] {
            let previous = cache[key]
            do {
                let snapshot = try await task.value
                try Task.checkCancellation()
                guard snapshot.isFresh(at: now()) else { throw IDFMPrimError.expired }
                return snapshot
            } catch {
                try Task.checkCancellation()
                if let retained = Self.retainedAfterFailure(previous, error: error, at: now()) { return retained }
                throw error
            }
        }
        if let retryAt, retryAt > date {
            if let previous = cache[key], previous.isFresh(at: date) { return previous }
            throw IDFMTransitError.unavailable(429, retryAfter: retryAt.timeIntervalSince(date))
        }
        retryByRequest = retryByRequest.filter { $0.value > date }
        if let retryAt = retryByRequest[key] {
            if let previous = cache[key], previous.isFresh(at: date) { return previous }
            throw IDFMTransitError.unavailable(503, retryAfter: retryAt.timeIntervalSince(date))
        }
        let endpoint = endpoint, loader = loader, clock = now
        let task = Task<IDFMPrimSnapshot, Error> {
            var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.httpBody = try JSONEncoder().encode(Request(routeId: routeId, stops: stops))
            let (data, response) = try await loader(request)
            guard response.statusCode == 200 else {
                throw IDFMTransitError.unavailable(response.statusCode,
                    retryAfter: Self.retryDelay(response: response, now: clock()))
            }
            if let age = response.value(forHTTPHeaderField: "Age").flatMap(Double.init), age >= 60 {
                throw IDFMPrimError.expired
            }
            return try IDFMTransitParser.snapshot(data: data, routeId: routeId,
                                                 stopRefs: Set(stops.map(\.ref)), now: clock())
        }
        inFlight[key] = task
        do {
            let snapshot = try await task.value
            inFlight[key] = nil
            guard snapshot.isFresh(at: now()) else { throw IDFMPrimError.expired }
            cache[key] = snapshot
            if cache.count > 32, let oldest = cache.min(by: { $0.value.fetchedAt < $1.value.fetchedAt })?.key {
                cache[oldest] = nil
            }
            try Task.checkCancellation()
            return snapshot
        } catch {
            inFlight[key] = nil
            if case let IDFMTransitError.unavailable(status, delay) = error {
                let next = now().addingTimeInterval(delay)
                if status == 429 { retryAt = max(retryAt ?? next, next) }
                else if status == 503 {
                    retryByRequest[key] = next
                    if retryByRequest.count > 32, let oldest = retryByRequest.min(by: { $0.value < $1.value })?.key {
                        retryByRequest[oldest] = nil
                    }
                }
            }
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
        else if case let IDFMTransitError.unavailable(status, _) = error { transient = status == 429 || status >= 500 }
        else { transient = false }
        guard transient, let previous, previous.isFresh(at: now) else { return nil }
        return previous
    }

    private static func retryDelay(response: HTTPURLResponse, now: Date) -> TimeInterval {
        guard let value = response.value(forHTTPHeaderField: "Retry-After") else { return 60 }
        if let seconds = Double(value), seconds.isFinite { return min(86400, max(1, seconds)) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return min(86400, max(1, formatter.date(from: value)?.timeIntervalSince(now) ?? 60))
    }
}

enum IDFMTransitParser {
    static func snapshot(data: Data, routeId: String, stopRefs: Set<String>, now: Date) throws -> IDFMPrimSnapshot {
        guard let line = IDFMPrimIdentity.lineRef(routeId: routeId),
              let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              envelope["source"] as? String == "transit",
              let fetched = IDFMPrimParser.date(envelope["fetchedAt"]),
              let expires = IDFMPrimParser.date(envelope["expiresAt"]),
              expires > fetched, expires.timeIntervalSince(fetched) <= 60,
              let rawCalls = envelope["calls"] as? [[String: Any]] else { throw IDFMPrimError.invalidResponse }
        let empty = IDFMPrimSnapshot(calls: [], fetchedAt: fetched, expiresAt: expires)
        guard empty.isFresh(at: now), now.timeIntervalSince(fetched) <= 60 else { throw IDFMPrimError.expired }
        var calls: [IDFMPrimCall] = []
        for raw in rawCalls {
            // Reject foreign identities rather than turning proximity or a
            // display name into an official line/stop correspondence.
            guard let id = raw["id"] as? String, !id.isEmpty,
                  let journey = raw["journeyRef"] as? String, journey.hasPrefix("transit:"), journey.count > 8,
                  raw["lineRef"] as? String == line,
                  let stop = raw["stopRef"] as? String, stopRefs.contains(stop), IDFMPrimIdentity.isStopRef(stop),
                  raw["monitored"] as? Bool == true else { continue }
            let aimedArrival = IDFMPrimParser.date(raw["aimedArrival"])
            let aimedDeparture = IDFMPrimParser.date(raw["aimedDeparture"])
            let expectedArrival = IDFMPrimParser.date(raw["expectedArrival"])
            let expectedDeparture = IDFMPrimParser.date(raw["expectedDeparture"])
            // The provider's explicit realtime flag is mandatory. A missing
            // planned clock can be used only after official course resolution;
            // the timetable-signature matcher still requires aimed clocks.
            let aimed = aimedDeparture ?? aimedArrival
            guard let expected = expectedDeparture ?? expectedArrival,
                  aimed.map({ abs(expected.timeIntervalSince($0)) <= 7200 }) ?? true,
                  (expectedArrival == nil || expectedDeparture == nil || expectedArrival! <= expectedDeparture!),
                  (aimedArrival == nil || aimedDeparture == nil || aimedArrival! <= aimedDeparture!) else { continue }
            var call = IDFMPrimCall(id: id, journeyRef: journey, lineRef: line, stopRef: stop,
                stopName: raw["stopName"] as? String ?? "", destination: raw["destination"] as? String ?? "",
                aimedArrival: aimedArrival, aimedDeparture: aimedDeparture,
                expectedArrival: expectedArrival, expectedDeparture: expectedDeparture,
                monitored: true, isCancelled: raw["isCancelled"] as? Bool)
            call.source = .transit
            call.collectionFetchedAt = fetched
            call.collectionExpiresAt = expires
            if call.isFreshRealtime(at: now) { calls.append(call) }
        }
        // Conflicting copies cannot arbitrarily choose a forecast. Independent
        // stop predictions can temporarily disagree on their order; retain the
        // authentic values for the timeline and let the position engine reject
        // inconsistent motion rather than inventing a corrected chronology.
        let grouped = Dictionary(grouping: calls, by: \.journeyRef)
        let coherent = grouped.values.flatMap { journey -> [IDFMPrimCall] in
            let byID = Dictionary(grouping: journey, by: \.id)
            guard byID.values.allSatisfy({ Set($0).count == 1 }) else { return [] }
            let unique = byID.values.compactMap(\.first).sorted {
                let left = $0.aimedDeparture ?? $0.aimedArrival ?? $0.expectedDeparture ?? $0.expectedArrival!
                let right = $1.aimedDeparture ?? $1.aimedArrival ?? $1.expectedDeparture ?? $1.expectedArrival!
                if left != right { return left < right }
                // Two nearby stops may share a minute-resolution aimed time;
                // that tie supplies no order evidence of its own.
                let leftExpected = $0.expectedDeparture ?? $0.expectedArrival!
                let rightExpected = $1.expectedDeparture ?? $1.expectedArrival!
                return leftExpected == rightExpected ? $0.id < $1.id : leftExpected < rightExpected
            }
            return unique
        }
        return IDFMPrimSnapshot(calls: coherent, fetchedAt: fetched, expiresAt: expires,
                                resolvedStopRefs: Set(coherent.map(\.stopRef)))
    }
}
