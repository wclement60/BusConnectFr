import SwiftUI
import CoreLocation

// MARK: - Realtime state

private enum RTState: Equatable {
    case theoretical
    case onTime
    case delayed(Int)          // >0 retard, <0 avance (minutes)
    case cancelled(String?)
    /// Arrêt non desservi (suppression manuelle admin à cet arrêt).
    case skipped(String?)
}

// MARK: - Model

private struct StopDeparture: Identifiable, Equatable {
    var id: String {
        let prefix = sourceNetworkId.map { "\($0)|" } ?? ""
        if let day = gtfsServiceDate {
            return "\(prefix)\(day)|\(tripId)|\(stopId)|\(stopSequence.map(String.init) ?? "")|\(scheduledTime)"
        }
        return "\(prefix)\(tripId)-\(scheduledTime)"
    }
    let tripId: String
    let routeId: String
    let stopId: String
    let stopSequence: Int?
    let tripHeadsign: String?
    let routeShortName: String?
    let routeColorHex: String?
    let routeType: Int
    let scheduledTime: String
    /// Horodatage API complet : conserve le jour civil, notamment après minuit.
    var scheduledDate: Date? = nil
    /// Jour de service producteur, distinct du jour civil pour 25:00.
    var gtfsServiceDate: String? = nil
    var gtfsTimeZone: String? = nil
    /// Réseau d’origine (plan interactif multi-réseaux au même arrêt).
    var sourceNetworkId: String? = nil
    /// Mode conservé depuis le catalogue IDFM, notamment pour distinguer RER et train.
    var idfmBadgeMode: String? = nil

    var rt: RTState = .theoretical
    var delayMinutes: Int = 0
    var isAtStop: Bool = false
    /// Prévision PRIM indépendante de l’horaire Cityway ; jamais persistée dans sa grille.
    var primExpectedDate: Date? = nil
    var isPrimRealtime: Bool = false
    /// Validité d'une prévision jointe à un horaire GTFS publié, sans position GPS.
    var forecastValidUntil: Date? = nil
    /// Validité d'un statut non desservi ; ne crée pas une prévision horaire.
    var realtimeStatusValidUntil: Date? = nil

    var lineColor: Color {
        (routeColorHex.flatMap { Color(hex: $0) } ?? .blue).darken(by: 0.12)
    }
    var lineTextColor: Color { lineColor.readableTextColor }
    var displayRouteName: String { routeShortName?.isEmpty == false ? routeShortName! : routeId }
    var badgeMode: String? {
        guard let sourceNetworkId, IDFMTransportSource.matches(sourceNetworkId) else { return nil }
        return idfmBadgeMode
    }

    var scheduledDisplay: String {
        if gtfsServiceDate != nil, let scheduledDate, let gtfsTimeZone {
            let formatter = DateFormatter()
            formatter.timeZone = TimeZone(identifier: gtfsTimeZone)
            formatter.dateFormat = "HH:mm"
            return formatter.string(from: scheduledDate)
        }
        let p = scheduledTime.split(separator: ":").compactMap { Int($0) }
        guard p.count >= 2 else { return scheduledTime }
        return String(format: "%02d:%02d", p[0] % 24, p[1])
    }

    var effectiveDisplay: String {
        if gtfsServiceDate != nil, let scheduledDate, let gtfsTimeZone {
            let formatter = DateFormatter()
            formatter.timeZone = TimeZone(identifier: gtfsTimeZone)
            formatter.dateFormat = "HH:mm"
            return formatter.string(from: scheduledDate.addingTimeInterval(Double(delayMinutes * 60)))
        }
        if let primExpectedDate {
            let formatter = DateFormatter()
            formatter.timeZone = IDFMStopDepartureBuilder.calendar.timeZone
            formatter.dateFormat = "HH:mm"
            return formatter.string(from: primExpectedDate)
        }
        guard delayMinutes != 0 else { return scheduledDisplay }
        let p = scheduledTime.split(separator: ":").compactMap { Int($0) }
        guard p.count >= 2 else { return scheduledDisplay }
        let total = (p[0] % 24) * 60 + p[1] + delayMinutes
        return String(format: "%02d:%02d", (total / 60) % 24, total % 60)
    }

    /// Clé de tri entière : secondes depuis minuit pour l'heure effective
    var effectiveSortKey: Int {
        let p = scheduledTime.split(separator: ":").compactMap { Int($0) }
        guard p.count >= 2 else { return Int.max }
        return (p[0] % 24) * 3600 + p[1] * 60 + (p.count > 2 ? p[2] : 0) + delayMinutes * 60
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
            && lhs.rt == rhs.rt
            && lhs.delayMinutes == rhs.delayMinutes
            && lhs.isAtStop == rhs.isAtStop
            && lhs.tripHeadsign == rhs.tripHeadsign
            && lhs.routeColorHex == rhs.routeColorHex
            && lhs.routeShortName == rhs.routeShortName
            && lhs.idfmBadgeMode == rhs.idfmBadgeMode
            && lhs.scheduledDate == rhs.scheduledDate
            && lhs.primExpectedDate == rhs.primExpectedDate
            && lhs.isPrimRealtime == rhs.isPrimRealtime
            && lhs.forecastValidUntil == rhs.forecastValidUntil
            && lhs.realtimeStatusValidUntil == rhs.realtimeStatusValidUntil
    }

    /// Secondes restantes avant le départ effectif (négatif = passé)
    func secondsFromNow(now: Date) -> Double? {
        if let primExpectedDate { return primExpectedDate.timeIntervalSince(now) }
        if let scheduledDate {
            return scheduledDate.addingTimeInterval(Double(delayMinutes * 60)).timeIntervalSince(now)
        }
        let p = scheduledTime.split(separator: ":").compactMap { Int($0) }
        guard p.count >= 2 else { return nil }
        let cal = Calendar.current
        var comps = cal.dateComponents([.year, .month, .day], from: now)
        comps.hour = p[0] % 24; comps.minute = p[1]; comps.second = p.count > 2 ? p[2] : 0
        guard let sched = cal.date(from: comps) else { return nil }
        return sched.addingTimeInterval(Double(delayMinutes * 60)).timeIntervalSince(now)
    }

    func minutesFromNow(now: Date, isToday: Bool) -> Int? {
        guard isToday else { return nil }
        guard let secs = secondsFromNow(now: now), secs > -30 else { return nil }
        // Plafond : 7m30s restantes → "8 min" (cohérent avec les apps de transport)
        return max(0, Int(ceil(secs / 60)))
    }

    /// Secondes restantes avant l'horaire théorique (sans retard RT).
    func scheduledSecondsFromNow(now: Date) -> Double? {
        if let scheduledDate { return scheduledDate.timeIntervalSince(now) }
        let p = scheduledTime.split(separator: ":").compactMap { Int($0) }
        guard p.count >= 2 else { return nil }
        let cal = Calendar.current
        var comps = cal.dateComponents([.year, .month, .day], from: now)
        comps.hour = p[0] % 24; comps.minute = p[1]; comps.second = p.count > 2 ? p[2] : 0
        guard let sched = cal.date(from: comps) else { return nil }
        return sched.timeIntervalSince(now)
    }
}

/// Conversion pure de la grille Cityway en départs d'un arrêt, sans requête GTFS.
private enum IDFMStopDepartureBuilder {
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        return calendar
    }

    static func departures(
        route: BusRoute,
        schedules: [CitywayLineSchedule],
        stopId: Int,
        day: Date,
        from minimumDate: Date
    ) -> [StopDeparture] {
        let calendar = Self.calendar
        let dayStart = calendar.startOfDay(for: day)
        guard let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else { return [] }
        let formatter = DateFormatter()
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "HH:mm:ss"
        var departures: [StopDeparture] = []
        var seen = Set<String>()
        for schedule in schedules {
            let stops = schedule.stops.sorted { $0.order < $1.order }
            for (index, stop) in stops.enumerated() where stop.id == stopId {
                for trip in schedule.trips {
                    guard let cell = schedule.cell(stop: stop, tripId: trip.id),
                          cell.date >= dayStart, cell.date < dayEnd, cell.date >= minimumDate else { continue }
                    // Une arrivée au terminus (y compris un terminus partiel ou
                    // le dernier passage d'une boucle) ne propose aucun départ.
                    guard stops.suffix(from: index + 1).contains(where: { next in
                        guard let nextCell = schedule.cell(stop: next, tripId: trip.id) else { return false }
                        return nextCell.date >= cell.date
                    }) else { continue }
                    let departure = StopDeparture(
                        tripId: "\(route.routeId)|\(schedule.direction)|\(trip.id)|\(stop.scheduleCellKey)",
                        routeId: route.routeId,
                        stopId: String(stop.id),
                        stopSequence: stop.order,
                        tripHeadsign: trip.destination.isEmpty ? schedule.directionName : trip.destination,
                        routeShortName: route.routeShortName,
                        routeColorHex: route.routeColor,
                        routeType: route.routeType,
                        scheduledTime: formatter.string(from: cell.date),
                        scheduledDate: cell.date,
                        sourceNetworkId: IDFMTransportSource.networkId,
                        idfmBadgeMode: IDFMTransportSource.badgeMode(for: route)
                    )
                    guard seen.insert(departure.id).inserted else { continue }
                    departures.append(departure)
                }
            }
        }
        return departures
    }
}

/// Les prochains passages PRIM remplacent la portion théorique de leur ligne.
/// Sans identité commune fiable, aucun rapprochement par heure ou destination.
private enum IDFMStopRealtimeBoard {
    static func departures(
        snapshot: IDFMPrimSnapshot?, routes: [BusRoute], stopId: String,
        theoretical: [StopDeparture], at now: Date
    ) -> [StopDeparture] {
        guard let snapshot else { return theoretical }
        let routeMap = Dictionary(routes.map { ($0.routeId, $0) }, uniquingKeysWith: { first, _ in first })
        let formatter = DateFormatter()
        formatter.timeZone = IDFMStopDepartureBuilder.calendar.timeZone
        formatter.dateFormat = "HH:mm:ss"
        var seen = Set<String>()
        let live: [StopDeparture] = snapshot.freshCalls(at: now).compactMap { call in
            guard snapshot.resolvedStopRefs.contains(call.stopRef),
                  let routeId = IDFMPrimIdentity.routeId(lineRef: call.lineRef),
                  let date = call.expectedDeparture ?? call.expectedArrival
                    ?? (call.isCancelled == true ? call.aimedDeparture ?? call.aimedArrival : nil),
                  date >= now.addingTimeInterval(-30),
                  call.actualDeparture.map({ $0 > now }) ?? true,
                  seen.insert(call.id).inserted else { return nil }
            let route = routeMap[routeId]
            // Une arrivée seule ne fournit aucun retard de départ. On conserve
            // l'événement et son heure, sans inventer de référence théorique.
            let aimed = call.expectedDeparture != nil ? call.aimedDeparture : call.aimedArrival
            let delay = aimed.map { Int((date.timeIntervalSince($0) / 60).rounded()) } ?? 0
            let state: RTState = call.isCancelled == true ? .cancelled(nil)
                : (aimed == nil ? .theoretical : (delay == 0 ? .onTime : .delayed(delay)))
            return StopDeparture(
                tripId: "PRIM|\(call.id)", routeId: routeId, stopId: stopId, stopSequence: nil,
                tripHeadsign: call.destination.isEmpty ? nil : call.destination,
                routeShortName: route?.routeShortName, routeColorHex: route?.routeColor,
                routeType: route?.routeType ?? 3,
                scheduledTime: formatter.string(from: aimed ?? date),
                scheduledDate: aimed ?? date, sourceNetworkId: IDFMTransportSource.networkId,
                idfmBadgeMode: route.flatMap { IDFMTransportSource.badgeMode(for: $0) },
                rt: state, delayMinutes: delay, isAtStop: false,
                primExpectedDate: date, isPrimRealtime: true
            )
        }
        guard !live.isEmpty else { return theoretical }
        let liveRouteIds = Set(live.map(\.routeId))
        return live + theoretical.filter { !liveRouteIds.contains($0.routeId) }
    }
}

private struct StopScheduleTripWorkItem: Hashable {
    let networkId: String
    let tripId: String
    let routeId: String
    let routeShortName: String
    let sampleStopId: String
}

// MARK: - Affichage ligne départ (temps réel)

private struct DepartureDisplayContext: Equatable {
    let isAtStop: Bool
    let isApproaching: Bool
    /// Bus vient de quitter le quai — ligne encore visible un moment.
    let isDepartingSoon: Bool
    let minutesUntilDeparture: Int?
    /// Même échéance pour le compte à rebours et le tri, y compris le repli GPS.
    let secondsUntilDeparture: TimeInterval?
    let delayMinutes: Int
    let rtState: RTState
    let isLive: Bool
}

// MARK: - Contexte Timetable parent

/// Contexte de la ligne/direction ouverte avant `StopScheduleView` — évite
/// la résolution hub (freeze iOS 18) quand on vient de l’horaire.
struct StopScheduleTimetableContext {
    let route: BusRoute
    let directionId: Int
    let directionName: String
    let preloadedDirections: [RouteDirection]?
}

// MARK: - StopScheduleView

struct StopScheduleView: View {
    let stopId: String
    let stopName: String
    let city: String?
    let networkId: String
    /// Coordonnées connues (timeline / carte) — évite un fetch avant le hub 200 m.
    var stopLat: Double? = nil
    var stopLon: Double? = nil
    /// Arrêts au même emplacement (autres réseaux / même rayon) — plan interactif.
    var collocatedStops: [BusStop]? = nil
    /// Si fourni (ex. depuis `TimetableView`), pas de résolution hub à l’ouverture.
    var timetableContext: StopScheduleTimetableContext? = nil

    private var isIDFM: Bool { IDFMTransportSource.matches(networkId) }
    private var usesPrototypeGTFS: Bool { GTFSAppSource.isEnabled(networkId: networkId) }
    private var usesLegacyIDFMSchedule: Bool { isIDFM && !usesPrototypeGTFS }
    private var scheduleCalendar: Calendar { isIDFM ? IDFMStopDepartureBuilder.calendar : .current }

    /// Hub résolu à l'ouverture (widget, favoris…) quand `collocatedStops` n'est pas passé.
    @State private var resolvedCollocatedStops: [BusStop]? = nil

    private var activeCollocatedStops: [BusStop]? {
        collocatedStops ?? resolvedCollocatedStops
    }

    private var isCollocatedMode: Bool {
        guard !usesLegacyIDFMSchedule else { return false }
        guard let activeCollocatedStops, !activeCollocatedStops.isEmpty else { return false }
        return activeCollocatedStops.count > 1 || Set(activeCollocatedStops.map(\.networkId)).count > 1
    }

    private var uniqueCollocatedNetworkIds: [String] {
        guard let activeCollocatedStops else { return [] }
        var seen = Set<String>()
        return activeCollocatedStops.compactMap { stop -> String? in
            let key = SupabaseService.normalizedNetworkId(stop.networkId)
            guard seen.insert(key).inserted else { return nil }
            return stop.networkId
        }
    }

    private func filterKey(for routeId: String, networkId: String? = nil) -> String {
        let nid = networkId ?? self.networkId
        return isCollocatedMode ? "\(nid)|\(routeId)" : routeId
    }

    private func filterKey(for departure: StopDeparture) -> String {
        filterKey(for: departure.routeId, networkId: departure.sourceNetworkId)
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var favorites = FavoritesStore.shared
    @ObservedObject private var auth = AuthStore.shared
    @State private var showLoginPrompt = false

    /// Sous-titre header — aligné BusConnect-RN `NetworkScreenHeader`.
    private var headerSubtitle: String {
        if let city, !city.isEmpty, city != stopName { return city }
        return "Horaires à l'arrêt"
    }

    private var isFavorite: Bool {
        favorites.isFavorite(stopId: stopId, networkId: networkId)
    }

    @State private var allDepartures: [StopDeparture] = []    // trips chargés (paginés serveur en mode simple)
    /// Snapshot d’affichage — évite de recalculer filtre/GPS à chaque tap UI (filtre / calendrier).
    @State private var visibleDepartures: [StopDeparture] = []
    @State private var rowDisplays: [String: DepartureDisplayContext] = [:]
    @State private var boardHasMore = false
    /// Pagination d’affichage client — aligné bus-connect `displayLimit` / `DEPARTURES_PER_PAGE`.
    @State private var displayedCount: Int = 20
    @State private var connectionLines: [StopConnectionLine] = []
    @State private var isLoading = true
    @State private var error: String? = nil
    @State private var idfmLoadGeneration = UUID()
    @State private var scheduleLoadGeneration = UUID()
    @State private var idfmPrimSnapshot: IDFMPrimSnapshot?
    @State private var idfmPrimRoutes: [BusRoute] = []
    @State private var idfmPrimGeneration = UUID()

    // Cache des données jour
    @State private var cachedCancelledMap: [String: String] = [:]
    @State private var cachedDelayedMap: [String: DelayedTrip] = [:]
    private struct GTFSAdminFlags {
        let cancelled: [String: String]
        let delayed: [String: DelayedTrip]
        let suppressions: [GTFSStopSuppressionKey: ManualStopSuppressionInfo]
    }
    private struct GTFSStopSuppressionKey: Hashable {
        let tripId: String
        let stopId: String
        let sequence: Int?
    }
    private enum GTFSStopScheduleError: LocalizedError {
        case manualStatusesUnavailable
        case legacyIDFMStop
        var errorDescription: String? {
            switch self {
            case .manualStatusesUnavailable:
                return "Les annulations et modifications manuelles ne peuvent pas être vérifiées. Réessayez dans quelques instants."
            case .legacyIDFMStop:
                return "Cet ancien identifiant d’arrêt n’a pas de correspondance vérifiée. Retrouvez l’arrêt dans le réseau Île-de-France Mobilités pour consulter ses nouveaux horaires. Votre favori reste enregistré."
            }
        }
    }
    @State private var gtfsAdminFlagsByDay: [String: GTFSAdminFlags] = [:]
    @State private var ambiguousGTFSRealtimeTrips: Set<String> = []
    @State private var prototypeLiveQueryDate: Date? = nil
    /// Suppressions d'arrêts par réseau — clés `tripId-stopId` / `tripId-stopId-seq`.
    @State private var manualStopSuppressionByNetwork: [String: [String: ManualStopSuppressionInfo]] = [:]
    /// Courses dont l'arrêt affiché est non desservi (perturbation Oise Mobilité).
    @State private var tripDisruptionSkippedAtStop: Set<String> = []

    // Pagination serveur — RPC stop_schedule_get_trips_paged (mono + multi).
    // On ne charge que `pageSize` passages à la fois ; "voir plus" tire la page suivante.
    private let pageSize = 20
    @State private var serverHasMore = false       // une page suivante existe côté serveur
    @State private var serverFetchedCount = 0      // nb de lignes déjà tirées (= offset de la prochaine page)
    @State private var isLoadingMore = false       // garde anti double "voir plus"
    @State private var pagedStartTime = ""         // heure de départ figée → offsets cohérents entre pages
    @State private var clientPaginationFallback = false

    /// Multi-réseaux OU repli : pagination d’affichage client (comme bus-connect). Sinon : pagination serveur.
    private var usesClientPagination: Bool {
        isCollocatedMode || clientPaginationFallback
    }

    /// Nb de départs affichables (filtres visibilité + lignes), avant `prefix(displayedCount)`.
    /// Miroir bus-connect : `displayableDepartures.length`.
    private var clientVisibleDepartureCount: Int {
        var deps = boardDepartures
        if isLiveNowSearch {
            let ref = now
            deps = deps.filter { isDepartureVisible($0, at: ref) }
        }
        if !selectedRouteIds.isEmpty {
            deps = deps.filter { selectedRouteIds.contains(filterKey(for: $0)) }
        }
        return deps.count
    }

    /// Miroir bus-connect : `totalDepartures > displayLimit`.
    private var hasMore: Bool {
        if usesClientPagination {
            return clientVisibleDepartureCount > displayedCount
        }
        return serverHasMore
    }

    @State private var selectedDate: Date = Date()
    @State private var showingDatePicker = false
    /// `false` = suivi « maintenant » (aujourd'hui). `true` = recherche date/heure précise.
    @State private var hasCustomScheduleQuery = false

    // Multi-sélection lignes : ensemble vide = toutes affichées
    @State private var selectedRouteIds: Set<String> = []
    @State private var showFilterPanel = false
    // Horloge locale — mise à jour toutes les 10 s pour filtrer les départs passés
    @State private var now: Date = Date()
    // Coordonnées de l'arrêt pour le match GPS "À quai"
    @State private var stopCoordinate: CLLocationCoordinate2D? = nil
    /// Coords par `stop_id` (quais voisins) — GPS « À quai » fiable hors Cityway.
    @State private var stopCoordinatesById: [String: CLLocationCoordinate2D] = [:]
    /// Positions véhicule par course — évite de masquer un départ dont le bus
    /// n'a pas encore desservi l'arrêt (retard, séquence GTFS-RT, distance GPS).
    @State private var vehiclesByTripId: [String: ActiveVehiclePosition] = [:]
    // Cityway Server R — positions / à quai / approche (retards = GTFS-RT).
    @State private var citywayVehicleTask: Task<Void, Never>? = nil
    @State private var citywayVehicleService: CitywaySDHVehicleService? = nil
    @State private var citywayLiveVehicles: [String: ActiveVehiclePosition] = [:]
    @State private var citywayStopTimesByVehicleId: [String: [CitywaySDHStopTime]] = [:]
    @State private var citywayJoinedKey: String = ""
    /// Coalesce les pushes Server R — sinon chaque upsert refait O(bus×départs) + rebuild UI.
    @State private var citywayApplyDebounceTask: Task<Void, Never>? = nil
    @State private var citywayPendingApply = false
    /// Tasks RT / load orphelines (fire-and-forget) — annulées à la sortie.
    @State private var ancillaryTasks: [Task<Void, Never>] = []
    // Tous les stop_ids du même groupe (même nom, ≤150 m) pour avoir les 2 sens
    @State private var nearbyStopIds: [String] = []
    @State private var tableContentWidth: CGFloat = 0

    private var isToday: Bool { scheduleCalendar.isDateInToday(selectedDate) }

    /// Mode live : aujourd'hui sans recherche date/heure personnalisée.
    private var isLiveNowSearch: Bool { isToday && !hasCustomScheduleQuery }

    /// Clé de rechargement — date + heure (ou « live ») pour respecter la recherche.
    private var scheduleQueryKey: String {
        if isLiveNowSearch { return "\(isoDate(from: selectedDate))|live" }
        return "\(isoDate(from: selectedDate))|\(timeKey(from: selectedDate))"
    }

    private var selectedDateLabel: String {
        if isToday { return "Aujourd'hui" }
        if scheduleCalendar.isDateInTomorrow(selectedDate) { return "Demain" }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "fr_FR")
        fmt.timeZone = scheduleCalendar.timeZone
        fmt.dateFormat = "EEE d MMM"
        return fmt.string(from: selectedDate).capitalized
    }

    private var selectedTimeLabel: String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "fr_FR")
        fmt.timeZone = scheduleCalendar.timeZone
        fmt.dateFormat = "HH:mm"
        return fmt.string(from: selectedDate)
    }

    private var isDayStartQuery: Bool {
        hasCustomScheduleQuery && isMidnightTime(selectedDate)
    }

    private var showsDayStartButton: Bool {
        !isLoading && error == nil && !isDayStartQuery
    }

    /// Libellé pastille heure (navbar).
    private var scheduleTimeChipLabel: String {
        if isDayStartQuery { return "Toute la journée" }
        if isLiveNowSearch {
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "fr_FR")
            fmt.timeZone = scheduleCalendar.timeZone
            fmt.dateFormat = "HH:mm"
            return fmt.string(from: now)
        }
        return selectedTimeLabel
    }

    private var boardDepartures: [StopDeparture] {
        guard usesLegacyIDFMSchedule, isLiveNowSearch, scenePhase == .active else { return allDepartures }
        return IDFMStopRealtimeBoard.departures(
            snapshot: idfmPrimSnapshot, routes: idfmPrimRoutes, stopId: stopId,
            theoretical: allDepartures, at: now
        )
    }

    private var idfmRealtimeKey: String {
        "\(stopId)|\(scheduleQueryKey)|\(scenePhase == .active)"
    }

    private var filteredDepartureEntries: [(departure: StopDeparture, display: DepartureDisplayContext)] {
        var deps = boardDepartures

        if isLiveNowSearch {
            let ref = now
            // À quai / Départ proche / approche : on garde même si l’horaire est dépassé.
            deps = deps.filter { isDepartureVisible($0, at: ref) }
        }

        if !selectedRouteIds.isEmpty {
            deps = deps.filter { selectedRouteIds.contains(filterKey(for: $0)) }
        }

        // Résoudre GPS/RT une fois par départ, avant le tri et la pagination.
        // La cellule réutilise ce contexte : son compte à rebours ne peut plus
        // diverger de la valeur utilisée pour classer les passages.
        let entries = deps.map { dep in
            let display = departureDisplayContext(for: dep)
            return (departure: dep, display: display, key: departureSortKey(for: dep, display: display))
        }.sorted { lhs, rhs in
            if lhs.key != rhs.key { return lhs.key < rhs.key }
            return lhs.departure.id < rhs.departure.id
        }
        let visible = usesClientPagination ? Array(entries.prefix(displayedCount)) : entries
        return visible.map { (departure: $0.departure, display: $0.display) }
    }

    private var filterLabel: String {
        if selectedRouteIds.isEmpty { return "Toutes les lignes" }
        if selectedRouteIds.count == connectionLines.count { return "Toutes les lignes" }
        return "\(selectedRouteIds.count)/\(connectionLines.count) lignes"
    }

    private var isFiltered: Bool {
        !selectedRouteIds.isEmpty && selectedRouteIds.count < connectionLines.count
    }

    // MARK: Body

    var body: some View {
        VStack(spacing: 0) {
            stopScheduleHeader

            // Filtre hors ScrollView — sinon chaque toggle recalcule / réanime toute la liste.
            if (!isLoading || !visibleDepartures.isEmpty), (error == nil || !visibleDepartures.isEmpty), !connectionLines.isEmpty, showFilterPanel {
                filterPanel
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 4)
            }

            Group {
                if isLoading && visibleDepartures.isEmpty {
                    LoadingView()
                } else if let err = error, visibleDepartures.isEmpty {
                    ErrorView(message: err) { Task { await load() } }
                } else if visibleDepartures.isEmpty {
                    emptyScheduleContent
                } else {
                    stopScheduleBoard
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        // `.toolbar(.hidden)` coupe le swipe-retour système — on le réactive.
        .background(InteractivePopGestureEnabler())
        .alert("Connexion requise", isPresented: $showLoginPrompt) {
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Connectez-vous pour sauvegarder vos arrêts favoris et les retrouver sur tous vos appareils.")
        }
        .task(id: scheduleQueryKey) {
            selectedRouteIds = []
            await load()
            guard !Task.isCancelled else { return }
            guard !usesLegacyIDFMSchedule, isLiveNowSearch else {
                stopCitywayStopTracking()
                return
            }
            await startCitywayStopTracking()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard !Task.isCancelled, isLiveNowSearch else { break }
                await loadRealtimeOnly()
            }
        }
        .task(id: idfmRealtimeKey) {
            await pollIDFMStopRealtime()
        }
        .onDisappear {
            idfmPrimGeneration = UUID()
            idfmPrimSnapshot = nil
            idfmLoadGeneration = UUID()
            tearDownStopScheduleLiveWork()
        }
        // Timer 10 s — met à jour "now" pour retirer les lignes passées.
        // Pas d’animation : sinon tout le tableau ré-anime et fige l’UI.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard !Task.isCancelled else { break }
                now = Date()
                refreshVisibleBoard()
            }
        }
        .onChange(of: selectedRouteIds) { _ in refreshVisibleBoard() }
        .onChange(of: displayedCount) { _ in refreshVisibleBoard() }
        .refreshable { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .gtfsPublishedDataDidChange)) { _ in
            Task { await load() }
        }
        .trackNativeScreen(NativeAppScreen.stopSchedule(networkId: networkId, stopId: stopId))
        .sheet(isPresented: $showingDatePicker) {
            StopDatePickerSheet(
                selectedDate: $selectedDate,
                hasCustomScheduleQuery: $hasCustomScheduleQuery,
                isPresented: $showingDatePicker,
                calendar: scheduleCalendar
            )
        }
    }

    /// Recalcule ensemble l'ordre affiché et les contextes de ligne (GPS / RT).
    private func refreshVisibleBoard() {
        expirePublishedRealtime()
        let entries = filteredDepartureEntries
        let deps = entries.map(\.departure)
        if usesLegacyIDFMSchedule {
            let liveConnections = deps.filter(\.isPrimRealtime).map {
                StopConnectionLine(routeId: $0.routeId, displayName: $0.displayRouteName, routeColorHex: $0.routeColorHex)
            }
            var known = Set(connectionLines.map(\.id))
            connectionLines += liveConnections.filter { known.insert($0.id).inserted }
        }
        var displays: [String: DepartureDisplayContext] = [:]
        displays.reserveCapacity(deps.count)
        for entry in entries {
            displays[entry.departure.id] = entry.display
        }
        visibleDepartures = deps
        rowDisplays = displays
        boardHasMore = hasMore
    }

    private func expirePublishedRealtime() {
        for index in allDepartures.indices {
            let departure = allDepartures[index]
            guard departure.forecastValidUntil.map({ $0 <= now }) == true
                    || departure.realtimeStatusValidUntil.map({ $0 <= now }) == true else { continue }
            allDepartures[index].forecastValidUntil = nil
            allDepartures[index].realtimeStatusValidUntil = nil
            allDepartures[index].delayMinutes = 0
            allDepartures[index].isAtStop = false
            allDepartures[index].rt = .theoretical
            applyTripAdminFlags(to: &allDepartures[index])
        }
    }

    // MARK: Header (BusConnect-RN NetworkScreenHeader)

    private var stopScheduleHeader: some View {
        HStack(spacing: 10) {
            stopHeaderCircleButton(
                systemName: "arrow.left",
                accessibilityLabel: "Retour",
                isActive: false,
                activeColor: nil
            ) {
                dismiss()
            }

            BundleLogoImage(
                url: BusNetwork.logoURL(for: networkId),
                maxHeight: 36,
                horizontalPadding: 0,
                verticalPadding: 0,
                forceWhiteInDarkMode: false
            )
            .frame(width: 36, height: 36)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(TimetableStopCity.displayStopName(stopName, city: city))
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Color(.label))
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .tracking(-0.3)
                Text(headerSubtitle)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color(.secondaryLabel))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                stopHeaderCircleButton(
                    systemName: isFavorite ? "star.fill" : "star",
                    accessibilityLabel: isFavorite ? "Retirer des favoris" : "Ajouter aux favoris",
                    isActive: isFavorite,
                    activeColor: Color(red: 1, green: 0.84, blue: 0.04)
                ) {
                    if auth.isAuthenticated {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) {
                            if isFavorite {
                                favorites.remove(stopId: stopId, networkId: networkId)
                            } else {
                                favorites.addManual(stopId: stopId, networkId: networkId, stopName: stopName)
                            }
                        }
                    } else {
                        showLoginPrompt = true
                    }
                }

                if !connectionLines.isEmpty {
                    stopHeaderCircleButton(
                        systemName: "slider.horizontal.3",
                        accessibilityLabel: "Filtrer les lignes",
                        isActive: isFiltered || showFilterPanel,
                        activeColor: Color.accentColor
                    ) {
                        // Pas d’animation : sinon SwiftUI réanime toute la liste (~1–2 s de lag).
                        showFilterPanel.toggle()
                    }
                }

                stopHeaderCircleButton(
                    systemName: "calendar",
                    accessibilityLabel: "Choisir une date",
                    isActive: showingDatePicker,
                    activeColor: Color.accentColor
                ) {
                    showingDatePicker = true
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .background(Color(.systemGroupedBackground))
    }

    private func stopHeaderCircleButton(
        systemName: String,
        accessibilityLabel: String,
        isActive: Bool,
        activeColor: Color?,
        action: @escaping () -> Void
    ) -> some View {
        let iconColor: Color = {
            if isActive, let activeColor { return activeColor }
            return Color(.label)
        }()
        let circleBg: Color = {
            if isActive, let activeColor { return activeColor.opacity(0.14) }
            return Color(.secondarySystemFill)
        }()
        return Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(iconColor)
                .frame(width: 44, height: 44)
                .background(circleBg, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }

    // MARK: Scroll content

    private var emptyScheduleContent: some View {
        VStack(spacing: 0) {
            scheduleDateTimeBar
            EmptyStateView(
                icon: "clock.badge.xmark",
                title: "Aucun départ",
                subtitle: isFiltered
                    ? "Aucun passage des lignes sélectionnées."
                    : isLiveNowSearch
                        ? "Fin de service."
                        : isDayStartQuery
                            ? "Aucun service ce jour-là."
                            : "Aucun départ à partir de \(selectedTimeLabel)."
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var stopScheduleBoard: some View {
        let metrics = departureTableMetrics
        return VStack(spacing: 0) {
            scheduleDateTimeBar
            if let error, usesPrototypeGTFS {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                    Text(error).font(.caption)
                    Button("Réessayer") { Task { await loadRealtimeOnly() } }
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(.secondary)
                .padding(12)
                .accessibilityElement(children: .contain)
            }
            StopScheduleDepartureBoard(
                departures: visibleDepartures,
                displays: rowDisplays,
                metrics: metrics,
                hasMore: boardHasMore,
                isLoadingMore: isLoadingMore,
                isToday: isToday,
                now: now,
                networkId: networkId,
                showNetworkLogo: showNetworkLogoInRows,
                onShowMore: { showMore() },
                onWidthChange: { newWidth in
                    guard abs(newWidth - tableContentWidth) > 0.5 else { return }
                    tableContentWidth = newWidth
                }
            )
            .equatable()
        }
    }

    // MARK: Date / heure (style TimetableView)

    private var scheduleDateTimeBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button { showingDatePicker = true } label: {
                    scheduleNavChip(
                        icon: "calendar",
                        title: selectedDateLabel,
                        expands: true
                    )
                }
                .buttonStyle(.plain)

                Button { showingDatePicker = true } label: {
                    scheduleNavChip(
                        icon: "clock",
                        title: scheduleTimeChipLabel,
                        expands: false,
                        monospaced: !isDayStartQuery
                    )
                }
                .buttonStyle(.plain)
            }

            if showsDayStartButton {
                Button {
                    jumpToDayStart()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sunrise.fill")
                            .font(.system(size: 12, weight: .semibold))
                        Text("Voir les horaires de début de journée")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(Color(.secondaryLabel))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Voir les horaires de début de journée")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 2)
    }

    private func scheduleNavChip(
        icon: String,
        title: String,
        expands: Bool,
        monospaced: Bool = false
    ) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
            Group {
                if monospaced {
                    Text(title)
                        .font(.system(.subheadline, design: .monospaced).weight(.bold))
                } else {
                    Text(title)
                        .font(.subheadline.weight(.bold))
                }
            }
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: expands ? .infinity : nil)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: Filter panel

    private var filterPanel: some View {
        VStack(spacing: 0) {
            // En-tête
            HStack {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(7)
                    .background(Color.purple, in: RoundedRectangle(cornerRadius: 8))

                Text(filterLabel)
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider()

            // Tout sélectionner / décocher
            Button {
                if selectedRouteIds.isEmpty || selectedRouteIds.count == connectionLines.count {
                    selectedRouteIds = []
                } else {
                    selectedRouteIds = Set(connectionLines.map(\.id))
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: selectedRouteIds.isEmpty ? "checkmark.square.fill" : "square")
                        .font(.system(size: 18))
                        .foregroundStyle(selectedRouteIds.isEmpty ? Color.accentColor : Color(.tertiaryLabel))
                    Text(selectedRouteIds.isEmpty ? "Tout décocher" : "Tout sélectionner")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color(.label))
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
            .buttonStyle(.plain)

            Divider()

            // Lignes individuelles
            FlowLayout(spacing: 10) {
                ForEach(connectionLines) { line in
                    Button {
                        toggleRoute(line.id)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: isRouteSelected(line.id) ? "checkmark.square.fill" : "square")
                                .font(.system(size: 16))
                                .foregroundStyle(isRouteSelected(line.id) ? Color.accentColor : Color(.tertiaryLabel))

                            Text(line.displayName)
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .foregroundStyle(line.badgeTextColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(line.badgeColor, in: Rectangle())
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func isRouteSelected(_ lineKey: String) -> Bool {
        selectedRouteIds.isEmpty || selectedRouteIds.contains(lineKey)
    }

    private func toggleRoute(_ lineKey: String) {
        if selectedRouteIds.isEmpty {
            selectedRouteIds = Set(connectionLines.map(\.id).filter { $0 != lineKey })
        } else if selectedRouteIds.contains(lineKey) {
            selectedRouteIds.remove(lineKey)
        } else {
            selectedRouteIds.insert(lineKey)
            if selectedRouteIds.count == connectionLines.count {
                selectedRouteIds = []
            }
        }
    }

    // MARK: Table card

    /// Aligné BusConnect-RN `STOP_SCHEDULE_SHOW_NETWORK_LOGO`.
    private let showNetworkLogoInRows = true
    private let tableHeaderBlue = Color(red: 0, green: 56 / 255, blue: 117 / 255) // #003875

    private var departureTableMetrics: DepartureRow.LayoutMetrics {
        let fallback = UIScreen.main.bounds.width
        let width = tableContentWidth > 0 ? tableContentWidth : fallback
        return DepartureRow.LayoutMetrics.make(width: width)
    }

    private func tableHeader(metrics: DepartureRow.LayoutMetrics) -> some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: metrics.icon, height: 30)
            headerCell("Ligne", width: metrics.line, align: .center)
            Text("Destination")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.leading, 8)
                .padding(.trailing, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            headerCell("Départ", width: metrics.depart, align: .center)
            headerCell("État", width: metrics.state, align: .center)
        }
        .padding(.horizontal, metrics.tableEdgeInset)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .background(tableHeaderBlue)
    }

    private func headerCell(_ label: String, width: CGFloat, align: Alignment) -> some View {
        Text(label)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, alignment: align)
            .padding(.horizontal, 4)
            .frame(width: width)
    }

    // MARK: - Load

    func load() async {
        let generation = UUID()
        scheduleLoadGeneration = generation
        prototypeLiveQueryDate = isLiveNowSearch ? Date() : nil
        tearDownStopScheduleLiveWork()
        isLoading = true; error = nil
        allDepartures = []
        ambiguousGTFSRealtimeTrips = []
        visibleDepartures = []
        rowDisplays = [:]
        boardHasMore = false
        displayedCount = pageSize
        serverHasMore = false
        serverFetchedCount = 0
        isLoadingMore = false
        clientPaginationFallback = false
        nearbyStopIds = []
        // Ne jamais réutiliser des coords d’un arrêt précédent (sinon « Mairie » PSM
        // agrège les Mairie autour d’anciennes coords → 636/6214 Silly-le-Long).
        stopCoordinate = nil
        resolvedCollocatedStops = nil
        vehiclesByTripId = [:]
        stopCoordinatesById = [:]
        citywayLiveVehicles = [:]
        citywayStopTimesByVehicleId = [:]
        tripDisruptionSkippedAtStop = []
        connectionLines = []

        do {
            _ = try await GTFSAppSource.resolve(networkId: networkId)
            for stop in collocatedStops ?? [] { _ = try await GTFSAppSource.resolve(networkId: stop.networkId) }
        } catch {
            self.error = error.localizedDescription
            isLoading = false
            return
        }
        if usesLegacyIDFMSchedule {
            await loadIDFMStopSchedule()
            return
        }

        if usesPrototypeGTFS,
           !(collocatedStops ?? []).contains(where: { !GTFSAppSource.isEnabled(networkId: $0.networkId) }) {
            await loadPrototypeStopSchedule(generation: generation)
            return
        }

        // Coords déjà connues (timeline) — pas besoin d’attendre le hub.
        // Favoris : souvent sans lat/lon → résolution via stop_id ensuite.
        if let lat = stopLat, let lon = stopLon {
            stopCoordinate = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            rememberStopCoordinate(stopId: stopId, lat: lat, lon: lon)
        }

        // Depuis TimetableView (`timetableContext`) : pas de résolution hub
        // (évite freeze iOS 18). Sinon (favoris / widget) : hub avant chargement.
        if timetableContext == nil {
            await resolveCollocatedStopsIfNeeded()
        }

        if isCollocatedMode, let primary = activeCollocatedStops?.first(where: { $0.stopId == stopId && $0.networkId == networkId })
            ?? activeCollocatedStops?.first {
            stopCoordinate = CLLocationCoordinate2D(latitude: primary.stopLat, longitude: primary.stopLon)
            rememberStopCoordinate(stopId: primary.stopId, lat: primary.stopLat, lon: primary.stopLon)
            for stop in activeCollocatedStops ?? [] {
                rememberStopCoordinate(stopId: stop.stopId, lat: stop.stopLat, lon: stop.stopLon)
            }
        }

        let date = selectedDate
        let iso  = isoDate(from: date)
        let todayLoad = Calendar.current.isDateInToday(date)
        let liveNow = isLiveNowSearch
        let startTime = computeStartTime(date: date, liveNow: liveNow)

        do {
            if isCollocatedMode {
                // Pagination 100 % client — comme BusConnect-RN `displayedCount`.
                clientPaginationFallback = true
                pagedStartTime = startTime
                try await loadCollocated(
                    date: date, iso: iso, todayLoad: todayLoad, startTime: startTime)
                // Board prêt AVANT de quitter le loader — sinon flash « Aucun départ ».
                refreshVisibleBoard()
                isLoading = false
                if liveNow {
                    Task {
                        let updated = await fetchAndApplyRealtimeWithTimeout(
                            on: Array(allDepartures.prefix(displayedCount)), limit: displayedCount)
                        if !Task.isCancelled {
                            mergeRT(updated, into: &allDepartures)
                            applyManualStopSuppressionsToAllDepartures()
                            refreshVisibleBoard()
                        }
                    }
                }
                return
            }

            // Phase 1 — métadonnées indexées. Les lignes de correspondance
            // attendent les stop_id GTFS (Cityway KO2 = `6046301` ≠ `60:46301`).
            async let nearbyTask  = fetchNearbyStopIds()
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

            let (nearby, cancelled, delayed) = await (nearbyTask, cancelTask, delayTask)
            nearbyStopIds      = nearby
            cachedCancelledMap = cancelled.dictionaryByTripId()
            cachedDelayedMap   = delayed.dictionaryByTripId()
            connectionLines    = await fetchConnectionLines(
                networkId: networkId,
                stopId: connectionStopId(from: nearby)
            )
            await refreshManualStopSuppressions()

            // Phase 2A : pré-chauffe les deux feeds RT en parallèle avec le RPC
            // → quand le planning arrive, les réponses SIRI sont déjà dans RTDataCache
            if liveNow {
                trackAncillaryTask {
                    _ = await VehicleRealtimeService.fetchVehiclePositions(networkId: networkId)
                }
                trackAncillaryTask {
                    _ = await VehicleRealtimeService.fetchAllTripSnapshots(networkId: networkId)
                }
            }

            // Phase 2B — BusConnect-RN : `stop_schedule_get_trips` (Postgres),
            // jamais le cache Storage bus-data (incomplet / périmé → départs manquants).
            clientPaginationFallback = true
            pagedStartTime = startTime
            let raw = try await fetchScheduleViaRPC(
                networkId: networkId, stopIds: nearby, primaryStopId: connectionStopId(from: nearby),
                date: date, startTime: startTime, todayLoad: todayLoad,
                cancelledMap: cachedCancelledMap, delayedMap: cachedDelayedMap)
            allDepartures = dedupeStopDepartures(raw, primaryStopId: connectionStopId(from: nearby), networkId: networkId)
            displayedCount = pageSize
            // Suppressions sync + board AVANT isLoading=false — sinon ~1 s de « Aucun départ ».
            applyManualStopSuppressionsToAllDepartures()
            refreshVisibleBoard()
            isLoading = false
            await refreshDisruptionSkippedStops()
            applyManualStopSuppressionsToAllDepartures()
            refreshVisibleBoard()

            if liveNow {
                trackAncillaryTask {
                    let updated = await fetchAndApplyRealtimeWithTimeout(
                        on: Array(allDepartures.prefix(displayedCount)), limit: displayedCount)
                    if !Task.isCancelled {
                        mergeRT(updated, into: &allDepartures)
                        applyManualStopSuppressionsToAllDepartures()
                        refreshVisibleBoard()
                    }
                }
            }
        } catch {
            self.error = error.localizedDescription
            isLoading = false
        }
    }

    /// The API pages are collected once; the existing 20-row board keeps its
    /// client pagination. Every dated row retains its original GTFS identity.
    @MainActor
    private func loadPrototypeStopSchedule(generation: UUID) async {
        let date = selectedDate
        let query = scheduleQueryKey
        let live = isLiveNowSearch
        func isCurrent() -> Bool {
            !Task.isCancelled && generation == scheduleLoadGeneration && query == scheduleQueryKey
        }
        do {
            let rows = try await prototypeNearbyStops(networkId: networkId, stopIds: [stopId], name: stopName)
            guard isCurrent() else { return }
            let ids = rows.map(\.stopId)
            nearbyStopIds = ids
            for row in rows {
                if let lat = row.stopLat, let lon = row.stopLon {
                    rememberStopCoordinate(stopId: row.stopId, lat: lat, lon: lon)
                }
            }
            let start = computeStartTime(date: date, liveNow: live)
            let departures = try await fetchPrototypeDepartures(
                networkId: networkId, stopIds: ids, date: date, startTime: start, liveNow: prototypeLiveQueryDate
            )
            guard isCurrent() else { return }
            var lines: [StopConnectionLine] = []
            var seen = Set<String>()
            for id in ids {
                let routes = try await GTFSAppDataService.shared.stopRoutes(networkId: networkId, stopId: id)
                guard isCurrent() else { return }
                for route in routes where seen.insert(route.routeId).inserted {
                    lines.append(StopConnectionLine(
                        routeId: route.routeId, networkId: isCollocatedMode ? networkId : nil,
                        displayName: route.routeShortName?.isEmpty == false ? route.routeShortName! : route.routeId,
                        routeColorHex: route.routeColor
                    ))
                }
            }
            let flags = try await fetchPrototypeAdminFlags(for: departures)
            guard isCurrent() else { return }
            gtfsAdminFlagsByDay = flags
            connectionLines = lines.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
            clientPaginationFallback = true
            pagedStartTime = start
            allDepartures = dedupeStopDepartures(departures, primaryStopId: stopId, networkId: networkId)
            ambiguousGTFSRealtimeTrips = ambiguousRealtimeTrips(in: allDepartures)
            applyManualStopSuppressionsToAllDepartures()
            refreshVisibleBoard()
            isLoading = false
            if live {
                trackAncillaryTask {
                    let updated = await fetchAndApplyRealtimeWithTimeout(
                        on: Array(allDepartures.prefix(displayedCount)), limit: displayedCount
                    )
                    guard isCurrent() else { return }
                    mergeRT(updated, into: &allDepartures)
                    applyManualStopSuppressionsToAllDepartures()
                    refreshVisibleBoard()
                }
            }
        } catch {
            guard isCurrent(), !(error is CancellationError) else { return }
            self.error = error.localizedDescription
            isLoading = false
        }
    }

    private func prototypeNearbyStops(networkId netId: String, stopIds: [String], name: String) async throws -> [GTFSPrototypeStop] {
        let stopIds = IDFMTransportSource.matches(netId)
            ? stopIds.compactMap { IDFMPublishedGTFSIdentity.stop($0)?.stopId } : stopIds
        guard !stopIds.isEmpty else {
            if IDFMTransportSource.matches(netId) { throw GTFSStopScheduleError.legacyIDFMStop }
            throw GTFSAppDataError.inconsistentData
        }
        let catalogue = try await GTFSAppDataService.shared.stops(networkId: netId)
        try Task.checkCancellation()
        guard let anchor = catalogue.first(where: { stopIds.contains($0.stopId) }) else {
            throw GTFSAppDataError.inconsistentData
        }
        let parent = anchor.locationType == 1 ? anchor.stopId : anchor.parentStation
        let anchorName = (anchor.stopName ?? name).trimmingCharacters(in: .whitespacesAndNewlines)
        let origin = anchor.stopLat.flatMap { lat in anchor.stopLon.map { CLLocation(latitude: lat, longitude: $0) } }
        return catalogue.filter { row in
            if stopIds.contains(row.stopId) || row.stopId == anchor.stopId { return true }
            if let parent, !parent.isEmpty, row.stopId == parent || row.parentStation == parent { return true }
            guard !anchorName.isEmpty,
                  row.stopName?.trimmingCharacters(in: .whitespacesAndNewlines)
                    .compare(anchorName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame,
                  let origin, let lat = row.stopLat, let lon = row.stopLon else { return false }
            return origin.distance(from: CLLocation(latitude: lat, longitude: lon)) <= 150
        }.sorted { $0.stopId < $1.stopId }
    }

    private func fetchPrototypeDepartures(
        networkId netId: String, stopIds: [String], date selectedDay: Date, startTime: String, liveNow: Date? = nil
    ) async throws -> [StopDeparture] {
        let source = GTFSAppDataService.shared
        let manifest = try await source.manifest(networkId: netId)
        let calendar = Calendar.current
        var date = selectedDay
        if let liveNow, let zone = TimeZone(identifier: manifest.timezone) {
            var feedCalendar = Calendar(identifier: .gregorian)
            feedCalendar.timeZone = zone
            var day = feedCalendar.dateComponents([.year, .month, .day], from: liveNow)
            // The adapter accepts picker-style civil components. Represent the
            // feed's current civil day in that same input convention.
            day.hour = 12
            guard let representedDay = calendar.date(from: day) else { throw GTFSAppDataError.inconsistentData }
            date = representedDay
        }
        let previous = calendar.date(byAdding: .day, value: -1, to: date) ?? date
        let day = GTFSAppSource.serviceDateString(on: date)
        let previousDay = GTFSAppSource.serviceDateString(on: previous)
        async let today = source.departures(networkId: netId, stopIds: stopIds, serviceDate: day, from: "00:00:00")
        async let yesterday = source.departures(networkId: netId, stopIds: stopIds, serviceDate: previousDay, from: "24:00:00")
        let (todayRows, previousRows) = try await (today, yesterday)
        try Task.checkCancellation()
        guard let threshold = liveNow?.addingTimeInterval(-900)
                ?? prototypeCivilThreshold(startTime, on: date, timeZone: manifest.timezone) else {
            throw GTFSAppDataError.inconsistentData
        }
        return try [(date, day, todayRows), (previous, previousDay, previousRows)].flatMap { serviceDate, day, rows in
            try rows.compactMap { row -> StopDeparture? in
                guard let instant = GTFSAppSource.dateFromGTFS(row.departureTime, on: serviceDate, timeZone: manifest.timezone) else {
                    throw GTFSAppDataError.inconsistentData
                }
                guard instant >= threshold else { return nil }
                return StopDeparture(
                    tripId: row.tripId, routeId: row.routeId, stopId: row.stopId,
                    stopSequence: row.stopSequence, tripHeadsign: row.displayHeadsign,
                    routeShortName: row.routeShortName, routeColorHex: row.routeColor,
                    routeType: row.routeType ?? 3, scheduledTime: row.departureTime,
                    scheduledDate: instant, gtfsServiceDate: day, gtfsTimeZone: manifest.timezone,
                    sourceNetworkId: netId,
                    idfmBadgeMode: IDFMTransportSource.badgeMode(networkId: netId, routeId: row.routeId, routeType: row.routeType ?? 3)
                )
            }
        }.sorted { ($0.scheduledDate ?? .distantFuture) < ($1.scheduledDate ?? .distantFuture) }
    }

    /// The search field is a civil clock, while GTFS times are elapsed seconds
    /// from noon minus twelve hours. These origins differ on a DST transition.
    private func prototypeCivilThreshold(_ time: String, on date: Date, timeZone: String) -> Date? {
        guard let seconds = GTFSAppSource.secondsFromGTFS(time), seconds < 86_400,
              let zone = TimeZone(identifier: timeZone) else { return nil }
        var components = Calendar.current.dateComponents([.year, .month, .day], from: date)
        components.hour = seconds / 3600
        components.minute = (seconds % 3600) / 60
        components.second = seconds % 60
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: components)
    }

    private func ambiguousRealtimeTrips(in departures: [StopDeparture]) -> Set<String> {
        var days: [String: Set<String>] = [:]
        for departure in departures {
            guard let day = departure.gtfsServiceDate else { continue }
            days["\(departure.sourceNetworkId ?? networkId)|\(departure.tripId)", default: []].insert(day)
        }
        return Set(days.filter { $0.value.count > 1 }.keys)
    }

    private func permitsRealtime(for departure: StopDeparture) -> Bool {
        guard let day = departure.gtfsServiceDate else { return true }
        guard !ambiguousGTFSRealtimeTrips.contains("\(departure.sourceNetworkId ?? networkId)|\(departure.tripId)") else { return false }
        // The shared realtime parser has no dated trip identity and assumes a
        // civil-midnight clock for time-only predictions. Keep static/manual
        // states on DST days where that origin differs from GTFS noon−12h.
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, let zone = departure.gtfsTimeZone,
              let date = Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)),
              let civil = prototypeCivilThreshold("00:00:00", on: date, timeZone: zone),
              let gtfs = GTFSAppSource.dateFromGTFS("00:00:00", on: date, timeZone: zone) else { return false }
        // Published IDFM joins a dated GTFS trip with absolute forecast times.
        // It does not use the older parser's civil-midnight approximation.
        if IDFMTransportSource.matches(departure.sourceNetworkId ?? networkId), zone == "Europe/Paris" { return true }
        return abs(gtfs.timeIntervalSince(civil)) < 1
    }

    private func prototypeSequenceRelation(_ departure: StopDeparture, vehicleSequence: Int?) -> ComparisonResult? {
        guard departure.gtfsServiceDate != nil, let stop = departure.stopSequence, let vehicleSequence else { return nil }
        if vehicleSequence < stop { return .orderedAscending }
        if vehicleSequence > stop { return .orderedDescending }
        return .orderedSame
    }

    private func isRepeatedGTFSStop(_ departure: StopDeparture) -> Bool {
        guard departure.gtfsServiceDate != nil else { return false }
        return Set(allDepartures.filter {
            $0.gtfsServiceDate == departure.gtfsServiceDate && $0.tripId == departure.tripId
                && $0.sourceNetworkId == departure.sourceNetworkId && $0.stopId == departure.stopId
        }.map(\.stopSequence)).count > 1
    }

    private func snapshotSkipsDeparture(_ departure: StopDeparture, snapshot: TripRealtimeSnapshot) -> Bool {
        if isRepeatedGTFSStop(departure) {
            return snapshot.tripCanceled
                || departure.stopSequence.map { snapshot.skippedByStopSequence[$0] == true } == true
        }
        return snapshot.isStopSkipped(stopId: departure.stopId, stopSequence: departure.stopSequence,
                                      strictIdentifiers: departure.gtfsServiceDate != nil)
    }

    private func realtimeSnapshot(for departure: StopDeparture,
                                  in snapshots: [String: TripRealtimeSnapshot?]) -> TripRealtimeSnapshot? {
        if let exact = snapshots[departure.tripId] { return exact }
        guard departure.gtfsServiceDate == nil else { return nil }
        return snapshots.first(where: {
            departure.tripId.hasSuffix($0.key) || $0.key.hasSuffix(departure.tripId)
        })?.value ?? nil
    }

    @discardableResult
    private func applySnapshotSuppression(to departure: inout StopDeparture,
                                          snapshot: TripRealtimeSnapshot, at instant: Date) -> Bool {
        guard snapshot.isFresh(at: instant), snapshotSkipsDeparture(departure, snapshot: snapshot) else { return false }
        departure.rt = .skipped(nil)
        departure.delayMinutes = 0
        departure.isAtStop = false
        departure.forecastValidUntil = nil
        departure.realtimeStatusValidUntil = snapshot.expiresAt
        return true
    }

    private func snapshotDelay(for departure: StopDeparture, snapshot: TripRealtimeSnapshot) -> Int? {
        if let sequence = departure.stopSequence, let delay = snapshot.delayByStopSequence[sequence] { return delay }
        guard !isRepeatedGTFSStop(departure) else { return nil }
        return snapshot.delayByStopId[departure.stopId] ?? snapshot.tripDelayMinutes
    }

    private func fetchPrototypeAdminFlags(for departures: [StopDeparture]) async throws -> [String: GTFSAdminFlags] {
        var result: [String: GTFSAdminFlags] = [:]
        for departure in departures {
            guard let day = departure.gtfsServiceDate else { continue }
            let netId = departure.sourceNetworkId ?? networkId
            let key = "\(netId)|\(day)"
            guard result[key] == nil else { continue }
            async let cancelled: [CancelledTrip] = SupabaseService.shared.fetch(
                from: "cancelled_trips", query: ["network_id": "eq.\(netId)", "cancellation_date": "eq.\(day)"], select: "trip_id,reason"
            )
            async let delayed: [DelayedTrip] = SupabaseService.shared.fetch(
                from: "delayed_trips", query: ["network_id": "eq.\(netId)", "delay_date": "eq.\(day)"], select: "trip_id,delay_minutes,reason"
            )
            async let suppressed: [ManualStopSuppression] = SupabaseService.shared.fetch(
                from: "manual_stop_suppressions",
                query: ["network_id": "eq.\(netId)", "date_from": "lte.\(day)", "date_to": "gte.\(day)"],
                select: "id,network_id,trip_id,stop_id,stop_sequence,date_from,date_to,reason,description,affected_stops_names"
            )
            do {
                let (cancellations, delays, suppressions) = try await (cancelled, delayed, suppressed)
                try Task.checkCancellation()
                var lookup: [GTFSStopSuppressionKey: ManualStopSuppressionInfo] = [:]
                for row in suppressions {
                    lookup[GTFSStopSuppressionKey(tripId: row.tripId, stopId: row.stopId, sequence: row.stopSequence)] =
                        ManualStopSuppressionInfo(reason: row.reason, description: row.description)
                }
                result[key] = GTFSAdminFlags(cancelled: cancellations.dictionaryByTripId(), delayed: delays.dictionaryByTripId(), suppressions: lookup)
            } catch {
                if Task.isCancelled || error is CancellationError { throw CancellationError() }
                throw GTFSStopScheduleError.manualStatusesUnavailable
            }
        }
        return result
    }

    private func prototypeAdminFlags(for departure: StopDeparture, networkId override: String? = nil) -> GTFSAdminFlags? {
        guard let day = departure.gtfsServiceDate else { return nil }
        return gtfsAdminFlagsByDay["\(override ?? departure.sourceNetworkId ?? networkId)|\(day)"]
    }

    private func manualDelay(for departure: StopDeparture) -> DelayedTrip? {
        if departure.gtfsServiceDate != nil { return prototypeAdminFlags(for: departure)?.delayed[departure.tripId] }
        return cachedDelayedMap[tripCacheKey(tripId: departure.tripId, networkId: departure.sourceNetworkId)]
    }

    @MainActor
    private func loadIDFMStopSchedule() async {
        let generation = UUID()
        idfmLoadGeneration = generation
        tearDownStopScheduleLiveWork()
        cachedCancelledMap = [:]
        cachedDelayedMap = [:]
        manualStopSuppressionByNetwork = [:]
        clientPaginationFallback = true
        let date = selectedDate
        let calendar = IDFMStopDepartureBuilder.calendar
        let minimumDate = isLiveNowSearch
            ? Date().addingTimeInterval(-30)
            : (calendar.dateInterval(of: .minute, for: date)?.start ?? date)
        do {
            guard let numericStopId = Int(stopId), numericStopId > 0 else {
                throw IDFMTransportError.invalidResponse
            }
            let routes = try await IDFMTransportService.shared.routes(servingStopId: stopId)
            try Task.checkCancellation()
            let departures = try await withThrowingTaskGroup(of: [StopDeparture].self) { group in
                var pending = routes.makeIterator()
                func enqueue(_ route: BusRoute) {
                    group.addTask {
                        do {
                            let bundle = try await CitywayLineScheduleService.shared.load(
                                networkId: IDFMTransportSource.networkId,
                                routeShortName: route.routeShortName ?? route.routeId,
                                routeId: route.routeId,
                                date: date
                            )
                            try Task.checkCancellation()
                            return IDFMStopDepartureBuilder.departures(
                                route: route, schedules: Array(bundle.schedules.values),
                                stopId: numericStopId, day: date, from: minimumDate
                            )
                        } catch CitywayLineScheduleError.empty {
                            return []
                        }
                    }
                }
                for _ in 0..<3 {
                    if let route = pending.next() { enqueue(route) }
                }
                var result: [StopDeparture] = []
                while let next = try await group.next() {
                    result += next
                    try Task.checkCancellation()
                    if let route = pending.next() { enqueue(route) }
                }
                return result
            }
            guard !Task.isCancelled, idfmLoadGeneration == generation else { return }
            connectionLines = routes.map {
                StopConnectionLine(
                    routeId: $0.routeId,
                    displayName: "\(IDFMTransportSource.category(for: $0).title) \($0.displayName)",
                    routeColorHex: $0.routeColor
                )
            }
            selectedRouteIds.formIntersection(Set(connectionLines.map(\.id)))
            allDepartures = departures
            now = Date()
            refreshVisibleBoard()
            isLoading = false
        } catch {
            guard !Task.isCancelled, idfmLoadGeneration == generation else { return }
            self.error = error.localizedDescription
            isLoading = false
        }
    }

    @MainActor
    private func pollIDFMStopRealtime() async {
        guard usesLegacyIDFMSchedule else { return }
        let generation = UUID()
        idfmPrimGeneration = generation
        idfmPrimSnapshot = nil
        refreshVisibleBoard()
        guard isLiveNowSearch, scenePhase == .active else { return }
        idfmPrimRoutes = await IDFMTransportService.shared.cachedRoutes() ?? []
        while !Task.isCancelled {
            do {
                let snapshot = try await IDFMPrimService.shared.stopSnapshot(citywayStopId: stopId)
                guard !Task.isCancelled, idfmPrimGeneration == generation,
                      isLiveNowSearch, scenePhase == .active else { return }
                idfmPrimSnapshot = snapshot
            } catch {
                guard !Task.isCancelled, idfmPrimGeneration == generation else { return }
                idfmPrimSnapshot = nil
            }
            now = Date()
            refreshVisibleBoard()
            do { try await Task.sleep(nanoseconds: 30_000_000_000) }
            catch { return }
            guard isLiveNowSearch, scenePhase == .active else { return }
        }
    }

    /// Widget / favoris : détecte le hub comme le widget (200 m) puis repli sur l'index local.
    /// Ne doit jamais bloquer le MainActor (pas de rebuild d’index France ici).
    private func resolveCollocatedStopsIfNeeded() async {
        guard !usesPrototypeGTFS else { return }
        guard collocatedStops == nil, resolvedCollocatedStops == nil else { return }

        // Ne pas passer les lat/lon du favori : hubStopsForSchedule résout via stop_id.
        let hub = await CollocatedStopsIndex.shared.hubStopsForSchedule(
            networkId: networkId,
            stopId: stopId,
            stopName: stopName,
            coordinate: nil
        )
        guard !Task.isCancelled, let hub else { return }
        resolvedCollocatedStops = hub
    }

    private struct CollocatedNetworkLoadResult {
        let networkId: String
        let stopIds: [String]
        let departures: [StopDeparture]
        let connections: [StopConnectionLine]
        let cancelled: [String: String]
        let delayed: [String: DelayedTrip]
    }

    /// Charge un lot par réseau via RPC (BusConnect-RN), puis pagination 100% client.
    private func loadCollocated(date: Date, iso: String, todayLoad: Bool, startTime: String) async throws {
        let generation = scheduleLoadGeneration
        let query = scheduleQueryKey
        guard let activeCollocatedStops else { return }
        let grouped = Dictionary(grouping: activeCollocatedStops) {
            SupabaseService.normalizedNetworkId($0.networkId)
        }

        var mergedDepartures: [StopDeparture] = []
        var mergedConnections: [StopConnectionLine] = []
        var mergedCancelled: [String: String] = [:]
        var mergedDelayed: [String: DelayedTrip] = [:]
        var mergedNearby: [String] = []

        try await withThrowingTaskGroup(of: CollocatedNetworkLoadResult.self) { group in
            for (_, stops) in grouped {
                guard let apiNetworkId = stops.first?.networkId else { continue }
                group.addTask {
                    try await self.loadCollocatedNetwork(
                        networkId: apiNetworkId,
                        stops: stops,
                        iso: iso,
                        date: date,
                        todayLoad: todayLoad,
                        startTime: startTime
                    )
                }
            }
            for try await result in group {
                mergedDepartures.append(contentsOf: result.departures)
                mergedConnections.append(contentsOf: result.connections)
                mergedNearby.append(contentsOf: result.stopIds)
                for (key, value) in result.cancelled { mergedCancelled[key] = value }
                for (key, value) in result.delayed { mergedDelayed[key] = value }
            }
        }

        let prototypeFlags = try await fetchPrototypeAdminFlags(for: mergedDepartures)
        guard !Task.isCancelled, generation == scheduleLoadGeneration, query == scheduleQueryKey else { throw CancellationError() }
        gtfsAdminFlagsByDay = prototypeFlags
        nearbyStopIds = Array(Set(mergedNearby))
        cachedCancelledMap = mergedCancelled
        cachedDelayedMap = mergedDelayed
        connectionLines = mergedConnections.sorted {
            $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
        allDepartures = dedupeMergedCollocatedDepartures(mergedDepartures).sorted { compareDepartures($0, $1) }
        ambiguousGTFSRealtimeTrips = ambiguousRealtimeTrips(in: allDepartures)
        displayedCount = pageSize
        await refreshManualStopSuppressions()
        await refreshDisruptionSkippedStops()
        applyManualStopSuppressionsToAllDepartures()
        refreshVisibleBoard()

        if isLiveNowSearch {
            await withTaskGroup(of: Void.self) { group in
                for (_, stops) in grouped {
                    guard let apiNetworkId = stops.first?.networkId else { continue }
                    group.addTask {
                        _ = await VehicleRealtimeService.fetchVehiclePositions(networkId: apiNetworkId)
                        _ = await VehicleRealtimeService.fetchAllTripSnapshots(networkId: apiNetworkId)
                    }
                }
            }
        }
    }

    /// Charge les départs via `stop_schedule_get_trips` (BusConnect-RN) — pas de cache Storage.
    private func loadCollocatedNetwork(
        networkId netId: String,
        stops: [BusStop],
        iso: String,
        date: Date,
        todayLoad: Bool,
        startTime: String
    ) async throws -> CollocatedNetworkLoadResult {
        let primaryStopIdForNetwork = primaryStopId(in: stops, networkId: netId)
        let primaryStop = stops.first(where: { $0.stopId == primaryStopIdForNetwork }) ?? stops.first

        // Ne pas charger tous les arrêts du hub 200 m (ex. Bibliothèque près de Mairie).
        // Ancre = arrêt ouvert / primaire du réseau, puis quais + homonymes proches.
        let seedName = primaryStop?.stopName.isEmpty == false
            ? primaryStop!.stopName
            : stopName
        var stopIds = await expandStopIdsWithinNetwork(
            networkId: netId,
            stopIds: [primaryStopIdForNetwork],
            stopName: seedName
        )

        async let cancelledTask: [CancelledTrip] = (try? await SupabaseService.shared.fetch(
            from: "cancelled_trips",
            query: ["network_id": "eq.\(netId)", "cancellation_date": "eq.\(iso)"],
            select: "trip_id,reason"
        )) ?? []
        async let delayedTask: [DelayedTrip] = (try? await SupabaseService.shared.fetch(
            from: "delayed_trips",
            query: ["network_id": "eq.\(netId)", "delay_date": "eq.\(iso)"],
            select: "trip_id,delay_minutes,reason"
        )) ?? []
        async let connectionsTask = fetchConnectionLines(
            networkId: netId,
            stopId: connectionStopId(from: stopIds)
        )

        let (cancelled, delayed, connections) = await (cancelledTask, delayedTask, connectionsTask)
        let cancelledMap = Dictionary(uniqueKeysWithValues: cancelled.dictionaryByTripId().map {
            (self.tripCacheKey(tripId: $0.key, networkId: netId), $0.value)
        })
        let delayedMap = Dictionary(uniqueKeysWithValues: delayed.dictionaryByTripId().map {
            (self.tripCacheKey(tripId: $0.key, networkId: netId), $0.value)
        })

        let schedulePrimary = connectionStopId(from: stopIds)
        var deps = try await fetchScheduleViaRPC(
            networkId: netId,
            stopIds: stopIds,
            primaryStopId: schedulePrimary,
            date: date,
            startTime: startTime,
            todayLoad: todayLoad,
            cancelledMap: cancelledMap,
            delayedMap: delayedMap
        )
        for idx in deps.indices {
            deps[idx].sourceNetworkId = netId
        }
        deps = dedupeStopDepartures(
            deps,
            primaryStopId: schedulePrimary,
            networkId: netId
        )
        return CollocatedNetworkLoadResult(
            networkId: netId,
            stopIds: stopIds,
            departures: deps,
            connections: connections,
            cancelled: cancelledMap,
            delayed: delayedMap
        )
    }

    private func primaryStopId(in stops: [BusStop], networkId netId: String) -> String {
        if SupabaseService.networkIdsMatch(netId, networkId) {
            return stopId
        }
        if let coord = stopCoordinate {
            let anchor = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
            return stops.min {
                CLLocation(latitude: $0.stopLat, longitude: $0.stopLon).distance(from: anchor)
                    < CLLocation(latitude: $1.stopLat, longitude: $1.stopLon).distance(from: anchor)
            }?.stopId ?? stops.first?.stopId ?? stopId
        }
        return stops.first?.stopId ?? stopId
    }

    /// Dédoublonnage BusConnect-RN : 1 ligne par trip (préfère le quai primaire).
    /// Ne fusionne plus les trips distincts même route/heure/destination (ça coupait des départs).
    private func dedupeStopDepartures(
        _ departures: [StopDeparture],
        primaryStopId preferredStopId: String,
        networkId: String
    ) -> [StopDeparture] {
        let sorted = departures.sorted { a, b in
            if let left = a.scheduledDate, let right = b.scheduledDate, left != right { return left < right }
            if a.effectiveSortKey != b.effectiveSortKey {
                return a.effectiveSortKey < b.effectiveSortKey
            }
            if a.stopId == preferredStopId && b.stopId != preferredStopId { return true }
            if b.stopId == preferredStopId && a.stopId != preferredStopId { return false }
            return a.tripId < b.tripId
        }
        var seenTripIds = Set<String>()
        var preferredGTFSStopByTrip: [String: String] = [:]
        for dep in sorted where dep.gtfsServiceDate != nil {
            let key = "\(dep.gtfsServiceDate ?? "")|\(tripCacheKey(tripId: dep.tripId, networkId: networkId))"
            if preferredGTFSStopByTrip[key] == nil || dep.stopId == preferredStopId {
                preferredGTFSStopByTrip[key] = dep.stopId
            }
        }
        var result: [StopDeparture] = []
        result.reserveCapacity(sorted.count)
        for dep in sorted {
            let tripKey = "\(dep.gtfsServiceDate ?? "")|\(tripCacheKey(tripId: dep.tripId, networkId: networkId))"
            if dep.gtfsServiceDate != nil {
                // Prefer one platform, but retain every visit to that platform
                // on loop trips (including stop_sequence = 0).
                guard preferredGTFSStopByTrip[tripKey] == dep.stopId,
                      seenTripIds.insert(dep.id).inserted else { continue }
                result.append(dep)
                continue
            }
            if seenTripIds.contains(tripKey) { continue }
            seenTripIds.insert(tripKey)
            result.append(dep)
        }
        return result
    }

    private func dedupeMergedCollocatedDepartures(_ departures: [StopDeparture]) -> [StopDeparture] {
        var seen = Set<String>()
        return departures.filter { dep in
            if dep.gtfsServiceDate != nil { return seen.insert(dep.id).inserted }
            return seen.insert("\(dep.gtfsServiceDate ?? "")|\(tripCacheKey(tripId: dep.tripId, networkId: dep.sourceNetworkId))").inserted
        }
    }

    private func tripCacheKey(tripId: String, networkId: String?) -> String {
        guard isCollocatedMode, let networkId else { return tripId }
        return "\(networkId)|\(tripId)"
    }

    private func networkIdsForSuppressions() -> [String] {
        if isCollocatedMode { return uniqueCollocatedNetworkIds }
        return [networkId]
    }

    private func refreshManualStopSuppressions() async {
        let generation = scheduleLoadGeneration
        let query = scheduleQueryKey
        let date = selectedDate
        if allDepartures.contains(where: { $0.gtfsServiceDate != nil }) {
            do {
                let flags = try await fetchPrototypeAdminFlags(for: allDepartures)
                guard !Task.isCancelled, generation == scheduleLoadGeneration, query == scheduleQueryKey else { return }
                gtfsAdminFlagsByDay = flags
                error = nil
            } catch {
                guard !Task.isCancelled, generation == scheduleLoadGeneration, query == scheduleQueryKey else { return }
                // Keep the last verified flags if the overlay service fails.
                self.error = error.localizedDescription
                return
            }
        }
        var byNet: [String: [String: ManualStopSuppressionInfo]] = [:]
        for netId in networkIdsForSuppressions() where !GTFSAppSource.isEnabled(networkId: netId) {
            let loaded = await ManualStopSuppressionLookup.load(networkId: netId, date: date)
            byNet[netId] = loaded.lookup
            if !loaded.lookup.isEmpty {
                SharedSuppressionCache.save(networkId: netId, date: date, lookup: loaded.lookup)
            }
        }
        guard !Task.isCancelled, generation == scheduleLoadGeneration, query == scheduleQueryKey else { return }
        manualStopSuppressionByNetwork = byNet
    }

    private func manualSuppressionInfo(for dep: StopDeparture, networkId override: String? = nil) -> ManualStopSuppressionInfo? {
        let netId = override ?? dep.sourceNetworkId ?? networkId
        if dep.gtfsServiceDate != nil {
            let lookup = prototypeAdminFlags(for: dep, networkId: netId)?.suppressions ?? [:]
            return lookup[GTFSStopSuppressionKey(tripId: dep.tripId, stopId: dep.stopId, sequence: dep.stopSequence)]
                ?? lookup[GTFSStopSuppressionKey(tripId: dep.tripId, stopId: dep.stopId, sequence: nil)]
        }
        let lookup = manualStopSuppressionByNetwork[netId] ?? [:]
        return ManualStopSuppressionLookup.info(
            in: lookup,
            tripId: dep.tripId,
            stopId: dep.stopId,
            stopSequence: dep.stopSequence
        )
    }

    private func applyTripAdminFlags(
        to dep: inout StopDeparture,
        cancelledMap: [String: String]? = nil,
        delayedMap: [String: DelayedTrip]? = nil,
        networkId netId: String? = nil
    ) {
        let resolvedNet = netId ?? dep.sourceNetworkId ?? networkId
        let key = tripCacheKey(
            tripId: dep.tripId,
            networkId: isCollocatedMode ? resolvedNet : dep.sourceNetworkId
        )
        let flags = prototypeAdminFlags(for: dep, networkId: resolvedNet)
        let cancelled = dep.gtfsServiceDate != nil ? (flags?.cancelled ?? [:]) : (cancelledMap ?? cachedCancelledMap)
        let delayed = dep.gtfsServiceDate != nil ? (flags?.delayed ?? [:]) : (delayedMap ?? cachedDelayedMap)
        let lookupKey = dep.gtfsServiceDate != nil ? dep.tripId : key
        let suppression = manualSuppressionInfo(for: dep, networkId: resolvedNet)
        let disruption = isDisruptionSkippedForDeparture(dep, networkId: resolvedNet)
        if cancelled[lookupKey] != nil || suppression != nil || disruption || delayed[lookupKey] != nil {
            dep.forecastValidUntil = nil
            dep.realtimeStatusValidUntil = nil
        }

        if let reason = cancelled[lookupKey] {
            dep.rt = .cancelled(reason.isEmpty ? nil : reason)
            dep.delayMinutes = 0
            return
        }
        if let info = suppression {
            dep.rt = .skipped(info.reason)
            dep.delayMinutes = 0
            return
        }
        if disruption {
            dep.rt = .skipped(nil)
            dep.delayMinutes = 0
            return
        }
        if let d = delayed[lookupKey] {
            dep.rt = .delayed(d.delayMinutes)
            dep.delayMinutes = d.delayMinutes
        }
    }

    private func applyManualStopSuppressionsToAllDepartures() {
        for idx in allDepartures.indices {
            applyTripAdminFlags(to: &allDepartures[idx])
        }
    }

    private func isDisruptionSkippedForDeparture(_ dep: StopDeparture, networkId netId: String) -> Bool {
        let tripKey = tripCacheKey(tripId: dep.tripId, networkId: isCollocatedMode ? netId : dep.sourceNetworkId)
        return tripDisruptionSkippedAtStop.contains(tripKey)
    }

    private func matchesDisruptionAtThisStop(_ skipped: OiseMobDisruptionSkippedStops, departureStopId: String) -> Bool {
        guard !skipped.isEmpty else { return false }
        var idsToTry = Set<String>([departureStopId, stopId])
        idsToTry.formUnion(nearbyStopIds)
        for id in idsToTry where skipped.matches(stopId: id, stopName: stopName) {
            return true
        }
        return skipped.matches(stopId: departureStopId, stopName: stopName)
    }

    /// Perturbations Oise Mobilité : par course, comme TimetableView (plus fiable que route+direction seul).
    private func refreshDisruptionSkippedStops() async {
        guard !allDepartures.isEmpty else {
            tripDisruptionSkippedAtStop = []
            return
        }

        let referenceDate = disruptionReferenceDateForStopSchedule()
        var skippedTrips = Set<String>()

        var workItems: [StopScheduleTripWorkItem] = []
        var seen = Set<String>()
        for dep in allDepartures {
            let netId = dep.sourceNetworkId ?? networkId
            let key = tripCacheKey(tripId: dep.tripId, networkId: isCollocatedMode ? netId : dep.sourceNetworkId)
            guard seen.insert(key).inserted else { continue }
            let line = dep.routeShortName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? dep.routeShortName! : dep.routeId
            workItems.append(StopScheduleTripWorkItem(
                networkId: netId,
                tripId: dep.tripId,
                routeId: dep.routeId,
                routeShortName: line,
                sampleStopId: dep.stopId
            ))
        }

        let networkContexts = await loadDisruptionContexts(for: workItems)

        await withTaskGroup(of: (String, Bool).self) { group in
            for item in workItems {
                group.addTask {
                    let tripKey = self.tripCacheKey(
                        tripId: item.tripId,
                        networkId: self.isCollocatedMode ? item.networkId : nil
                    )
                    let context = networkContexts[item.networkId]
                    let affected = await self.isTripDisruptionSkippedAtStop(
                        networkId: item.networkId,
                        tripId: item.tripId,
                        routeId: item.routeId,
                        routeShortName: item.routeShortName,
                        departureStopId: item.sampleStopId,
                        referenceDate: referenceDate,
                        disruptions: context?.disruptions ?? [],
                        citywayNetworkId: context?.citywayId
                    )
                    return (tripKey, affected)
                }
            }
            for await (tripKey, affected) in group where affected {
                skippedTrips.insert(tripKey)
            }
        }

        tripDisruptionSkippedAtStop = skippedTrips
    }

    private struct NetworkDisruptionContext {
        let citywayId: Int
        let disruptions: [OiseMobDisruption]
    }

    private func loadDisruptionContexts(for items: [StopScheduleTripWorkItem]) async -> [String: NetworkDisruptionContext] {
        let networkIds = Set(items.map(\.networkId))
        var result: [String: NetworkDisruptionContext] = [:]
        await withTaskGroup(of: (String, NetworkDisruptionContext?).self) { group in
            for netId in networkIds {
                let sample = items.first { $0.networkId == netId }
                group.addTask {
                    guard let sample else { return (netId, nil) }
                    let line = sample.routeShortName
                    let (_, citywayId) = await OiseMobDisruptionService.shared.disruptionsForLine(
                        networkId: netId,
                        routeShortName: line,
                        routeId: sample.routeId,
                        activeOnlyAt: nil
                    )
                    guard let citywayId else { return (netId, nil) }
                    do {
                        let all = try await OiseMobDisruptionService.shared.fetchDisruptions()
                        let filtered = all.filter { disruption in
                            disruption.affectedLines.contains { $0.networkId == citywayId }
                        }
                        return (netId, NetworkDisruptionContext(citywayId: citywayId, disruptions: filtered))
                    } catch {
                        return (netId, nil)
                    }
                }
            }
            for await (netId, context) in group {
                if let context { result[netId] = context }
            }
        }
        return result
    }

    private func disruptionReferenceDateForStopSchedule() -> Date {
        var cal = Calendar.current
        cal.locale = Locale(identifier: "fr_FR")
        var comps = cal.dateComponents([.year, .month, .day], from: selectedDate)
        comps.hour = 12
        comps.minute = 0
        comps.second = 0
        return cal.date(from: comps) ?? selectedDate
    }

    private func isTripDisruptionSkippedAtStop(
        networkId netId: String,
        tripId: String,
        routeId: String,
        routeShortName: String,
        departureStopId: String,
        referenceDate: Date,
        disruptions: [OiseMobDisruption],
        citywayNetworkId: Int?
    ) async -> Bool {
        guard !GTFSAppSource.isEnabled(networkId: netId) else { return false }
        guard let citywayNetworkId, !disruptions.isEmpty else { return false }

        struct TripMeta: Decodable {
            let directionId: Int?
            let tripHeadsign: String?
        }
        let metaRows: [TripMeta] = (try? await SupabaseService.shared.fetch(
            from: "trips",
            query: ["network_id": "eq.\(netId)", "trip_id": "eq.\(tripId)"],
            select: "direction_id,trip_headsign",
            limit: 1
        )) ?? []
        let meta = metaRows.first

        let stopTimes = await fetchStopTimesForTrip(networkId: netId, tripId: tripId)
        guard !stopTimes.isEmpty else { return false }

        let lineNumber = routeShortName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? routeId : routeShortName

        let tripRef = stopTimes.first?.departureDate(referenceDate: selectedDate) ?? referenceDate
        let skipped = OiseMobDisruptionSkippedStops.compute(
            disruptions: disruptions,
            citywayNetworkId: citywayNetworkId,
            routeShortName: lineNumber,
            routeId: routeId,
            directionId: meta?.directionId ?? 0,
            tripHeadsign: meta?.tripHeadsign,
            stopTimes: stopTimes,
            referenceDate: tripRef
        )
        return matchesDisruptionAtThisStop(skipped, departureStopId: departureStopId)
    }

    private func fetchStopTimesForTrip(networkId netId: String, tripId: String) async -> [StopTimeEntry] {
        if GTFSAppSource.isEnabled(networkId: netId) {
            return (try? await GTFSAppDataService.shared.tripStopTimes(networkId: netId, tripId: tripId)) ?? []
        }
        if await BusScheduleService.shared.supportsStorage(networkId: netId) {
            if let rows = try? await BusScheduleService.shared.loadTripStopTimes(
                networkId: netId,
                tripId: tripId,
                screen: "StopScheduleView.tripMeta"
            ) {
                return rows
            }
            return []
        }

        struct Row: Decodable {
            let stopId: String?
            let stopSequence: Int?
            let departureTime: String?
            let arrivalTime: String?
            let stops: StopEmbed?
            struct StopEmbed: Decodable {
                let stopName: String?
            }
        }
        let rows: [Row] = (try? await SupabaseService.shared.fetch(
            from: "stop_times",
            query: ["network_id": "eq.\(netId)", "trip_id": "eq.\(tripId)"],
            select: "stop_id,stop_sequence,departure_time,arrival_time,stops(stop_name)",
            order: "stop_sequence",
            limit: 250
        )) ?? []
        return rows.map { row in
            StopTimeEntry(
                stopId: row.stopId,
                arrivalTime: row.arrivalTime,
                departureTime: row.departureTime,
                stopSequence: row.stopSequence,
                stops: row.stops.map { StopInfo(stopId: row.stopId, stopName: $0.stopName, city: nil, stopDesc: nil, stopLat: nil, stopLon: nil) }
            )
        }
    }

    /// Ligne HDF Cityway (KO2 / TRIO / RIO4) : le `code` Server R est `6046301`,
    /// le GTFS est `60:46301`. TOHM / AXO ont déjà le même identifiant des deux côtés.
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

    private struct ScheduleStopAnchorRow: Decodable {
        let stopId: String
        let stopName: String?
        let stopLat: Double?
        let stopLon: Double?
        let parentStation: String?
        let city: String?
    }

    private func fetchStopRows(
        networkId netId: String,
        stopId rawStopId: String,
        limit: Int = 1
    ) async -> [ScheduleStopAnchorRow] {
        if GTFSAppSource.isEnabled(networkId: netId) {
            let rows = (try? await GTFSAppDataService.shared.stops(networkId: netId)) ?? []
            return rows.filter { $0.stopId == rawStopId }.prefix(limit).map {
                ScheduleStopAnchorRow(stopId: $0.stopId, stopName: $0.stopName, stopLat: $0.stopLat,
                                      stopLon: $0.stopLon, parentStation: $0.parentStation,
                                      city: GTFSAppSource.stopCity(networkId: netId, stopDescription: $0.stopDesc, explicitCity: $0.stopCity))
            }
        }
        for id in Self.gtfsStopIdCandidates(from: rawStopId) {
            let rows: [ScheduleStopAnchorRow] = (try? await SupabaseService.shared.fetch(
                from: "stops",
                query: ["network_id": "eq.\(netId)", "stop_id": "eq.\(id)"],
                select: "stop_id,stop_name,stop_lat,stop_lon,parent_station,city",
                limit: limit
            )) ?? []
            if !rows.isEmpty { return rows }
        }
        return []
    }

    /// Quai avec `stop_times` (pas le STOPAREA parent, sans passages).
    private func connectionStopId(from nearby: [String]) -> String {
        nearby.first { !$0.hasPrefix("STOPAREA:") } ?? nearby.first ?? stopId
    }

    private func expandStopIdsWithinNetwork(networkId netId: String, stopIds: [String], stopName: String) async -> [String] {
        if GTFSAppSource.isEnabled(networkId: netId) {
            return (try? await prototypeNearbyStops(networkId: netId, stopIds: stopIds, name: stopName))?.map(\.stopId) ?? stopIds
        }
        // Ancre = arrêt ouvert (pas un homonyme tiré d’un limit 50).
        let rawAnchor = stopIds.first(where: { $0 == stopId }) ?? stopIds.first ?? stopId
        let byId = await fetchStopRows(networkId: netId, stopId: rawAnchor, limit: 1)
        guard let anchor = byId.first else {
            return Array(Set(stopIds + Self.gtfsStopIdCandidates(from: rawAnchor)))
        }
        let anchorId = anchor.stopId

        if let lat = anchor.stopLat, let lon = anchor.stopLon {
            rememberStopCoordinate(stopId: anchor.stopId, lat: lat, lon: lon)
        }

        var expanded = stopIds + Self.gtfsStopIdCandidates(from: rawAnchor)
        expanded.append(anchor.stopId)
        let parentId: String? = {
            if anchorId.hasPrefix("STOPAREA:") { return anchorId }
            let p = anchor.parentStation?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return p.isEmpty ? nil : p
        }()
        if let parentId {
            expanded.append(parentId)
            let siblings: [ScheduleStopAnchorRow] = (try? await SupabaseService.shared.fetch(
                from: "stops",
                query: ["network_id": "eq.\(netId)", "parent_station": "eq.\(parentId)"],
                select: "stop_id,stop_name,stop_lat,stop_lon,parent_station,city",
                limit: 50
            )) ?? []
            for row in siblings {
                if let lat = row.stopLat, let lon = row.stopLon {
                    rememberStopCoordinate(stopId: row.stopId, lat: lat, lon: lon)
                }
            }
            expanded.append(contentsOf: siblings.map(\.stopId))
        }

        guard let lat = anchor.stopLat, let lon = anchor.stopLon else {
            return Array(Set(expanded))
        }

        let canonicalName = (anchor.stopName?.isEmpty == false ? anchor.stopName! : stopName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !canonicalName.isEmpty else { return Array(Set(expanded)) }

        let anchorCity = (anchor.city?.isEmpty == false ? anchor.city : city)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let rows: [ScheduleStopAnchorRow] = (try? await SupabaseService.shared.fetch(
            from: "stops",
            query: ["network_id": "eq.\(netId)", "stop_name": "eq.\(canonicalName)"],
            select: "stop_id,stop_name,stop_lat,stop_lon,parent_station,city",
            limit: 500
        )) ?? []

        let origin = CLLocation(latitude: lat, longitude: lon)
        let sameNameNearby = rows.filter { row in
            if row.stopId == anchorId { return true }
            if let anchorCity, !anchorCity.isEmpty,
               let rowCity = row.city?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rowCity.isEmpty,
               rowCity.compare(anchorCity, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame {
                return false
            }
            guard let rLat = row.stopLat, let rLon = row.stopLon else { return false }
            return origin.distance(from: CLLocation(latitude: rLat, longitude: rLon)) <= 150
        }.map(\.stopId)
        return Array(Set(expanded + sameNameNearby))
    }

    /// "Voir plus" — BusConnect-RN : `setDisplayedCount(prev + PAGE_SIZE)` + enrichissement RT.
    private func showMore() {
        if usesClientPagination {
            let next = min(clientVisibleDepartureCount, displayedCount + pageSize)
            displayedCount = next
            if !usesLegacyIDFMSchedule, isLiveNowSearch {
                Task {
                    let updated = await fetchAndApplyRealtimeWithTimeout(
                        on: Array(allDepartures.prefix(next)), limit: next)
                    if !Task.isCancelled {
                        mergeRT(updated, into: &allDepartures)
                        applyManualStopSuppressionsToAllDepartures()
                        refreshVisibleBoard()
                    }
                }
            }
            return
        }
        Task { await loadNextSchedulePage() }
    }

    /// Remonte la recherche à 00:00 pour afficher les horaires du matin.
    private func jumpToDayStart() {
        let cal = scheduleCalendar
        var comps = cal.dateComponents([.year, .month, .day], from: selectedDate)
        comps.hour = 0
        comps.minute = 0
        comps.second = 0
        hasCustomScheduleQuery = true
        selectedDate = cal.date(from: comps) ?? selectedDate
    }

    /// Fusionne les résultats RT (rt/delayMinutes/isAtStop) dans le tableau principal.
    private func realtimeMergeKey(_ departure: StopDeparture) -> String {
        departure.gtfsServiceDate != nil ? departure.id : tripCacheKey(tripId: departure.tripId, networkId: departure.sourceNetworkId)
    }

    private func mergeRT(_ updated: [StopDeparture], into dest: inout [StopDeparture]) {
        let byId = Dictionary(updated.map { (realtimeMergeKey($0), $0) },
                              uniquingKeysWith: { f, _ in f })
        for idx in dest.indices {
            let key = realtimeMergeKey(dest[idx])
            guard let u = byId[key] else { continue }
            if manualDelay(for: dest[idx]) != nil { continue }
            if case .cancelled = dest[idx].rt, dest[idx].realtimeStatusValidUntil == nil { continue }
            if case .skipped = dest[idx].rt, dest[idx].realtimeStatusValidUntil == nil { continue }
            dest[idx].rt = u.rt
            dest[idx].delayMinutes = u.delayMinutes
            dest[idx].isAtStop = u.isAtStop
            dest[idx].forecastValidUntil = u.forecastValidUntil
            dest[idx].realtimeStatusValidUntil = u.realtimeStatusValidUntil
        }
    }

    // MARK: - RPC schedule (1 appel serveur, calendrier filtré côté DB)

    private struct RPCTripRow: Decodable {
        let tripId: String?; let departureTime: String?
        let routeShortName: String?; let routeColor: String?
        let tripHeadsign: String?; let routeId: String?
        let routeType: Int?; let stopId: String?; let stopSequence: Int?
    }

    private func fetchScheduleViaRPC(
        networkId: String,
        stopIds: [String],
        primaryStopId: String,
        date: Date,
        startTime: String,
        todayLoad: Bool,
        cancelledMap: [String: String],
        delayedMap: [String: DelayedTrip]
    ) async throws -> [StopDeparture] {
        if GTFSAppSource.isEnabled(networkId: networkId) {
            return try await fetchPrototypeDepartures(networkId: networkId,
                stopIds: stopIds.isEmpty ? [primaryStopId] : stopIds, date: date, startTime: startTime,
                liveNow: prototypeLiveQueryDate)
        }
        // BusConnect-RN : toujours Postgres `stop_schedule_get_trips`.
        // Le cache Storage (`BusScheduleService`) peut renvoyer un lot incomplet / périmé.
        let cal = Calendar.current
        BusScheduleDiagnostics.record(networkId: networkId, source: .postgres, screen: "StopScheduleView")
        let dayOfWeek   = cal.component(.weekday, from: date) - 1  // 0 = dimanche
        let dateCompact = DateFormatter.yyyyMMdd.string(from: date)
        let ids = stopIds.isEmpty ? [primaryStopId] : stopIds

        let yesterday = cal.date(byAdding: .day, value: -1, to: date) ?? date
        let yesterdayCompact = DateFormatter.yyyyMMdd.string(from: yesterday)
        let yesterdayDow = cal.component(.weekday, from: yesterday) - 1

        // Jour courant + veille overnight (≥ 24h) — comme RN `fetchScheduleViaRpc`.
        async let todayTask: [RPCTripRow] = (try? await SupabaseService.shared.rpc(
            "stop_schedule_get_trips",
            params: ["p_network_id": networkId, "p_stop_ids": ids,
                     "p_current_time": startTime, "p_current_date": dateCompact,
                     "p_day_of_week": dayOfWeek]
        )) ?? []
        async let overnightTask: [RPCTripRow] = (try? await SupabaseService.shared.rpc(
            "stop_schedule_get_trips",
            params: ["p_network_id": networkId, "p_stop_ids": ids,
                     "p_current_time": "00:00:00", "p_current_date": yesterdayCompact,
                     "p_day_of_week": yesterdayDow]
        )) ?? []

        let todayRows = await todayTask
        let overnight = (await overnightTask).filter {
            guard let t = $0.departureTime,
                  let h = Int(t.split(separator: ":").first ?? "") else { return false }
            return h >= 24
        }

        let nowSnap = Date()
        let trimPast = todayLoad && isLiveNowSearch
        return (overnight + todayRows).compactMap { row -> StopDeparture? in
            guard let tripId = row.tripId, let time = row.departureTime,
                  let routeId = row.routeId else { return nil }

            var dep = StopDeparture(
                tripId: tripId, routeId: routeId, stopId: row.stopId ?? primaryStopId,
                stopSequence: row.stopSequence, tripHeadsign: row.tripHeadsign,
                routeShortName: row.routeShortName, routeColorHex: row.routeColor,
                routeType: row.routeType ?? 3, scheduledTime: time
            )
            applyTripAdminFlags(to: &dep, cancelledMap: cancelledMap, delayedMap: delayedMap, networkId: networkId)
            if trimPast {
                if case .cancelled = dep.rt { /* garder */ } else if case .skipped = dep.rt { /* garder */ } else {
                    guard let secs = dep.secondsFromNow(now: nowSnap), secs > -600 else { return nil }
                }
            }
            return dep
        }
    }

    // MARK: - Pagination serveur (mode simple)

    private enum SchedulePageFetchResult {
        /// `fetchedCount` = nb de lignes brutes consommées (offset suivant), avant trim RT.
        case page([StopDeparture], hasMore: Bool, fetchedCount: Int)
        /// RPC absente (404 / PGRST202) — repli autorisé sur l'ancienne fonction.
        case unavailable
        /// Timeout ou erreur serveur — ne PAS retomber sur l'ancienne RPC (timeout aussi).
        case failed(String)
    }

    /// Une page d'horaires théoriques via `stop_schedule_get_trips_paged`.
    /// On demande `limit + 1` lignes : si le serveur en renvoie plus que `limit`,
    /// c'est qu'une page suivante existe (pas de COUNT global, donc rapide).
    private func fetchSchedulePage(
        stopIds: [String],
        date: Date,
        startTime: String,
        offset: Int,
        limit: Int,
        forNetworkId: String? = nil,
        primaryStopId: String? = nil
    ) async -> SchedulePageFetchResult {
        let netId = forNetworkId ?? networkId
        let primaryId = primaryStopId ?? stopId

        if GTFSAppSource.isEnabled(networkId: netId) {
            do {
                let rows = try await fetchPrototypeDepartures(networkId: netId,
                    stopIds: stopIds.isEmpty ? [primaryId] : stopIds, date: date, startTime: startTime,
                    liveNow: prototypeLiveQueryDate)
                let page = Array(rows.dropFirst(offset).prefix(limit)).map { row in
                    var departure = row
                    applyTripAdminFlags(to: &departure, networkId: netId)
                    return departure
                }
                return .page(page, hasMore: offset + page.count < rows.count, fetchedCount: page.count)
            } catch {
                return .failed(error.localizedDescription)
            }
        }

        if await BusScheduleService.shared.supportsStorage(networkId: netId) {
            let cal = Calendar.current
            let todayLoad = cal.isDateInToday(date)
            let searchHour = cal.component(.hour, from: isLiveNowSearch ? Date() : date)
            let includeOvernight = todayLoad && searchHour < 6
            do {
                let (rows, hasMore) = try await BusScheduleService.shared.fetchSchedulePageWithStops(
                    networkId: netId,
                    stopIds: stopIds,
                    primaryStopId: primaryId,
                    date: date,
                    startTime: startTime,
                    includeOvernightFromPreviousDay: includeOvernight,
                    offset: offset,
                    limit: limit,
                    screen: "StopScheduleView.paged"
                )
                // Pas de trim « passés » ici : ça vidait la page et coupait `hasMore`
                // (plus que 8:17 sans suite). `filteredDepartureEntries` masque l’affichage.
                let page = rows.map { row -> StopDeparture in
                    let d = row.departure
                    var dep = StopDeparture(
                        tripId: d.tripId,
                        routeId: d.routeId,
                        stopId: row.stopId,
                        stopSequence: d.stopSequence,
                        tripHeadsign: d.tripHeadsign,
                        routeShortName: d.routeShortName,
                        routeColorHex: d.routeColor,
                        routeType: d.routeType,
                        scheduledTime: d.departureTime
                    )
                    applyTripAdminFlags(to: &dep, networkId: netId)
                    return dep
                }
                // Page pleine ⇒ bouton « Voir plus » (même si la sentinelle +1 manque).
                let more = hasMore || page.count >= limit
                return .page(page, hasMore: more, fetchedCount: rows.count)
            } catch {
                return .failed(error.localizedDescription)
            }
        }

        let cal = Calendar.current
        let dayOfWeek   = cal.component(.weekday, from: date) - 1   // 0 = dimanche
        let dateCompact = DateFormatter.yyyyMMdd.string(from: date)
        let ids = stopIds.isEmpty ? [primaryId] : stopIds

        let params: [String: Any] = [
            "p_network_id": netId,
            "p_stop_ids": ids,
            "p_current_time": startTime,
            "p_current_date": dateCompact,
            "p_day_of_week": dayOfWeek,
            "p_primary_stop_id": primaryId,
            "p_limit": limit + 1,
            "p_offset": offset
        ]

        let rows: [RPCTripRow]
        do {
            rows = try await SupabaseService.shared.rpc(
                "stop_schedule_get_trips_paged", params: params)
        } catch let error as SupabaseError {
            if error.httpStatusCode == 404 { return .unavailable }
            return .failed(error.localizedDescription ?? "Erreur serveur")
        } catch {
            return .failed(error.localizedDescription)
        }

        // Page pleine (limit) ⇒ suite probable, même sans la ligne sentinelle (+1).
        let more = rows.count >= limit
        let rawPage = Array(rows.prefix(limit))
        let page = rawPage.compactMap { row -> StopDeparture? in
            guard let tripId = row.tripId, let time = row.departureTime,
                  let routeId = row.routeId else { return nil }
            var dep = StopDeparture(
                tripId: tripId, routeId: routeId, stopId: row.stopId ?? primaryId,
                stopSequence: row.stopSequence, tripHeadsign: row.tripHeadsign,
                routeShortName: row.routeShortName, routeColorHex: row.routeColor,
                routeType: row.routeType ?? 3, scheduledTime: time
            )
            applyTripAdminFlags(to: &dep, networkId: netId)
            return dep
        }
        return .page(page, hasMore: more, fetchedCount: rawPage.count)
    }

    private func departureDedupeKey(_ dep: StopDeparture) -> String {
        "\(dep.sourceNetworkId ?? networkId)|\(dep.gtfsServiceDate ?? "")|\(dep.tripId)|\(dep.scheduledTime)|\(dep.stopId)|\(dep.stopSequence.map(String.init) ?? "")"
    }

    /// Tire la page serveur suivante (horaires seuls) et l'ajoute à `allDepartures`.
    /// Renvoie les nouveaux passages (vide si fin de liste ou chargement en cours).
    @discardableResult
    private func appendNextSchedulePage() async -> [StopDeparture] {
        guard serverHasMore else { return [] }

        switch await fetchSchedulePage(
            stopIds: nearbyStopIds, date: selectedDate, startTime: pagedStartTime,
            offset: serverFetchedCount, limit: pageSize) {
        case .page(let page, let more, let fetched):
            serverFetchedCount += max(fetched, 0)
            if fetched == 0 {
                serverHasMore = false
                return []
            }
            // Page incomplète ⇒ vraiment la fin. Page pleine ⇒ encore une suite.
            serverHasMore = more || fetched >= pageSize
            var seen = Set(allDepartures.map(departureDedupeKey))
            let fresh = page.filter { seen.insert(departureDedupeKey($0)).inserted }
            if fresh.isEmpty {
                // Doublons uniquement : si le serveur dit encore "more", on garde le bouton.
                if !more { serverHasMore = false }
                return []
            }
            let startIdx = allDepartures.count
            allDepartures.append(contentsOf: fresh)
            await refreshDisruptionSkippedStops()
            for idx in startIdx..<allDepartures.count {
                applyTripAdminFlags(to: &allDepartures[idx])
            }
            refreshVisibleBoard()
            return fresh
        case .unavailable, .failed:
            // Erreur transitoire : ne pas cacher le bouton « Voir plus ».
            return []
        }
    }

    /// Applique le temps réel à un sous-ensemble de passages (silencieux).
    private func applyRealtime(to deps: [StopDeparture]) async {
        guard isLiveNowSearch, !deps.isEmpty else { return }
        let updated = await fetchAndApplyRealtimeWithTimeout(on: deps, limit: deps.count)
        if !Task.isCancelled {
            mergeRT(updated, into: &allDepartures)
            applyManualStopSuppressionsToAllDepartures()
            refreshVisibleBoard()
        }
    }

    /// Une page de plus si trop peu de départs visibles (passages déjà partis).
    private func ensureVisibleFill() async {
        guard !usesClientPagination, isLiveNowSearch, serverHasMore else { return }
        let visibleCount = allDepartures.filter { isDepartureVisible($0) }.count
        guard visibleCount < pageSize / 2 else { return }
        let fresh = await appendNextSchedulePage()
        await applyRealtime(to: fresh)
    }

    /// "Voir plus" : charge la page suivante (la suite), sans changer l’heure.
    private func loadNextSchedulePage() async {
        guard !usesClientPagination, serverHasMore, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }

        let before = allDepartures.count
        let fresh = await appendNextSchedulePage()
        if isLiveNowSearch {
            await applyRealtime(to: fresh)
        }
        // Si la page ne rajoute rien (doublons) mais qu’il reste du serveur, retenter 1×.
        if allDepartures.count == before, serverHasMore {
            let retry = await appendNextSchedulePage()
            if isLiveNowSearch {
                await applyRealtime(to: retry)
            }
        }
    }

    // MARK: - Helpers load

    /// Heure de départ de la requête.
    /// - Live now : maintenant − 15 min (grâce pour les bus un peu en retard).
    /// - Recherche précise : heure exacte sélectionnée (ex. 22:00 → rien avant 22:00).
    private func computeStartTime(date: Date, liveNow: Bool) -> String {
        let cal = Calendar.current
        if liveNow {
            let now = Date()
            let h = cal.component(.hour, from: now)
            let m = cal.component(.minute, from: now)
            let totalMins = max(0, h * 60 + m - 15)
            return String(format: "%02d:%02d:00", totalMins / 60, totalMins % 60)
        }
        let h = cal.component(.hour, from: date)
        let m = cal.component(.minute, from: date)
        return String(format: "%02d:%02d:00", h, m)
    }

    private func fetchNearbyStopIds() async -> [String] {
        if !nearbyStopIds.isEmpty { return nearbyStopIds }
        if usesPrototypeGTFS {
            return (try? await prototypeNearbyStops(networkId: networkId, stopIds: [stopId], name: stopName))?.map(\.stopId) ?? [stopId]
        }

        let candidates = Self.gtfsStopIdCandidates(from: stopId)
        var me = (await fetchStopRows(networkId: networkId, stopId: stopId, limit: 1)).first

        // Filet GPS : code Cityway inconnu du GTFS, mais coords déjà fournies (carte ligne).
        if me == nil, let coord = stopCoordinate {
            let canonicalName = stopName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !canonicalName.isEmpty {
                let rows: [ScheduleStopAnchorRow] = (try? await SupabaseService.shared.fetch(
                    from: "stops",
                    query: ["network_id": "eq.\(networkId)", "stop_name": "eq.\(canonicalName)"],
                    select: "stop_id,stop_name,stop_lat,stop_lon,parent_station,city",
                    limit: 500
                )) ?? []
                let origin = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                me = rows
                    .compactMap { row -> (ScheduleStopAnchorRow, CLLocationDistance)? in
                        guard let lat = row.stopLat, let lon = row.stopLon else { return nil }
                        let dist = origin.distance(from: CLLocation(latitude: lat, longitude: lon))
                        return dist <= 150 ? (row, dist) : nil
                    }
                    .min(by: { $0.1 < $1.1 })?
                    .0
            }
        }

        guard let me else {
            return Array(Set(candidates))
        }
        if let lat = me.stopLat, let lon = me.stopLon {
            stopCoordinate = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            rememberStopCoordinate(stopId: me.stopId, lat: lat, lon: lon)
        }

        var ids: [String] = candidates
        ids.append(me.stopId)
        let knownIds = Set(ids)
        let anchorCity = (me.city?.isEmpty == false ? me.city : city)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // 2) Quais de la même zone (parent_station).
        let parentId: String? = {
            if me.stopId.hasPrefix("STOPAREA:") { return me.stopId }
            if stopId.hasPrefix("STOPAREA:") { return stopId }
            let p = me.parentStation?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return p.isEmpty ? nil : p
        }()
        if let parentId {
            ids.append(parentId)
            let siblings: [ScheduleStopAnchorRow] = (try? await SupabaseService.shared.fetch(
                from: "stops",
                query: [
                    "network_id": "eq.\(networkId)",
                    "parent_station": "eq.\(parentId)",
                ],
                select: "stop_id,stop_name,stop_lat,stop_lon,parent_station,city",
                limit: 50
            )) ?? []
            for row in siblings {
                if let lat = row.stopLat, let lon = row.stopLon {
                    rememberStopCoordinate(stopId: row.stopId, lat: lat, lon: lon)
                }
            }
            ids.append(contentsOf: siblings.map(\.stopId))
        }

        // 3) Filet : même nom BDD à < 150 m, et même ville si connue.
        if let coord = stopCoordinate {
            let canonicalName = (me.stopName?.isEmpty == false ? me.stopName! : stopName)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !canonicalName.isEmpty {
                let rows: [ScheduleStopAnchorRow] = (try? await SupabaseService.shared.fetch(
                    from: "stops",
                    query: ["network_id": "eq.\(networkId)", "stop_name": "eq.\(canonicalName)"],
                    select: "stop_id,stop_name,stop_lat,stop_lon,parent_station,city",
                    limit: 500
                )) ?? []
                let nearby = rows.filter { row in
                    if knownIds.contains(row.stopId) { return true }
                    if let anchorCity, !anchorCity.isEmpty,
                       let rowCity = row.city?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !rowCity.isEmpty,
                       rowCity.compare(anchorCity, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame {
                        return false
                    }
                    guard let lat = row.stopLat, let lon = row.stopLon else { return false }
                    return CLLocation(latitude: lat, longitude: lon)
                        .distance(from: CLLocation(latitude: coord.latitude, longitude: coord.longitude)) <= 150
                }.map(\.stopId)
                ids.append(contentsOf: nearby)
            }
        }

        return Array(Set(ids))
    }

    private func rememberStopCoordinate(stopId: String, lat: Double, lon: Double) {
        guard lat != 0 || lon != 0 else { return }
        stopCoordinatesById[stopId] = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        if stopCoordinate == nil || stopId == self.stopId {
            stopCoordinate = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
    }

    private func loadRealtimeOnly() async {
        guard !usesLegacyIDFMSchedule, isLiveNowSearch, !allDepartures.isEmpty else { return }
        let generation = scheduleLoadGeneration
        let query = scheduleQueryKey
        if allDepartures.allSatisfy({ $0.gtfsServiceDate != nil }) {
            do {
                let flags = try await fetchPrototypeAdminFlags(for: allDepartures)
                guard !Task.isCancelled, generation == scheduleLoadGeneration, query == scheduleQueryKey else { return }
                gtfsAdminFlagsByDay = flags
                error = nil
                var updated = allDepartures
                for idx in updated.indices {
                    updated[idx].rt = .theoretical
                    updated[idx].delayMinutes = 0
                    updated[idx].forecastValidUntil = nil
                    updated[idx].realtimeStatusValidUntil = nil
                    applyTripAdminFlags(to: &updated[idx])
                }
                allDepartures = updated
                refreshVisibleBoard()
                let targets = Array(updated.filter { isDepartureVisible($0) }.prefix(displayedCount))
                let refreshed = await fetchAndApplyRealtimeWithTimeout(on: targets, limit: max(targets.count, 1))
                guard !Task.isCancelled, generation == scheduleLoadGeneration, query == scheduleQueryKey else { return }
                mergeRT(refreshed, into: &allDepartures)
                applyManualStopSuppressionsToAllDepartures()
                refreshVisibleBoard()
            } catch {
                guard !Task.isCancelled, generation == scheduleLoadGeneration, query == scheduleQueryKey else { return }
                self.error = error.localizedDescription
            }
            return
        }
        let iso = isoDate(from: selectedDate)

        if isCollocatedMode {
            let networkIds = Set(allDepartures.compactMap(\.sourceNetworkId))
            var cancelledMerged: [String: String] = [:]
            var delayedMerged: [String: DelayedTrip] = [:]
            await withTaskGroup(of: (String, [CancelledTrip], [DelayedTrip]).self) { group in
                for netId in networkIds {
                    group.addTask {
                        async let cancelledTask: [CancelledTrip] = (try? await SupabaseService.shared.fetch(
                            from: "cancelled_trips",
                            query: ["network_id": "eq.\(netId)", "cancellation_date": "eq.\(iso)"],
                            select: "trip_id,reason"
                        )) ?? []
                        async let delayedTask: [DelayedTrip] = (try? await SupabaseService.shared.fetch(
                            from: "delayed_trips",
                            query: ["network_id": "eq.\(netId)", "delay_date": "eq.\(iso)"],
                            select: "trip_id,delay_minutes,reason"
                        )) ?? []
                        let (cancelled, delayed) = await (cancelledTask, delayedTask)
                        return (netId, cancelled, delayed)
                    }
                }
                for await (netId, cancelled, delayed) in group {
                    for item in cancelled {
                        cancelledMerged[tripCacheKey(tripId: item.tripId, networkId: netId)] = item.reason ?? ""
                    }
                    for item in delayed {
                        delayedMerged[tripCacheKey(tripId: item.tripId, networkId: netId)] = item
                    }
                }
            }
            cachedCancelledMap = cancelledMerged
            cachedDelayedMap = delayedMerged
        } else {
            async let cancelledTask: [CancelledTrip] = (try? await SupabaseService.shared.fetch(
                from: "cancelled_trips",
                query: ["network_id": "eq.\(networkId)", "cancellation_date": "eq.\(iso)"],
                select: "trip_id,reason"
            )) ?? []
            async let delayedTask: [DelayedTrip] = (try? await SupabaseService.shared.fetch(
                from: "delayed_trips",
                query: ["network_id": "eq.\(networkId)", "delay_date": "eq.\(iso)"],
                select: "trip_id,delay_minutes,reason"
            )) ?? []

            let (cancelled, delayed) = await (cancelledTask, delayedTask)
            cachedCancelledMap = cancelled.dictionaryByTripId()
            cachedDelayedMap   = delayed.dictionaryByTripId()
        }

        await refreshManualStopSuppressions()
        await refreshDisruptionSkippedStops()

        // Appliquer cancelled / suppressions / delayed sur tous les trips.
        // Ne pas retirer les passages « passés » de `allDepartures` en pagination serveur :
        // `filteredDepartureEntries` les masque à l’affichage, et les retirer ici vidait la liste
        // (ex. plus que 8:17) sans pouvoir recharger la suite.
        var updated = allDepartures
        for idx in updated.indices {
            applyTripAdminFlags(to: &updated[idx])
            if case .cancelled = updated[idx].rt { updated[idx].delayMinutes = 0; continue }
            if case .skipped = updated[idx].rt { updated[idx].delayMinutes = 0; continue }
            if manualDelay(for: updated[idx]) == nil {
                updated[idx].rt = .theoretical
                updated[idx].delayMinutes = 0
            }
        }
        // Ne pas retirer les passages masqués de `allDepartures` :
        // `filteredDepartureEntries` gère l’affichage (comme bus-connect displayLimit).
        let nowSnap = Date()
        let visible = updated.filter { isDepartureVisible($0, at: nowSnap) }
        let rtTargets = usesClientPagination
            ? Array(visible.prefix(displayedCount))
            : visible
        let refreshed = await fetchAndApplyRealtimeWithTimeout(on: rtTargets, limit: max(rtTargets.count, 1))
        if !Task.isCancelled, generation == scheduleLoadGeneration, query == scheduleQueryKey {
            allDepartures = updated
            mergeRT(refreshed, into: &allDepartures)
            applyManualStopSuppressionsToAllDepartures()
            await ensureVisibleFill()
            refreshVisibleBoard()
        }
    }

    // MARK: - Visibilité / passage arrêt (aligné TimetableView + plan interactif)

    /// Présence live à cet arrêt : À quai, À l’approche ou Départ proche.
    /// Tant que c’est vrai, on force l’affichage même si l’horaire théorique est dépassé.
    private func hasLivePresenceAtStop(_ dep: StopDeparture) -> Bool {
        if isDepartureAtStop(dep) { return true }
        let delay = effectiveDelayMinutes(for: dep)
        let minutes = effectiveMinutesUntilDeparture(dep, atStop: false, delayMinutes: delay)
        let approaching = isDepartureApproaching(dep, atStop: false, minutesUntil: minutes)
        if approaching { return true }
        return isDepartureDepartingSoon(
            dep, atStop: false, approaching: approaching, minutesUntil: minutes
        )
    }

    private func isDepartureVisible(_ dep: StopDeparture, at referenceNow: Date? = nil) -> Bool {
        let ref = referenceNow ?? now
        if usesLegacyIDFMSchedule { return (dep.secondsFromNow(now: ref) ?? -999) >= -30 }
        // À quai / approche / départ proche : ne jamais masquer sur l’horloge seule.
        if hasLivePresenceAtStop(dep) { return true }
        if case .cancelled = dep.rt {
            return (dep.secondsFromNow(now: ref) ?? -999) > -300
        }
        if case .skipped = dep.rt {
            return (dep.secondsFromNow(now: ref) ?? -999) > -300
        }
        return !isDeparturePassed(dep, at: ref)
    }

    /// Aligné `TimetableViewModel.isStopPassed` : vrai temps réel.
    /// - Bus connecté + séquence → masqué **seulement** si `stop_sequence` véhicule > arrêt
    ///   (sécurité : égalité = encore à quai / en approche → on garde).
    /// - Cityway : arrêt encore dans StopTimeList → on garde ; retiré → grâce GPS / horaire
    ///   pour afficher « Départ proche » un moment.
    /// - Sinon → horaire théorique + retard/avance RT (seuil −30 s).
    private func isDeparturePassed(_ dep: StopDeparture, at referenceNow: Date) -> Bool {
        let vehicle = vehicleFor(dep)
        if let vehicle, !vehicle.isVeryStale,
           let relation = prototypeSequenceRelation(dep, vehicleSequence: vehicle.stopSequence) {
            return relation == .orderedDescending
        }

        // 0) À quai / approche / départ proche → jamais masqué (horaire dépassé ou non).
        if hasLivePresenceAtStop(dep) { return false }

        let citywayList: [CitywaySDHStopTime]? = {
            guard let vehicle else { return nil }
            return citywayStopTimesByVehicleId[vehicle.id]
                ?? vehicle.vehicleId.flatMap { citywayStopTimesByVehicleId[$0] }
        }()

        // 1) Cityway StopTimeList : encore annoncé à cet arrêt → pas passé.
        if let list = citywayList,
           list.contains(where: { citywayStopMatchesDeparture($0, dep: dep) }) {
            return false
        }

        // 1b) Cityway vient de retirer l’arrêt → grâce pour « Départ proche »
        //     (même si GPS déjà loin : on s’appuie sur l’horaire effectif).
        if let vehicle, !vehicle.isVeryStale, let list = citywayList, !list.isEmpty {
            let stillServing = list.contains { citywayStopMatchesDeparture($0, dep: dep) }
            if !stillServing {
                if isWithinDepartingGrace(dep, vehicle: vehicle, at: referenceNow) {
                    return false
                }
                var probe = dep
                probe.delayMinutes = effectiveDelayMinutes(for: dep)
                if let secs = probe.secondsFromNow(now: referenceNow),
                   secs > -Self.departingGraceSeconds {
                    return false
                }
            }
        }

        // 2) Véhicule frais + séquence : masqué seulement si vraiment au-delà.
        if let vehicle, !vehicle.isVeryStale,
           let vehicleSeq = vehicle.stopSequence,
           let stopSeq = dep.stopSequence {
            // Encore signalé sur cet arrêt → pas passé.
            if let vid = vehicle.stopId?.trimmingCharacters(in: .whitespacesAndNewlines),
               !vid.isEmpty, vid == dep.stopId {
                return false
            }
            // Sécurité : `>` strict (pas `>=`) — égalité = bus à cet arrêt.
            if stopSeq < vehicleSeq {
                if isWithinDepartingGrace(dep, vehicle: vehicle, at: referenceNow) {
                    return false
                }
                return true
            }
            return false
        }

        // 3) Repli horaire effectif = théorique + retard/avance (admin / TripUpdates).
        var probe = dep
        probe.delayMinutes = effectiveDelayMinutes(for: dep)
        guard let seconds = probe.secondsFromNow(now: referenceNow) else { return true }
        return seconds < -30
    }

    /// Grâce après quai : GPS encore près ou horaire de départ encore « maintenant ».
    private func isWithinDepartingGrace(
        _ dep: StopDeparture,
        vehicle: ActiveVehiclePosition,
        at referenceNow: Date
    ) -> Bool {
        if let dist = vehicleDistanceToStop(vehicle, dep: dep),
           dist <= Self.departingGraceMeters {
            return true
        }
        var probe = dep
        probe.delayMinutes = effectiveDelayMinutes(for: dep)
        if let secs = probe.secondsFromNow(now: referenceNow),
           secs > -Self.departingGraceSeconds,
           secs <= TimeInterval(Self.approachMaxMinutes * 60) {
            return true
        }
        return false
    }

    private func citywayList(for vehicle: ActiveVehiclePosition) -> [CitywaySDHStopTime] {
        citywayStopTimesByVehicleId[vehicle.id]
            ?? vehicle.vehicleId.flatMap { citywayStopTimesByVehicleId[$0] }
            ?? []
    }

    private func citywayFeedStopped(_ vehicle: ActiveVehiclePosition) -> Bool {
        let raw = (vehicle.currentStatus ?? "").uppercased()
        return raw.contains("STOPPED_AT") || raw == "STOPPED" || raw == "1"
    }

    private func departureIsTimeClose(
        _ dep: StopDeparture,
        minutesUntil: Int?,
        maxMinutes: Int = approachMaxMinutes
    ) -> Bool {
        if let minutesUntil, minutesUntil >= 0, minutesUntil <= maxMinutes { return true }
        var probe = dep
        probe.delayMinutes = effectiveDelayMinutes(for: dep)
        let maxSecs = TimeInterval(maxMinutes * 60)
        if let secs = probe.secondsFromNow(now: now), secs >= -30, secs <= maxSecs {
            return true
        }
        return false
    }

    private func vehicleFor(_ dep: StopDeparture) -> ActiveVehiclePosition? {
        guard permitsRealtime(for: dep) else { return nil }
        let key = tripCacheKey(tripId: dep.tripId, networkId: dep.sourceNetworkId)
        if let vehicle = vehiclesByTripId[key] { return vehicle }
        if let vehicle = vehiclesByTripId[dep.tripId] { return vehicle }
        // Repli fuzzy (GTFS-RT / Cityway tripId préfixe-suffixe) — limité aux petites maps.
        guard vehiclesByTripId.count <= 80 else { return nil }
        return vehiclesByTripId.first(where: {
            dep.tripId.hasSuffix($0.key) || $0.key.hasSuffix(dep.tripId)
                || SupabaseService.tripIdsMatch($0.key, dep.tripId)
        })?.value
    }

    /// Même échéance que la cellule ; sans contexte, ordre initial des données chargées.
    private func departureSortKey(
        for dep: StopDeparture,
        display: DepartureDisplayContext? = nil
    ) -> TimeInterval {
        if let display {
            switch display.rtState {
            case .cancelled, .skipped:
                // Ces lignes affichent l'horaire théorique barré, sans état GPS.
                return dep.scheduledSecondsFromNow(now: now) ?? .infinity
            default:
                break
            }
            if isToday {
                if display.isAtStop || display.isApproaching || display.isDepartingSoon { return 0 }
                if let seconds = display.secondsUntilDeparture { return max(0, seconds) }
            }
        }
        let delay = display?.delayMinutes ?? effectiveDelayMinutes(for: dep)
        var probe = dep
        probe.delayMinutes = delay
        if let secs = probe.secondsFromNow(now: now) {
            return secs
        }
        return .infinity
    }

    private func compareDepartures(_ a: StopDeparture, _ b: StopDeparture) -> Bool {
        let keyA = departureSortKey(for: a)
        let keyB = departureSortKey(for: b)
        if keyA != keyB { return keyA < keyB }
        return a.id < b.id
    }

    /// Minutes restantes : horaire effectif (théorique + retard RT), GPS en secours.
    private func effectiveMinutesUntilDeparture(
        _ dep: StopDeparture,
        atStop: Bool,
        delayMinutes: Int
    ) -> Int? {
        effectiveSecondsUntilDeparture(dep, atStop: atStop, delayMinutes: delayMinutes)
            .map { max(0, Int(ceil($0 / 60))) }
    }

    private func effectiveSecondsUntilDeparture(
        _ dep: StopDeparture,
        atStop: Bool,
        delayMinutes: Int
    ) -> TimeInterval? {
        guard isToday else { return nil }
        if atStop { return 0 }

        var delayedDep = dep
        delayedDep.delayMinutes = delayMinutes
        if let secs = delayedDep.secondsFromNow(now: now), secs > -30 {
            return max(0, secs)
        }

        if isDepartureLive(dep),
           let vehicle = vehicleFor(dep), !vehicle.isVeryStale,
           let meters = vehicleDistanceToStop(vehicle, dep: dep) {
            if meters < Self.atStopMeters { return 0 }
            let speed: Double = {
                if let s = vehicle.speed, s > 0.5 { return s }
                return 8.0
            }()
            return max(0, meters / speed)
        }

        return nil
    }

    /// Véhicule GTFS-RT connecté pour cette course (aligné `TimetableViewModel.isCurrentTripVehicleConnected`).
    private func isVehicleConnected(for dep: StopDeparture) -> Bool {
        isToday && vehicleFor(dep).map { !$0.isVeryStale } == true
    }

    private func isDepartureLive(_ dep: StopDeparture) -> Bool {
        if dep.forecastValidUntil.map({ $0 > now }) == true { return true }
        if isVehicleConnected(for: dep) { return true }
        switch dep.rt {
        case .cancelled, .skipped: return true
        default: return false
        }
    }

    /// Zone « À quai » (m) — le bus est physiquement à l’arrêt.
    private static let atStopMeters: CLLocationDistance = 40
    /// Zone « À l’approche » Cityway (m) — IN_TRANSIT_TO uniquement, avant l’arrêt.
    private static let citywayApproachMeters: CLLocationDistance = 200
    /// Zone « À l’approche » GTFS-RT (m) — avant l’arrêt, pas encore à quai.
    private static let approachMeters: CLLocationDistance = 200
    /// Après départ du quai : garder la ligne tant que le bus est dans ce rayon.
    private static let departingGraceMeters: CLLocationDistance = 220
    /// Grâce horaire (s) après l’heure de départ pour « Départ proche ».
    private static let departingGraceSeconds: TimeInterval = 120
    /// Fenêtre « approche / départ proche » (minutes restantes).
    private static let approachMaxMinutes: Int = 3

    private func coordinate(forStopId id: String) -> CLLocationCoordinate2D? {
        stopCoordinatesById[id] ?? stopCoordinate
    }

    private func vehicleDistanceToStop(
        _ vehicle: ActiveVehiclePosition,
        dep: StopDeparture
    ) -> CLLocationDistance? {
        guard let coord = vehicle.coordinate,
              let sCoord = coordinate(forStopId: dep.stopId) else { return nil }
        return CLLocation(latitude: coord.latitude, longitude: coord.longitude)
            .distance(from: CLLocation(latitude: sCoord.latitude, longitude: sCoord.longitude))
    }

    private func vehicleStopIdMatches(_ vehicle: ActiveVehiclePosition, dep: StopDeparture) -> Bool {
        guard let vehicleStopId = vehicle.stopId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !vehicleStopId.isEmpty else { return false }
        return vehicleStopId == dep.stopId
            || vehicleStopId.hasSuffix(dep.stopId)
            || dep.stopId.hasSuffix(vehicleStopId)
    }

    private func vehicleSequenceMatches(_ vehicle: ActiveVehiclePosition, dep: StopDeparture) -> Bool {
        guard let stopSeq = dep.stopSequence, let vehicleSeq = vehicle.stopSequence else {
            return false
        }
        return stopSeq == vehicleSeq
    }

    /// Preuve que le bus a **dépassé / quitté** l’arrêt affiché.
    /// Priorité : GPS encore au quai → non ; puis `stop_sequence` ; sinon Cityway / GPS+horaire.
    private func hasVehiclePassedDepartureStop(
        _ dep: StopDeparture,
        vehicle: ActiveVehiclePosition
    ) -> Bool {
        if let relation = prototypeSequenceRelation(dep, vehicleSequence: vehicle.stopSequence) {
            return relation == .orderedDescending
        }
        // GPS encore au quai → pas passé (tous réseaux, y compris GTFS-RT).
        if let dist = vehicleDistanceToStop(vehicle, dep: dep), dist < Self.atStopMeters {
            return false
        }

        // 1) Séquence GTFS-RT / SIRI : véhicule au-delà de cet arrêt.
        if let stopSeq = dep.stopSequence, let vehicleSeq = vehicle.stopSequence {
            if vehicleSeq > stopSeq { return true }
        }

        let list = citywayList(for: vehicle)
        if !list.isEmpty {
            let stillServing = list.contains { citywayStopMatchesDeparture($0, dep: dep) }
            if stillServing { return false }
            return true
        }

        // GTFS-RT / autres : hors quai + horaire juste passé → Départ proche
        // (évite le faux « À l’approche » quand le bus vient de partir).
        let feedStopped = citywayFeedStopped(vehicle)
        if !feedStopped,
           let dist = vehicleDistanceToStop(vehicle, dep: dep),
           dist >= Self.atStopMeters,
           dist <= Self.departingGraceMeters {
            var probe = dep
            probe.delayMinutes = effectiveDelayMinutes(for: dep)
            if let secs = probe.secondsFromNow(now: now),
               secs <= 0,
               secs > -Self.departingGraceSeconds {
                return true
            }
            if !vehicleStopIdMatches(vehicle, dep: dep),
               let vid = vehicle.stopId?.trimmingCharacters(in: .whitespacesAndNewlines),
               !vid.isEmpty {
                return true
            }
        }

        if vehicleStopIdMatches(vehicle, dep: dep) { return false }
        if let dist = vehicleDistanceToStop(vehicle, dep: dep) {
            return dist >= Self.atStopMeters && dist <= Self.departingGraceMeters
        }
        if let vid = vehicle.stopId?.trimmingCharacters(in: .whitespacesAndNewlines), !vid.isEmpty {
            return true
        }
        return false
    }

    /// `true` seulement si le bus est **déjà** dans la zone arrêt (pas en approche).
    private func isDepartureAtStop(_ dep: StopDeparture) -> Bool {
        if let vehicle = vehicleFor(dep), !vehicle.isVeryStale {
            return computeDepartureAtStopLive(dep, vehicle: vehicle)
        }
        // Pas de véhicule live → dernier flag connu (poll GTFS-RT).
        return dep.isAtStop
    }

    private func computeDepartureAtStopLive(
        _ dep: StopDeparture,
        vehicle: ActiveVehiclePosition
    ) -> Bool {
        if let relation = prototypeSequenceRelation(dep, vehicleSequence: vehicle.stopSequence), relation != .orderedSame {
            return false
        }
        let list = citywayList(for: vehicle)
        let dist = vehicleDistanceToStop(vehicle, dep: dep)
        let feedStopped = citywayFeedStopped(vehicle)
        let stopIdMatch = vehicleStopIdMatches(vehicle, dep: dep)
        let seqMatch = vehicleSequenceMatches(vehicle, dep: dep)

        // ── Cityway Server R : À quai / départ ──
        if !list.isEmpty {
            if hasVehiclePassedDepartureStop(dep, vehicle: vehicle) { return false }
            let stillServing = list.contains { citywayStopMatchesDeparture($0, dep: dep) }
            let nextIsThis = list.first.map { citywayStopMatchesDeparture($0, dep: dep) } == true
            if !stillServing { return false }
            // GPS collé au quai → À quai (même si VehicleAtStop lag → évite faux « À l’approche »).
            if let dist, dist < Self.atStopMeters, nextIsThis || stillServing {
                return true
            }
            if !feedStopped { return false }
            if feedStopped && nextIsThis { return true }
            if feedStopped, let dist, dist < Self.atStopMeters { return true }
            return false
        }

        // ── GTFS-RT / SIRI (tous les autres réseaux) — aligné TimetableView + RN ──
        // GPS < 40 m = À quai (sans exiger STOPPED_AT).
        if let dist, dist < Self.atStopMeters { return true }

        // Déjà passé (séquence / stop_id) → plus à quai.
        if hasVehiclePassedDepartureStop(dep, vehicle: vehicle) { return false }

        // STOPPED_AT + match stop_id / séquence (GPS un peu décalé OK jusqu’à 200 m).
        if feedStopped && (stopIdMatch || seqMatch) {
            if let dist { return dist < Self.approachMeters }
            return true
        }
        return false
    }

    /// « À l’approche » : bus en route vers cet arrêt, pas encore à quai.
    private func isDepartureApproaching(
        _ dep: StopDeparture,
        atStop: Bool,
        minutesUntil: Int?
    ) -> Bool {
        guard !atStop else { return false }
        guard let vehicle = vehicleFor(dep), !vehicle.isVeryStale else { return false }
        if hasVehiclePassedDepartureStop(dep, vehicle: vehicle) { return false }

        let list = citywayList(for: vehicle)
        let feedStopped = citywayFeedStopped(vehicle)
        let dist = vehicleDistanceToStop(vehicle, dep: dep)
        let timeClose = departureIsTimeClose(dep, minutesUntil: minutesUntil)
        let stopIdMatch = vehicleStopIdMatches(vehicle, dep: dep)
        let seqMatch = vehicleSequenceMatches(vehicle, dep: dep)

        // Cityway : À l’approche SSI IN_TRANSIT_TO + ≤ 200 m + avant l’arrêt (stop_sequence).
        // Si l’horaire est déjà passé / <1 min hors quai → Départ proche (pas approche).
        if !list.isEmpty {
            guard !feedStopped else { return false }
            let stillServing = list.contains { citywayStopMatchesDeparture($0, dep: dep) }
            guard stillServing else { return false }
            if let stopSeq = dep.stopSequence, let vehicleSeq = vehicle.stopSequence,
               vehicleSeq > stopSeq {
                return false
            }
            let nextIsThis = list.first.map { citywayStopMatchesDeparture($0, dep: dep) } == true
            guard nextIsThis else { return false }
            guard let dist else { return false }
            guard dist >= Self.atStopMeters && dist <= Self.citywayApproachMeters else { return false }
            if let minutesUntil, minutesUntil == 0 { return false }
            var probe = dep
            probe.delayMinutes = effectiveDelayMinutes(for: dep)
            if let secs = probe.secondsFromNow(now: now), secs <= 0 { return false }
            return true
        }

        // ── GTFS-RT / autres réseaux ──
        // Ne pas afficher « À l’approche » quand c’est un Départ proche.
        if let stopSeq = dep.stopSequence, let vehicleSeq = vehicle.stopSequence,
           vehicleSeq > stopSeq {
            return false
        }
        if let dist, dist <= Self.approachMeters {
            // Hors quai + horaire déjà passé → Départ proche, pas approche.
            if dist >= Self.atStopMeters {
                var probe = dep
                probe.delayMinutes = effectiveDelayMinutes(for: dep)
                if let secs = probe.secondsFromNow(now: now), secs < 0 {
                    return false
                }
                if !feedStopped, !stopIdMatch, !seqMatch {
                    return false
                }
            }
            if stopIdMatch || seqMatch { return true }
            return timeClose || dist < Self.atStopMeters
        }

        // Sans GPS : signalé sur cet arrêt (séquence / stop_id) + fenêtre horaire.
        if feedStopped { return false }
        if stopIdMatch || seqMatch || (
            dep.stopSequence != nil && vehicle.stopSequence != nil
                && vehicle.stopSequence! == dep.stopSequence! - 1
        ) {
            return timeClose
        }
        return false
    }

    /// « Départ proche » : bus a **quitté** le quai (séquence / Cityway / GPS).
    private func isDepartureDepartingSoon(
        _ dep: StopDeparture,
        atStop: Bool,
        approaching: Bool,
        minutesUntil: Int?
    ) -> Bool {
        guard !atStop, !approaching else { return false }
        guard let vehicle = vehicleFor(dep), !vehicle.isVeryStale else { return false }
        guard !citywayFeedStopped(vehicle) else { return false }

        let list = citywayList(for: vehicle)
        let dist = vehicleDistanceToStop(vehicle, dep: dep)

        // ── Cityway Server R ──
        if !list.isEmpty {
            let stillServing = list.contains { citywayStopMatchesDeparture($0, dep: dep) }
            let nextIsThis = list.first.map { citywayStopMatchesDeparture($0, dep: dep) } == true

            // 1) Arrêt retiré du StopTimeList → Départ proche.
            if !stillServing {
                if isWithinDepartingGrace(dep, vehicle: vehicle, at: now) { return true }
                return isDepartingTimeWindow(dep, minutesUntil: minutesUntil)
            }

            // 2) stop_sequence véhicule au-delà de l’arrêt.
            if let stopSeq = dep.stopSequence, let vehicleSeq = vehicle.stopSequence,
               vehicleSeq > stopSeq {
                if isWithinDepartingGrace(dep, vehicle: vehicle, at: now) { return true }
                return isDepartingTimeWindow(dep, minutesUntil: minutesUntil)
            }

            // 3) Encore « next » mais hors quai + départ imminent / passé
            //    (sinon l’UI restait sur « <1 min » tant que la liste Cityway n’avait pas bougé).
            if nextIsThis,
               let dist,
               dist >= Self.atStopMeters,
               dist <= Self.departingGraceMeters {
                if let minutesUntil, minutesUntil == 0 { return true }
                var probe = dep
                probe.delayMinutes = effectiveDelayMinutes(for: dep)
                if let secs = probe.secondsFromNow(now: now), secs <= 45 {
                    return true
                }
            }
            return false
        }

        // ── GTFS-RT / autres ──
        guard hasVehiclePassedDepartureStop(dep, vehicle: vehicle) else { return false }
        if isWithinDepartingGrace(dep, vehicle: vehicle, at: now) { return true }
        return isDepartingTimeWindow(dep, minutesUntil: minutesUntil)
    }

    private func isDepartingTimeWindow(_ dep: StopDeparture, minutesUntil: Int?) -> Bool {
        var probe = dep
        probe.delayMinutes = effectiveDelayMinutes(for: dep)
        if let secs = probe.secondsFromNow(now: now),
           secs > -Self.departingGraceSeconds,
           secs < 60 {
            return true
        }
        if let minutesUntil, minutesUntil == 0 { return true }
        return false
    }

    private func effectiveDelayMinutes(for dep: StopDeparture) -> Int {
        if let manual = manualDelay(for: dep) { return manual.delayMinutes }
        // Uniquement retard admin / GTFS-RT / SIRI — jamais inventé à partir
        // d’un horaire théorique dépassé (sinon faux « +N' » alors que RT = à l’heure).
        if dep.delayMinutes != 0 { return dep.delayMinutes }
        if case .delayed(let d) = dep.rt { return d }
        return 0
    }

    private func effectiveRTState(for dep: StopDeparture, delayMinutes: Int) -> RTState {
        if case .cancelled = dep.rt { return dep.rt }
        if case .skipped = dep.rt { return dep.rt }
        if manualDelay(for: dep) != nil { return dep.rt }
        if delayMinutes > 0 || delayMinutes < 0 { return .delayed(delayMinutes) }
        // Vert / horloge RT uniquement si le bus est connecté (comme TimetableView).
        if isVehicleConnected(for: dep) || dep.forecastValidUntil.map({ $0 > now }) == true { return .onTime }
        return .theoretical
    }

    private func departureDisplayContext(for dep: StopDeparture) -> DepartureDisplayContext {
        if usesLegacyIDFMSchedule {
            return DepartureDisplayContext(
                isAtStop: false, isApproaching: false, isDepartingSoon: false,
                minutesUntilDeparture: dep.minutesFromNow(now: now, isToday: isToday),
                secondsUntilDeparture: isToday ? dep.secondsFromNow(now: now) : nil,
                delayMinutes: dep.delayMinutes, rtState: dep.rt, isLive: dep.isPrimRealtime
            )
        }
        let atStop = isDepartureAtStop(dep)
        let delay = effectiveDelayMinutes(for: dep)
        let live = isDepartureLive(dep)
        let rt = effectiveRTState(for: dep, delayMinutes: delay)
        let seconds = effectiveSecondsUntilDeparture(dep, atStop: atStop, delayMinutes: delay)
        let minutes = seconds.map { max(0, Int(ceil($0 / 60))) }
        let approaching = isDepartureApproaching(dep, atStop: atStop, minutesUntil: minutes)
        let departingSoon = isDepartureDepartingSoon(
            dep, atStop: atStop, approaching: approaching, minutesUntil: minutes
        )
        return DepartureDisplayContext(
            isAtStop: atStop,
            isApproaching: approaching,
            isDepartingSoon: departingSoon,
            minutesUntilDeparture: minutes,
            secondsUntilDeparture: seconds,
            delayMinutes: delay,
            rtState: rt,
            isLive: live
        )
    }

    private func mergeVehicles(_ vehicles: [ActiveVehiclePosition], matching departures: [StopDeparture], networkId netId: String) {
        let tripIdSet = Set(departures.map(\.tripId))
        for vehicle in vehicles {
            guard let rawTripId = vehicle.tripId, !rawTripId.isEmpty else { continue }
            let dep: StopDeparture? = {
                if tripIdSet.contains(rawTripId) {
                    return departures.first(where: { $0.tripId == rawTripId })
                }
                return departures.first(where: { rawTripId.contains($0.tripId) || $0.tripId.contains(rawTripId) })
            }()
            guard let dep else { continue }
            let key = tripCacheKey(tripId: dep.tripId, networkId: dep.sourceNetworkId ?? netId)
            vehiclesByTripId[key] = vehicle
        }
    }

    // MARK: RT + positions

    /// Appelle fetchAndApplyRealtime avec un timeout de 6 s.
    /// Si les APIs SIRI/GTFS-RT ne répondent pas à temps, retourne les horaires théoriques sans bloquer.
    private func fetchAndApplyRealtimeWithTimeout(on departures: [StopDeparture], limit: Int) async -> [StopDeparture] {
        await withTaskGroup(of: [StopDeparture]?.self) { group in
            group.addTask { await self.fetchAndApplyRealtime(on: departures, limit: limit) }
            group.addTask {
                try? await Task.sleep(nanoseconds: 6_000_000_000)  // 6 s max
                return nil  // timeout
            }
            for await result in group {
                group.cancelAll()
                return result ?? departures
            }
            return departures
        }
    }

    private func fetchAndApplyRealtime(on departures: [StopDeparture], limit: Int) async -> [StopDeparture] {
        if isCollocatedMode {
            var result = departures
            let grouped = Dictionary(grouping: Array(result.prefix(limit))) {
                $0.sourceNetworkId ?? networkId
            }
            for (netId, deps) in grouped {
                let refreshed = await fetchAndApplyRealtimeForNetwork(
                    networkId: netId,
                    departures: deps,
                    limit: deps.count
                )
                let byKey = Dictionary(refreshed.map {
                    (realtimeMergeKey($0), $0)
                }, uniquingKeysWith: { f, _ in f })
                for idx in result.indices {
                    let key = realtimeMergeKey(result[idx])
                    guard let u = byKey[key] else { continue }
                    result[idx] = u
                }
            }
            return result
        }
        return await fetchAndApplyRealtimeForNetwork(
            networkId: networkId,
            departures: departures,
            limit: limit
        )
    }

    private func fetchAndApplyRealtimeForNetwork(
        networkId netId: String,
        departures: [StopDeparture],
        limit: Int
    ) async -> [StopDeparture] {
        var result = departures
        let generation = scheduleLoadGeneration
        let query = scheduleQueryKey

        let toFetch = Array(result.prefix(limit).filter { dep in
            guard permitsRealtime(for: dep) else { return false }
            switch dep.rt {
            case .theoretical: return true
            case .cancelled, .skipped: return false
            default: return false
            }
        })

        async let vehiclesTask = fetchVehiclesWithFallback(networkId: netId)
        async let snapshotsTask = fetchTripSnapshots(for: toFetch, networkId: netId)

        let (vehicles, snapshots) = await (vehiclesTask, snapshotsTask)
        guard !Task.isCancelled, generation == scheduleLoadGeneration, query == scheduleQueryKey else { return departures }
        mergeVehicles(vehicles, matching: result, networkId: netId)

        let vehicleByTripId = Dictionary(vehicles.compactMap { v in v.tripId.map { ($0, v) } },
                                         uniquingKeysWith: { f, _ in f })

        // SKIPPED / CANCELED (TripUpdates) → non desservi, avant GPS / retards.
        for idx in result.indices {
            switch result[idx].rt {
            case .cancelled, .skipped: continue
            default: break
            }
            let dep = result[idx]
            guard permitsRealtime(for: dep) else { continue }
            guard let snap = realtimeSnapshot(for: dep, in: snapshots) else { continue }
            applySnapshotSuppression(to: &result[idx], snapshot: snap, at: Date())
        }

        // Appliquer les positions → isAtStop (GPS / GTFS-RT, même logique live).
        for idx in result.indices {
            result[idx].isAtStop = false
            let dep = result[idx]
            guard permitsRealtime(for: dep) else { continue }
            if case .skipped = dep.rt { continue }
            if case .cancelled = dep.rt { continue }
            guard let v = vehicleByTripId[dep.tripId]
                ?? vehicleByTripId.first(where: { dep.tripId.hasSuffix($0.key) || $0.key.hasSuffix(dep.tripId) })?.value,
                  !v.isVeryStale else { continue }

            // Utilise la même règle que l’UI (coords du stop_id du départ).
            if computeDepartureAtStopLive(dep, vehicle: v) {
                result[idx].isAtStop = true
                switch result[idx].rt {
                case .theoretical: result[idx].rt = .onTime
                case .cancelled, .skipped: break
                default: break
                }
            }
        }

        // Appliquer les snapshots RT (ignorer les trips déjà marqués "À quai",
        // ou retardés manuellement — le manuel prime, comme React StopSchedule.js).
        for idx in result.indices {
            guard permitsRealtime(for: result[idx]),
                  let snap = snapshots[result[idx].tripId] ?? nil, snap.isFresh(),
                  !result[idx].isAtStop else { continue }
            switch result[idx].rt {
            case .cancelled, .skipped: continue
            default: break
            }
            if manualDelay(for: result[idx]) != nil { continue }
            let dep = result[idx]
            // GTFS-RT / SIRI : arrêt SKIPPED ou CANCELED → non desservi (comme BusConnect-RN).
            if applySnapshotSuppression(to: &result[idx], snapshot: snap, at: Date()) {
                continue
            }
            let delay = snapshotDelay(for: dep, snapshot: snap)
            if let d = delay {
                result[idx].delayMinutes = d
                if snap.sourceName == IDFMPublishedGTFSRealtime.sourceName, snap.isFresh() {
                    result[idx].forecastValidUntil = snap.expiresAt
                }
                let connected = vehicleByTripId[dep.tripId]
                    ?? vehicleByTripId.first(where: { dep.tripId.hasSuffix($0.key) || $0.key.hasSuffix(dep.tripId) })?.value
                let isConnected = connected.map { !$0.isVeryStale } == true
                if d == 0 {
                    result[idx].rt = isConnected || result[idx].forecastValidUntil.map({ $0 > now }) == true ? .onTime : .theoretical
                } else {
                    result[idx].rt = .delayed(d)
                }
            }
        }

        // Cityway Server R : rattacher StopTimeList → trip GTFS (à quai / approche / passé).
        if !citywayLiveVehicles.isEmpty, !GTFSAppSource.isEnabled(networkId: netId) {
            await MainActor.run { applyCitywayMatchesToDepartures() }
            for idx in result.indices {
                let key = tripCacheKey(tripId: result[idx].tripId, networkId: result[idx].sourceNetworkId)
                if vehiclesByTripId[key] != nil || vehiclesByTripId[result[idx].tripId] != nil {
                    var probe = result[idx]
                    probe.isAtStop = false
                    result[idx].isAtStop = isDepartureAtStop(probe)
                    if result[idx].isAtStop, case .theoretical = result[idx].rt {
                        result[idx].rt = .onTime
                    }
                }
            }
        }
        return result
    }

    private func fetchVehiclesWithFallback(networkId netId: String) async -> [ActiveVehiclePosition] {
        // Cityway Server R d’abord (positions / à quai / approche).
        let cityway = citywayVehicles(forNetworkId: netId)
        if !cityway.isEmpty { return cityway }

        let snap = await CitywaySDHPositionCache.shared.snapshot(networkId: netId, routeId: nil)
        if !snap.isEmpty,
           await CitywaySDHPositionCache.shared.isPreferred(networkId: netId, routeId: nil) {
            return snap
        }

        var vehicles = await VehicleRealtimeService.fetchVehiclePositions(networkId: netId)
        if vehicles.isEmpty {
            vehicles = (try? await SupabaseService.shared.fetchActiveVehicles(networkId: netId, minutesAgo: 5)) ?? []
        }
        return vehicles
    }

    private func citywayVehicles(forNetworkId netId: String) -> [ActiveVehiclePosition] {
        let norm = SupabaseService.normalizedNetworkId(netId)
        return citywayLiveVehicles.values.filter {
            SupabaseService.normalizedNetworkId($0.networkId ?? networkId) == norm
        }
    }

    // MARK: - Cityway Server R (arrêt)

    private func startCitywayStopTracking() async {
        guard !usesLegacyIDFMSchedule, isToday else { return }
        var lineToRoute: [Int: String] = [:]
        var baseURL: String?
        let routeIds = Set(allDepartures.map(\.routeId) + connectionLines.map(\.routeId))
        let networkIds: [String] = {
            if isCollocatedMode {
                return Array(Set(allDepartures.compactMap(\.sourceNetworkId) + [networkId]))
            }
            return [networkId]
        }()

        for netId in networkIds {
            for routeId in routeIds.sorted() {
                let shortName = connectionLines.first(where: {
                    $0.routeId == routeId && ($0.networkId == nil || $0.networkId == netId)
                })?.displayName
                    ?? allDepartures.first(where: {
                        $0.routeId == routeId && ($0.sourceNetworkId ?? networkId) == netId
                    })?.routeShortName
                    ?? routeId
                guard let resolved = await CitywaySDHLineResolver.resolve(
                    networkId: netId,
                    routeShortName: shortName,
                    routeId: routeId
                ) else { continue }
                lineToRoute[resolved.lineId] = routeId
                baseURL = resolved.baseURL
            }
        }

        let joinKey = lineToRoute.keys.sorted().map(String.init).joined(separator: ",")
        if lineToRoute.isEmpty {
            stopCitywayStopTracking()
            return
        }
        if joinKey == citywayJoinedKey, citywayVehicleTask != nil {
            applyCitywayMatchesToDepartures()
            return
        }

        stopCitywayStopTracking(clearLive: false)
        citywayJoinedKey = joinKey
        await CitywaySDHPositionCache.shared.markPreferred(networkId: networkId, routeId: nil)

        // Seed cache partagé (timeline / carte).
        let snap = await CitywaySDHPositionCache.shared.snapshot(networkId: networkId, routeId: nil)
        if !snap.isEmpty, citywayLiveVehicles.isEmpty {
            citywayLiveVehicles = Dictionary(snap.map { ($0.id, $0) }, uniquingKeysWith: { _, n in n })
            applyCitywayMatchesToDepartures()
        }

        let queries = lineToRoute.keys.sorted().flatMap { ["#lineId:\($0):1", "#lineId:\($0):2"] }
        let resolvedBase = baseURL ?? CitywayService.defaultBaseUrl
        citywayVehicleTask = Task {
            for lineId in lineToRoute.keys {
                await CitywaySDHTripIdResolver.shared.warmup(lineId: lineId, baseURL: resolvedBase)
            }
            let service = CitywaySDHVehicleService(baseURL: resolvedBase)
            await MainActor.run { citywayVehicleService = service }
            let stream = service.subscribe(queries: queries)
            for await event in stream {
                guard !Task.isCancelled else { break }
                await handleCitywayStopEvent(event, lineToRoute: lineToRoute)
            }
        }
    }

    private func stopCitywayStopTracking(clearLive: Bool = true) {
        citywayApplyDebounceTask?.cancel()
        citywayApplyDebounceTask = nil
        citywayPendingApply = false
        citywayVehicleTask?.cancel()
        citywayVehicleTask = nil
        let service = citywayVehicleService
        citywayVehicleService = nil
        if clearLive {
            citywayLiveVehicles = [:]
            citywayStopTimesByVehicleId = [:]
            citywayJoinedKey = ""
        }
        if let service {
            Task { await service.disconnect() }
        }
    }

    /// Coupe WebSocket + tasks orphelines à la sortie — sinon le tel reste lent après « Précédent ».
    private func tearDownStopScheduleLiveWork() {
        stopCitywayStopTracking()
        for task in ancillaryTasks { task.cancel() }
        ancillaryTasks = []
    }

    private func trackAncillaryTask(_ work: @escaping () async -> Void) {
        let task = Task { await work() }
        ancillaryTasks.append(task)
    }

    @MainActor
    private func handleCitywayStopEvent(
        _ event: CitywaySDHVehicleEvent,
        lineToRoute: [Int: String]
    ) async {
        switch event {
        case .upsert(let payload, _):
            let routeId = event.effectiveLineId.flatMap { lineToRoute[$0] }
                ?? (lineToRoute.count == 1 ? lineToRoute.values.first : nil)
            guard let routeId else { return }
            let netId = allDepartures.first(where: { $0.routeId == routeId })?.sourceNetworkId
                ?? networkId
            guard let vehicle = payload.toActiveVehiclePosition(
                networkId: netId,
                routeId: routeId
            ) else { return }
            citywayLiveVehicles[vehicle.id] = vehicle
            citywayStopTimesByVehicleId[vehicle.id] = payload.stopTimeList ?? []
        case .obsolete(let payload, _):
            if let ref = payload.vehicleRef, !ref.isEmpty {
                citywayLiveVehicles.removeValue(forKey: ref)
                citywayStopTimesByVehicleId.removeValue(forKey: ref)
            } else if let vj = payload.vJourneyId,
                      let key = citywayLiveVehicles.first(where: {
                          $0.value.tripId == String(vj)
                      })?.key {
                citywayLiveVehicles.removeValue(forKey: key)
                citywayStopTimesByVehicleId.removeValue(forKey: key)
            }
        }
        scheduleCitywayApply()
    }

    /// Regroupe les upserts Server R (~1 refresh UI / 300 ms) pour ne pas saturer le MainActor.
    private func scheduleCitywayApply() {
        citywayPendingApply = true
        guard citywayApplyDebounceTask == nil else { return }
        citywayApplyDebounceTask = Task { @MainActor in
            defer { citywayApplyDebounceTask = nil }
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, citywayPendingApply else { return }
            citywayPendingApply = false
            applyCitywayMatchesToDepartures()
            await CitywaySDHPositionCache.shared.store(
                Array(citywayLiveVehicles.values),
                networkId: networkId,
                routeId: nil
            )
        }
    }

    /// Relie les bus Server R aux passages (StopTimeList + trip GTFS) et pose
    /// stop_sequence pour le masquage sûr des arrêts déjà dépassés.
    @MainActor
    private func applyCitywayMatchesToDepartures() {
        guard !allDepartures.isEmpty, !citywayLiveVehicles.isEmpty else {
            now = Date()
            refreshVisibleBoard()
            return
        }

        // Matching complet bus × départs (comme avant) — le debounce limite la cadence.
        for (vehicleId, vehicle) in citywayLiveVehicles {
            let list = citywayStopTimesByVehicleId[vehicleId] ?? []
            for dep in allDepartures {
                guard citywayVehicleMatchesDeparture(vehicle, stopTimes: list, dep: dep) else { continue }
                let key = tripCacheKey(tripId: dep.tripId, networkId: dep.sourceNetworkId)
                vehiclesByTripId[key] = citywayEnrichedVehicle(vehicle, stopTimes: list, dep: dep)
            }
        }

        // Rafraîchir "À quai" à chaque push Server R (retrait si bus reparti).
        for idx in allDepartures.indices {
            allDepartures[idx].isAtStop = false
            let atStop = isDepartureAtStop(allDepartures[idx])
            allDepartures[idx].isAtStop = atStop
            if atStop, case .theoretical = allDepartures[idx].rt {
                allDepartures[idx].rt = .onTime
            }
        }
        now = Date()
        refreshVisibleBoard()
    }

    private func citywayVehicleMatchesDeparture(
        _ vehicle: ActiveVehiclePosition,
        stopTimes: [CitywaySDHStopTime],
        dep: StopDeparture
    ) -> Bool {
        // Trip GTFS déjà résolu (y compris trip_id numériques GTFS-RT / TBM —
        // ne pas les traiter comme VJourney Cityway non mappé).
        if let tid = vehicle.tripId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !tid.isEmpty,
           SupabaseService.tripIdsMatch(tid, dep.tripId) {
            return true
        }
        // Même ligne + cet arrêt dans le StopTimeList avec aimed ≈ horaire théorique.
        let routeOK = vehicle.routeId == nil
            || SupabaseService.routeIdsMatch(vehicle.routeId, dep.routeId)
        guard routeOK else { return false }
        return stopTimes.contains { citywayStopMatchesDeparture($0, dep: dep) }
    }

    private func citywayStopMatchesDeparture(_ st: CitywaySDHStopTime, dep: StopDeparture) -> Bool {
        let name = CitywaySDHTimelineAnchor.normalizeStopName(st.stopPointName ?? "")
        let stopNeedle = CitywaySDHTimelineAnchor.normalizeStopName(stopName)
        let nameOK = !name.isEmpty && (
            name == stopNeedle
            || name.contains(stopNeedle)
            || stopNeedle.contains(name)
        )
        let idOK: Bool = {
            guard let spid = st.stopPointId else { return false }
            let token = String(spid)
            return dep.stopId == token
                || dep.stopId.hasSuffix(token)
                || dep.stopId.hasSuffix(":\(token)")
        }()
        guard nameOK || idOK else { return false }
        guard let aimed = st.aimedDate else { return nameOK || idOK }
        let cal = Calendar.current
        let aimedMins = cal.component(.hour, from: aimed) * 60 + cal.component(.minute, from: aimed)
        let parts = dep.scheduledTime.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return true }
        let schedMins = (parts[0] % 24) * 60 + parts[1]
        return abs(aimedMins - schedMins) <= 3
    }

    private func citywayEnrichedVehicle(
        _ vehicle: ActiveVehiclePosition,
        stopTimes: [CitywaySDHStopTime],
        dep: StopDeparture
    ) -> ActiveVehiclePosition {
        let stillServing = stopTimes.contains { citywayStopMatchesDeparture($0, dep: dep) }
        let nextIsThis = stopTimes.first.map { citywayStopMatchesDeparture($0, dep: dep) } == true
        let dist = vehicleDistanceToStop(vehicle, dep: dep)
        let feedAtStop = (vehicle.currentStatus ?? "").uppercased().contains("STOPPED_AT")
            || vehicle.currentStatus == "1"
        // À quai : STOPPED_AT Server R, ou GPS < 40 m sur le prochain arrêt (lag VehicleAtStop).
        let atQuai = (feedAtStop && (nextIsThis || (dist.map { $0 < Self.atStopMeters } ?? false)))
            || (nextIsThis && (dist.map { $0 < Self.atStopMeters } ?? false))

        let status: String
        let seq: Int?
        let sid: String?
        if stillServing && (nextIsThis || atQuai) {
            status = atQuai ? "STOPPED_AT" : "IN_TRANSIT_TO"
            seq = dep.stopSequence
            sid = dep.stopId
        } else if !stillServing, let stopSeq = dep.stopSequence {
            // Arrêt retiré du StopTimeList → bus au-delà (séquence > arrêt).
            status = "IN_TRANSIT_TO"
            seq = stopSeq + 1
            sid = vehicle.stopId
        } else {
            // Conserver le statut Server R brut (refresh À quai → départ).
            status = feedAtStop && stillServing ? "STOPPED_AT" : (vehicle.currentStatus ?? "IN_TRANSIT_TO")
            seq = vehicle.stopSequence
            sid = vehicle.stopId
        }

        let tripId: String = {
            // Conserver le trip_id du flux s’il matche déjà le départ (GTFS-RT
            // numérique inclus). Sinon VJourney Cityway → trip du départ.
            if let tid = vehicle.tripId?.trimmingCharacters(in: .whitespacesAndNewlines),
               !tid.isEmpty,
               SupabaseService.tripIdsMatch(tid, dep.tripId) {
                return tid
            }
            if let tid = vehicle.tripId?.trimmingCharacters(in: .whitespacesAndNewlines),
               !tid.isEmpty,
               !CitywaySDHVehicleMatching.looksLikeCitywayVJourneyId(tid, citywayActive: true) {
                return tid
            }
            return dep.tripId
        }()

        return ActiveVehiclePosition(
            vehicleId: vehicle.vehicleId,
            vehicleLabel: vehicle.vehicleLabel,
            networkId: vehicle.networkId ?? dep.sourceNetworkId ?? networkId,
            routeId: vehicle.routeId ?? dep.routeId,
            tripId: tripId,
            directionId: vehicle.directionId,
            stopId: sid,
            stopSequence: seq,
            currentStatus: status,
            latitude: vehicle.latitude,
            longitude: vehicle.longitude,
            lat: vehicle.lat,
            lon: vehicle.lon,
            bearing: vehicle.bearing,
            speed: vehicle.speed,
            timestamp: vehicle.timestamp,
            isApproximate: false
        )
    }

    private func fetchTripSnapshots(for deps: [StopDeparture], networkId netId: String) async -> [String: TripRealtimeSnapshot?] {
        guard !deps.isEmpty else { return [:] }
        var result: [String: TripRealtimeSnapshot?] = [:]
        let timeZone: String?
        do {
            timeZone = try await GTFSAppSource.resolve(networkId: netId)
                ? try await GTFSAppDataService.shared.manifest(networkId: netId).timezone : nil
        } catch { return [:] }
        let groups = Dictionary(grouping: deps.filter { permitsRealtime(for: $0) }) { $0.gtfsServiceDate ?? "" }
        for (day, departures) in groups {
            guard !Task.isCancelled else { return [:] }
            var scheduledByTrip: [String: [StopTimeEntry]] = [:]
            for dep in departures {
                scheduledByTrip[dep.tripId, default: []].append(StopTimeEntry(
                    stopId: dep.stopId, arrivalTime: nil, departureTime: dep.scheduledTime,
                    stopSequence: dep.stopSequence, stops: nil
                ))
            }
            let parts = day.split(separator: "-").compactMap { Int($0) }
            let serviceDate = parts.count == 3
                ? Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)) : nil
            let all = await VehicleRealtimeService.fetchAllTripSnapshots(
                networkId: netId, scheduledStopTimesByTripId: scheduledByTrip,
                serviceDate: serviceDate, strictIdentifiers: !day.isEmpty, serviceTimeZone: timeZone,
                routeId: Set(departures.map(\.routeId)).count == 1 ? departures.first?.routeId : nil
            )
            for dep in departures {
                if let snap = all[dep.tripId] {
                    result[dep.tripId] = snap
                } else if day.isEmpty, let match = all.first(where: { dep.tripId.hasSuffix($0.key) || $0.key.hasSuffix(dep.tripId) }) {
                    result[dep.tripId] = match.value
                }
            }
        }
        return result
    }

    // MARK: Correspondances

    private func fetchConnectionLines(networkId netId: String, stopId targetStopId: String) async -> [StopConnectionLine] {
        if GTFSAppSource.isEnabled(networkId: netId) {
            let routes = (try? await GTFSAppDataService.shared.stopRoutes(networkId: netId, stopId: targetStopId)) ?? []
            return routes.map {
                StopConnectionLine(routeId: $0.routeId, networkId: isCollocatedMode ? netId : nil,
                    displayName: $0.routeShortName?.isEmpty == false ? $0.routeShortName! : $0.routeId,
                    routeColorHex: $0.routeColor)
            }.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        }
        struct RouteRow: Decodable {
            let routeId: String?; let routeShortName: String?; let routeColor: String?
            let routeType: Int?;  let routeLongName: String?;  let routeDesc: String?
        }
        guard let rows: [RouteRow] = try? await SupabaseService.shared.rpc(
            "stopmap_get_routes",
            params: ["p_network_id": netId, "p_stop_id": targetStopId]
        ) else { return [] }
        var seen = Set<String>()
        return rows.compactMap { row -> StopConnectionLine? in
            guard let routeId = row.routeId, !routeId.isEmpty else { return nil }
        let name = (row.routeShortName.flatMap { $0.isEmpty ? nil : $0 }) ?? routeId
            let lineKey = isCollocatedMode ? "\(netId)|\(routeId)" : routeId
            guard seen.insert(lineKey).inserted else { return nil }
            return StopConnectionLine(
                routeId: routeId,
                networkId: isCollocatedMode ? netId : nil,
                displayName: name,
                routeColorHex: row.routeColor
            )
        }
        .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    private func isoDate(from date: Date) -> String {
        let c = scheduleCalendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private func timeKey(from date: Date) -> String {
        let c = scheduleCalendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    private func isMidnightTime(_ date: Date) -> Bool {
        let c = scheduleCalendar.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) == 0 && (c.minute ?? 0) == 0
    }
}

// MARK: - FlowLayout (badges multi-ligne)

private struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = computeRows(proposal: proposal, subviews: subviews)
        let height = rows.map { row in row.map { subviews[$0].sizeThatFits(.unspecified).height }.max() ?? 0 }
            .reduce(0) { $0 + $1 } + max(0, CGFloat(rows.count - 1)) * spacing
        return CGSize(width: proposal.width ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = computeRows(proposal: proposal, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            let rowHeight = row.map { subviews[$0].sizeThatFits(.unspecified).height }.max() ?? 0
            var x = bounds.minX
            for idx in row {
                let size = subviews[idx].sizeThatFits(.unspecified)
                subviews[idx].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += rowHeight + spacing
        }
    }

    private func computeRows(proposal: ProposedViewSize, subviews: Subviews) -> [[Int]] {
        let maxWidth = proposal.width ?? .infinity
        var rows: [[Int]] = []
        var currentRow: [Int] = []
        var currentWidth: CGFloat = 0
        for (i, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            if currentWidth + size.width > maxWidth, !currentRow.isEmpty {
                rows.append(currentRow)
                currentRow = [i]
                currentWidth = size.width + spacing
            } else {
                currentRow.append(i)
                currentWidth += size.width + spacing
            }
        }
        if !currentRow.isEmpty { rows.append(currentRow) }
        return rows
    }
}

// MARK: - StopDatePickerSheet

private struct StopDatePickerSheet: View {
    @Binding var selectedDate: Date
    @Binding var hasCustomScheduleQuery: Bool
    @Binding var isPresented: Bool
    @State private var tempDate: Date
    /// Jour civil affiché dans le sélecteur (pour détecter un changement de jour).
    @State private var lastPickedDay: Date
    let calendar: Calendar

    init(
        selectedDate: Binding<Date>,
        hasCustomScheduleQuery: Binding<Bool>,
        isPresented: Binding<Bool>,
        calendar: Calendar = .current
    ) {
        _selectedDate = selectedDate
        _hasCustomScheduleQuery = hasCustomScheduleQuery
        _isPresented = isPresented
        self.calendar = calendar
        let initial = selectedDate.wrappedValue
        _tempDate = State(initialValue: initial)
        _lastPickedDay = State(initialValue: calendar.startOfDay(for: initial))
    }

    private var minDate: Date { calendar.date(byAdding: .day, value: -7, to: Date()) ?? Date() }
    private var maxDate: Date { calendar.date(byAdding: .day, value: 30, to: Date()) ?? Date() }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    // Sélecteur de date (graphique)
                    DatePicker("", selection: $tempDate, in: minDate...maxDate,
                               displayedComponents: .date)
                        .datePickerStyle(.graphical)
                        .padding(.horizontal)
                        .padding(.top, 4)
                        .onChange(of: tempDate) { newValue in
                            normalizeTimeAfterDayChange(newValue)
                        }

                    Divider().padding(.horizontal)

                    // Sélecteur d'heure
                    HStack {
                        Label("Heure de départ", systemImage: "clock")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color(.label))
                        Spacer()
                        DatePicker("", selection: $tempDate,
                                   displayedComponents: .hourAndMinute)
                            .labelsHidden()
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 12)

                    Text("Les horaires sont affichés à partir de cette heure précise.")
                        .font(.system(size: 12))
                        .foregroundStyle(Color(.secondaryLabel))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                        .padding(.bottom, 4)

                    Divider().padding(.horizontal)

                    // Raccourci "maintenant"
                    Button {
                        tempDate = Date()
                        lastPickedDay = calendar.startOfDay(for: tempDate)
                    } label: {
                        Label("Maintenant", systemImage: "clock.arrow.circlepath")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .padding(.horizontal)
                    .padding(.top, 12)

                    Button {
                        let cal = calendar
                        var comps = cal.dateComponents([.year, .month, .day], from: tempDate)
                        comps.hour = 0
                        comps.minute = 0
                        comps.second = 0
                        tempDate = cal.date(from: comps) ?? tempDate
                        lastPickedDay = cal.startOfDay(for: tempDate)
                    } label: {
                        Label("Début de journée (00:00)", systemImage: "sunrise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .padding(.horizontal)
                    .padding(.vertical, 12)
                }
            }
            .navigationTitle("Date et heure")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { isPresented = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Valider") { applySelection() }.bold()
                }
            }
        }
        .environment(\.timeZone, calendar.timeZone)
        .environment(\.calendar, calendar)
        .presentationDetents([.large])
    }

    /// Autre jour → 00:00 (journée complète). Retour à aujourd'hui → heure actuelle.
    private func normalizeTimeAfterDayChange(_ newValue: Date) {
        let cal = calendar
        let newDay = cal.startOfDay(for: newValue)
        guard newDay != lastPickedDay else { return }
        lastPickedDay = newDay

        if cal.isDateInToday(newValue) {
            let now = Date()
            var comps = cal.dateComponents([.year, .month, .day], from: newValue)
            comps.hour = cal.component(.hour, from: now)
            comps.minute = cal.component(.minute, from: now)
            comps.second = 0
            tempDate = cal.date(from: comps) ?? newValue
        } else {
            var comps = cal.dateComponents([.year, .month, .day], from: newValue)
            comps.hour = 0
            comps.minute = 0
            comps.second = 0
            tempDate = cal.date(from: comps) ?? newValue
        }
    }

    private func applySelection() {
        let cal = calendar
        let now = Date()
        // Aujourd'hui + heure ≈ maintenant → suivi live (pas une recherche figée).
        if cal.isDateInToday(tempDate), abs(tempDate.timeIntervalSince(now)) < 90 {
            hasCustomScheduleQuery = false
            selectedDate = now
        } else {
            hasCustomScheduleQuery = true
            selectedDate = tempDate
        }
        isPresented = false
    }
}

// MARK: - Departure board (Equatable — skip rebuild sur filtre / calendrier)

private struct StopScheduleDepartureBoard: View, Equatable {
    let departures: [StopDeparture]
    let displays: [String: DepartureDisplayContext]
    let metrics: DepartureRow.LayoutMetrics
    let hasMore: Bool
    let isLoadingMore: Bool
    let isToday: Bool
    let now: Date
    let networkId: String
    let showNetworkLogo: Bool
    let onShowMore: () -> Void
    let onWidthChange: (CGFloat) -> Void

    private let tableHeaderBlue = Color(red: 0, green: 56 / 255, blue: 117 / 255)

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.departures == rhs.departures
            && lhs.displays == rhs.displays
            && lhs.hasMore == rhs.hasMore
            && lhs.isLoadingMore == rhs.isLoadingMore
            && lhs.isToday == rhs.isToday
            && lhs.now == rhs.now
            && lhs.networkId == rhs.networkId
            && lhs.showNetworkLogo == rhs.showNetworkLogo
            && lhs.metrics == rhs.metrics
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                Color.clear.frame(height: 10)
                boardHeader

                ForEach(Array(departures.enumerated()), id: \.element.id) { index, dep in
                    VStack(spacing: 0) {
                        if index > 0 {
                            Rectangle()
                                .fill(Color.black.opacity(0.12))
                                .frame(height: 1)
                                .frame(maxWidth: .infinity)
                        }
                        DepartureRow(
                            departure: dep,
                            isToday: isToday,
                            now: now,
                            display: displays[dep.id],
                            metrics: metrics,
                            showNetworkLogo: showNetworkLogo,
                            networkLogoURL: BusNetwork.logoURL(for: dep.sourceNetworkId ?? networkId)
                        )
                    }
                    .background(Color(.secondarySystemGroupedBackground))
                }

                if hasMore {
                    Button(action: onShowMore) {
                        HStack(spacing: 8) {
                            if isLoadingMore {
                                ProgressView()
                                    .tint(.white)
                                    .scaleEffect(0.9)
                            }
                            Text(isLoadingMore ? "Chargement…" : "Voir plus de départs")
                                .font(.system(size: 13, weight: .bold))
                                .tracking(0.2)
                            if !isLoadingMore {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 13, weight: .bold))
                            }
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(tableHeaderBlue)
                    }
                    .buttonStyle(.plain)
                    .disabled(isLoadingMore)
                }
            }
            .frame(maxWidth: .infinity)
            .background(
                GeometryReader { geo in
                    Color.clear.preference(key: TableContentWidthKey.self, value: geo.size.width)
                }
            )
            .onPreferenceChange(TableContentWidthKey.self, perform: onWidthChange)
            .padding(.bottom, 24)
        }
    }

    private var boardHeader: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: metrics.icon, height: 30)
            headerCell("Ligne", width: metrics.line)
            Text("Destination")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.leading, 8)
                .padding(.trailing, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            headerCell("Départ", width: metrics.depart)
            headerCell("État", width: metrics.state)
        }
        .padding(.horizontal, metrics.tableEdgeInset)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .background(tableHeaderBlue)
    }

    private func headerCell(_ label: String, width: CGFloat) -> some View {
        Text(label)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, 4)
            .frame(width: width)
    }
}

// MARK: - DepartureRow

private struct TableContentWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct DepartureRow: View {
    /// Constantes alignées BusConnect-RN `stopScheduleLayout.ts`.
    struct LayoutMetrics: Equatable {
        let icon: CGFloat
        let line: CGFloat
        let depart: CGFloat
        let state: CGFloat
        let rowHeight: CGFloat
        let statusBanner: CGFloat
        let tableEdgeInset: CGFloat
        let compact: Bool

        static func make(width: CGFloat) -> LayoutMetrics {
            let compact = width < 380
            let depart: CGFloat = compact ? 68 : 76
            let state: CGFloat = compact ? 40 : 44
            return LayoutMetrics(
                icon: compact ? 20 : 24,
                line: compact ? RouteBadgeMetrics.width : RouteBadgeMetrics.width + 4,
                depart: depart,
                state: state,
                rowHeight: 44,
                statusBanner: depart + state,
                tableEdgeInset: compact ? 10 : 12,
                compact: compact
            )
        }
    }

    let departure: StopDeparture
    let isToday: Bool
    let now: Date
    var display: DepartureDisplayContext? = nil
    var metrics: LayoutMetrics
    var showNetworkLogo: Bool = true
    var networkLogoURL: URL? = nil

    /// Alternance destination ↔ bandeau SUPPRIMÉ — bascule nette, sans fade.
    @State private var nonServedShowOverlay = false

    private var ctx: DepartureDisplayContext {
        display ?? DepartureDisplayContext(
            isAtStop: departure.isAtStop,
            isApproaching: false,
            isDepartingSoon: false,
            minutesUntilDeparture: departure.minutesFromNow(now: now, isToday: isToday),
            secondsUntilDeparture: isToday ? departure.secondsFromNow(now: now) : nil,
            delayMinutes: departure.delayMinutes,
            rtState: departure.rt,
            isLive: false
        )
    }

    private var isApproaching: Bool { ctx.isApproaching }
    private var isDepartingSoon: Bool { ctx.isDepartingSoon }
    private var isAtStop: Bool { ctx.isAtStop }
    private var isOnDemand: Bool { departure.routeType == 715 }
    private var iconType: VehicleIconType { VehicleIconType(routeType: departure.routeType) }
    private var destinationLabel: String { departure.tripHeadsign ?? departure.displayRouteName }

    var body: some View {
        HStack(spacing: 0) {
            iconCell
                .frame(width: metrics.icon)

            lineBadge
                .frame(width: metrics.line)

            if isNonServed {
                cancelledBlock
            } else {
                Text(destinationLabel)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color(.label))
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if isAtStop {
                    statusTag(label: "À quai", color: Color(red: 52 / 255, green: 199 / 255, blue: 89 / 255))
                } else if isApproaching {
                    statusTag(label: "À l'approche", color: Color(red: 1, green: 149 / 255, blue: 0))
                } else if isDepartingSoon {
                    statusTag(label: "Départ proche", color: Color(red: 0, green: 122 / 255, blue: 1))
                } else {
                    departureCell
                        .frame(width: metrics.depart)
                    stateCell
                        .frame(width: metrics.state)
                }
            }
        }
        .padding(.horizontal, metrics.tableEdgeInset)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: metrics.rowHeight, alignment: .leading)
        .background(rowBackground)
    }

    @ViewBuilder
    private var iconCell: some View {
        if showNetworkLogo {
            BundleLogoImage(
                url: networkLogoURL,
                maxHeight: 16,
                horizontalPadding: 0,
                verticalPadding: 0,
                forceWhiteInDarkMode: false
            )
            .frame(width: 16, height: 16)
            .frame(maxWidth: .infinity)
        } else {
            VehicleTypeIcon(
                iconType: iconType,
                size: 14,
                color: isNonServed ? Color(.tertiaryLabel) : Color(.secondaryLabel)
            )
            .frame(maxWidth: .infinity)
        }
    }

    private var lineBadge: some View {
        Group {
            if isOnDemand {
                VehicleTypeIcon(
                    iconType: .navette,
                    size: 15,
                    color: departure.lineTextColor
                )
                .frame(width: RouteBadgeMetrics.width, height: RouteBadgeMetrics.height)
                .background(
                    departure.lineColor,
                    in: RoundedRectangle(cornerRadius: RouteBadgeMetrics.cornerRadius, style: .continuous)
                )
                .clipShape(
                    RoundedRectangle(cornerRadius: RouteBadgeMetrics.cornerRadius, style: .continuous)
                )
            } else {
                LinesRouteBadge(
                    label: departure.displayRouteName,
                    backgroundColor: departure.lineColor,
                    textColor: departure.lineTextColor,
                    mode: departure.badgeMode
                )
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var cancelledBlock: some View {
        Group {
            if nonServedShowOverlay {
                ZStack {
                    Color(red: 1, green: 59 / 255, blue: 48 / 255)
                    Text(nonServedOverlayText)
                        .font(.system(size: 11, weight: .heavy))
                        .tracking(0.4)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                        .padding(.horizontal, 10)
                }
            } else {
                HStack(spacing: 0) {
                    Text(destinationLabel)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color(.tertiaryLabel))
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Text(departure.scheduledDisplay)
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color(.tertiaryLabel))
                        .strikethrough(true, color: Color(red: 1, green: 59 / 255, blue: 48 / 255))
                        .frame(width: metrics.depart)

                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(Color(red: 1, green: 59 / 255, blue: 48 / 255))
                        .frame(width: metrics.state)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 26)
        .transaction { $0.animation = nil }
        .task(id: nonServedOverlayTaskId) {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { nonServedShowOverlay = false }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard !Task.isCancelled else { break }
                withTransaction(transaction) { nonServedShowOverlay = true }
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard !Task.isCancelled else { break }
                withTransaction(transaction) { nonServedShowOverlay = false }
            }
        }
    }

    private func statusTag(label: String, color: Color) -> some View {
        Text(label)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .frame(width: metrics.statusBanner, height: 24)
            .background(color)
    }

    private var rowBackground: Color {
        if isAtStop { return Color.green.opacity(0.05) }
        if isApproaching { return Color.orange.opacity(0.05) }
        if isDepartingSoon { return Color.blue.opacity(0.05) }
        return .clear
    }

    private var cancelledReason: String? {
        if case .cancelled(let reason) = departure.rt { return reason }
        return nil
    }

    @ViewBuilder
    private var departureCell: some View {
        if isToday, let min = ctx.minutesUntilDeparture, min < 60 {
            minutesCountdown(min)
        } else {
            Text(isSkipped ? departure.scheduledDisplay : departure.effectiveDisplay)
                .font(.system(size: 14, weight: .bold, design: .monospaced))
                .foregroundStyle(isSkipped ? Color(.tertiaryLabel) : timeColor)
                .strikethrough(isSkipped, color: Color(red: 1, green: 59 / 255, blue: 48 / 255))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity)
        }
    }

    private func minutesCountdown(_ min: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(min == 0 ? "<1" : "\(min)")
                .font(.system(size: 16, weight: .heavy))
                .foregroundStyle(timeColor)
                .contentTransition(.numericText(countsDown: true))
                .animation(.spring(duration: 0.4), value: min)
            Text("min")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(timeColor)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var stateCell: some View {
        switch ctx.rtState {
        case .theoretical:
            if ctx.isLive {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.green)
                    .accessibilityLabel("Prévision en temps réel")
            } else {
                Text("*")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Color(.tertiaryLabel))
            }
        case .onTime:
            Image(systemName: "clock.fill")
                .font(.system(size: 14))
                .foregroundStyle(Color(red: 52 / 255, green: 199 / 255, blue: 89 / 255))
        case .delayed(let d) where d == 0:
            Text("*")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Color(.tertiaryLabel))
        case .delayed(let d):
            Text(d > 0 ? "+\(d)'" : "\(d)'")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(delayColor(d))
                .lineLimit(1)
                .contentTransition(.numericText())
                .animation(.spring(duration: 0.4), value: d)
        case .cancelled, .skipped:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13))
                .foregroundStyle(Color(red: 1, green: 59 / 255, blue: 48 / 255))
        }
    }

    // MARK: Helpers

    private var isCancelled: Bool {
        if case .cancelled = departure.rt { return true }
        return false
    }

    private var isSkipped: Bool {
        if case .skipped = departure.rt { return true }
        return false
    }

    private var isNonServed: Bool { isCancelled || isSkipped }

    private var nonServedOverlayTaskId: String {
        if isSkipped { return "skipped|\(departure.id)" }
        return "cancelled|\(departure.id)"
    }

    /// Raison d’annulation, sinon « SUPPRIMÉ » (y compris non desservi).
    private var nonServedOverlayText: String {
        if isCancelled, let reason = cancelledReason?.uppercased(), !reason.isEmpty {
            return reason
        }
        return "SUPPRIMÉ"
    }

    private var timeColor: Color {
        switch ctx.rtState {
        case .theoretical:     return Color(.label)
        case .onTime:          return Color(red: 52 / 255, green: 199 / 255, blue: 89 / 255)
        case .delayed(let d):  return d == 0 ? Color(.label) : delayColor(d)
        case .cancelled, .skipped: return Color(.tertiaryLabel)
        }
    }

    private func delayColor(_ d: Int) -> Color {
        if d > 0 { return Color(red: 1, green: 59 / 255, blue: 48 / 255) }
        if d < 0 { return Color(red: 1, green: 149 / 255, blue: 0) }
        return Color(.label)
    }
}

private extension Array {
    func chunkedForFetch(size: Int) -> [[Element]] {
        guard size > 0, !isEmpty else { return isEmpty ? [] : [self] }
        return stride(from: 0, to: count, by: size).map {
            Array(self[$0..<Swift.min($0 + size, count)])
        }
    }
}

// MARK: - Swipe retour (nav bar masquée)

/// Réactive `interactivePopGestureRecognizer` quand `.toolbar(.hidden)` l’a coupé.
struct InteractivePopGestureEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController {
        Controller()
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}

    private final class Controller: UIViewController, UIGestureRecognizerDelegate {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            enablePopGesture()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            enablePopGesture()
        }

        private func enablePopGesture() {
            guard let nav = navigationController,
                  let pop = nav.interactivePopGestureRecognizer else { return }
            pop.isEnabled = true
            pop.delegate = self
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            (navigationController?.viewControllers.count ?? 0) > 1
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}
