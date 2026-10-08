import Foundation
import CoreLocation

/// Horaires GTFS pour la carte + timeline (même modèles que Cityway).
/// Ne remplace pas Cityway : on l’utilise seulement si le réseau n’a pas Server R.
actor GtfsLineScheduleService {
    static let shared = GtfsLineScheduleService()

    struct Loaded: Sendable {
        let bundle: CitywayLineScheduleBundle
        let tripIdByInt: [Int: String]
        let intByTripId: [String: Int]
        var serviceDateByInt: [Int: Date] = [:]
        var intByServiceIdentity: [String: Int] = [:]
    }

    func load(
        networkId: String,
        routeId: String,
        routeShortName: String?,
        date: Date,
        gtfsDirections: [RouteDirection]
    ) async throws -> Loaded {
        if try await GTFSAppSource.resolve(networkId: networkId) {
            return try await loadPrototype(
                networkId: networkId, routeId: routeId, routeShortName: routeShortName,
                date: date, gtfsDirections: gtfsDirections
            )
        }
        let day = Calendar.current.startOfDay(for: date)
        async let layoutStops = fetchStops(networkId: networkId, routeId: routeId)
        async let shapes = fetchShapes(
            networkId: networkId,
            routeId: routeId,
            routeShortName: routeShortName
        )

        let wanted = gtfsDirections.isEmpty
            ? [0, 1]
            : gtfsDirections.map(\.directionId).sorted()

        var tripIdByInt: [Int: String] = [:]
        var intByTripId: [String: Int] = [:]
        var schedules: [Int: CitywayLineSchedule] = [:]
        var names: [Int: String] = [:]

        for item in gtfsDirections {
            let dir = Self.citywayDirection(fromGtfs: item.directionId)
            let name = item.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { names[dir] = name }
        }

        await withTaskGroup(of: (Int, CitywayLineSchedule, [Int: String]).self) { group in
            for gtfsDir in wanted {
                group.addTask {
                    let citywayDir = Self.citywayDirection(fromGtfs: gtfsDir)
                    let (schedule, mapping) = await self.schedule(
                        networkId: networkId,
                        routeId: routeId,
                        gtfsDirectionId: gtfsDir,
                        date: day,
                        directionName: names[citywayDir]
                    )
                    return (citywayDir, schedule, mapping)
                }
            }
            for await (dir, schedule, mapping) in group {
                schedules[dir] = schedule
                for (key, value) in mapping {
                    tripIdByInt[key] = value
                    intByTripId[value] = key
                }
            }
        }

        let stops = await layoutStops
        let polylines = await shapes
        var bundle = CitywayLineScheduleBundle(
            lineId: 0,
            baseURL: "",
            lineNumber: routeShortName ?? routeId,
            schedules: schedules,
            geometries: [:],
            directionNames: names
        )
        bundle = bundle.fillingStaticLayout(
            stops: stops,
            polylines: polylines,
            directionNames: names
        )
        if bundle.schedules.isEmpty, bundle.geometries.isEmpty, bundle.directionNames.isEmpty {
            throw CitywayLineScheduleError.empty
        }
        return Loaded(bundle: bundle, tripIdByInt: tripIdByInt, intByTripId: intByTripId)
    }

    /// Premier jour après `from` qui a au moins une course (`get_available_trips`).
    /// On avance par vagues, sans se fier au calendrier GTFS (échantillon incomplet).
    func nextServiceDate(
        networkId: String,
        routeId: String,
        from date: Date,
        gtfsDirections: [Int]
    ) async -> Date? {
        let migrated: Bool
        do { migrated = try await GTFSAppSource.resolve(networkId: networkId) }
        catch { return nil }
        if migrated {
            return await nextPrototypeServiceDate(
                networkId: networkId, routeId: routeId, from: date, gtfsDirections: gtfsDirections
            )
        }
        let cal = Calendar.current
        let start = cal.startOfDay(for: date)
        let dirs = gtfsDirections.isEmpty ? [0, 1] : Array(Set(gtfsDirections)).sorted()

        func hasTrips(_ probe: Date) async -> Bool {
            await withTaskGroup(of: Bool.self) { group in
                for dir in dirs {
                    group.addTask {
                        let (schedule, _) = await self.schedule(
                            networkId: networkId,
                            routeId: routeId,
                            gtfsDirectionId: dir,
                            date: probe,
                            directionName: nil
                        )
                        return !schedule.trips.isEmpty
                    }
                }
                for await hit in group where hit {
                    group.cancelAll()
                    return true
                }
                return false
            }
        }

        func firstHit(in days: [Date]) async -> Date? {
            await withTaskGroup(of: Date?.self) { group in
                for day in days {
                    group.addTask { await hasTrips(day) ? day : nil }
                }
                var hits: [Date] = []
                for await hit in group {
                    if let hit { hits.append(hit) }
                }
                return hits.min()
            }
        }

        let waveSize = 5
        var offset = 1
        while offset <= 45 {
            let end = min(offset + waveSize - 1, 45)
            var wave: [Date] = []
            wave.reserveCapacity(waveSize)
            for dayOffset in offset...end {
                if let day = cal.date(byAdding: .day, value: dayOffset, to: start) {
                    wave.append(day)
                }
            }
            if let hit = await firstHit(in: wave) { return hit }
            offset = end + 1
        }
        return nil
    }

    func tripSchedule(
        networkId: String,
        tripId: String,
        direction: Int,
        directionName: String,
        date: Date
    ) async throws -> CitywayLineSchedule? {
        let prototype = try await GTFSAppSource.resolve(networkId: networkId)
        let rows: [StopTimeEntry]
        let timeZone: String
        if prototype {
            let manifest = try await GTFSAppDataService.shared.manifest(networkId: networkId)
            timeZone = manifest.timezone
            rows = try await GTFSAppDataService.shared.tripStopTimes(networkId: networkId, tripId: tripId)
                .sorted { ($0.stopSequence ?? 0) < ($1.stopSequence ?? 0) }
            try Self.validateStopIdentities(rows)
        } else {
            timeZone = "Europe/Paris"
            rows = await loadStopTimes(networkId: networkId, tripId: tripId)
        }
        guard !rows.isEmpty else { return nil }
        var stops: [CitywayScheduleStop] = []
        var cells: [Int: [Int: CitywayScheduleCell]] = [:]
        let hashedTrip = Self.stableId(prototype ? GTFSAppSource.serviceDateString(on: date) + "|" + tripId : tripId)
        for (index, row) in rows.enumerated() {
            guard let stop = stop(from: row, order: index + 1, lastIndex: rows.count - 1,
                                  preserveGTFSSequence: prototype) else { continue }
            stops.append(stop)
            let time = stop.isLast
                ? (row.arrivalTime ?? row.departureTime)
                : (row.departureTime ?? row.arrivalTime)
            let dateValue = prototype
                ? time.flatMap { GTFSAppSource.dateFromGTFS($0, on: date, timeZone: timeZone) }
                : Self.date(fromGtfsTime: time, on: date)
            guard let dateValue else { continue }
            cells[stop.scheduleCellKey] = [
                hashedTrip: CitywayScheduleCell(
                    date: dateValue,
                    displayTime: CitywayLineScheduleService.clock(from: dateValue),
                    isCanceled: false,
                    isDisrupted: false
                )
            ]
        }
        guard !stops.isEmpty else { return nil }
        return CitywayLineSchedule(
            direction: direction,
            directionName: directionName,
            stops: stops,
            trips: [],
            cells: cells
        )
    }

    private enum PrototypeScheduleError: LocalizedError {
        case identifierCollision(kind: String, first: String, second: String)
        case missingDeparture(String)

        var errorDescription: String? {
            switch self {
            case let .identifierCollision(kind, first, second):
                return "Deux identifiants GTFS de \(kind) ont la même identité d’affichage : \(first), \(second)."
            case let .missingDeparture(tripId):
                return "L’heure de départ de la course \(tripId) est indisponible."
            }
        }
    }

    /// Keep the existing timeline models while obtaining every static resource
    /// from the adapter's pinned version. Errors never fall back to another feed.
    private func loadPrototype(
        networkId: String,
        routeId: String,
        routeShortName: String?,
        date: Date,
        gtfsDirections: [RouteDirection]
    ) async throws -> Loaded {
        let source = GTFSAppDataService.shared
        let manifest = try await source.manifest(networkId: networkId)
        async let tripsRequest = source.civilTrips(networkId: networkId, routeId: routeId, directionId: nil, date: date)
        async let stopsRequest = source.routeStops(networkId: networkId, routeId: routeId)
        async let shapesRequest = source.routeShapes(networkId: networkId, routeId: routeId)
        let (rows, layoutRows, polylines) = try await (tripsRequest, stopsRequest, shapesRequest)
        try Task.checkCancellation()
        try Self.validateStopIdentities(layoutRows)

        var tripIdByInt: [Int: String] = [:]
        var intByTripId: [String: Int] = [:]
        var serviceDateByInt: [Int: Date] = [:]
        var intByServiceIdentity: [String: Int] = [:]
        var displayIdentities: [Int: String] = [:]
        let rawCounts = Dictionary(grouping: rows, by: \.tripId).mapValues(\.count)
        var tripsByDirection: [Int: [CitywayScheduleTrip]] = [:]
        var names: [Int: String] = [:]
        for direction in gtfsDirections {
            let name = direction.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { names[Self.citywayDirection(fromGtfs: direction.directionId)] = name }
        }
        for row in rows {
            let id = Self.stableId(row.scheduleIdentity)
            try Self.registerIdentity(row.scheduleIdentity, id: id, kind: "course", in: &displayIdentities)
            tripIdByInt[id] = row.tripId
            if rawCounts[row.tripId] == 1 { intByTripId[row.tripId] = id }
            intByServiceIdentity[row.scheduleIdentity] = id
            let serviceDate = row.gtfsServiceDate ?? date
            serviceDateByInt[id] = serviceDate
            guard let rawTime = row.firstDepartureTime,
                  let firstDate = GTFSAppSource.dateFromGTFS(rawTime, on: serviceDate, timeZone: manifest.timezone) else {
                throw PrototypeScheduleError.missingDeparture(row.tripId)
            }
            let direction = Self.citywayDirection(fromGtfs: row.directionId ?? 0)
            let destination = row.displayHeadsign?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            tripsByDirection[direction, default: []].append(
                CitywayScheduleTrip(id: id, destination: destination, firstDate: firstDate)
            )
            if names[direction] == nil, !destination.isEmpty { names[direction] = destination }
        }
        let wanted = Set(gtfsDirections.map { Self.citywayDirection(fromGtfs: $0.directionId) })
            .union(tripsByDirection.keys)
        let directions = wanted.isEmpty ? Set([1, 2]) : wanted
        let schedules = Dictionary(uniqueKeysWithValues: directions.map { direction in
            (direction, CitywayLineSchedule(
                direction: direction, directionName: names[direction] ?? "Direction \(direction == 1 ? 0 : 1)",
                stops: [], trips: tripsByDirection[direction] ?? [], cells: [:]
            ))
        })
        let stops = layoutRows.enumerated().compactMap { index, row in
            stop(from: row, order: index + 1, lastIndex: layoutRows.count - 1, preserveGTFSSequence: true)
        }
        let bundle = CitywayLineScheduleBundle(
            lineId: 0, baseURL: "", lineNumber: routeShortName ?? routeId,
            schedules: schedules, geometries: [:], directionNames: names
        ).fillingStaticLayout(stops: stops, polylines: polylines, directionNames: names)
        return Loaded(bundle: bundle, tripIdByInt: tripIdByInt, intByTripId: intByTripId,
                      serviceDateByInt: serviceDateByInt, intByServiceIdentity: intByServiceIdentity)
    }

    private func nextPrototypeServiceDate(
        networkId: String, routeId: String, from date: Date, gtfsDirections: [Int]
    ) async -> Date? {
        do {
            let source = GTFSAppDataService.shared
            let manifest = try await source.manifest(networkId: networkId)
            guard let start = Self.coverageDate(manifest.serviceStart),
                  let end = Self.coverageDate(manifest.serviceEnd) else { return nil }
            let calendar = Calendar.current
            guard let next = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date)),
                  let horizon = calendar.date(byAdding: .day, value: 45, to: calendar.startOfDay(for: date)) else { return nil }
            var probe = max(next, start)
            let last = min(end, horizon)
            let directions = Set(gtfsDirections)
            while probe <= last {
                try Task.checkCancellation()
                // The picker opens a civil day. Adjacent probes share the
                // immutable operating-day calendars, including overnight runs.
                let trips = try await source.civilTrips(networkId: networkId, routeId: routeId, directionId: nil, date: probe)
                if trips.contains(where: { directions.isEmpty || directions.contains($0.directionId ?? 0) }) {
                    return probe
                }
                guard let following = calendar.date(byAdding: .day, value: 1, to: probe) else { return nil }
                probe = following
            }
        } catch {
            // This optional prefetch must not start legacy requests on failure.
            return nil
        }
        return nil
    }

    private static func coverageDate(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let compact = raw.replacingOccurrences(of: "-", with: "")
        guard compact.count == 8, compact.allSatisfy(\.isNumber),
              let year = Int(compact.prefix(4)), let month = Int(compact.dropFirst(4).prefix(2)),
              let day = Int(compact.suffix(2)) else { return nil }
        return Calendar.current.date(from: DateComponents(year: year, month: month, day: day))
    }

    private static func registerIdentity(_ raw: String, id: Int, kind: String, in identities: inout [Int: String]) throws {
        if let previous = identities[id], previous != raw {
            throw PrototypeScheduleError.identifierCollision(kind: kind, first: previous, second: raw)
        }
        identities[id] = raw
    }

    private static func validateStopIdentities(_ rows: [StopTimeEntry]) throws {
        var identities: [Int: String] = [:]
        for row in rows {
            guard let raw = row.stopId ?? row.stops?.stopId else { continue }
            try registerIdentity(raw, id: stableId(raw), kind: "arrêt", in: &identities)
        }
    }

    private func schedule(
        networkId: String,
        routeId: String,
        gtfsDirectionId: Int,
        date: Date,
        directionName: String?
    ) async -> (CitywayLineSchedule, [Int: String]) {
        let dateStr = DateFormatter.yyyyMMdd.string(from: date)
        let dow = Calendar.current.component(.weekday, from: date) - 1
        let rows: [AvailableTrip] = (try? await SupabaseService.shared.rpc(
            "get_available_trips",
            params: [
                "p_network_id": networkId,
                "p_route_id": routeId,
                "p_direction_id": String(gtfsDirectionId),
                "p_current_date": dateStr,
                "p_day_of_week": String(dow)
            ],
            order: nil
        )) ?? []
        let filtered = rows.filter {
            ($0.networkId == nil || $0.networkId == networkId)
                && ($0.routeId == nil || $0.routeId == routeId)
                && ($0.directionId == nil || $0.directionId == gtfsDirectionId)
        }
        .sorted { $0.sortMinutes < $1.sortMinutes }

        var mapping: [Int: String] = [:]
        let trips: [CitywayScheduleTrip] = filtered.compactMap { row in
            let id = Self.stableId(row.tripId)
            mapping[id] = row.tripId
            guard let first = Self.date(fromGtfsTime: row.firstDepartureTime, on: date) else { return nil }
            return CitywayScheduleTrip(
                id: id,
                destination: row.displayHeadsign?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                firstDate: first
            )
        }

        let name = (directionName?.isEmpty == false ? directionName : nil)
            ?? trips.last?.destination
            ?? "Direction \(gtfsDirectionId)"
        return (
            CitywayLineSchedule(
                direction: Self.citywayDirection(fromGtfs: gtfsDirectionId),
                directionName: name,
                stops: [],
                trips: trips,
                cells: [:]
            ),
            mapping
        )
    }

    private func loadStopTimes(networkId: String, tripId: String) async -> [StopTimeEntry] {
        if await BusScheduleService.shared.supportsStorage(networkId: networkId) {
            if let rows = try? await BusScheduleService.shared.loadTripStopTimes(
                networkId: networkId,
                tripId: tripId,
                screen: "LineScheduleMapView.trip"
            ), !rows.isEmpty {
                return rows.sorted { ($0.stopSequence ?? 0) < ($1.stopSequence ?? 0) }
            }
        }
        let rows: [StopTimeEntry] = (try? await SupabaseService.shared.fetch(
            from: "stop_times",
            query: ["trip_id": "eq.\(tripId)", "network_id": "eq.\(networkId)"],
            select: "stop_id,arrival_time,departure_time,stop_sequence,stops(stop_id,stop_name,city,stop_desc,stop_lat,stop_lon)",
            order: "stop_sequence"
        )) ?? []
        return rows.sorted { ($0.stopSequence ?? 0) < ($1.stopSequence ?? 0) }
    }

    private func fetchStops(networkId: String, routeId: String) async -> [CitywayScheduleStop] {
        let items = (try? await SupabaseService.shared.fetchRouteAllStops(
            networkId: networkId,
            routeId: routeId,
            preferAll: false
        )) ?? []
        return items.enumerated().map { index, item in
            CitywayScheduleStop(
                id: Self.stableId(item.stopId),
                logicalId: nil,
                code: item.stopId,
                name: item.stopName,
                locality: item.city,
                latitude: item.stopLat,
                longitude: item.stopLon,
                order: item.stopSequence > 0 ? item.stopSequence : index + 1,
                isFirst: index == 0,
                isLast: index == items.count - 1
            )
        }
    }

    private func fetchShapes(
        networkId: String,
        routeId: String,
        routeShortName: String?
    ) async -> [[CLLocationCoordinate2D]] {
        (try? await SupabaseService.shared.fetchRouteShapes(
            networkId: networkId,
            routeId: routeId,
            routeShortName: routeShortName,
            allowMapboxGeneration: false
        )) ?? []
    }

    private func stop(from row: StopTimeEntry, order: Int, lastIndex: Int, preserveGTFSSequence: Bool = false) -> CitywayScheduleStop? {
        let stopId = row.stopId ?? row.stops?.stopId ?? ""
        guard !stopId.isEmpty else { return nil }
        let lat = row.stops?.stopLat ?? 0
        let lon = row.stops?.stopLon ?? 0
        guard lat != 0 || lon != 0 else { return nil }
        let name = row.stops?.stopName?.trimmingCharacters(in: .whitespacesAndNewlines)
        return CitywayScheduleStop(
            id: Self.stableId(stopId),
            logicalId: nil,
            code: stopId,
            name: (name?.isEmpty == false ? name : stopId) ?? stopId,
            locality: row.stops?.city,
            latitude: lat,
            longitude: lon,
            order: preserveGTFSSequence ? order : ((row.stopSequence ?? 0) > 0 ? (row.stopSequence ?? order) : order),
            isFirst: order == 1,
            isLast: order - 1 == lastIndex,
            gtfsSequence: preserveGTFSSequence ? row.stopSequence : nil
        )
    }

    private static func citywayDirection(fromGtfs directionId: Int) -> Int {
        directionId == 0 ? 1 : (directionId == 1 ? 2 : directionId)
    }

    static func stableId(_ raw: String) -> Int {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value = Int(trimmed), value > 0 { return value }
        var hash: UInt64 = 5381
        for byte in trimmed.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        let value = Int(hash & 0x7fff_ffff)
        return value == 0 ? 1 : value
    }

    static func date(fromGtfsTime raw: String?, on day: Date) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let parts = raw.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return nil }
        let dayOffset = parts[0] / 24
        var comps = Calendar.current.dateComponents([.year, .month, .day], from: day)
        comps.hour = parts[0] % 24
        comps.minute = parts[1]
        comps.second = parts.count > 2 ? parts[2] : 0
        guard let base = Calendar.current.date(from: comps) else { return nil }
        return Calendar.current.date(byAdding: .day, value: dayOffset, to: base)
    }
}
