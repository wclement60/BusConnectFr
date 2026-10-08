import Foundation

#if !WIDGET_EXTENSION
private actor IDFMTransitLookupLimiter {
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func acquire() async {
        if running < 4 { running += 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func release() {
        if waiters.isEmpty { running -= 1 }
        else { waiters.removeFirst().resume() }
    }
}

/// Cityway publishes the original IDFM course code through GetVehicleJourney.
/// Resolve only requested courses, never every course of a daily line grid.
actor IDFMTransitJourneyResolver {
    static let shared = IDFMTransitJourneyResolver()
    typealias Identity = IDFMPrimSnapshot.OfficialJourneyIdentity
    typealias Loader = IDFMPrimService.Loader

    private struct Entry { let identity: Identity?; let expiresAt: Date }
    private let endpoint: URL
    private let loader: Loader
    private let now: @Sendable () -> Date
    private let limiter = IDFMTransitLookupLimiter()
    private var cache: [String: Entry] = [:]
    private var pending: [String: Task<Identity?, Never>] = [:]

    init(endpoint: URL = URL(string: "https://api.oisemob.cityway.fr/api/transport/v3/trip/GetVehicleJourney/json")!,
         now: @escaping @Sendable () -> Date = { Date() },
         loader: @escaping Loader = { request in
             let (data, response) = try await URLSession.shared.data(for: request)
             guard let http = response as? HTTPURLResponse else { throw IDFMPrimError.invalidResponse }
             return (data, http)
         }) {
        self.endpoint = endpoint; self.now = now; self.loader = loader
    }

    func identities(routeId: String, schedules: [CitywayLineSchedule], tripIDs: Set<Int>) async -> Set<Identity> {
        guard IDFMPrimIdentity.lineRef(routeId: routeId) != nil else { return [] }
        let targets = Set(schedules.flatMap { schedule in
            schedule.trips.filter { tripIDs.contains($0.id) && $0.id > 0 }.map {
                Identity(routeId: routeId, tripId: $0.id, direction: schedule.direction,
                         serviceDay: Identity.serviceDay(for: $0.firstDate), journeyRef: "")
            }
        })
        // Reserve work before suspending so simultaneous screens cannot each
        // enqueue another four uncached lookups. A later refresh continues
        // with the remaining favourites while retaining every cached identity.
        let work = targets.sorted { $0.tripId == $1.tripId ? $0.direction < $1.direction : $0.tripId < $1.tripId }
            .compactMap { task(for: $0) }
        return await withTaskGroup(of: Identity?.self) { group in
            for task in work { group.addTask { await task.value } }
            var result = Set<Identity>()
            for await value in group { if let value { result.insert(value) } }
            return result
        }
    }

    private func task(for target: Identity) -> Task<Identity?, Never>? {
        let key = "\(target.routeId)|\(target.tripId)|\(target.direction)|\(target.serviceDay)"
        if let entry = cache[key], entry.expiresAt > now() { return Task { entry.identity } }
        if let task = pending[key] { return task }
        guard pending.count < 4 else { return nil }
        let endpoint = endpoint, loader = loader, limiter = limiter
        let task = Task<Identity?, Never> {
            await limiter.acquire()
            let result: Identity?
            do {
                try Task.checkCancellation()
                var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
                components.queryItems = [URLQueryItem(name: "VehicleJourneyId", value: String(target.tripId)), URLQueryItem(name: "Lang", value: "fr")]
                var request = URLRequest(url: components.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                let (data, response) = try await loader(request)
                result = response.statusCode == 200 ? Self.identity(data: data, target: target) : nil
            } catch { result = nil }
            await limiter.release()
            self.complete(key: key, identity: result)
            return result
        }
        pending[key] = task
        return task
    }

    private func complete(key: String, identity result: Identity?) {
        pending[key] = nil
        cache[key] = Entry(identity: result, expiresAt: now().addingTimeInterval(result == nil ? 60 : 86400))
        if cache.count > 256, let oldest = cache.min(by: { $0.value.expiresAt < $1.value.expiresAt })?.key { cache[oldest] = nil }
    }

    static func identity(data: Data, target: Identity) -> Identity? {
        guard IDFMPrimIdentity.lineRef(routeId: target.routeId) != nil,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["StatusCode"] as? Int == 200, let body = root["Data"] as? [String: Any],
              body["Id"] as? Int == target.tripId,
              body["JourneyDirection"] as? Int == target.direction else { return nil }
        let code = (body["Code"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let operatorCode = (body["OperatorJourneyId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code == nil || operatorCode == nil || code == operatorCode,
              let canonical = operatorCode ?? code, canonical.hasPrefix("IDFM:"), canonical.count > 5,
              canonical.utf8.count <= 512, !canonical.contains(where: { $0.isWhitespace || $0.isNewline }) else { return nil }
        return Identity(routeId: target.routeId, tripId: target.tripId, direction: target.direction,
                        serviceDay: target.serviceDay, journeyRef: "transit:" + canonical)
    }
}
#endif
