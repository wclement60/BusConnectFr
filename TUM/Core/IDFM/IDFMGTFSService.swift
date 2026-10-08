import Foundation

enum IDFMGTFSError: LocalizedError {
    case unavailable(Int, retryAfter: TimeInterval)

    var errorDescription: String? { "Les prévisions Île-de-France Mobilités sont momentanément indisponibles." }
}

/// A bounded public aggregate read, shared by every screen using one line.
/// Provider credentials and the full regional protobuf never enter the app.
actor IDFMGTFSService {
    static let shared = IDFMGTFSService()
    typealias Loader = IDFMPrimService.Loader

    private let endpoint: URL
    private let loader: Loader
    private let now: @Sendable () -> Date
    private var cache: [String: IDFMPrimSnapshot] = [:]
    private var inFlight: [String: Task<IDFMPrimSnapshot, Error>] = [:]
    private var retryAt: Date?
    private var retryByRoute: [String: Date] = [:]
    private var history = IDFMGTFSHistoryCache()

    init(endpoint: URL = URL(string: "https://bus-connect-idfm-api.vercel.app/api/idfm/gtfs")!,
         now: @escaping @Sendable () -> Date = { Date() },
         loader: @escaping Loader = { request in
             let (data, response) = try await URLSession.shared.data(for: request)
             guard let http = response as? HTTPURLResponse else { throw IDFMPrimError.invalidResponse }
             return (data, http)
         }) {
        self.endpoint = endpoint; self.now = now; self.loader = loader
    }

    func lineSnapshot(routeId: String) async throws -> IDFMPrimSnapshot {
        try Task.checkCancellation()
        guard IDFMPrimIdentity.lineRef(routeId: routeId) != nil else { throw IDFMPrimError.invalidIdentity }
        let date = now()
        let previous = cache[routeId]
        if let previous, previous.isFresh(at: date), date.timeIntervalSince(previous.fetchedAt) < 45,
           previous.expiresAt.timeIntervalSince(date) > 15 { return previous }
        if let task = inFlight[routeId] {
            do {
                let value = try await task.value
                try Task.checkCancellation()
                guard value.isFresh(at: now()) else { throw IDFMPrimError.expired }
                return value
            } catch {
                try Task.checkCancellation()
                if let retained = Self.retained(previous, after: error, at: now()) { return retained }
                throw error
            }
        }
        if let retryAt, retryAt > date {
            if let previous, previous.isFresh(at: date) { return previous }
            throw IDFMGTFSError.unavailable(429, retryAfter: retryAt.timeIntervalSince(date))
        }
        retryByRoute = retryByRoute.filter { $0.value > date }
        if let retryAt = retryByRoute[routeId] {
            if let previous, previous.isFresh(at: date) { return previous }
            throw IDFMGTFSError.unavailable(503, retryAfter: retryAt.timeIntervalSince(date))
        }
        let endpoint = endpoint, loader = loader, clock = now
        let task = Task<IDFMPrimSnapshot, Error> {
            var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
            components.queryItems = [URLQueryItem(name: "routeId", value: routeId)]
            guard let url = components.url else { throw IDFMPrimError.invalidIdentity }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await loader(request)
            guard response.statusCode == 200 else {
                throw IDFMGTFSError.unavailable(response.statusCode, retryAfter: Self.retryDelay(response, at: clock()))
            }
            if let length = response.value(forHTTPHeaderField: "Content-Length").flatMap(Int.init), length > IDFMGTFSParser.maximumBytes {
                throw IDFMPrimError.invalidResponse
            }
            if let age = response.value(forHTTPHeaderField: "Age") {
                guard let seconds = Double(age), seconds.isFinite, seconds >= 0, seconds < 60 else { throw IDFMPrimError.expired }
            }
            let decoded = try IDFMGTFSParser.snapshot(data: data, routeId: routeId, now: clock())
            return self.history.attaching(to: decoded, routeId: routeId, at: clock())
        }
        inFlight[routeId] = task
        do {
            let snapshot = try await task.value
            inFlight[routeId] = nil
            guard snapshot.isFresh(at: now()) else { throw IDFMPrimError.expired }
            cache[routeId] = snapshot
            if cache.count > 32, let oldest = cache.min(by: { $0.value.fetchedAt < $1.value.fetchedAt })?.key { cache[oldest] = nil }
            try Task.checkCancellation()
            return snapshot
        } catch {
            inFlight[routeId] = nil
            if case let IDFMGTFSError.unavailable(status, delay) = error {
                let next = now().addingTimeInterval(delay)
                if status == 429 { retryAt = max(retryAt ?? next, next) }
                else if status == 503 {
                    retryByRoute[routeId] = next
                    if retryByRoute.count > 32, let oldest = retryByRoute.min(by: { $0.value < $1.value })?.key { retryByRoute[oldest] = nil }
                }
            }
            try Task.checkCancellation()
            if let retained = Self.retained(previous, after: error, at: now()) { return retained }
            cache[routeId] = nil
            throw error
        }
    }

    private static func retained(_ previous: IDFMPrimSnapshot?, after error: Error, at now: Date) -> IDFMPrimSnapshot? {
        let transient: Bool
        if let error = error as? URLError { transient = error.code != .cancelled }
        else if case let IDFMGTFSError.unavailable(status, _) = error { transient = status == 429 || status >= 500 }
        else { transient = false }
        guard transient, let previous, previous.isFresh(at: now) else { return nil }
        return previous
    }

    private static func retryDelay(_ response: HTTPURLResponse, at now: Date) -> TimeInterval {
        guard let value = response.value(forHTTPHeaderField: "Retry-After") else { return 30 }
        if let seconds = Double(value), seconds.isFinite { return min(86400, max(1, seconds)) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return min(86400, max(1, formatter.date(from: value)?.timeIntervalSince(now) ?? 30))
    }
}

/// Bounded, in-memory course context. Kept separately from the short-lived
/// realtime cache so a missing old stop cannot shrink a course already opened.
struct IDFMGTFSHistoryCache {
    private struct Entry { var calls: [String: IDFMPrimCall]; var accessedAt: Date }
    private var routes: [String: Entry] = [:]
    private let maximumRoutes: Int
    private let maximumPerRoute: Int
    private let maximumCalls: Int

    init(maximumRoutes: Int = 32, maximumPerRoute: Int = 4096, maximumCalls: Int = 20_000) {
        self.maximumRoutes = max(1, maximumRoutes)
        self.maximumPerRoute = max(1, maximumPerRoute)
        self.maximumCalls = max(1, maximumCalls)
    }

    mutating func attaching(to snapshot: IDFMPrimSnapshot, routeId: String, at now: Date) -> IDFMPrimSnapshot {
        guard let lineRef = IDFMPrimIdentity.lineRef(routeId: routeId), snapshot.isFresh(at: now) else { return snapshot }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        let days = Set((-1...1).compactMap { calendar.date(byAdding: .day, value: $0, to: now) }
            .map { IDFMPrimSnapshot.OfficialJourneyIdentity.serviceDay(for: $0) })
        func permitted(_ call: IDFMPrimCall) -> Bool {
            guard call.source == .idfmGTFS, let day = call.serviceDay, days.contains(day),
                  let order = call.order, (0..<1_000_000).contains(order),
                  let event = call.expectedDeparture ?? call.expectedArrival else { return false }
            return event >= now.addingTimeInterval(-21_600) && event <= now.addingTimeInterval(7200)
        }
        // Prune other routes as well, rather than waiting for them to be opened.
        for key in Array(routes.keys) {
            guard var entry = routes[key] else { continue }
            entry.calls = entry.calls.filter { permitted($0.value) }
            routes[key] = entry.calls.isEmpty ? nil : entry
        }
        var remembered = routes[routeId]?.calls ?? [:]
        for call in snapshot.gtfsHistory + snapshot.calls where call.lineRef == lineRef && permitted(call) {
            let key = "\(call.serviceDay!)|\(call.journeyRef)|\(call.order!)"
            remembered[key] = call
        }
        if remembered.count > maximumPerRoute {
            let newest = remembered.sorted {
                let left = $0.value.expectedDeparture ?? $0.value.expectedArrival ?? .distantPast
                let right = $1.value.expectedDeparture ?? $1.value.expectedArrival ?? .distantPast
                return left == right ? $0.key < $1.key : left > right
            }.prefix(maximumPerRoute)
            remembered = Dictionary(uniqueKeysWithValues: Array(newest))
        }
        routes[routeId] = Entry(calls: remembered, accessedAt: now)
        while routes.count > maximumRoutes || routes.values.reduce(0, { $0 + $1.calls.count }) > maximumCalls {
            guard let oldest = routes.min(by: {
                $0.value.accessedAt == $1.value.accessedAt ? $0.key < $1.key : $0.value.accessedAt < $1.value.accessedAt
            })?.key else { break }
            routes[oldest] = nil
        }
        let active = Set(snapshot.freshCalls(at: now).filter {
            $0.source == .idfmGTFS && ($0.expectedDeparture ?? $0.expectedArrival ?? .distantPast) >= now
        }.map { "\($0.serviceDay ?? "")|\($0.journeyRef)" })
        let liveOrders = Set(snapshot.calls.compactMap { call in
            call.order.map { "\(call.serviceDay ?? "")|\(call.journeyRef)|\($0)" }
        })
        // Cache eviction limits retention across refreshes, not the legitimate
        // history already included in this response.
        var displayed = routes[routeId]?.calls ?? [:]
        for call in snapshot.gtfsHistory where call.lineRef == lineRef && permitted(call) {
            displayed["\(call.serviceDay!)|\(call.journeyRef)|\(call.order!)"] = call
        }
        var result = snapshot
        result.gtfsHistory = displayed.compactMap { key, original in
            guard active.contains("\(original.serviceDay ?? "")|\(original.journeyRef)"), !liveOrders.contains(key),
                  (original.expectedDeparture ?? original.expectedArrival ?? .distantFuture) <= now else { return nil }
            var historical = original
            historical.monitored = false
            historical.isPriorAnchor = false
            return historical
        }.sorted { $0.id < $1.id }
        return result
    }
}

enum IDFMGTFSParser {
    static let maximumBytes = 4 * 1024 * 1024

    static func snapshot(data: Data, routeId: String, now: Date) throws -> IDFMPrimSnapshot {
        let fractionalISO = ISO8601DateFormatter()
        fractionalISO.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let wholeISO = ISO8601DateFormatter()
        wholeISO.formatOptions = [.withInternetDateTime]
        var parsedDates: [String: Date] = [:]
        func date(_ value: Any?) -> Date? {
            guard let raw = value as? String else { return nil }
            if let parsed = parsedDates[raw] { return parsed }
            // Arrival/departure clocks are commonly identical, including across
            // trains. Decode each distinct ISO timestamp only once per response.
            let parsed = raw.contains(".")
                ? fractionalISO.date(from: raw) ?? wholeISO.date(from: raw)
                : wholeISO.date(from: raw) ?? fractionalISO.date(from: raw)
            if let parsed { parsedDates[raw] = parsed }
            return parsed
        }
        guard data.count <= maximumBytes,
              let lineRef = IDFMPrimIdentity.lineRef(routeId: routeId),
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["source"] as? String == "idfm-gtfs",
              let fetched = date(root["fetchedAt"]),
              let feed = date(root["feedTimestamp"]),
              let expires = date(root["expiresAt"]),
              expires > fetched, expires.timeIntervalSince(fetched) <= 60,
              expires <= feed.addingTimeInterval(120),
              let rawCalls = root["calls"] as? [[String: Any]], rawCalls.count <= 30_000 else { throw IDFMPrimError.invalidResponse }
        let rawHistory = root["history"] as? [[String: Any]] ?? []
        let rawSkipped = root["skippedStops"] as? [[String: Any]] ?? []
        guard root["history"] == nil || root["history"] is [[String: Any]],
              root["skippedStops"] == nil || root["skippedStops"] is [[String: Any]],
              rawCalls.count + rawHistory.count + rawSkipped.count <= 30_000 else { throw IDFMPrimError.invalidResponse }
        let empty = IDFMPrimSnapshot(calls: [], fetchedAt: fetched, expiresAt: expires)
        guard empty.isFresh(at: now), now.timeIntervalSince(fetched) <= 60,
              feed <= now, now.timeIntervalSince(feed) <= 120 else { throw IDFMPrimError.expired }

        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Europe/Paris")!
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = formatter.timeZone
        let today = calendar.startOfDay(for: now)
        let allowedDays = Dictionary(uniqueKeysWithValues:
            (-1...1).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
                .map { (formatter.string(from: $0), $0) })

        var skipped: [IDFMPrimSnapshot.GTFSSkippedStop] = []
        for raw in rawSkipped {
            guard let id = raw["id"] as? String, !id.isEmpty, id.utf8.count <= 2048,
                  let journey = raw["journeyRef"] as? String, journey.hasPrefix("gtfs:IDFM:"), journey.count > 10,
                  journey.utf8.count <= 1024, !journey.contains(where: { $0.isWhitespace || $0.isNewline }),
                  raw["lineRef"] as? String == lineRef,
                  let stop = raw["stopRef"] as? String, IDFMPrimIdentity.isStopRef(stop),
                  let day = raw["serviceDay"] as? String, allowedDays[day] != nil,
                  let order = raw["order"] as? Int, (0..<1_000_000).contains(order),
                  raw["isSkipped"] as? Bool == true, raw["monitored"] as? Bool == true,
                  raw["isCancelled"] as? Bool != true,
                  raw["expectedArrival"] == nil, raw["expectedDeparture"] == nil else { continue }
            skipped.append(.init(id: id, journeyRef: journey, lineRef: lineRef, stopRef: stop,
                serviceDay: day, order: order, fetchedAt: fetched, feedTimestamp: feed, expiresAt: expires))
        }
        var calls: [IDFMPrimCall] = [], historical: [IDFMPrimCall] = []
        for (raw, isHistory) in rawCalls.map({ ($0, false) }) + rawHistory.map({ ($0, true) }) {
            guard let id = raw["id"] as? String, !id.isEmpty, id.utf8.count <= 2048,
                  let journey = raw["journeyRef"] as? String, journey.hasPrefix("gtfs:IDFM:"), journey.count > 10,
                  journey.utf8.count <= 1024, !journey.contains(where: { $0.isWhitespace || $0.isNewline }),
                  raw["lineRef"] as? String == lineRef,
                  let stop = raw["stopRef"] as? String, IDFMPrimIdentity.isStopRef(stop),
                  let day = raw["serviceDay"] as? String, let serviceStart = allowedDays[day],
                  raw["monitored"] as? Bool == !isHistory,
                  raw["isCancelled"] as? Bool != true else { continue }
            let expectedArrival = date(raw["expectedArrival"])
            let expectedDeparture = date(raw["expectedDeparture"])
            let aimedArrival = date(raw["aimedArrival"])
            let aimedDeparture = date(raw["aimedDeparture"])
            guard let expected = expectedDeparture ?? expectedArrival,
                  expected >= serviceStart,
                  expected < serviceStart.addingTimeInterval(48 * 3600),
                  (expectedArrival == nil || expectedDeparture == nil || expectedArrival! <= expectedDeparture!),
                  (aimedArrival == nil || aimedDeparture == nil || aimedArrival! <= aimedDeparture!),
                  (aimedDeparture ?? aimedArrival).map({ abs(expected.timeIntervalSince($0)) <= 7200 }) ?? true else { continue }
            let order = raw["order"] as? Int
            guard raw["order"] == nil || (order.map { $0 >= 0 } ?? false) else { continue }
            var call = IDFMPrimCall(id: id, journeyRef: journey, lineRef: lineRef, stopRef: stop,
                stopName: raw["stopName"] as? String ?? "", destination: raw["destination"] as? String ?? "",
                aimedArrival: aimedArrival, aimedDeparture: aimedDeparture,
                expectedArrival: expectedArrival, expectedDeparture: expectedDeparture,
                monitored: !isHistory, isCancelled: false, order: order, source: .idfmGTFS,
                collectionFetchedAt: fetched, collectionExpiresAt: expires,
                feedTimestamp: feed, serviceDay: day, isPriorAnchor: !isHistory && raw["isPriorAnchor"] as? Bool == true)
            if let direction = raw["directionRef"] as? Int, (0...1).contains(direction) { call.directionRef = String(direction) }
            if isHistory {
                guard order != nil, expected <= fetched, expected >= fetched.addingTimeInterval(-21_600),
                      raw["isPriorAnchor"] as? Bool != true else { continue }
                historical.append(call)
            } else if call.isFreshRealtime(at: now) { calls.append(call) }
        }
        // A duplicated producer ID with conflicting forecasts cannot pick an
        // arbitrary ETA. Preserve independent authentic stop times unchanged.
        let coherent = Dictionary(grouping: calls, by: { "\($0.serviceDay ?? "")|\($0.journeyRef)" }).values.flatMap { journey -> [IDFMPrimCall] in
            let copies = Dictionary(grouping: journey, by: \.id)
            guard copies.values.allSatisfy({ Set($0).count == 1 }) else { return [] }
            let unique = copies.values.compactMap(\.first)
            let anchors = unique.filter(\.isPriorAnchor)
            let hasFuture = unique.contains { !$0.isPriorAnchor && ($0.expectedDeparture ?? $0.expectedArrival ?? .distantPast) >= now }
            // An orphan/ambiguous anchor must not keep a completed course alive.
            return unique.filter { !$0.isPriorAnchor || (anchors.count == 1 && hasFuture) }
        }.sorted {
            if $0.journeyRef != $1.journeyRef { return $0.journeyRef < $1.journeyRef }
            if $0.order != $1.order { return ($0.order ?? Int.max) < ($1.order ?? Int.max) }
            return $0.id < $1.id
        }
        let activeJourneys = Set(coherent.filter { ($0.expectedDeparture ?? $0.expectedArrival ?? .distantPast) >= now }
            .map { "\($0.serviceDay ?? "")|\($0.journeyRef)" })
        let freshIDs = Set(coherent.map(\.id))
        let history = Dictionary(grouping: historical.filter {
            activeJourneys.contains("\($0.serviceDay ?? "")|\($0.journeyRef)") && !freshIDs.contains($0.id)
        }, by: \.id).values.compactMap { copies -> IDFMPrimCall? in
            Set(copies).count == 1 ? copies.first : nil
        }.sorted { $0.id < $1.id }
        func visit(_ journey: String, _ day: String, _ stop: String, _ order: Int?) -> String {
            "\(journey)|\(day)|\(stop)|\(order.map(String.init) ?? "")"
        }
        let forecastVisits = Set(coherent.map { visit($0.journeyRef, $0.serviceDay ?? "", $0.stopRef, $0.order) })
        let skippedVisits = Set(skipped.map { visit($0.journeyRef, $0.serviceDay, $0.stopRef, $0.order) })
        let unambiguousCalls = coherent.filter { !skippedVisits.contains(visit($0.journeyRef, $0.serviceDay ?? "", $0.stopRef, $0.order)) }
        let conflictingSkipIDs = Set(Dictionary(grouping: skipped, by: \.id).filter { Set($0.value).count > 1 }.keys)
        let unambiguousSkipped = Array(Set(skipped)).filter {
            !conflictingSkipIDs.contains($0.id)
                &&
            !forecastVisits.contains(visit($0.journeyRef, $0.serviceDay, $0.stopRef, $0.order))
        }.sorted { $0.id < $1.id }
        return IDFMPrimSnapshot(calls: unambiguousCalls, fetchedAt: fetched, expiresAt: expires,
            gtfsSkippedStops: unambiguousSkipped, resolvedStopRefs: Set(unambiguousCalls.map(\.stopRef)), gtfsHistory: history)
    }
}
