import CoreLocation
import Foundation

enum WidgetTimeDisplay: Hashable, Codable {
    case minutes(Int)
    case clock(String)
    case atStop
    case approaching
    case cancelled(displayTime: String, reason: String?)
    case skipped(displayTime: String, reason: String?)
}

struct WidgetDeparture: Identifiable, Hashable, Codable {
    let networkId: String
    let tripId: String
    let lineName: String
    let direction: String?
    let routeColorHex: String?
    let timeDisplay: WidgetTimeDisplay
    let sortKey: Int
    /// Minutes de retard (>0 retard, <0 avance). 0 si inconnu ou à l'heure.
    let delayMinutes: Int
    /// Vrai si le temps réel a confirmé "à l'heure" (GTFS-RT onTime).
    let isOnTime: Bool
    /// Heure effective absolue (programmée + retard). Nil pour les cas spéciaux (annulé, atStop sans heure).
    let effectiveDate: Date?
    /// Heure affichée en format horloge "HH:mm" (heure effective).
    let clockString: String
    var realtimeObservedAt: Date? = nil
    var realtimeValidUntil: Date? = nil
    var gtfsDepartureKey: String? = nil
    var theoreticalDate: Date? = nil
    var theoreticalClock: String? = nil

    var id: String { gtfsDepartureKey ?? "\(networkId)|\(tripId)-\(sortKey)" }

    var directionLabel: String {
        guard let direction, !direction.isEmpty else { return lineName }
        return direction
    }

    /// Recalcule le timeDisplay en fonction de la date courante `now`.
    /// Retourne nil si le départ est passé de plus de 30 secondes.
    func recomputed(at now: Date) -> WidgetDeparture? {
        if let theoreticalDate, let theoreticalClock,
           (realtimeValidUntil.map { now >= $0 } == true
            || realtimeObservedAt.map { $0 > now || now.timeIntervalSince($0) > 120 } == true) {
            return WidgetDeparture(networkId: networkId, tripId: tripId, lineName: lineName, direction: direction,
                routeColorHex: routeColorHex, timeDisplay: .clock(theoreticalClock), sortKey: Int(theoreticalDate.timeIntervalSince1970),
                delayMinutes: 0, isOnTime: false, effectiveDate: theoreticalDate, clockString: theoreticalClock,
                gtfsDepartureKey: gtfsDepartureKey).recomputed(at: now)
        }
        if let expiry = realtimeValidUntil, now >= expiry { return nil }
        if let observed = realtimeObservedAt,
           observed > now || now.timeIntervalSince(observed) > 120 { return nil }
        // Annulations et arrêts non desservis restent visibles
        if case .cancelled = timeDisplay { return self }
        if case .skipped = timeDisplay { return self }
        // À quai : garder 90 secondes max
        if case .atStop = timeDisplay {
            guard let d = effectiveDate, d.timeIntervalSince(now) > -90 else {
                // Si pas de date, garder quand même (on ne sait pas)
                if effectiveDate == nil { return self }
                return nil
            }
            return self
        }
        guard let d = effectiveDate else { return self }
        let secs = d.timeIntervalSince(now)
        // Filtrer si passé de plus de 30s
        if secs < -30 { return nil }

        let newDisplay: WidgetTimeDisplay
        if secs <= 30 {
            newDisplay = IDFMTransportSource.matches(networkId) ? .minutes(0) : .approaching
        } else {
            let mins = Int(ceil(secs / 60))
            newDisplay = mins < 60 ? .minutes(mins) : .clock(clockString)
        }
        return WidgetDeparture(
            networkId: networkId, tripId: tripId, lineName: lineName, direction: direction,
            routeColorHex: routeColorHex, timeDisplay: newDisplay,
            sortKey: sortKey, delayMinutes: delayMinutes, isOnTime: isOnTime,
            effectiveDate: effectiveDate, clockString: clockString,
            realtimeObservedAt: realtimeObservedAt, realtimeValidUntil: realtimeValidUntil,
            gtfsDepartureKey: gtfsDepartureKey, theoreticalDate: theoreticalDate, theoreticalClock: theoreticalClock
        )
    }
}

enum WidgetScheduleFetcher {
    private enum RTState {
        case theoretical
        case onTime
        case delayed(Int)
        case cancelled(String?)
        case skipped(String?)
    }

    private struct RawDeparture {
        let networkId: String
        let tripId: String
        let routeId: String
        let stopId: String
        let stopSequence: Int?
        let tripHeadsign: String?
        let routeShortName: String?
        let routeColorHex: String?
        let routeType: Int
        let scheduledTime: String
        var scheduledDate: Date? = nil
        var gtfsServiceDate: String? = nil
        var gtfsTimeZone: String? = nil
        var realtimeObservedAt: Date? = nil
        var realtimeValidUntil: Date? = nil
        var manualUnavailable = false
        var rt: RTState = .theoretical
        var delayMinutes: Int = 0
        var isAtStop: Bool = false

        var lineName: String {
            (routeShortName?.isEmpty == false) ? (routeShortName ?? routeId) : routeId
        }

        var scheduledDisplay: String {
            if let scheduledDate, let gtfsTimeZone { return WidgetScheduleFetcher.clock(scheduledDate, timeZone: gtfsTimeZone) }
            return WidgetScheduleFetcher.formatClock(scheduledTime)
        }

        var effectiveDisplay: String {
            if let scheduledDate, let gtfsTimeZone {
                return WidgetScheduleFetcher.clock(scheduledDate.addingTimeInterval(Double(delayMinutes * 60)), timeZone: gtfsTimeZone)
            }
            guard delayMinutes != 0 else { return scheduledDisplay }
            let p = scheduledTime.split(separator: ":").compactMap { Int($0) }
            guard p.count >= 2 else { return scheduledDisplay }
            let total = (p[0] % 24) * 60 + p[1] + delayMinutes
            return String(format: "%02d:%02d", (total / 60) % 24, total % 60)
        }

        var effectiveSortKey: Int {
            let now = Date()
            if let seconds = secondsFromNow(now: now) { return Int(now.timeIntervalSince1970 + seconds) }
            let p = scheduledTime.split(separator: ":").compactMap { Int($0) }
            guard p.count >= 2 else { return Int.max }
            return (p[0] % 24) * 3600 + p[1] * 60 + (p.count > 2 ? p[2] : 0) + delayMinutes * 60
        }

        func secondsFromNow(now: Date) -> Double? {
            if let scheduledDate { return scheduledDate.addingTimeInterval(Double(delayMinutes * 60)).timeIntervalSince(now) }
            let p = scheduledTime.split(separator: ":").compactMap { Int($0) }
            guard p.count >= 2 else { return nil }
            var comps = Calendar.current.dateComponents([.year, .month, .day], from: now)
            comps.hour = p[0] % 24
            comps.minute = p[1]
            comps.second = p.count > 2 ? p[2] : 0
            guard let sched = Calendar.current.date(from: comps) else { return nil }
            return sched.addingTimeInterval(Double(delayMinutes * 60)).timeIntervalSince(now)
        }
    }

    private struct TripRow: Decodable {
        let tripId: String?
        let departureTime: String?
        let routeShortName: String?
        let routeId: String?
        let routeColor: String?
        let routeType: Int?
        let tripHeadsign: String?
        let stopId: String?
        let stopSequence: Int?
    }

    private struct StopRow: Decodable {
        let stopId: String
        let stopLat: Double?
        let stopLon: Double?
        let parentStation: String?
    }

    /// Ligne HDF Cityway (KO2 / TRIO / RIO4) : `6046301` → GTFS `60:46301`.
    private static func gtfsStopIdCandidates(from raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var ids = [trimmed]
        if !trimmed.contains(":"),
           trimmed.count >= 4,
           trimmed.unicodeScalars.allSatisfy({ CharacterSet.decimalDigits.contains($0) }) {
            let deptEnd = trimmed.index(trimmed.startIndex, offsetBy: 2)
            let colonId = "\(trimmed[..<deptEnd]):\(trimmed[deptEnd...])"
            ids.append(colonId)
            ids.append("STOPAREA:\(colonId)")
        }
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }

    private static func fetchStopRow(networkId: String, stopId rawStopId: String) async -> StopRow? {
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) {
                guard let row = try await GTFSAppDataService.shared.stops(networkId: networkId).first(where: { $0.stopId == rawStopId }) else { return nil }
                return StopRow(stopId: row.stopId, stopLat: row.stopLat, stopLon: row.stopLon, parentStation: row.parentStation)
            }
        } catch { return nil }
        for id in gtfsStopIdCandidates(from: rawStopId) {
            let rows: [StopRow] = (try? await SupabaseService.shared.fetch(
                from: "stops",
                query: ["network_id": "eq.\(networkId)", "stop_id": "eq.\(id)"],
                select: "stop_id,stop_lat,stop_lon,parent_station",
                limit: 1
            )) ?? []
            if let row = rows.first { return row }
        }
        return nil
    }

    struct FetchResult {
        let departures: [WidgetDeparture]
        /// Réseaux présents dans le hub (même sans départ imminent).
        let hubNetworkIds: Set<String>
        var statusMessage: String? = nil
    }

    static func fetchDepartures(
        networkId: String,
        stopId: String,
        stopName: String,
        limit: Int = 5
    ) async -> [WidgetDeparture] {
        await fetchDeparturesWithHub(
            networkId: networkId,
            stopId: stopId,
            stopName: stopName,
            limit: limit
        ).departures
    }

    static func fetchDeparturesWithHub(
        networkId: String,
        stopId: String,
        stopName: String,
        limit: Int = 5
    ) async -> FetchResult {
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) {
                return try await fetchPublishedDeparturesWithHub(networkId: networkId, stopId: stopId,
                                                                 stopName: stopName, limit: limit)
            }
        } catch {
            return FetchResult(departures: [], hubNetworkIds: [networkId], statusMessage: "Horaires momentanément indisponibles")
        }
        // PRIM resolves the physical Cityway stop through public API metadata.
        // Never send these identifiers into GTFS or the transport database.
        if IDFMTransportSource.matches(networkId) {
            let departures = await fetchIDFMDepartures(stopId: stopId, limit: limit)
            return FetchResult(departures: departures, hubNetworkIds: [networkId])
        }
        let stopCoordinate = await resolveStopCoordinate(
            networkId: networkId,
            stopId: stopId,
            stopName: stopName
        )

        if let stopCoordinate {
            let collocated = await resolveCollocatedStops(
                networkId: networkId,
                stopId: stopId,
                stopName: stopName,
                coordinate: stopCoordinate
            )
            let hubNetworkIds = Set(collocated.map(\.networkId))
            let uniqueNetworks = Set(collocated.map { SupabaseService.normalizedNetworkId($0.networkId) })
            if collocated.count > 1 || uniqueNetworks.count > 1 {
                let departures = await fetchCollocatedDepartures(
                    collocatedStops: collocated,
                    anchorCoordinate: stopCoordinate,
                    primaryNetworkId: networkId,
                    primaryStopId: stopId,
                    limit: limit
                )
                return FetchResult(departures: departures, hubNetworkIds: hubNetworkIds)
            }
        }

        let departures = await fetchSingleNetworkDepartures(
            networkId: networkId,
            stopId: stopId,
            stopName: stopName,
            limit: limit
        )
        return FetchResult(departures: departures, hubNetworkIds: [networkId])
    }

    private static func fetchIDFMDepartures(stopId: String, limit: Int) async -> [WidgetDeparture] {
        guard let snapshot = try? await IDFMPrimService.shared.stopSnapshot(citywayStopId: stopId) else { return [] }
        let routes = await IDFMTransportService.shared.cachedRoutes() ?? []
        let now = Date()
        let format = DateFormatter()
        format.locale = Locale(identifier: "fr_FR")
        format.timeZone = TimeZone(identifier: "Europe/Paris")
        format.dateFormat = "HH:mm"
        let calls = snapshot.freshCalls(at: now).filter { call in
            guard let date = call.expectedDeparture ?? call.expectedArrival ?? call.aimedDeparture ?? call.aimedArrival else { return false }
            return date >= now.addingTimeInterval(-30) && date <= now.addingTimeInterval(6 * 3600)
        }.sorted {
            ($0.expectedDeparture ?? $0.expectedArrival ?? $0.aimedDeparture ?? $0.aimedArrival!)
                < ($1.expectedDeparture ?? $1.expectedArrival ?? $1.aimedDeparture ?? $1.aimedArrival!)
        }
        return calls.prefix(max(0, min(limit, 20))).compactMap { call in
            guard let expected = call.expectedDeparture ?? call.expectedArrival ?? call.aimedDeparture ?? call.aimedArrival,
                  let routeId = IDFMPrimIdentity.routeId(lineRef: call.lineRef),
                  let stamp = call.sourceRecordedAt else { return nil }
            let route = routes.first { $0.routeId == routeId }
            let clock = format.string(from: expected)
            let aimed = call.expectedDeparture != nil ? call.aimedDeparture : call.aimedArrival
            let delta = aimed.flatMap { aimed -> Int? in
                guard let prediction = call.expectedDeparture ?? call.expectedArrival else { return nil }
                let minutes = Int((prediction.timeIntervalSince(aimed) / 60).rounded())
                return abs(minutes) <= 120 ? minutes : nil
            }
            let display: WidgetTimeDisplay
            if call.isCancelled == true { display = .cancelled(displayTime: clock, reason: "Passage supprimé") }
            else if call.vehicleAtStop == true { display = .atStop }
            else { display = .clock(clock) }
            let value = WidgetDeparture(networkId: "IDFM", tripId: call.id,
                lineName: route?.routeShortName ?? String(routeId.dropFirst(5)), direction: call.destination,
                routeColorHex: route?.routeColor, timeDisplay: display,
                sortKey: Int(expected.timeIntervalSince1970), delayMinutes: delta ?? 0,
                isOnTime: delta == 0, effectiveDate: expected, clockString: clock,
                realtimeObservedAt: stamp, realtimeValidUntil: min(snapshot.expiresAt, stamp.addingTimeInterval(120)))
            return value.recomputed(at: now)
        }
    }

    // MARK: - Collocated (multi-réseaux / hub par rayon)

    /// Rayon de recherche autour de l'arrêt favori (aligné sur la carte interactive).
    private static let collocatedFetchRadiusMeters: CLLocationDistance = 200
    /// Regroupe tous les arrêts dans ce rayon (noms différents OK : « Gare », « Gare routière », etc.).
    private static let hubGroupRadiusMeters: CLLocationDistance = 200
    private static let sameNameExpansionRadiusMeters: CLLocationDistance = 200

    private static func resolveCollocatedStops(
        networkId: String,
        stopId: String,
        stopName: String,
        coordinate: CLLocationCoordinate2D
    ) async -> [BusStop] {
        let anchor = fallbackBusStop(
            networkId: networkId,
            stopId: stopId,
            stopName: stopName,
            coordinate: coordinate
        )

        let nearby: [BusStop]
        do {
            nearby = try await SupabaseService.shared.fetchBusStopsInHubRadius(
                coordinate: coordinate,
                radiusMeters: collocatedFetchRadiusMeters
            )
        } catch {
            return [anchor]
        }

        guard !nearby.isEmpty else { return [anchor] }

        let origin = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)

        var grouped: [BusStop] = nearby.filter { stop in
            CLLocation(latitude: stop.stopLat, longitude: stop.stopLon)
                .distance(from: origin) <= hubGroupRadiusMeters
        }

        if !grouped.contains(where: {
            $0.stopId == stopId && $0.networkId == networkId
        }) {
            grouped.append(anchor)
        }

        var seen = Set<String>()
        return grouped.filter { stop in
            seen.insert("\(stop.networkId)|\(stop.stopId)").inserted
        }
    }

    private static func fallbackBusStop(
        networkId: String,
        stopId: String,
        stopName: String,
        coordinate: CLLocationCoordinate2D
    ) -> BusStop {
        BusStop(
            stopId: stopId,
            networkId: networkId,
            stopName: stopName,
            stopLat: coordinate.latitude,
            stopLon: coordinate.longitude,
            stopCode: nil,
            locationType: nil,
            parentStation: nil
        )
    }

    private static func fetchCollocatedDepartures(
        collocatedStops: [BusStop],
        anchorCoordinate: CLLocationCoordinate2D,
        primaryNetworkId: String,
        primaryStopId: String,
        limit: Int
    ) async -> [WidgetDeparture] {
        let now = Date()
        let todayLoad = Calendar.current.isDateInToday(now)
        let startTime = computeStartTime(now: now, todayLoad: todayLoad)
        let grouped = Dictionary(grouping: collocatedStops, by: \.networkId)
        let anchor = CLLocation(latitude: anchorCoordinate.latitude, longitude: anchorCoordinate.longitude)

        var merged: [RawDeparture] = []
        await withTaskGroup(of: [RawDeparture].self) { group in
            for (_, stops) in grouped {
                guard let apiNetworkId = stops.first?.networkId else { continue }
                let primaryForNetwork: String
                if apiNetworkId == primaryNetworkId {
                    primaryForNetwork = primaryStopId
                } else {
                    primaryForNetwork = stops.min {
                        CLLocation(latitude: $0.stopLat, longitude: $0.stopLon).distance(from: anchor)
                            < CLLocation(latitude: $1.stopLat, longitude: $1.stopLon).distance(from: anchor)
                    }?.stopId ?? stops.first?.stopId ?? primaryStopId
                }
                group.addTask {
                    await fetchNetworkRawDepartures(
                        networkId: apiNetworkId,
                        stops: stops,
                        primaryStopId: primaryForNetwork,
                        startTime: startTime,
                        now: now,
                        todayLoad: todayLoad,
                        rtLimit: max(limit * 3, 15)
                    )
                }
            }
            for await batch in group {
                merged.append(contentsOf: batch)
            }
        }

        var seen = Set<String>()
        let deduped = merged
            .sorted { $0.effectiveSortKey < $1.effectiveSortKey }
            .filter { seen.insert(departureIdentity($0)).inserted }
        return selectBalancedDepartures(from: deduped, limit: limit)
            .map { toWidgetDeparture($0, now: now, todayLoad: todayLoad) }
    }

    /// Garantit au moins quelques départs par réseau avant la coupe globale.
    private static func selectBalancedDepartures(from sorted: [RawDeparture], limit: Int) -> [RawDeparture] {
        let networks = Set(sorted.map(\.networkId))
        guard networks.count > 1, limit > networks.count else {
            return Array(sorted.prefix(limit))
        }

        let minPerNetwork = min(3, max(1, limit / networks.count))
        var picked: [RawDeparture] = []
        var pickedKeys = Set<String>()
        var perNetworkCount = Dictionary(uniqueKeysWithValues: networks.map { ($0, 0) })

        for netId in networks.sorted() {
            for dep in sorted where dep.networkId == netId {
                let key = departureIdentity(dep)
                guard pickedKeys.insert(key).inserted else { continue }
                picked.append(dep)
                perNetworkCount[netId, default: 0] += 1
                if perNetworkCount[netId, default: 0] >= minPerNetwork { break }
            }
        }

        for dep in sorted {
            guard picked.count < limit else { break }
            let key = departureIdentity(dep)
            guard pickedKeys.insert(key).inserted else { continue }
            picked.append(dep)
        }

        return picked.sorted { $0.effectiveSortKey < $1.effectiveSortKey }
    }

    private static func fetchSingleNetworkDepartures(
        networkId: String,
        stopId: String,
        stopName: String,
        limit: Int
    ) async -> [WidgetDeparture] {
        let now = Date()
        let todayLoad = Calendar.current.isDateInToday(now)
        let startTime = computeStartTime(now: now, todayLoad: todayLoad)
        let coordinate = await resolveStopCoordinate(
            networkId: networkId,
            stopId: stopId,
            stopName: stopName
        ) ?? CLLocationCoordinate2D(latitude: 0, longitude: 0)

        let raw = await fetchNetworkRawDepartures(
            networkId: networkId,
            stops: [fallbackBusStop(
                networkId: networkId,
                stopId: stopId,
                stopName: stopName,
                coordinate: coordinate
            )],
            primaryStopId: stopId,
            startTime: startTime,
            now: now,
            todayLoad: todayLoad,
            rtLimit: max(limit * 2, 10)
        )

        return dedupeRawDepartures(raw, primaryStopId: stopId)
            .prefix(limit)
            .map { toWidgetDeparture($0, now: now, todayLoad: todayLoad) }
    }

    private static func fetchNetworkRawDepartures(
        networkId: String,
        stops: [BusStop],
        primaryStopId: String,
        startTime: String,
        now: Date,
        todayLoad: Bool,
        rtLimit: Int
    ) async -> [RawDeparture] {
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) {
                return try await fetchPublishedRawDepartures(networkId: networkId, stops: stops,
                    primaryStopId: primaryStopId, now: now, rtLimit: rtLimit)
            }
        } catch { return [] }
        let iso = isoDate(from: now)
        var stopIds = Set(stops.map(\.stopId))
        stopIds.formUnion(gtfsStopIdCandidates(from: primaryStopId))
        for stop in stops {
            stopIds.formUnion(gtfsStopIdCandidates(from: stop.stopId))
        }
        // Un seul nom d'arrêt (celui du primary), comme StopScheduleView — évite les doublons
        // quand plusieurs quais du hub ont des noms différents pour le même réseau.
        let primaryStop = stops.first(where: { $0.stopId == primaryStopId }) ?? stops.first
        if let primaryStop, !primaryStop.stopName.isEmpty {
            let expanded = await expandStopIdsWithinNetwork(
                networkId: networkId,
                stopIds: Array(stopIds),
                stopName: primaryStop.stopName
            )
            stopIds.formUnion(expanded)
        }
        let resolvedStopIds = Array(stopIds)

        async let cancelTask: [CancelledTrip] = (try? await SupabaseService.shared.fetch(
            from: "cancelled_trips",
            query: ["network_id": "eq.\(networkId)", "cancellation_date": "eq.\(iso)"],
            select: "trip_id,reason"
        )) ?? []
        async let delayTask: [DelayedTrip] = (try? await SupabaseService.shared.fetch(
            from: "delayed_trips",
            query: ["network_id": "eq.\(networkId)", "delay_date": "eq.\(iso)"],
            select: "trip_id,delay_minutes,reason"
        )) ?? []
        async let suppressionTask = ManualStopSuppressionLookup.load(networkId: networkId, date: now)

        let (cancelled, delayed, suppression) = await (cancelTask, delayTask, suppressionTask)
        let cancelledMap = cancelled.dictionaryByTripId()
        let delayedMap = delayed.dictionaryByTripId()
        let suppressionLookup = suppression.lookup

        let stopCoordinate: CLLocationCoordinate2D? = {
            guard let stop = stops.first(where: { $0.stopId == primaryStopId }) ?? stops.first else { return nil }
            return CLLocationCoordinate2D(latitude: stop.stopLat, longitude: stop.stopLon)
        }()

        if todayLoad {
            async let vp = VehicleRealtimeService.fetchVehiclePositions(networkId: networkId)
            async let ts = VehicleRealtimeService.fetchAllTripSnapshots(networkId: networkId)
            _ = await (vp, ts)
        }

        let candidateStopIds = Set(resolvedStopIds)
        var raw = await fetchScheduleViaRPC(
            networkId: networkId,
            stopIds: resolvedStopIds,
            primaryStopId: primaryStopId,
            startTime: startTime,
            now: now,
            todayLoad: todayLoad,
            cancelledMap: cancelledMap,
            delayedMap: delayedMap,
            suppressionLookup: suppressionLookup,
            candidateStopIds: candidateStopIds
        )

        if todayLoad, !raw.isEmpty {
            let enriched = await fetchAndApplyRealtimeWithTimeout(
                departures: Array(raw.prefix(rtLimit)),
                networkId: networkId,
                stopCoordinate: stopCoordinate,
                delayedMap: delayedMap,
                suppressionLookup: suppressionLookup,
                candidateStopIds: candidateStopIds
            )
            mergeRT(enriched, into: &raw, delayedMap: delayedMap)
        }

        // Réappliquer après le temps réel (comme StopScheduleView.refreshManual…)
        for idx in raw.indices {
            applyAdminFlags(
                to: &raw[idx],
                candidateStopIds: candidateStopIds,
                cancelledMap: cancelledMap,
                delayedMap: delayedMap,
                suppressionLookup: suppressionLookup
            )
        }

        return dedupeRawDepartures(raw, primaryStopId: primaryStopId)
    }

    private static func tripCacheKey(tripId: String, networkId: String) -> String {
        "\(networkId)|\(tripId)"
    }

    private static func departureIdentity(_ departure: RawDeparture) -> String {
        guard let day = departure.gtfsServiceDate else { return tripCacheKey(tripId: departure.tripId, networkId: departure.networkId) }
        return "\(departure.networkId)|\(day)|\(departure.tripId)|\(departure.stopId)|\(departure.stopSequence.map(String.init) ?? "")"
    }

    /// Même ligne / même horaire / même direction via des trip_id ou quais différents (hub multi-réseaux).
    private static func departureServiceKey(_ dep: RawDeparture) -> String {
        let headsign = dep.tripHeadsign?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased() ?? ""
        return "\(SupabaseService.normalizedNetworkId(dep.networkId))|\(dep.routeId)|\(dep.scheduledTime)|\(headsign)"
    }

    private static func dedupeRawDepartures(
        _ departures: [RawDeparture],
        primaryStopId: String
    ) -> [RawDeparture] {
        let sorted = departures.sorted { a, b in
            if a.effectiveSortKey != b.effectiveSortKey {
                return a.effectiveSortKey < b.effectiveSortKey
            }
            if a.stopId == primaryStopId && b.stopId != primaryStopId { return true }
            if b.stopId == primaryStopId && a.stopId != primaryStopId { return false }
            return a.tripId < b.tripId
        }
        var seenTripIds = Set<String>()
        var seenServices = Set<String>()
        var result: [RawDeparture] = []
        result.reserveCapacity(sorted.count)
        for dep in sorted {
            let tripKey = departureIdentity(dep)
            if seenTripIds.contains(tripKey) { continue }
            if dep.gtfsServiceDate == nil && seenServices.contains(departureServiceKey(dep)) { continue }
            seenTripIds.insert(tripKey)
            seenServices.insert(departureServiceKey(dep))
            result.append(dep)
        }
        return result
    }

    private static func expandStopIdsWithinNetwork(
        networkId: String,
        stopIds: [String],
        stopName: String
    ) async -> [String] {
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) {
                let catalogue = try await GTFSAppDataService.shared.stops(networkId: networkId)
                return publishedStopIds(in: catalogue, requested: stopIds)
            }
        } catch { return [] }
        let rawAnchor = stopIds.first
        guard let rawAnchor else { return stopIds }

        var expanded = Set(stopIds)
        for id in stopIds {
            expanded.formUnion(gtfsStopIdCandidates(from: id))
        }

        guard let anchor = await fetchStopRow(networkId: networkId, stopId: rawAnchor) else {
            return Array(expanded)
        }
        expanded.insert(anchor.stopId)

        let parentId: String? = {
            if anchor.stopId.hasPrefix("STOPAREA:") { return anchor.stopId }
            if rawAnchor.hasPrefix("STOPAREA:") { return rawAnchor }
            let p = anchor.parentStation?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return p.isEmpty ? nil : p
        }()
        if let parentId {
            expanded.insert(parentId)
            let siblings: [StopRow] = (try? await SupabaseService.shared.fetch(
                from: "stops",
                query: [
                    "network_id": "eq.\(networkId)",
                    "parent_station": "eq.\(parentId)",
                ],
                select: "stop_id,stop_lat,stop_lon,parent_station",
                limit: 50
            )) ?? []
            expanded.formUnion(siblings.map(\.stopId))
        }

        guard let lat = anchor.stopLat, let lon = anchor.stopLon else {
            return Array(expanded)
        }

        let canonicalName = stopName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !canonicalName.isEmpty else { return Array(expanded) }

        let rows: [StopRow] = (try? await SupabaseService.shared.fetch(
            from: "stops",
            query: ["network_id": "eq.\(networkId)", "stop_name": "eq.\(canonicalName)"],
            select: "stop_id,stop_lat,stop_lon,parent_station",
            limit: 500
        )) ?? []

        let origin = CLLocation(latitude: lat, longitude: lon)
        let nearby = rows.filter { row in
            if expanded.contains(row.stopId) { return true }
            guard let rLat = row.stopLat, let rLon = row.stopLon else { return false }
            return origin.distance(from: CLLocation(latitude: rLat, longitude: rLon)) <= sameNameExpansionRadiusMeters
        }.map(\.stopId)
        expanded.formUnion(nearby)
        return Array(expanded)
    }

    // MARK: - Stop coordinate

    private static func resolveStopCoordinate(
        networkId: String,
        stopId: String,
        stopName: String,
        rows: [StopRow]? = nil
    ) async -> CLLocationCoordinate2D? {
        let candidates = Set(gtfsStopIdCandidates(from: stopId))
        if let rows,
           let me = rows.first(where: { candidates.contains($0.stopId) }),
           let lat = me.stopLat, let lon = me.stopLon {
            return CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
        guard let me = await fetchStopRow(networkId: networkId, stopId: stopId),
              let lat = me.stopLat, let lon = me.stopLon else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    // MARK: - Schedule RPC

    private static func fetchScheduleViaRPC(
        networkId: String,
        stopIds: [String],
        primaryStopId: String,
        startTime: String,
        now: Date,
        todayLoad: Bool,
        cancelledMap: [String: String],
        delayedMap: [String: DelayedTrip],
        suppressionLookup: [String: ManualStopSuppressionInfo],
        candidateStopIds: Set<String>
    ) async -> [RawDeparture] {
        if await BusScheduleService.shared.supportsStorage(networkId: networkId) {
            do {
                let resolved = try await BusScheduleService.shared.fetchResolvedDepartures(
                    networkId: networkId,
                    stopIds: stopIds,
                    primaryStopId: primaryStopId,
                    date: now,
                    startTime: startTime,
                    includeOvernightFromPreviousDay: todayLoad,
                    screen: "Widget"
                )
                return resolved.compactMap { row -> RawDeparture? in
                    let dep = row.departure
                    var raw = RawDeparture(
                        networkId: networkId,
                        tripId: dep.tripId,
                        routeId: dep.routeId,
                        stopId: row.stopId,
                        stopSequence: dep.stopSequence,
                        tripHeadsign: dep.tripHeadsign,
                        routeShortName: dep.routeShortName,
                        routeColorHex: dep.routeColor,
                        routeType: dep.routeType,
                        scheduledTime: dep.departureTime
                    )
                    applyAdminFlags(
                        to: &raw,
                        candidateStopIds: candidateStopIds,
                        cancelledMap: cancelledMap,
                        delayedMap: delayedMap,
                        suppressionLookup: suppressionLookup
                    )
                    if todayLoad {
                        if case .cancelled = raw.rt { return raw }
                        if case .skipped = raw.rt { return raw }
                        if let secs = raw.secondsFromNow(now: now), secs <= -600 { return nil }
                    }
                    return raw
                }
            } catch {
                return []
            }
        }

        BusScheduleDiagnostics.record(networkId: networkId, source: .postgres, screen: "Widget")
        let cal = Calendar.current
        let dayOfWeek = cal.component(.weekday, from: now) - 1
        let dateCompact = WidgetDateFormatters.yyyyMMdd.string(from: now)
        let ids = stopIds.isEmpty ? [primaryStopId] : stopIds

        async let todayTask: [TripRow] = (try? await SupabaseService.shared.rpc(
            "stop_schedule_get_trips",
            params: [
                "p_network_id": networkId,
                "p_stop_ids": ids,
                "p_current_time": startTime,
                "p_current_date": dateCompact,
                "p_day_of_week": dayOfWeek
            ]
        )) ?? []

        let yesterday = cal.date(byAdding: .day, value: -1, to: now) ?? now
        let yesterdayCompact = WidgetDateFormatters.yyyyMMdd.string(from: yesterday)
        let yesterdayDow = cal.component(.weekday, from: yesterday) - 1

        async let overnightTask: [TripRow] = (try? await SupabaseService.shared.rpc(
            "stop_schedule_get_trips",
            params: [
                "p_network_id": networkId,
                "p_stop_ids": ids,
                "p_current_time": "00:00:00",
                "p_current_date": yesterdayCompact,
                "p_day_of_week": yesterdayDow
            ]
        )) ?? []

        let (todayRows, overnightRows) = await (todayTask, overnightTask)
        let overnight = overnightRows.filter {
            guard let t = $0.departureTime,
                  let h = Int(t.split(separator: ":").first ?? "") else { return false }
            return h >= 24
        }

        return (overnight + todayRows).compactMap { row -> RawDeparture? in
            guard let tripId = row.tripId,
                  let time = row.departureTime,
                  let routeId = row.routeId,
                  (row.routeType ?? 0) != 715 else { return nil }

            var dep = RawDeparture(
                networkId: networkId,
                tripId: tripId,
                routeId: routeId,
                stopId: row.stopId ?? primaryStopId,
                stopSequence: row.stopSequence,
                tripHeadsign: row.tripHeadsign,
                routeShortName: row.routeShortName,
                routeColorHex: row.routeColor,
                routeType: row.routeType ?? 3,
                scheduledTime: time
            )

            applyAdminFlags(
                to: &dep,
                candidateStopIds: candidateStopIds,
                cancelledMap: cancelledMap,
                delayedMap: delayedMap,
                suppressionLookup: suppressionLookup
            )

            if todayLoad {
                if case .cancelled = dep.rt {
                    // keep cancelled trips
                } else if case .skipped = dep.rt {
                    // keep manually suppressed stops
                } else if let secs = dep.secondsFromNow(now: now), secs <= -600 {
                    return nil
                }
            }
            return dep
        }
    }

    // MARK: - Published GTFS

    private static func fetchPublishedDeparturesWithHub(networkId: String, stopId: String,
                                                         stopName: String, limit: Int) async throws -> FetchResult {
        let source = GTFSAppDataService.shared
        let requestedId = stopId
        let stopId: String
        if IDFMTransportSource.matches(networkId) {
            guard let identity = IDFMPublishedGTFSIdentity.stop(requestedId) else { throw GTFSAppDataError.inconsistentData }
            stopId = identity.stopId
        } else { stopId = requestedId }
        let catalogue = try await source.stops(networkId: networkId)
        guard let stop = catalogue.first(where: { $0.stopId == stopId }) else { throw GTFSAppDataError.inconsistentData }
        let anchor = fallbackBusStop(networkId: networkId, stopId: stopId, stopName: stop.stopName ?? stopName,
            coordinate: CLLocationCoordinate2D(latitude: stop.stopLat ?? 0, longitude: stop.stopLon ?? 0))
        let nearby: [BusStop]
        if let lat = stop.stopLat, let lon = stop.stopLon {
            nearby = await resolveCollocatedStops(networkId: networkId, stopId: stopId, stopName: stopName,
                                                  coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon))
        } else { nearby = [anchor] }
        let grouped = Dictionary(grouping: nearby, by: \.networkId)
        let now = Date()
        var departures: [RawDeparture] = []
        for (network, stops) in grouped {
            let primary = network == networkId ? stopId : stops[0].stopId
            if try await GTFSAppSource.resolve(networkId: network) {
                departures += try await fetchPublishedRawDepartures(networkId: network, stops: stops,
                    primaryStopId: primary, now: now, rtLimit: min(30, max(10, limit * 2)))
            } else {
                departures += await fetchNetworkRawDepartures(networkId: network, stops: stops, primaryStopId: primary,
                    startTime: computeStartTime(now: now, todayLoad: true), now: now, todayLoad: true, rtLimit: max(10, limit * 2))
            }
        }
        let sorted = dedupeRawDepartures(departures, primaryStopId: stopId)
        let warning = sorted.contains(where: \.manualUnavailable)
            ? "Actualisation des perturbations indisponible" : nil
        return FetchResult(departures: selectBalancedDepartures(from: sorted, limit: max(0, min(limit, 20)))
            .map { toWidgetDeparture($0, now: now, todayLoad: true) }, hubNetworkIds: Set(grouped.keys), statusMessage: warning)
    }

    private static func publishedStopIds(in catalogue: [GTFSPrototypeStop], requested: [String]) -> [String] {
        let exact = catalogue.filter { requested.contains($0.stopId) }
        var ids = Set(exact.map(\.stopId))
        for anchor in exact {
            let parent = anchor.parentStation.flatMap { $0.isEmpty ? nil : $0 } ?? anchor.stopId
            ids.formUnion(catalogue.filter { $0.parentStation == parent || $0.stopId == parent }.map(\.stopId))
            guard let lat = anchor.stopLat, let lon = anchor.stopLon, let name = anchor.stopName, !name.isEmpty else { continue }
            let location = CLLocation(latitude: lat, longitude: lon)
            ids.formUnion(catalogue.filter { row in
                guard row.stopName == name, let rowLat = row.stopLat, let rowLon = row.stopLon else { return false }
                return CLLocation(latitude: rowLat, longitude: rowLon).distance(from: location) <= sameNameExpansionRadiusMeters
            }.map(\.stopId))
        }
        return ids.sorted()
    }

    private struct PublishedSuppression: Decodable {
        let tripId: String
        let stopId: String
        let stopSequence: Int?
        let reason: String?
    }

    private struct PublishedFlags {
        let cancelled: [CancelledTrip]
        let delayed: [DelayedTrip]
        let suppressed: [PublishedSuppression]
    }

    private actor PublishedFlagsCache {
        static let shared = PublishedFlagsCache()
        private var values: [String: PublishedFlags] = [:]
        func get(network: String, day: String) -> PublishedFlags? { values[network + "|" + day] }
        func put(_ flags: PublishedFlags, network: String, day: String) {
            values[network + "|" + day] = flags
            while values.count > 24, let oldest = values.keys.sorted().first { values[oldest] = nil }
        }
    }

    private static func publishedFlags(networkId: String, day: String) async throws -> (PublishedFlags, Bool) {
        do {
            async let cancelled: [CancelledTrip] = SupabaseService.shared.fetch(from: "cancelled_trips",
                query: ["network_id": "eq.\(networkId)", "cancellation_date": "eq.\(day)"], select: "trip_id,reason")
            async let delayed: [DelayedTrip] = SupabaseService.shared.fetch(from: "delayed_trips",
                query: ["network_id": "eq.\(networkId)", "delay_date": "eq.\(day)"], select: "trip_id,delay_minutes,reason")
            async let suppressed: [PublishedSuppression] = SupabaseService.shared.fetch(from: "manual_stop_suppressions",
                query: ["network_id": "eq.\(networkId)", "date_from": "lte.\(day)", "date_to": "gte.\(day)"],
                select: "trip_id,stop_id,stop_sequence,reason")
            let flags = try await PublishedFlags(cancelled: cancelled, delayed: delayed, suppressed: suppressed)
            await PublishedFlagsCache.shared.put(flags, network: networkId, day: day)
            return (flags, false)
        } catch {
            try Task.checkCancellation()
            if let cached = await PublishedFlagsCache.shared.get(network: networkId, day: day) { return (cached, true) }
            throw error
        }
    }

    private static func applyPublishedFlags(_ flags: PublishedFlags, to departure: inout RawDeparture) {
        if let cancelled = flags.cancelled.first(where: { $0.tripId == departure.tripId }) {
            departure.rt = .cancelled(cancelled.reason); departure.delayMinutes = 0; departure.isAtStop = false
            departure.realtimeObservedAt = nil
            departure.realtimeValidUntil = nil
        } else if let suppressed = flags.suppressed.first(where: {
            $0.tripId == departure.tripId && $0.stopId == departure.stopId
                && ($0.stopSequence == nil || $0.stopSequence == departure.stopSequence)
        }) {
            departure.rt = .skipped(suppressed.reason); departure.delayMinutes = 0; departure.isAtStop = false
            departure.realtimeObservedAt = nil
            departure.realtimeValidUntil = nil
        } else if let delay = flags.delayed.first(where: { $0.tripId == departure.tripId }) {
            departure.rt = .delayed(delay.delayMinutes); departure.delayMinutes = delay.delayMinutes
            departure.realtimeObservedAt = nil
            departure.realtimeValidUntil = nil
        }
    }

    private static func fetchPublishedRawDepartures(networkId: String, stops: [BusStop], primaryStopId: String,
                                                     now: Date, rtLimit: Int) async throws -> [RawDeparture] {
        let source = GTFSAppDataService.shared
        let manifest = try await source.manifest(networkId: networkId)
        let catalogue = try await source.stops(networkId: networkId)
        let ids = publishedStopIds(in: catalogue, requested: [primaryStopId] + stops.map(\.stopId))
        guard !ids.isEmpty, let zone = TimeZone(identifier: manifest.timezone) else { throw GTFSAppDataError.inconsistentData }
        var feedCalendar = Calendar(identifier: .gregorian)
        feedCalendar.timeZone = zone
        var selected = feedCalendar.dateComponents([.year, .month, .day], from: now)
        selected.hour = 12
        var civil = Calendar(identifier: .gregorian)
        civil.timeZone = .current
        guard let selectedDay = civil.date(from: selected) else { throw GTFSAppDataError.inconsistentData }
        var rows: [RawDeparture] = []
        // Previous service day retains >=24h calls. Tomorrow supplies upcoming
        // departures when the widget is opened shortly before midnight.
        for offset in [-1, 0, 1] {
            guard let date = civil.date(byAdding: .day, value: offset, to: selectedDay) else { continue }
            let day = GTFSAppSource.serviceDateString(on: date)
            let departures = try await source.departures(networkId: networkId, stopIds: ids, serviceDate: day,
                                                         from: offset == -1 ? "24:00:00" : "00:00:00")
            for departure in departures {
                guard let instant = GTFSAppSource.dateFromGTFS(departure.departureTime, on: date, timeZone: manifest.timezone) else {
                    throw GTFSAppDataError.inconsistentData
                }
                guard instant >= now.addingTimeInterval(-900), instant <= now.addingTimeInterval(6 * 3600),
                      (departure.routeType ?? 3) != 715 else { continue }
                rows.append(RawDeparture(networkId: networkId, tripId: departure.tripId, routeId: departure.routeId,
                    stopId: departure.stopId, stopSequence: departure.stopSequence, tripHeadsign: departure.tripHeadsign,
                    routeShortName: departure.routeShortName, routeColorHex: departure.routeColor,
                    routeType: departure.routeType ?? 3, scheduledTime: departure.departureTime,
                    scheduledDate: instant, gtfsServiceDate: day, gtfsTimeZone: manifest.timezone))
            }
        }
        var flagsByDay: [String: PublishedFlags] = [:]
        for day in Set(rows.compactMap(\.gtfsServiceDate)) {
            let (flags, unavailable) = try await publishedFlags(networkId: networkId, day: day)
            flagsByDay[day] = flags
            for index in rows.indices where rows[index].gtfsServiceDate == day {
                applyPublishedFlags(flags, to: &rows[index]); rows[index].manualUnavailable = unavailable
            }
        }
        rows = dedupeRawDepartures(rows, primaryStopId: primaryStopId)
        rows = await applyPublishedRealtime(rows, networkId: networkId, now: now, limit: rtLimit)
        for index in rows.indices {
            if let day = rows[index].gtfsServiceDate, let flags = flagsByDay[day] { applyPublishedFlags(flags, to: &rows[index]) }
        }
        return rows.filter { row in
            if case .cancelled = row.rt { return true }
            if case .skipped = row.rt { return true }
            return (row.secondsFromNow(now: now) ?? -.infinity) >= -30
        }
    }

    /// Keep the service date and feed timezone together. An undated snapshot
    /// still cannot identify a trip ID present on two different service days.
    private static func publishedRealtimeDate(_ row: RawDeparture) -> Date? {
        guard let day = row.gtfsServiceDate,
              row.gtfsTimeZone.flatMap(TimeZone.init(identifier:)) != nil else { return nil }
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, let date = Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)) else { return nil }
        return date
    }

    private static func applyPublishedRealtime(_ input: [RawDeparture], networkId: String, now: Date, limit: Int) async -> [RawDeparture] {
        var rows = input
        let days = Dictionary(grouping: rows, by: \.tripId).mapValues { Set($0.compactMap(\.gtfsServiceDate)) }
        let candidates = rows.indices.filter { index in
            guard days[rows[index].tripId]?.count == 1, publishedRealtimeDate(rows[index]) != nil else { return false }
            if case .theoretical = rows[index].rt { return true }
            return false
        }.prefix(max(0, limit))
        guard !candidates.isEmpty else { return rows }
        let groups = Dictionary(grouping: candidates) { rows[$0].gtfsServiceDate! }
        for indices in groups.values {
            guard let first = indices.first, let date = publishedRealtimeDate(rows[first]) else { continue }
            var schedule: [String: [StopTimeEntry]] = [:]
            for index in indices {
                let row = rows[index]
                schedule[row.tripId, default: []].append(StopTimeEntry(stopId: row.stopId, arrivalTime: nil,
                    departureTime: row.scheduledTime, stopSequence: row.stopSequence, stops: nil))
            }
            let snapshots = await VehicleRealtimeService.fetchAllTripSnapshots(networkId: networkId,
                scheduledStopTimesByTripId: schedule, serviceDate: date, strictIdentifiers: true,
                serviceTimeZone: rows[first].gtfsTimeZone,
                routeId: Set(indices.map { rows[$0].routeId }).count == 1 ? rows[first].routeId : nil)
            for index in indices {
                let row = rows[index]
                guard let snapshot = snapshots[row.tripId], snapshot.isFresh(at: now), let stamp = snapshot.observedAt,
                      stamp <= now, now.timeIntervalSince(stamp) < 120 else { continue }
                let repeated = Set(rows.filter { $0.gtfsServiceDate == row.gtfsServiceDate && $0.tripId == row.tripId && $0.stopId == row.stopId }.map(\.stopSequence)).count > 1
                let skipped = repeated ? row.stopSequence.map { snapshot.skippedByStopSequence[$0] == true } == true
                    : snapshot.isStopSkipped(stopId: row.stopId, stopSequence: row.stopSequence, strictIdentifiers: true)
                if snapshot.tripCanceled { rows[index].rt = .cancelled("Passage supprimé") }
                else if skipped { rows[index].rt = .skipped("Arrêt non desservi") }
                else {
                    let delay = row.stopSequence.flatMap { snapshot.delayByStopSequence[$0] }
                        ?? (repeated ? nil : snapshot.delayByStopId[row.stopId] ?? snapshot.tripDelayMinutes)
                    guard let delay else { continue }
                    rows[index].delayMinutes = delay; rows[index].rt = delay == 0 ? .onTime : .delayed(delay)
                }
                rows[index].realtimeObservedAt = stamp
                rows[index].realtimeValidUntil = min(snapshot.expiresAt ?? stamp.addingTimeInterval(120), stamp.addingTimeInterval(120))
            }
        }
        return rows
    }

    // MARK: - Realtime

    private static func fetchAndApplyRealtimeWithTimeout(
        departures: [RawDeparture],
        networkId: String,
        stopCoordinate: CLLocationCoordinate2D?,
        delayedMap: [String: DelayedTrip],
        suppressionLookup: [String: ManualStopSuppressionInfo],
        candidateStopIds: Set<String>
    ) async -> [RawDeparture] {
        await withTaskGroup(of: [RawDeparture]?.self) { group in
            group.addTask {
                await fetchAndApplyRealtime(
                    departures: departures,
                    networkId: networkId,
                    stopCoordinate: stopCoordinate,
                    delayedMap: delayedMap,
                    suppressionLookup: suppressionLookup,
                    candidateStopIds: candidateStopIds
                )
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                return nil
            }
            for await result in group {
                group.cancelAll()
                return result ?? departures
            }
            return departures
        }
    }

    private static func fetchAndApplyRealtime(
        departures: [RawDeparture],
        networkId: String,
        stopCoordinate: CLLocationCoordinate2D?,
        delayedMap: [String: DelayedTrip],
        suppressionLookup: [String: ManualStopSuppressionInfo],
        candidateStopIds: Set<String>
    ) async -> [RawDeparture] {
        var result = departures
        let toFetch = result.filter {
            if case .theoretical = $0.rt { return true }
            return false
        }

        async let vehiclesTask = fetchVehiclesWithFallback(networkId: networkId)
        async let snapshotsTask = fetchTripSnapshots(networkId: networkId, departures: toFetch)
        let (vehicles, snapshots) = await (vehiclesTask, snapshotsTask)

        let vehicleByTripId = Dictionary(
            vehicles.compactMap { v in v.tripId.map { ($0, v) } },
            uniquingKeysWith: { first, _ in first }
        )

        for idx in result.indices {
            result[idx].isAtStop = false
            let dep = result[idx]
            if case .cancelled = dep.rt { continue }
            if case .skipped = dep.rt { continue }
            guard let v = vehicleByTripId[dep.tripId], !v.isVeryStale else { continue }

            let rawStatus = (v.currentStatus ?? "").uppercased()
            let isStopped = rawStatus.contains("STOPPED_AT") || rawStatus == "STOPPED" || rawStatus == "1"
            guard isStopped else { continue }

            let stopIdMatch = v.stopId.map { $0 == dep.stopId } ?? false
            let seqMatch = v.stopSequence.map { $0 == dep.stopSequence } ?? false
            var gpsMatch = false
            if !stopIdMatch, !seqMatch,
               let vCoord = v.coordinate, let sCoord = stopCoordinate {
                let dist = CLLocation(latitude: vCoord.latitude, longitude: vCoord.longitude)
                    .distance(from: CLLocation(latitude: sCoord.latitude, longitude: sCoord.longitude))
                gpsMatch = dist < 30
            }
            if stopIdMatch || seqMatch || gpsMatch {
                result[idx].isAtStop = true
                if case .theoretical = result[idx].rt { result[idx].rt = .onTime }
            }
        }

        for (tripId, snap) in snapshots {
            guard let snap,
                  let idx = result.firstIndex(where: { $0.tripId == tripId }),
                  !result[idx].isAtStop,
                  delayedMap[tripId] == nil,
                  ManualStopSuppressionLookup.infoForWidgetDeparture(
                      in: suppressionLookup,
                      tripId: result[idx].tripId,
                      candidateStopIds: candidateStopIds,
                      stopSequence: result[idx].stopSequence
                  ) == nil else { continue }
            if case .cancelled = result[idx].rt { continue }
            if case .skipped = result[idx].rt { continue }
            let dep = result[idx]
            let delay: Int?
            if let seq = dep.stopSequence, let d = snap.delayByStopSequence[seq] { delay = d }
            else if let d = snap.delayByStopId[dep.stopId] { delay = d }
            else { delay = snap.tripDelayMinutes }
            if let d = delay {
                result[idx].delayMinutes = d
                result[idx].rt = d == 0 ? .onTime : .delayed(d)
            }
        }

        return result
    }

    private static func fetchVehiclesWithFallback(networkId: String) async -> [ActiveVehiclePosition] {
        var vehicles = await VehicleRealtimeService.fetchVehiclePositions(networkId: networkId)
        if vehicles.isEmpty {
            vehicles = (try? await SupabaseService.shared.fetchActiveVehicles(networkId: networkId, minutesAgo: 5)) ?? []
        }
        return vehicles
    }

    private static func fetchTripSnapshots(
        networkId: String,
        departures: [RawDeparture]
    ) async -> [String: TripRealtimeSnapshot?] {
        guard !departures.isEmpty else { return [:] }

        var scheduledByTrip: [String: [StopTimeEntry]] = [:]
        scheduledByTrip.reserveCapacity(departures.count)
        for dep in departures {
            scheduledByTrip[dep.tripId] = [StopTimeEntry(
                stopId: dep.stopId,
                arrivalTime: nil,
                departureTime: dep.scheduledTime,
                stopSequence: dep.stopSequence,
                stops: nil
            )]
        }

        let all = await VehicleRealtimeService.fetchAllTripSnapshots(
            networkId: networkId,
            scheduledStopTimesByTripId: scheduledByTrip
        )

        var result: [String: TripRealtimeSnapshot?] = [:]
        result.reserveCapacity(departures.count)
        for dep in departures {
            if let snap = all[dep.tripId] {
                result[dep.tripId] = snap
            } else if let match = all.first(where: { dep.tripId.hasSuffix($0.key) || $0.key.hasSuffix(dep.tripId) }) {
                result[dep.tripId] = match.value
            } else {
                result[dep.tripId] = nil
            }
        }
        return result
    }

    private static func mergeRT(
        _ updated: [RawDeparture],
        into dest: inout [RawDeparture],
        delayedMap: [String: DelayedTrip]
    ) {
        let byId = Dictionary(updated.map { ($0.tripId, $0) }, uniquingKeysWith: { first, _ in first })
        for idx in dest.indices {
            guard let u = byId[dest[idx].tripId] else { continue }
            if delayedMap[dest[idx].tripId] != nil { continue }
            if case .cancelled = dest[idx].rt { continue }
            if case .skipped = dest[idx].rt { continue }
            dest[idx].rt = u.rt
            dest[idx].delayMinutes = u.delayMinutes
            dest[idx].isAtStop = u.isAtStop
        }
    }

    // MARK: - Admin flags (annulation / non desservi / retard manuel)

    private static func applyAdminFlags(
        to dep: inout RawDeparture,
        candidateStopIds: Set<String>,
        cancelledMap: [String: String],
        delayedMap: [String: DelayedTrip],
        suppressionLookup: [String: ManualStopSuppressionInfo]
    ) {
        if let reason = cancelledMap[dep.tripId] {
            dep.rt = .cancelled(reason.isEmpty ? nil : reason)
            dep.delayMinutes = 0
            dep.isAtStop = false
            return
        }
        if let info = ManualStopSuppressionLookup.infoForWidgetDeparture(
            in: suppressionLookup,
            tripId: dep.tripId,
            candidateStopIds: candidateStopIds,
            stopSequence: dep.stopSequence
        ) {
            dep.rt = .skipped(info.reason)
            dep.delayMinutes = 0
            dep.isAtStop = false
            return
        }
        if let d = delayedMap[dep.tripId] {
            dep.rt = .delayed(d.delayMinutes)
            dep.delayMinutes = d.delayMinutes
        }
    }

    // MARK: - Display mapping

    private static func toWidgetDeparture(_ dep: RawDeparture, now: Date, todayLoad: Bool) -> WidgetDeparture {
        let timeDisplay: WidgetTimeDisplay
        let isNonServed: Bool = {
            if case .cancelled = dep.rt { return true }
            if case .skipped = dep.rt { return true }
            return false
        }()

        if isNonServed {
            let displayTime = dep.scheduledDisplay
            timeDisplay = {
                if case .cancelled(let reason) = dep.rt {
                    return .cancelled(displayTime: displayTime, reason: reason)
                }
                if case .skipped(let reason) = dep.rt {
                    return .skipped(displayTime: displayTime, reason: reason)
                }
                return .skipped(displayTime: displayTime, reason: nil)
            }()
        } else if dep.isAtStop {
            timeDisplay = .atStop
        } else if todayLoad, let secs = dep.secondsFromNow(now: now), secs >= 0, secs <= 30 {
            timeDisplay = .approaching
        } else if todayLoad, let secs = dep.secondsFromNow(now: now), secs > -30 {
            let mins = max(0, Int(ceil(secs / 60)))
            timeDisplay = mins < 60 ? .minutes(mins) : .clock(dep.effectiveDisplay)
        } else {
            timeDisplay = .clock(dep.effectiveDisplay)
        }

        let isOnTime: Bool
        switch dep.rt {
        case .onTime: isOnTime = true
        default:      isOnTime = false
        }

        // Calcule la date absolue du départ effectif pour les mises à jour automatiques
        let effectiveDate: Date? = {
            if let date = dep.scheduledDate { return date.addingTimeInterval(Double(dep.delayMinutes * 60)) }
            let p = dep.scheduledTime.split(separator: ":").compactMap { Int($0) }
            guard p.count >= 2 else { return nil }
            var comps = Calendar.current.dateComponents([.year, .month, .day], from: now)
            comps.hour   = p[0] % 24
            comps.minute = p[1]
            comps.second = p.count > 2 ? p[2] : 0
            guard let sched = Calendar.current.date(from: comps) else { return nil }
            return sched.addingTimeInterval(Double(dep.delayMinutes * 60))
        }()

        return WidgetDeparture(
            networkId: dep.networkId,
            tripId: dep.tripId,
            lineName: dep.lineName,
            direction: dep.tripHeadsign,
            routeColorHex: dep.routeColorHex,
            timeDisplay: timeDisplay,
            sortKey: dep.effectiveSortKey,
            delayMinutes: dep.delayMinutes,
            isOnTime: isOnTime,
            effectiveDate: effectiveDate,
            clockString: dep.effectiveDisplay,
            realtimeObservedAt: dep.realtimeObservedAt,
            realtimeValidUntil: dep.realtimeValidUntil ?? dep.realtimeObservedAt?.addingTimeInterval(120),
            gtfsDepartureKey: dep.gtfsServiceDate == nil ? nil : departureIdentity(dep),
            theoreticalDate: dep.gtfsServiceDate == nil ? nil : dep.scheduledDate,
            theoreticalClock: dep.gtfsServiceDate == nil ? nil : dep.scheduledDisplay
        )
    }

    // MARK: - Helpers

    private static func clock(_ date: Date, timeZone: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.timeZone = TimeZone(identifier: timeZone)
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    private static func computeStartTime(now: Date, todayLoad: Bool) -> String {
        let cal = Calendar.current
        if todayLoad {
            let h = cal.component(.hour, from: now)
            let m = cal.component(.minute, from: now)
            let totalMins = max(0, h * 60 + m - 15)
            return String(format: "%02d:%02d:00", totalMins / 60, totalMins % 60)
        }
        return WidgetDateFormatters.hhmmss.string(from: now)
    }

    private static func isoDate(from date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static func formatClock(_ value: String) -> String {
        let parts = value.split(separator: ":")
        guard parts.count >= 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return value }
        return String(format: "%02d:%02d", h % 24, m)
    }
}

private enum WidgetDateFormatters {
    static let yyyyMMdd: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd"
        return f
    }()

    static let hhmmss: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}
