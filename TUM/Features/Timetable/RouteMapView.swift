import SwiftUI
import MapKit
import CoreLocation

private struct SelectedRouteVehicle: Identifiable {
    let id: String
    let vehicle: ActiveVehiclePosition

    init(_ vehicle: ActiveVehiclePosition) {
        self.id = vehicle.id
        self.vehicle = vehicle
    }
}

// MARK: - Route Map View

struct RouteMapView: View {
    let route: BusRoute
    /// Arrêts de la course courante (repli si le tracé complet n’est pas disponible)
    let stopTimes: [StopTimeEntry]
    let directionName: String
    let currentTripId: String?
    var selectedDate: Date = Date()
    /// Arrêts non desservis (suppression admin) pour la course affichée.
    var suppressedStopIds: Set<String> = []
    /// Arrêts non desservis déjà connus depuis la timeline (warnings immédiats à l’ouverture).
    var initialDisruptionSkippedStops: OiseMobDisruptionSkippedStops = .empty
    /// Centrer et ouvrir le panneau du véhicule du trajet courant (bouton bus vert).
    var autoSelectVehicle: Bool = false
    /// Position déjà connue depuis l’horaire (zoom immédiat sans attendre le fetch carte).
    var initialVehicle: ActiveVehiclePosition? = nil
    /// Positions Cityway déjà connues depuis la timeline (évite flash GTFS-RT).
    var initialVehicles: [ActiveVehiclePosition] = []
    /// Retards GTFS-RT déjà connus depuis la timeline Timetable (affichage immédiat panneau).
    var initialRealtime: TripRealtimeSnapshot? = nil

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    @State private var selectedStop: MapStopItem? = nil
    @State private var selectedStopCity: String? = nil
    @State private var selectedStopConnections: [StopConnectionLine] = []
    /// Correspondances par arrêt (terminus + sélection) — réf. BusConnect-RN `mapConnectionsByStopId`.
    @State private var mapConnectionsByStopId: [String: [StopConnectionLine]] = [:]
    @State private var showStopSchedule = false
    @State private var allStops: [MapStopItem] = []
    /// Séquence ordonnée pour la propagation des villes (course courante ou trip le plus long).
    @State private var tripStopsForCity: [MapStopItem] = []
    @State private var terminusIds: Set<String> = []   // first/last du trip le plus long
    /// Noms normalisés des terminus : l’autre sens dessert le même terminus
    /// depuis un quai qui porte un `stop_id` différent.
    @State private var terminusNames: Set<String> = []
    @State private var isLoopRoute = false
    @State private var shapes: [[CLLocationCoordinate2D]] = []
    @State private var loaded = false
    @StateObject private var locationService = UserLocationService()
    @State private var centerOnCoordinate: CLLocationCoordinate2D? = nil
    @State private var nearbyStops: [NearbyMapStop] = []
    @State private var vehicles: [ActiveVehiclePosition] = []
    /// `nil` tant que non déterminé ; `false` → réseau sans API véhicule (positions approximatives).
    @State private var networkHasVehicleApi: Bool? = nil
    @State private var vehicleTypesMap: [String: String] = [:]
    @State private var vehicleRefreshTask: Task<Void, Never>? = nil
    /// Hub SignalR Cityway `/sdh/vehicles` — push positions ~12–25 s (Oise Mob).
    @State private var citywayVehicleTask: Task<Void, Never>? = nil
    @State private var citywayVehicleService: CitywaySDHVehicleService? = nil
    @State private var citywayLiveVehicles: [String: ActiveVehiclePosition] = [:]
    @State private var citywayDestinationByVehicleId: [String: String] = [:]
    @State private var citywayJourneyByVehicleId: [String: Int] = [:]
    @State private var citywayStopTimesByVehicleId: [String: [CitywaySDHStopTime]] = [:]
    @State private var citywayResolvedLineId: Int? = nil
    @State private var citywayResolvedBaseURL: String? = nil
    /// VJourneyId → trip_id GTFS (modale timeline + cache partagé).
    @State private var citywayResolvedTripByVehicleId: [String: String] = [:]
    /// `true` dès que la ligne a un hub SDH — bloque le poll GTFS-RT.
    @State private var citywayPreferred = false
    /// Debounce reconcile trip_id exclusifs (2 bus collés).
    @State private var citywayFleetReconcileTask: Task<Void, Never>? = nil
    @State private var selectedVehicle: SelectedRouteVehicle? = nil
    @State private var vehicleStopsSheet: SelectedRouteVehicle? = nil
    @State private var selectedVehicleStops: [VehicleStopRow] = []
    @State private var selectedVehicleDetails: VehicleDetails? = nil
    @State private var selectedVehicleRealtime: TripRealtimeSnapshot? = nil
    @State private var vehiclePanelLoading = false
    /// Clé course affichée dans la modal (`vehicleId|gtfsTripId|vJourneyId`).
    /// Sert à recharger dès qu’un bus change de trajet au terminus.
    @State private var selectedPanelCourseKey: String? = nil
    /// Incrémente à chaque load — ignore les résultats obsolètes (double tap / push).
    @State private var selectedPanelLoadGeneration: Int = 0
    @State private var mapLoadGeneration = 0
    @State private var autoSelectedTripId: String? = nil
    @State private var mapCenterSpanMeters: CLLocationDistance = 1100
    @State private var mapFocusGeneration: Int = 0
    /// `true` = pan uniquement (garde le zoom actuel) — suivi GPS / inset footer.
    @State private var mapFocusPreserveSpan = false
    @State private var selectedTripStops: [MapStopItem] = []
    /// `true` quand `selectedTripStops` vient d’une source qui décrit la course
    /// entière (GTFS / structure Cityway) : son 1er arrêt est alors le vrai
    /// départ, même si la course ne part pas d’un terminus de ligne.
    @State private var selectedTripStopsAreFullTrip = false
    @State private var selectedTripShapes: [[CLLocationCoordinate2D]] = []
    /// Arrêts du bus sélectionné indexés sur son tracé (abscisses curvilignes).
    @State private var selectedTripShapeMatcher: TripShapeMatcher?
    /// Position / arrêts franchis du bus sélectionné, recalculés hors du `body`
    /// (sinon chaque tick GPS + l’ouverture de la sheet reprojettent le tracé
    /// sur le thread UI et figent « Voir le trajet »).
    @State private var cachedSelectedShapeFix: TripShapeFix?
    @State private var cachedMapPassedStopIds: Set<String> = []
    /// Clé véhicule+course du plancher pastilles — évite qu’un GPS qui saute
    /// remette des points en blanc après qu’ils aient déjà noircis.
    @State private var cachedMapPassedTripKey: String = ""
    @State private var zoomToken = 0
    @State private var zoomIn = true
    @State private var mapSuppressedStopIds: Set<String> = []
    @State private var mapSuppressedStopOccurrences: Set<PublishedGTFSMapSuppression.Occurrence> = []
    @State private var suppressionLoadGeneration = 0
    /// Arrêts non desservis (API Oise Mobilité) — icône warning sur la carte.
    @State private var mapDisruptionSkippedStops: OiseMobDisruptionSkippedStops = .empty
    @State private var mapViewportSize: CGSize = .zero
    /// MKMapView monté après la transition (sinon freeze iOS 18 au push).
    @State private var isMapSurfaceReady = false
    /// Tap GPS avant que la position soit dispo (auth / 1er fix).
    @State private var pendingUserLocationCenter = false
    /// Alerte si GPS off ou permission refusée (sinon le bouton « Me localiser » ne fait rien).
    @State private var locationHelpAlert: LocationHelpAlert?

    private static let vehicleFocusSpanMeters: CLLocationDistance = 420
    private static let userLocationSpanMeters: CLLocationDistance = 1100
    /// Distance mini avant de recentrer la caméra pendant le suivi live.
    private static let vehicleFollowMoveThresholdMeters: CLLocationDistance = 14
    /// Fraction écran du detent `.medium` du panneau arrêts.
    private static let vehicleSheetMediumScreenFraction: CGFloat = 0.52

    private var suppressionTripId: String? {
        if let raw = liveSelectedVehicle?.tripId {
            let value = GTFSAppSource.isEnabled(networkId: route.networkId) ? raw : raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { return value }
        }
        return currentTripId
    }

    private var effectiveSuppressedStopIds: Set<String> {
        if GTFSAppSource.isEnabled(networkId: route.networkId) { return mapSuppressedStopIds }
        return mapSuppressedStopIds.isEmpty ? suppressedStopIds : mapSuppressedStopIds
    }

    /// Arrêts sautés (croix) : **uniquement** le bus sélectionné.
    /// Sans bus, pas de croix RT — `openInteractiveMap` ne seed `initialRealtime`
    /// que si `autoSelectVehicle`. Les suppressions manuelles / Oise restent
    /// via `effectiveSuppressedStopIds` / `mapDisruptionSkippedStops`.
    private var tripSkippedStopIds: Set<String> {
        guard !GTFSAppSource.isEnabled(networkId: route.networkId), selectedVehicle != nil, let realtime = selectedVehicleRealtime else {
            return []
        }
        var ids = Set<String>()
        for stop in selectedVehicleStops {
            guard let stopId = stop.stopId, !stopId.isEmpty else { continue }
            if realtime.isStopSkipped(stopId: stopId, stopSequence: stop.sequence) {
                ids.insert(stopId)
            }
        }
        return ids
    }

    private var mapNotServedStopOccurrences: Set<PublishedGTFSMapSuppression.Occurrence> {
        guard GTFSAppSource.isEnabled(networkId: route.networkId) else { return [] }
        var result = mapSuppressedStopOccurrences
        if selectedVehicle != nil, let realtime = selectedVehicleRealtime {
            for stop in selectedVehicleStops {
                guard let stopId = stop.stopId else { continue }
                if realtime.tripCanceled || realtime.skippedByStopSequence[stop.sequence] == true {
                    result.insert(.init(stopId: stopId, sequence: stop.sequence))
                }
            }
        }
        return result
    }

    /// Arrêts marqués « non desservi » sur la carte : suppressions manuelles,
    /// perturbations réseau, et arrêts sautés par la course affichée.
    private var mapNotServedStopIds: Set<String> {
        effectiveSuppressedStopIds.union(tripSkippedStopIds)
    }

    init(
        route: BusRoute,
        stopTimes: [StopTimeEntry],
        directionName: String,
        currentTripId: String?,
        selectedDate: Date = Date(),
        suppressedStopIds: Set<String> = [],
        initialDisruptionSkippedStops: OiseMobDisruptionSkippedStops = .empty,
        autoSelectVehicle: Bool = false,
        initialVehicle: ActiveVehiclePosition? = nil,
        initialVehicles: [ActiveVehiclePosition] = [],
        initialRealtime: TripRealtimeSnapshot? = nil
    ) {
        self.route = route
        self.stopTimes = stopTimes
        self.directionName = directionName
        self.currentTripId = currentTripId
        self.selectedDate = selectedDate
        self.suppressedStopIds = suppressedStopIds
        self.initialDisruptionSkippedStops = initialDisruptionSkippedStops
        self.autoSelectVehicle = autoSelectVehicle
        self.initialVehicle = initialVehicle
        self.initialVehicles = initialVehicles
        self.initialRealtime = initialRealtime

        let shouldFocusVehicle = autoSelectVehicle && initialVehicle?.coordinate != nil
        _centerOnCoordinate = State(initialValue: shouldFocusVehicle ? initialVehicle?.coordinate : nil)
        _mapCenterSpanMeters = State(initialValue: shouldFocusVehicle ? Self.vehicleFocusSpanMeters : 1100)
        _mapFocusGeneration = State(initialValue: shouldFocusVehicle ? 1 : 0)
        // Seed immédiat des bus déjà connus (timeline).
        // Ne pas forcer `citywayPreferred` : Amétis / GTFS-RT seraient bloqués.
        var seeded = initialVehicles
        if seeded.isEmpty, let initialVehicle { seeded = [initialVehicle] }
        _vehicles = State(initialValue: seeded)
        // Approx (ex. ILE) → `false` pour ne pas poller une API GPS inexistante
        // qui renverrait [] et effacerait les icônes au 1er refresh.
        if seeded.contains(where: { !$0.isApproximate }) {
            _networkHasVehicleApi = State(initialValue: true)
        } else if !seeded.isEmpty, seeded.allSatisfy(\.isApproximate) {
            _networkHasVehicleApi = State(initialValue: false)
        }
        // Warnings immédiats (déjà connus depuis la timeline) — pas d’attente réseau.
        _mapSuppressedStopIds = State(initialValue: GTFSAppSource.isEnabled(networkId: route.networkId) ? [] : suppressedStopIds)
        _mapDisruptionSkippedStops = State(initialValue: initialDisruptionSkippedStops)

        if #available(iOS 26, *) {
            // iOS 26 : comportement d’origine — seed immédiat.
            let seededStops = Self.mapStops(from: stopTimes)
            _tripStopsForCity = State(initialValue: seededStops)
            _allStops = State(initialValue: seededStops)
            if seededStops.count >= 2 {
                _shapes = State(initialValue: [seededStops.map(\.coordinate)])
            } else {
                _shapes = State(initialValue: [])
            }
            _isMapSurfaceReady = State(initialValue: true)
        } else {
            // iOS 18 : init léger — seed différé (évite freeze).
            _tripStopsForCity = State(initialValue: [])
            _allStops = State(initialValue: [])
            _shapes = State(initialValue: [])
            _isMapSurfaceReady = State(initialValue: false)
        }
    }

    private static func mapStops(from stopTimes: [StopTimeEntry]) -> [MapStopItem] {
        stopTimes.compactMap { st in
            guard let lat = st.stops?.stopLat, let lon = st.stops?.stopLon else { return nil }
            return MapStopItem(
                stopId: st.stopId ?? "",
                stopName: st.stops?.stopName ?? st.stopId ?? "",
                city: st.stops?.city,
                stopLat: lat,
                stopLon: lon,
                stopSequence: st.stopSequence ?? 0,
                cityIsExplicit: st.stops?.stopDescIsCity == false
            )
        }
    }

    private var bootstrapCoordinates: [CLLocationCoordinate2D] {
        let raw: [CLLocationCoordinate2D]
        if !mapDisplayStops.isEmpty {
            raw = mapDisplayStops.map(\.coordinate)
        } else if !mapDisplayShapes.isEmpty {
            raw = mapDisplayShapes.flatMap { $0 }
        } else {
            raw = stopTimes.compactMap { entry in
                guard let lat = entry.stops?.stopLat, let lon = entry.stops?.stopLon else { return nil }
                return CLLocationCoordinate2D(latitude: lat, longitude: lon)
            }
        }
        return MapCameraFit.compactCoordinates(raw)
    }

    private var mapDisplayStops: [MapStopItem] {
        if selectedVehicle != nil, !selectedTripStops.isEmpty { return selectedTripStops }
        return allStops
    }

    private var mapDisplayShapes: [[CLLocationCoordinate2D]] {
        if selectedVehicle != nil, !selectedTripShapes.isEmpty { return selectedTripShapes }
        return shapes
    }

    /// Positions (dans `mapDisplayStops`) des extrémités mises en avant : gros
    /// point + badge terminus. Repérées par rang et non par `stop_id`, car le
    /// départ et l’arrivée partagent le même `stop_id` sur une boucle et sont
    /// tous les deux vides sur une liste d’arrêts Cityway sans `stop_id`.
    private var mapTerminusStopIndices: Set<Int> {
        let stops = mapDisplayStops
        guard let first = stops.first, let last = stops.last else { return [] }
        let lastIndex = stops.count - 1

        if selectedVehicle != nil, !selectedTripStops.isEmpty {
            // Boucle : départ et arrivée au même arrêt → un seul badge.
            if stops.count > 1, Self.isSamePhysicalStop(first, last) { return [0] }
            // Destination de la course : toujours un badge.
            var indices: Set<Int> = [lastIndex]
            // Départ : seulement si la liste commence vraiment au début de la
            // course. La `StopTimeList` Cityway ne garde que les arrêts
            // restants — son 1er élément est souvent le prochain arrêt.
            if selectedTripStopsAreFullTrip || isTripDepartureStop(first) {
                indices.insert(0)
            }
            return indices
        }

        // Ligne entière : un badge par terminus. `allStops` fusionne les deux
        // sens, donc un terminus peut tomber au milieu de la liste (et le
        // dernier arrêt être le quai retour du départ).
        var indices = Set<Int>()
        var claimed = Set<String>()
        // Un seul badge par terminus : les deux quais portent le même nom.
        func claim(_ index: Int) {
            let name = CitywaySDHTimelineAnchor.normalizeStopName(stops[index].stopName)
            guard claimed.insert(name.isEmpty ? "#\(index)" : name).inserted else { return }
            indices.insert(index)
        }
        // Le `stop_id` du trip le plus long prime ; le nom rattrape le quai d’en face.
        for (index, stop) in stops.enumerated()
        where !stop.stopId.isEmpty && terminusIds.contains(stop.stopId) {
            claim(index)
        }
        for (index, stop) in stops.enumerated() {
            let name = CitywaySDHTimelineAnchor.normalizeStopName(stop.stopName)
            if !name.isEmpty, terminusNames.contains(name) { claim(index) }
        }
        // Les deux bouts du tracé sont le départ et l’arrivée de la ligne
        // affichée : ils gardent un badge même quand le RPC terminus les rate.
        // Une boucle n’a qu’un terminus — ne pas forcer l’autre bout.
        if !isLoopRoute, indices.count < 2 {
            claim(0)
            claim(lastIndex)
        }
        return indices
    }

    /// `stop_id` des extrémités affichées — pour charger leurs correspondances.
    private var mapDisplayTerminusIds: Set<String> {
        let indices = mapTerminusStopIndices
        guard !indices.isEmpty else { return [] }
        let stops = mapDisplayStops
        return Set(indices.compactMap { index in
            let stopId = stops[index].stopId
            return stopId.isEmpty ? nil : stopId
        })
    }

    /// Terminus de ligne : `stop_id` du trip le plus long, ou même nom d’arrêt
    /// (l’autre sens part du quai d’en face, avec son propre `stop_id`).
    private func isLineTerminusStop(_ stop: MapStopItem) -> Bool {
        let sid = stop.stopId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sid.isEmpty, terminusIds.contains(sid) { return true }
        let name = CitywaySDHTimelineAnchor.normalizeStopName(stop.stopName)
        return !name.isEmpty && terminusNames.contains(name)
    }

    /// Départ crédible d’une course : terminus de ligne ou 1er arrêt du parcours.
    private func isTripDepartureStop(_ stop: MapStopItem) -> Bool {
        if isLineTerminusStop(stop) { return true }
        let sid = stop.stopId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sid.isEmpty, sid == allStops.first?.stopId { return true }
        guard let depName = allStops.first?.stopName else { return false }
        let a = CitywaySDHTimelineAnchor.normalizeStopName(stop.stopName)
        let b = CitywaySDHTimelineAnchor.normalizeStopName(depName)
        return !a.isEmpty && a == b
    }

    /// Seed carte OK seulement si la liste commence au départ (terminus),
    /// pas au « prochain arrêt » d’une StopTimeList tronquée.
    private func isCompleteTripSeedForMap(_ stops: [MapStopItem]) -> Bool {
        guard let first = stops.first else { return false }
        return isTripDepartureStop(first)
    }

    /// Même arrêt physique. Le `stop_id` seul ne suffit pas : vide des deux
    /// côtés il faisait passer n’importe quelle course pour une boucle, et deux
    /// quais opposés d’un même terminus ont des `stop_id` différents.
    private static func isSamePhysicalStop(_ a: MapStopItem, _ b: MapStopItem) -> Bool {
        let idA = a.stopId.trimmingCharacters(in: .whitespacesAndNewlines)
        let idB = b.stopId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !idA.isEmpty, idA == idB { return true }
        let nameA = CitywaySDHTimelineAnchor.normalizeStopName(a.stopName)
        let nameB = CitywaySDHTimelineAnchor.normalizeStopName(b.stopName)
        guard !nameA.isEmpty, nameA == nameB else { return false }
        return CLLocation(latitude: a.stopLat, longitude: a.stopLon)
            .distance(from: CLLocation(latitude: b.stopLat, longitude: b.stopLon)) <= 150
    }

    private var liveSelectedVehicle: ActiveVehiclePosition? {
        guard let selection = selectedVehicle else { return nil }
        return vehicles.first { $0.id == selection.id } ?? selection.vehicle
    }

    /// Décale la caméra uniquement quand la sheet « Voir les arrêts » est ouverte.
    private var vehicleMapCameraLayout: (bottomInset: CGFloat, focusPointY: CGFloat?) {
        guard vehicleStopsSheet != nil else { return (0, nil) }
        let h = mapViewportSize.height
        guard h > 100 else { return (0, nil) }

        let sheetH = h * Self.vehicleSheetMediumScreenFraction
        let bottomInset = sheetH + 20
        let focusY = h - sheetH - 56
        return (bottomInset, focusY)
    }

    /// Position du bus sélectionné sur le tracé — cache tenu par
    /// `refreshSelectedVehicleProgress()`.
    private var selectedVehicleShapeFix: TripShapeFix? { cachedSelectedShapeFix }

    /// Clés = `MapStopItem.id` (`stopId-sequence`) : sur une boucle le même
    /// `stopId` apparaît deux fois, et seul le passage déjà desservi doit noircir.
    private var mapPassedStopIds: Set<String> { cachedMapPassedStopIds }

    /// Signature légère : quand elle change, on recalcule fix + pastilles.
    private var selectedVehicleProgressTick: String {
        guard let vehicle = liveSelectedVehicle else { return "" }
        let lat = vehicle.latitude.map { String(format: "%.5f", $0) } ?? ""
        let lon = vehicle.longitude.map { String(format: "%.5f", $0) } ?? ""
        let trip = citywayResolvedTripByVehicleId[vehicle.id]
            ?? vehicle.tripId
            ?? ""
        return "\(vehicle.id)|\(trip)|\(lat)|\(lon)|\(selectedVehicleStops.count)|\(selectedTripShapeMatcher != nil)|\(selectedTripShapes.count)|\(shapes.count)|\(selectedVehicleRealtime?.tripDelayMinutes ?? 0)"
    }

    private var mapPresentation: some View {
        ZStack(alignment: .bottom) {
            if isMapSurfaceReady {
                BusRouteMapView(
                    stops: mapDisplayStops,
                    terminusStopIndices: mapTerminusStopIndices,
                    shapes: mapDisplayShapes,
                    bootstrapCoordinates: bootstrapCoordinates,
                    vehicles: vehicles,
                    vehicleTypesMap: vehicleTypesMap,
                    routeColor: route.badgeColor,
                    routeType: route.iconRouteType,
                    selectedStopId: selectedStop?.id,
                    selectedVehicleId: selectedVehicle?.id,
                    passedStopIds: mapPassedStopIds,
                    suppressedStopIds: mapNotServedStopIds,
                    suppressedStopOccurrences: mapNotServedStopOccurrences,
                    disruptionSkippedStops: mapDisruptionSkippedStops,
                    connectionsByStopId: mapConnectionsByStopId,
                    centerOnCoordinate: centerOnCoordinate,
                    centerRegionSpanMeters: mapCenterSpanMeters,
                    mapFocusGeneration: mapFocusGeneration,
                    mapFocusPreserveSpan: mapFocusPreserveSpan,
                    mapCenterBottomInset: vehicleMapCameraLayout.bottomInset,
                    mapFocusPointY: vehicleMapCameraLayout.focusPointY,
                    zoomToken: zoomToken,
                    zoomIn: zoomIn
                ) { stop in
                    withAnimation(.spring(response: 0.3)) {
                        nearbyStops = []
                        selectedStop = stop
                        selectedStopCity = cityFor(stop)
                        selectedStopConnections = mapConnectionsByStopId[stop.stopId] ?? []
                        selectedVehicle = nil
                        vehicleStopsSheet = nil
                        clearSelectedTripMapOverlay()
                    }
                    Task { await loadSelectedStopDetails(stop) }
                } onSelectVehicle: { vehicle in
                    // Pas de focus caméra au tap : le bus est déjà sous le doigt.
                    // (Le recentrage reste pour autoSelect timeline / sheet « Voir les arrêts ».)
                    withAnimation(.spring(response: 0.3)) {
                        selectedStop = nil
                        selectedStopCity = nil
                        selectedStopConnections = []
                        nearbyStops = []
                        vehicleStopsSheet = nil
                        selectedVehicle = SelectedRouteVehicle(vehicle)
                        selectedPanelCourseKey = nil
                        primeSelectedTripMapOverlay(for: vehicle)
                    }
                    Task { await loadSelectedVehicleDetails(vehicle) }
                }
                .ignoresSafeArea()
            } else {
                Color(.systemGroupedBackground).ignoresSafeArea()
            }

            VStack(spacing: 10) {
                HStack {
                    Spacer()
                    VStack(spacing: 10) {
                        mapZoomControls
                        mapUserLocationButton
                    }
                }

                if selectedStop == nil, !nearbyStops.isEmpty {
                    nearbyStopsCard
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
        .background {
            GeometryReader { geo in
                Color.clear
                    .onAppear { mapViewportSize = geo.size }
                    .onChange(of: geo.size) { mapViewportSize = $0 }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                let longName = route.routeLongName?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let showLongName = !(longName?.isEmpty ?? true)
                    && longName?.caseInsensitiveCompare(route.displayName) != .orderedSame

                VStack(alignment: .center, spacing: 4) {
                    BusLineTag(route: route, size: 13)
                    if showLongName, let longName {
                        Text(longName)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(colorScheme == .dark ? .white : .black)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: 220)
                            .offset(y: 1)
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let stop = selectedStop {
                stopSelectionFooter(stop)
            } else if let selection = selectedVehicle {
                let liveVehicle = vehicles.first { $0.id == selection.id } ?? selection.vehicle
                vehicleSelectionFooter(liveVehicle)
            }
        }
        .navigationDestination(isPresented: $showStopSchedule) {
            Group {
                if let stop = selectedStop {
                    StopScheduleView(
                        stopId: stop.stopId,
                        stopName: stop.stopName,
                        city: cityFor(stop),
                        networkId: route.networkId,
                        stopLat: stop.stopLat,
                        stopLon: stop.stopLon
                    )
                }
            }
        }
        .sheet(item: $vehicleStopsSheet) { selection in
            let snapVehicle = selection.vehicle
            let liveVehicle = vehicles.first { $0.id == snapVehicle.id } ?? snapVehicle
            VehicleInfoPanel(
                vehicle: liveVehicle,
                stops: selectedVehicleStops,
                details: selectedVehicleDetails,
                realtime: selectedVehicleRealtime,
                isLoading: vehiclePanelLoading,
                routeColor: route.badgeColor,
                routeShortName: route.displayName,
                routeLongName: route.routeLongName,
                routeType: route.iconRouteType,
                vehicleTypesMap: vehicleTypesMap,
                citywayStopTimes: citywayStopTimes(for: liveVehicle),
                shapeFix: selectedVehicleShapeFix,
                shapeProgressTripId: citywayResolvedTripByVehicleId[liveVehicle.id]
                    ?? liveVehicle.tripId
            )
        }
    }

    var body: some View {
        mapPresentation
        .task {
            // Chrono dès le seed timeline (avant le 1er paint badge).
            if !vehicles.isEmpty {
                VehicleLastMovedStore.observe(vehicles: vehicles)
            }
            // Cityway avant tout poll GTFS-RT (sinon saut de position à l’ouverture).
            await bootstrapCitywayVehicleTracking()
            if #available(iOS 26, *) {
                await loadData()
                startVehicleRefreshLoop()
                return
            }
            // iOS 18 : seed puis montage différé de MKMapView.
            let seededStops = Self.mapStops(from: stopTimes)
            tripStopsForCity = seededStops
            allStops = seededStops
            if seededStops.count >= 2 {
                shapes = [seededStops.map(\.coordinate)]
            }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled else { return }
            isMapSurfaceReady = true
            await loadData()
            startVehicleRefreshLoop()
        }
        .onReceive(NotificationCenter.default.publisher(for: .gtfsPublishedDataDidChange)) { event in
            handlePublishedDataChange(event)
        }
        .task(id: suppressionRefreshKey) {
            // Refresh immédiat (seed timeline déjà affiché) — plus de délai artificiel.
            await refreshMapSuppressions()
        }
        .task(id: terminusConnectionFetchKey) {
            await loadTerminusConnections()
        }
        .onChange(of: suppressedStopIds) { value in
            if !GTFSAppSource.isEnabled(networkId: route.networkId) { mapSuppressedStopIds = value }
        }
        .onDisappear {
            stopVehicleRefreshLoop()
            stopCitywayVehicleTracking(clearLive: false)
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                // Relancer sans passer par GTFS-RT si Cityway est la source.
                stopVehicleRefreshLoop()
                stopCitywayVehicleTracking(clearLive: false)
                Task {
                    await bootstrapCitywayVehicleTracking()
                    startVehicleRefreshLoop()
                }
            }
        }
        .onChange(of: currentTripId) { _ in
            autoSelectedTripId = nil
        }
        .onAppear {
            if autoSelectVehicle {
                mapCenterSpanMeters = Self.vehicleFocusSpanMeters
                applyAutoSelectVehicleIfNeeded()
            }
        }
        .onChange(of: vehicles.map(\.id)) { _ in
            applyAutoSelectVehicleIfNeeded()
        }
        .onChange(of: selectedVehicleProgressTick) { _ in
            refreshSelectedVehicleProgress()
        }
        // Plus de `focusMapOnSelectedVehicle` à l’ouverture de la sheet : l’inset
        // bas (`vehicleMapCameraLayout`) suffit, et le re-zoom MapKit au même
        // tick que la présentation bloquait « Voir le trajet ».
        .onChange(of: locationService.location) { location in
            guard pendingUserLocationCenter, let location else { return }
            pendingUserLocationCenter = false
            centerMapOnUserLocation(location)
        }
        .onChange(of: locationService.authorizationStatus) { status in
            guard pendingUserLocationCenter else { return }
            if status == .authorizedWhenInUse || status == .authorizedAlways {
                locationService.requestSingleLocation()
                locationService.startUpdating()
            } else if status == .denied || status == .restricted {
                pendingUserLocationCenter = false
                locationHelpAlert = .denied
            }
        }
        .alert(
            locationHelpAlert?.title ?? "Localisation",
            isPresented: Binding(
                get: { locationHelpAlert != nil },
                set: { if !$0 { locationHelpAlert = nil } }
            ),
            presenting: locationHelpAlert
        ) { _ in
            Button("Ouvrir Réglages") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    openURL(url)
                }
            }
            Button("Annuler", role: .cancel) {}
        } message: { alert in
            Text(alert.message)
        }
        .trackNativeScreen(NativeAppScreen.routeMap(networkId: route.networkId, lineId: route.routeId))
    }

    private var mapUserLocationButton: some View {
        Button {
            focusOnUserLocation()
        } label: {
            Image(systemName: "location.fill")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 44, height: 44)
                .background(.regularMaterial, in: Circle())
                .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Me localiser")
    }

    private var mapZoomControls: some View {
        VStack(spacing: 0) {
            Button {
                zoomIn = true
                zoomToken += 1
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 36)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Zoom avant")

            Rectangle()
                .fill(Color(.separator))
                .frame(width: 26, height: 0.5)

            Button {
                zoomIn = false
                zoomToken += 1
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 36)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Zoom arrière")
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
    }

    private var nearbyStopsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Arrêts à proximité")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            ForEach(nearbyStops.prefix(5)) { nearby in
                Button {
                    let stop = nearby.stop
                    withAnimation(.spring(response: 0.3)) {
                        selectedStop = stop
                        selectedStopCity = cityFor(stop)
                        selectedStopConnections = mapConnectionsByStopId[stop.stopId] ?? []
                        nearbyStops = []
                    }
                    Task { await loadSelectedStopDetails(stop) }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "mappin.and.ellipse")
                            .foregroundStyle(route.badgeColor)
                        Text(nearby.stop.stopName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(formatDistance(nearby.distance))
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(route.badgeColor.opacity(0.65), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
    }

    private var terminusConnectionFetchKey: String {
        let ids = mapDisplayTerminusIds.sorted().joined(separator: ",")
        return "\(route.networkId)|\(route.routeId)|\(ids)"
    }

    private func loadTerminusConnections() async {
        let stopIds = Array(mapDisplayTerminusIds).filter { !$0.isEmpty }
        guard !stopIds.isEmpty else { return }
        let fetched = await fetchConnectionsForStops(stopIds)
        guard !Task.isCancelled else { return }
        mergeMapConnections(fetched)
    }

    private func mergeMapConnections(_ partial: [String: [StopConnectionLine]]) {
        guard !partial.isEmpty else { return }
        mapConnectionsByStopId.merge(partial) { _, new in new }
        if let selected = selectedStop,
           let connections = partial[selected.stopId] {
            selectedStopConnections = connections
        }
    }

    private func fetchConnectionsForStops(_ stopIds: [String]) async -> [String: [StopConnectionLine]] {
        var result: [String: [StopConnectionLine]] = [:]
        for stopId in stopIds {
            result[stopId] = await fetchStopConnections(for: stopId)
        }
        return result
    }

    /// Boucle uniquement si le premier et le dernier arrêt du trip ont le même `stopId`.
    private func applyTerminusMetadata(from orderedStops: [MapStopItem]) {
        guard let first = orderedStops.first else {
            terminusIds = []
            terminusNames = []
            isLoopRoute = false
            return
        }
        let last = orderedStops.last

        if orderedStops.count > 1, last?.stopId == first.stopId {
            isLoopRoute = true
            terminusIds = [first.stopId]
            terminusNames = Self.normalizedStopNames([first])
            return
        }

        isLoopRoute = false
        if let last {
            terminusIds = [first.stopId, last.stopId]
            terminusNames = Self.normalizedStopNames([first, last])
        } else {
            terminusIds = [first.stopId]
            terminusNames = Self.normalizedStopNames([first])
        }
    }

    private static func normalizedStopNames(_ stops: [MapStopItem]) -> Set<String> {
        Set(
            stops
                .map { CitywaySDHTimelineAnchor.normalizeStopName($0.stopName) }
                .filter { !$0.isEmpty }
        )
    }

    private var suppressionRefreshKey: String {
        let trip = suppressionTripId ?? ""
        let day = DateFormatter.shortDate.string(from: selectedDate)
        // Inclure l'horaire du bus tapé : plages « 20h–6h » du texte API.
        let vehicleSched = selectedVehicleStops.map { "\($0.sequence):\($0.scheduledTime)" }.joined(separator: "|")
        return "\(route.networkId)|\(trip)|\(day)|\(stopTimes.count)|\(vehicleSched)"
    }

    private func refreshMapSuppressions() async {
        suppressionLoadGeneration &+= 1
        let generation = suppressionLoadGeneration
        let refreshKey = suppressionRefreshKey
        guard let tripId = suppressionTripId else {
            mapSuppressedStopIds = []
            mapSuppressedStopOccurrences = []
            return
        }
        do {
            if try await GTFSAppSource.resolve(networkId: route.networkId) {
                // A live trip may belong to yesterday (25h+), while the selected
                // calendar date belongs to today's timetable.
                let liveStops: [StopTimeEntry]? = liveSelectedVehicle == nil ? nil : selectedVehicleStops.map {
                    StopTimeEntry(stopId: $0.stopId, arrivalTime: nil, departureTime: $0.scheduledTime,
                                  stopSequence: $0.sequence, stops: nil)
                }
                mapSuppressedStopIds = []
                mapSuppressedStopOccurrences = []
                let suppression = try await PublishedGTFSMapSuppression.load(networkId: route.networkId,
                    tripId: tripId, selectedDate: selectedDate, liveStops: liveStops)
                let disruption = await loadMapDisruptionSkippedStops(tripId: tripId)
                guard generation == suppressionLoadGeneration, refreshKey == suppressionRefreshKey, !Task.isCancelled else { return }
                mapSuppressedStopIds = suppression.stopIds
                mapSuppressedStopOccurrences = suppression.occurrences
                mapDisruptionSkippedStops = disruption
                return
            }
        } catch { return }
        async let manualTask = ManualStopSuppressionLookup.load(
            networkId: route.networkId,
            date: selectedDate
        )
        async let disruptionTask = loadMapDisruptionSkippedStops(tripId: tripId)
        let (loaded, disruption) = await (manualTask, disruptionTask)
        guard generation == suppressionLoadGeneration, refreshKey == suppressionRefreshKey, !Task.isCancelled else { return }
        mapSuppressedStopOccurrences = []
        let manualIds = ManualStopSuppressionLookup.stopIds(for: tripId, in: loaded.lookup)
        if !manualIds.isEmpty || mapSuppressedStopIds.isEmpty {
            mapSuppressedStopIds = manualIds.isEmpty ? suppressedStopIds : manualIds
        }
        // Ne pas effacer le seed timeline si le refresh réseau renvoie vide (échec / hors Oise).
        if !disruption.isEmpty || mapDisruptionSkippedStops.isEmpty {
            mapDisruptionSkippedStops = disruption
        }
    }

    /// Perturbations Oise Mobilité pour la course affichée (aligné bus-connect `map.js`).
    private func loadMapDisruptionSkippedStops(tripId: String) async -> OiseMobDisruptionSkippedStops {
        guard !stopTimes.isEmpty else { return .empty }

        struct TripMeta: Decodable {
            let directionId: Int?
            let tripHeadsign: String?
            enum CodingKeys: String, CodingKey {
                case directionId = "direction_id"
                case tripHeadsign = "trip_headsign"
            }
        }
        let metaRows: [TripMeta]
        do {
            if try await GTFSAppSource.resolve(networkId: route.networkId) {
                let trip = try await GTFSAppDataService.shared.lookupTrip(networkId: route.networkId, tripId: tripId)
                metaRows = trip.map { [TripMeta(directionId: $0.directionId, tripHeadsign: $0.tripHeadsign)] } ?? []
            } else {
                metaRows = (try? await SupabaseService.shared.fetch(
            from: "trips",
            query: ["network_id": "eq.\(route.networkId)", "trip_id": "eq.\(tripId)"],
            select: "direction_id,trip_headsign",
            limit: 1
                )) ?? []
            }
        } catch { return .empty }
        let meta = metaRows.first
        let directionId = meta?.directionId ?? 0

        let lineNumber = route.routeShortName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? route.routeShortName! : route.routeId
        let (_, citywayId) = await OiseMobDisruptionService.shared.disruptionsForLine(
            networkId: route.networkId,
            routeShortName: lineNumber,
            routeId: route.routeId,
            activeOnlyAt: nil
        )
        guard let citywayId else { return .empty }

        let allDisruptions: [OiseMobDisruption]
        do {
            let all = try await OiseMobDisruptionService.shared.fetchDisruptions()
            allDisruptions = all.filter { disruption in
                disruption.affectedLines.contains { $0.networkId == citywayId }
            }
        } catch {
            return .empty
        }

        let referenceDate: Date = {
            if let firstVehicleStop = selectedVehicleStops.first,
               !firstVehicleStop.scheduledTime.isEmpty {
                let probe = StopTimeEntry(
                    stopId: firstVehicleStop.stopId,
                    arrivalTime: firstVehicleStop.scheduledTime,
                    departureTime: firstVehicleStop.scheduledTime,
                    stopSequence: firstVehicleStop.sequence,
                    stops: nil
                )
                if let date = probe.departureDate(referenceDate: selectedDate) {
                    return date
                }
            }
            return stopTimes.first?.departureDate(referenceDate: selectedDate) ?? selectedDate
        }()
        return OiseMobDisruptionSkippedStops.compute(
            disruptions: allDisruptions,
            citywayNetworkId: citywayId,
            routeShortName: lineNumber,
            routeId: route.routeId,
            directionId: directionId,
            tripHeadsign: meta?.tripHeadsign,
            stopTimes: stopTimes,
            referenceDate: referenceDate
        )
    }

    private func handlePublishedDataChange(_ event: Notification) {
        guard (event.object as? String) == nil || event.object as? String == route.networkId else { return }
        mapLoadGeneration &+= 1
        suppressionLoadGeneration &+= 1
        mapSuppressedStopIds = []
        mapSuppressedStopOccurrences = []
        loaded = false
        shapes = []
        allStops = []
        tripStopsForCity = []
        selectedPanelLoadGeneration &+= 1
        selectedVehicleStops = []
        selectedVehicleRealtime = nil
        Task {
            await loadData()
            await refreshMapSuppressions()
        }
    }

    private func loadData() async {
        guard !loaded else { return }
        mapLoadGeneration &+= 1
        let generation = mapLoadGeneration
        loaded = true
        let usesPublished: Bool
        do { usesPublished = try await GTFSAppSource.resolve(networkId: route.networkId) }
        catch { if generation == mapLoadGeneration { loaded = false }; return }
        guard !Task.isCancelled, generation == mapLoadGeneration else { return }

        // Chemin rapide : terminus + villes (léger). La carte utilise déjà stopTimes (init).
        // Shapes en parallèle dès le début (souvent déjà en cache via prefetch Timetable).
        if usesPublished {
            let current = if let currentTripId {
                (try? await GTFSAppDataService.shared.tripStopTimes(networkId: route.networkId, tripId: currentTripId)) ?? []
            } else { [StopTimeEntry]() }
            guard !Task.isCancelled, generation == mapLoadGeneration else { return }
            tripStopsForCity = Self.mapStops(from: current)
        } else {
            tripStopsForCity = Self.mapStops(from: stopTimes)
        }
        let networkId = route.networkId
        let routeId = route.routeId
        let routeShortName = route.routeShortName

        async let longestTask = SupabaseService.shared.fetchRouteAllStops(
            networkId: networkId,
            routeId: routeId,
            preferAll: false
        )
        async let allStopsTask = SupabaseService.shared.fetchRouteAllStops(
            networkId: networkId,
            routeId: routeId,
            preferAll: true
        )
        // ILE : shapes GTFS absents → Mapbox (comme avant). Autres réseaux : RPC uniquement.
        async let shapesTask = SupabaseService.shared.fetchRouteShapes(
            networkId: networkId,
            routeId: routeId,
            routeShortName: routeShortName,
            allowMapboxGeneration: RouteShapeGenerator.usesGeneratedShapes(networkId: networkId)
        )

        let (fetchedLongest, fetchedAll, fetchedShapes) = await (
            (try? longestTask) ?? [],
            (try? allStopsTask) ?? [],
            (try? shapesTask) ?? []
        )

        guard !Task.isCancelled, generation == mapLoadGeneration else { return }
        if !fetchedLongest.isEmpty {
            applyTerminusMetadata(from: fetchedLongest)
            if tripStopsForCity.isEmpty {
                tripStopsForCity = fetchedLongest
            }
        } else if !isLoopRoute {
            applyTerminusMetadata(from: allStops)
        }

        if fetchedAll.isEmpty {
            if allStops.isEmpty {
                allStops = tripStopsForCity
            }
        } else {
            var seen = Set<String>()
            allStops = fetchedAll.filter { seen.insert($0.stopId).inserted }
        }

        if !fetchedShapes.isEmpty {
            shapes = fetchedShapes
        } else if shapes.isEmpty, allStops.count >= 2 {
            shapes = [allStops.map(\.coordinate)]
        }
    }

    private func startVehicleRefreshLoop() {
        guard vehicleRefreshTask == nil else { return }
        vehicleRefreshTask = Task {
            while !Task.isCancelled {
                await refreshVehicles()
                try? await Task.sleep(nanoseconds: 15_000_000_000)
            }
        }
    }

    private func stopVehicleRefreshLoop() {
        vehicleRefreshTask?.cancel()
        vehicleRefreshTask = nil
    }

    /// Resolve + souscription SDH. À appeler avant le poll GTFS-RT.
    private func bootstrapCitywayVehicleTracking() async {
        do { if try await GTFSAppSource.resolve(networkId: route.networkId) { return } }
        catch { return }
        if citywayVehicleTask != nil { return }
        // Seed cache partagé (timeline) — aussi dans `citywayLiveVehicles`
        // pour ne pas réécrire le cache à 1 bus au 1er upsert Server R.
        let snap = await CitywaySDHPositionCache.shared.snapshot(
            networkId: route.networkId, routeId: route.routeId
        )
        // Ne garder que les bus de CETTE ligne (évite B/Zola seedé sur C1 via cache réseau).
        let filtered = snap.filter { v in
            guard let rid = v.routeId, !rid.isEmpty else { return false }
            guard rid == route.routeId else { return false }
            // Ne pas réhydrater un fantôme déjà trop vieux (cache SDH).
            return !VehicleLastMovedStore.shouldDropFromMap(v)
        }
        if !filtered.isEmpty {
            if vehicles.isEmpty { vehicles = filtered }
            if citywayLiveVehicles.isEmpty {
                citywayLiveVehicles = Dictionary(
                    filtered.map { ($0.id, $0) },
                    uniquingKeysWith: { _, new in new }
                )
            }
            networkHasVehicleApi = true
            citywayPreferred = true
            // Reprend le chrono timeline (ou RecordedAtTime déjà vieux) avant le 1er badge.
            VehicleLastMovedStore.observe(vehicles: filtered)
        }
        startCitywayVehicleTracking()
        // Attendre brièvement le resolve pour poser `citywayPreferred` avant le 1er poll.
        for _ in 0..<20 {
            if citywayPreferred || citywayResolvedLineId != nil { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private func startCitywayVehicleTracking() {
        guard citywayVehicleTask == nil else { return }
        citywayVehicleTask = Task {
            let shortName = route.routeShortName ?? route.routeId
            guard let resolved = await CitywaySDHLineResolver.resolve(
                networkId: route.networkId,
                routeShortName: shortName,
                routeId: route.routeId
            ) else {
                // Pas Cityway (Amétis…) → laisser le poll GTFS-RT.
                await MainActor.run {
                    if citywayVehicleService == nil {
                        citywayVehicleTask = nil
                        citywayPreferred = false
                    }
                }
                return
            }

            await CitywaySDHPositionCache.shared.markPreferred(
                networkId: route.networkId, routeId: route.routeId
            )
            await MainActor.run {
                citywayResolvedLineId = resolved.lineId
                citywayResolvedBaseURL = resolved.baseURL
                citywayPreferred = true
                networkHasVehicleApi = true
                // Marqueur « tracking actif » (le WebSocket vit dans le broker).
                citywayVehicleService = CitywaySDHVehicleService(baseURL: resolved.baseURL)
            }
            // Warmup en parallèle — ne bloque plus le 1er push SignalR.
            Task {
                await CitywaySDHTripIdResolver.shared.warmup(
                    lineId: resolved.lineId,
                    baseURL: resolved.baseURL
                )
            }

            // Hub partagé avec la timeline : évite d’attendre un 2ᵉ cycle ~15 s.
            let stream = await CitywaySDHLineBroker.shared.subscribe(
                lineId: resolved.lineId,
                baseURL: resolved.baseURL,
                directions: [1, 2]
            )
            for await event in stream {
                guard !Task.isCancelled else { break }
                await handleCitywayVehicleEvent(event)
            }
        }
    }

    private func stopCitywayVehicleTracking(clearLive: Bool = true) {
        citywayFleetReconcileTask?.cancel()
        citywayFleetReconcileTask = nil
        citywayVehicleTask?.cancel()
        citywayVehicleTask = nil
        citywayVehicleService = nil
        if clearLive {
            citywayLiveVehicles = [:]
            citywayDestinationByVehicleId = [:]
            citywayJourneyByVehicleId = [:]
            citywayStopTimesByVehicleId = [:]
            citywayResolvedTripByVehicleId = [:]
            citywayResolvedLineId = nil
            citywayResolvedBaseURL = nil
        }
        // WebSocket géré par CitywaySDHLineBroker (timeline peut encore écouter).
    }

    private func handleCitywayVehicleEvent(_ event: CitywaySDHVehicleEvent) async {
        switch event {
        case .upsert(let payload, let channelLineId):
            // Filtrer les bus d’une autre ligne Cityway (ex. B/Zola sur carte C1).
            if let channelLineId, let expected = citywayResolvedLineId, channelLineId != expected {
                return
            }
            let shortName = route.routeShortName ?? route.routeId
            guard CitywaySDHVehicleMatching.payloadBelongsToRoute(
                payload,
                routeShortName: shortName,
                stopTimes: stopTimes,
                directionName: directionName
            ) else { return }
            guard var vehicle = payload.toActiveVehiclePosition(
                networkId: route.networkId,
                routeId: route.routeId
            ) else { return }
            // Vrai message hub — pas un republish cache (sinon les ghosts
            // jamais `obsolete` restaient affichés indéfiniment).
            VehicleLastMovedStore.noteHeard(for: vehicle)
            // Les pushes GPS partiels gardent la destination de la même course.
            // À la course suivante, oublier le dépôt même si Destination manque.
            if let previous = citywayJourneyByVehicleId[vehicle.id],
               let next = payload.vJourneyId, previous != next {
                citywayDestinationByVehicleId.removeValue(forKey: vehicle.id)
            }
            if let destination = payload.destination?.trimmingCharacters(in: .whitespacesAndNewlines),
               !destination.isEmpty {
                citywayDestinationByVehicleId[vehicle.id] = destination
            }
            if let vj = payload.vJourneyId {
                let previousVj = citywayJourneyByVehicleId[vehicle.id]
                citywayJourneyByVehicleId[vehicle.id] = vj
                // Nouvelle course Server R → oublier le trip GTFS de l'ancienne
                // (sinon le panneau reste collé à 13:48 alors que le bus prend 14:33).
                if let previousVj, previousVj != vj {
                    citywayResolvedTripByVehicleId.removeValue(forKey: vehicle.id)
                }
                let list = payload.stopTimeList ?? []
                // Ne jamais écraser une StopTimeList connue par un push GPS vide
                // (sinon clic → « Aucun arrêt » jusqu’au prochain full update).
                storeCitywayStopTimes(list, for: vehicle, previousJourneyId: previousVj, newJourneyId: vj)
                let dest = payload.destination?.trimmingCharacters(in: .whitespacesAndNewlines)
                    ?? list.last?.stopPointName?.trimmingCharacters(in: .whitespacesAndNewlines)
                    ?? citywayStopTimes(for: vehicle).last?.stopPointName?
                        .trimmingCharacters(in: .whitespacesAndNewlines)

                let matchList = list.isEmpty ? citywayStopTimes(for: vehicle) : list
                // GPS immédiat (comme oise-mobilite.fr) — resolve GTFS en fond.
                let stopCoords = citywayStopCoordinateIndex
                let implausibleSticky = CitywaySDHVehicleMatching.isImplausibleOppositeTerminusTrip(
                    stopTimeList: matchList,
                    vehicleCoordinate: vehicle.coordinate,
                    stopCoordinatesByNormalizedName: stopCoords
                ) || CitywaySDHVehicleMatching.isImplausibleFarFutureDepartureTrip(
                    stopTimeList: matchList,
                    vehicleCoordinate: vehicle.coordinate,
                    stopCoordinatesByNormalizedName: stopCoords
                )
                if implausibleSticky {
                    citywayResolvedTripByVehicleId.removeValue(forKey: vehicle.id)
                } else if let known = citywayResolvedTripByVehicleId[vehicle.id] {
                    vehicle = CitywaySDHVehicleMatching.withTripId(
                        vehicle, known, directionId: vehicle.directionId
                    )
                } else if let currentTripId, !currentTripId.isEmpty, !stopTimes.isEmpty,
                          CitywaySDHVehicleMatching.stopTimeListMatchesStops(matchList, stops: stopTimes) {
                    // Ne coller la course *affichée* (flèches timeline) que si elle
                    // n'est pas déjà largement partie — sinon un bus au terminus
                    // pour le prochain départ héritait du mauvais trip_id.
                    let nearStartOK: Bool = {
                        guard let first = stopTimes.first,
                              let dep = first.departureDate(referenceDate: Date()),
                              let lat = first.stops?.stopLat,
                              let lon = first.stops?.stopLon,
                              let coord = vehicle.coordinate
                        else { return false }
                        // Départ il y a > 3 min : ce n'est plus « le bus de cette fiche ».
                        guard dep > Date().addingTimeInterval(-180) else { return false }
                        let d = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                            .distance(from: CLLocation(latitude: lat, longitude: lon))
                        return d < 700
                    }()
                    let expectedDir = initialVehicle?.directionId
                    let dirOK = expectedDir == nil
                        || vehicle.directionId == nil
                        || vehicle.directionId == expectedDir
                    if dirOK, nearStartOK {
                        citywayResolvedTripByVehicleId[vehicle.id] = currentTripId
                        vehicle = CitywaySDHVehicleMatching.withTripId(
                            vehicle, currentTripId, directionId: vehicle.directionId
                        )
                    }
                } else if let currentTripId, !currentTripId.isEmpty {
                    let isInitial = initialVehicle.map { $0.id == vehicle.id } == true
                        || (initialVehicle?.tripId).map {
                            SupabaseService.tripIdsMatch($0, String(vj))
                        } == true
                    if isInitial {
                        citywayResolvedTripByVehicleId[vehicle.id] = currentTripId
                        vehicle = CitywaySDHVehicleMatching.withTripId(
                            vehicle, currentTripId, directionId: vehicle.directionId
                        )
                    }
                }
                citywayLiveVehicles[vehicle.id] = vehicle
                scheduleCitywayGtfsResolve(
                    vehicleId: vehicle.id,
                    vJourneyId: vj,
                    tripId: vehicle.tripId ?? String(vj),
                    destinationHint: dest
                )
            } else {
                citywayLiveVehicles[vehicle.id] = vehicle
            }
        case .obsolete(let payload, let channelLineId):
            if let channelLineId, let expected = citywayResolvedLineId, channelLineId != expected {
                return
            }
            var removedKeys: [String] = []
            if let vehicle = payload.toActiveVehiclePosition(
                networkId: route.networkId,
                routeId: route.routeId
            ) {
                citywayLiveVehicles.removeValue(forKey: vehicle.id)
                citywayDestinationByVehicleId.removeValue(forKey: vehicle.id)
                citywayJourneyByVehicleId.removeValue(forKey: vehicle.id)
                citywayStopTimesByVehicleId.removeValue(forKey: vehicle.id)
                citywayResolvedTripByVehicleId.removeValue(forKey: vehicle.id)
                removedKeys = [vehicle.id, vehicle.globalMapKey]
            } else if let ref = payload.vehicleRef, !ref.isEmpty {
                citywayLiveVehicles.removeValue(forKey: ref)
                citywayDestinationByVehicleId.removeValue(forKey: ref)
                citywayJourneyByVehicleId.removeValue(forKey: ref)
                citywayStopTimesByVehicleId.removeValue(forKey: ref)
                citywayResolvedTripByVehicleId.removeValue(forKey: ref)
                removedKeys = [ref]
            } else if let vj = payload.vJourneyId {
                if let key = citywayJourneyByVehicleId.first(where: { $0.value == vj })?.key {
                    citywayLiveVehicles.removeValue(forKey: key)
                    citywayDestinationByVehicleId.removeValue(forKey: key)
                    citywayJourneyByVehicleId.removeValue(forKey: key)
                    citywayStopTimesByVehicleId.removeValue(forKey: key)
                    citywayResolvedTripByVehicleId.removeValue(forKey: key)
                    removedKeys = [key]
                }
            }
            if !removedKeys.isEmpty {
                await CitywaySDHPositionCache.shared.remove(
                    vehicleKeys: removedKeys,
                    networkId: route.networkId,
                    routeId: route.routeId
                )
            }
        }

        networkHasVehicleApi = true
        citywayPreferred = true
        pruneStaleCitywayVehicles(forcePublish: false)
        let live = Array(citywayLiveVehicles.values)
        vehicles = live
        VehicleLastMovedStore.observe(vehicles: live)
        // Cache + types en fond : ne pas sérialiser le burst Join (flotte « petit à petit »).
        Task {
            await CitywaySDHPositionCache.shared.store(
                live, networkId: route.networkId, routeId: route.routeId
            )
        }
        applyAutoSelectVehicleIfNeeded()
        // Suivre le véhicule sélectionné quand il bouge (footer + modal badge).
        if let selected = selectedVehicle,
           let updated = live.first(where: { $0.id == selected.id }),
           let coord = updated.coordinate {
            let previousKey = selectedPanelCourseKey
            selectedVehicle = SelectedRouteVehicle(updated)
            if vehicleDepotDestination(for: updated) != nil {
                vehicleStopsSheet = nil
            } else if vehicleStopsSheet?.id == selected.id {
                vehicleStopsSheet = SelectedRouteVehicle(updated)
            }
            // Au terminus Server R change VJourney / trip_id → recharger la modal
            // (sinon « Aucun arrêt » jusqu’au 2ᵉ clic).
            let courseKey = selectedVehicleCourseKey(for: updated)
            let courseChanged = previousKey != courseKey
            // Footer OU sheet vide : recharger dès qu’on a une liste / trip
            // (pas seulement si la sheet est ouverte).
            let selectedEmpty = selectedVehicleStops.isEmpty && !vehiclePanelLoading
            let hasUsableList = citywayStopTimes(for: updated).count >= 2
            let hasResolved = citywayResolvedTripByVehicleId[updated.id] != nil
            if courseChanged
                || (selectedEmpty && (hasUsableList || hasResolved || vehicleStopsSheet != nil)),
               !vehiclePanelLoading {
                Task {
                    await loadSelectedVehicleDetails(
                        updated,
                        preserveStopsUntilLoaded: !selectedVehicleStops.isEmpty && courseChanged
                    )
                }
            }
            if autoSelectVehicle || vehicleStopsSheet != nil {
                followMapOnSelectedVehicle(coord)
            }
        }
        Task { await refreshVehicleTypes(for: live) }
    }

    /// Resolve GTFS hors du chemin critique SignalR (burst Join = tous les bus d’un coup).
    private func scheduleCitywayGtfsResolve(
        vehicleId: String,
        vJourneyId: Int,
        tripId: String,
        destinationHint: String?
    ) {
        // Debounce : un seul reconcile flotte (exclusif) après le burst Join.
        citywayFleetReconcileTask?.cancel()
        citywayFleetReconcileTask = Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            await reconcileCitywayFleetTripIds()
        }
    }

    /// Coords arrêts pour veto GPS (carte complète + course courante).
    private var citywayStopCoordinateIndex: [String: CLLocationCoordinate2D] {
        var names: [(name: String, lat: Double?, lon: Double?)] = allStops.map {
            ($0.stopName, $0.stopLat, $0.stopLon)
        }
        for entry in stopTimes {
            names.append((entry.displayName, entry.stops?.stopLat, entry.stops?.stopLon))
        }
        return CitywaySDHVehicleMatching.stopCoordinatesByNormalizedName(names: names)
    }

    /// Assigne les trip_id GTFS de façon exclusive (1 course = 1 bus).
    private func reconcileCitywayFleetTripIds() async {
        do { if try await GTFSAppSource.resolve(networkId: route.networkId) { return } }
        catch { return }
        let live = Array(citywayLiveVehicles.values)
        guard !live.isEmpty else { return }

        let dateStr = DateFormatter.yyyyMMdd.string(from: selectedDate)
        let rpcDow = Calendar.current.component(.weekday, from: selectedDate) - 1
        var trips: [AvailableTrip] = []
        for dir in [0, 1] {
            if let rows: [AvailableTrip] = try? await SupabaseService.shared.rpc(
                "get_available_trips",
                params: [
                    "p_network_id": route.networkId,
                    "p_route_id": route.routeId,
                    "p_direction_id": String(dir),
                    "p_current_date": dateStr,
                    "p_day_of_week": String(rpcDow)
                ],
                order: nil
            ) {
                trips.append(contentsOf: rows)
            }
        }
        guard !trips.isEmpty else { return }

        let stopCoords = citywayStopCoordinateIndex
        let now = Date()

        var exclusive: [String: String] = [:]
        var claimed = Set<String>()
        // `citywayLiveVehicles` est un dictionnaire : sans ordre stable, le bus servi
        // en premier changeait d'un cycle à l'autre et les deux bus échangeaient
        // leur trajet.
        let ordered = live.sorted { $0.id < $1.id }

        // 1) Affectation officielle : le flux GTFS-RT du réseau publie `vehicle → trip`.
        let officialTrips = await GtfsRtVehicleTripIndex.shared.tripsByVehicle(
            networkId: route.networkId
        )
        if !officialTrips.isEmpty {
            for vehicle in ordered {
                let keys = [vehicle.vehicleLabel, vehicle.vehicleId]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
                    .filter { !$0.isEmpty }
                guard let gtfs = keys.compactMap({ officialTrips[$0] }).first,
                      trips.contains(where: { SupabaseService.tripIdsMatch($0.tripId, gtfs) }),
                      !claimed.contains(gtfs)
                else { continue }
                exclusive[vehicle.id] = gtfs
                claimed.insert(gtfs)
            }
        }

        // 2) Index Cityway : VJourneyId → course GTFS, pour les bus que le flux
        // GTFS-RT n'affecte pas. Chaque bus est résolu contre TOUTES les courses,
        // indépendamment des autres : en ne lui proposant que les courses libres, un
        // bus dont la course était déjà prise recevait la course voisine.
        var vehiclesWithJourney = Set<String>()
        if let lineId = citywayResolvedLineId {
            let base = citywayResolvedBaseURL ?? CitywayService.defaultBaseUrl
            var proposals: [(vehicleId: String, gtfs: String)] = []
            for vehicle in ordered where exclusive[vehicle.id] == nil {
                guard let vj = citywayJourneyByVehicleId[vehicle.id]
                        ?? Int(vehicle.tripId ?? "") else { continue }
                vehiclesWithJourney.insert(vehicle.id)
                if let gtfs = await CitywaySDHTripIdResolver.shared.resolveGtfsTripId(
                    vJourneyId: vj,
                    lineId: lineId,
                    baseURL: base,
                    networkId: route.networkId,
                    trips: trips,
                    date: selectedDate,
                    vehicleDirectionId: vehicle.directionId
                ) {
                    proposals.append((vehicle.id, gtfs))
                }
            }
            // Deux VJourneyId distincts désignent deux courses distinctes : une
            // collision signale une résolution douteuse. Mieux vaut n'attribuer la
            // course à personne que de la donner au premier arrivé.
            var proposalCount: [String: Int] = [:]
            for p in proposals { proposalCount[p.gtfs, default: 0] += 1 }
            for p in proposals where proposalCount[p.gtfs] == 1 && !claimed.contains(p.gtfs) {
                exclusive[p.vehicleId] = p.gtfs
                claimed.insert(p.gtfs)
            }
        }

        // 3) Arbitrage heuristique (Aimed / GPS) réservé aux bus dont Server R ne
        // pousse aucune course : si un VJourneyId est présent mais non résolu, le
        // bus reste sans trajet plutôt que d'hériter d'une course non affectée.
        let unresolved = ordered.filter {
            exclusive[$0.id] == nil && !vehiclesWithJourney.contains($0.id)
        }
        if !unresolved.isEmpty {
            let inputs: [(
                id: String,
                stopTimeList: [CitywaySDHStopTime],
                directionId: Int?,
                destination: String?,
                coordinate: CLLocationCoordinate2D?
            )] =
                unresolved.map { v in
                    let list = citywayStopTimes(for: v)
                    let dest = list.last?.stopPointName?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return (v.id, list, v.directionId, dest, v.coordinate)
                }
            let extra = CitywaySDHVehicleMatching.assignExclusiveGtfsTripIds(
                vehicles: inputs,
                trips: trips.filter { trip in
                    !claimed.contains(where: { SupabaseService.tripIdsMatch($0, trip.tripId) })
                },
                now: now,
                stopCoordinatesByNormalizedName: stopCoords
            )
            for (vehicleId, gtfs) in extra
            where !claimed.contains(where: { SupabaseService.tripIdsMatch($0, gtfs) }) {
                exclusive[vehicleId] = gtfs
                claimed.insert(gtfs)
            }
        }

        var changed = false
        for vehicle in live {
            if let gtfs = exclusive[vehicle.id] {
                if citywayResolvedTripByVehicleId[vehicle.id] != gtfs {
                    citywayResolvedTripByVehicleId[vehicle.id] = gtfs
                    changed = true
                }
                let stamped = CitywaySDHVehicleMatching.withTripId(
                    vehicle, gtfs,
                    directionId: trips.first(where: {
                        SupabaseService.tripIdsMatch($0.tripId, gtfs)
                    })?.directionId ?? vehicle.directionId
                )
                if citywayLiveVehicles[vehicle.id]?.tripId != gtfs {
                    citywayLiveVehicles[vehicle.id] = stamped
                    changed = true
                }
            } else if let sticky = citywayResolvedTripByVehicleId[vehicle.id],
                      claimed.contains(where: { SupabaseService.tripIdsMatch($0, sticky) }) {
                // Sticky = course d’un autre bus → lâcher.
                citywayResolvedTripByVehicleId.removeValue(forKey: vehicle.id)
                changed = true
            } else {
                let list = citywayStopTimes(for: vehicle)
                let stickyDep = citywayResolvedTripByVehicleId[vehicle.id].flatMap { tid in
                    trips.first(where: { SupabaseService.tripIdsMatch($0.tripId, tid) })?.departureMinutes
                }
                if CitywaySDHVehicleMatching.isImplausibleOppositeTerminusTrip(
                    stopTimeList: list,
                    vehicleCoordinate: vehicle.coordinate,
                    stopCoordinatesByNormalizedName: stopCoords,
                    now: now
                ) || CitywaySDHVehicleMatching.isImplausibleFarFutureDepartureTrip(
                    stopTimeList: list,
                    vehicleCoordinate: vehicle.coordinate,
                    stopCoordinatesByNormalizedName: stopCoords,
                    tripDepartureMinutes: stickyDep,
                    now: now
                ) {
                    citywayResolvedTripByVehicleId.removeValue(forKey: vehicle.id)
                    // Rematch immédiat (fenêtre active) — sinon le tripId stampé
                    // 17:xx reste affiché jusqu’au prochain clic.
                    if let gtfs = CitywaySDHVehicleMatching.matchGtfsTripId(
                        stopTimeList: list,
                        trips: trips.filter { trip in
                            !claimed.contains(where: { SupabaseService.tripIdsMatch($0, trip.tripId) })
                        },
                        vehicleDirectionId: vehicle.directionId,
                        destination: list.last?.stopPointName,
                        now: now,
                        excludingTripIds: claimed,
                        vehicleCoordinate: vehicle.coordinate,
                        stopCoordinatesByNormalizedName: stopCoords
                    ) {
                        exclusive[vehicle.id] = gtfs
                        claimed.insert(gtfs)
                        citywayResolvedTripByVehicleId[vehicle.id] = gtfs
                        citywayLiveVehicles[vehicle.id] = CitywaySDHVehicleMatching.withTripId(
                            vehicle, gtfs,
                            directionId: trips.first(where: {
                                SupabaseService.tripIdsMatch($0.tripId, gtfs)
                            })?.directionId ?? vehicle.directionId
                        )
                    } else if let live = citywayLiveVehicles[vehicle.id],
                              let tid = live.tripId,
                              trips.contains(where: { SupabaseService.tripIdsMatch($0.tripId, tid) }) {
                        // Oublier le mauvais GTFS stampé (redevient VJourney / brut).
                        var cleared = live
                        if let vj = citywayJourneyByVehicleId[vehicle.id] {
                            cleared = CitywaySDHVehicleMatching.withTripId(
                                live, String(vj), directionId: live.directionId
                            )
                        }
                        citywayLiveVehicles[vehicle.id] = cleared
                    }
                    changed = true
                }
            }
        }

        guard changed else { return }
        vehicles = Array(citywayLiveVehicles.values)
        Task {
            await CitywaySDHPositionCache.shared.store(
                vehicles, networkId: route.networkId, routeId: route.routeId
            )
        }
    }

    /// Retire les bus que Server R ne pousse plus (sans `obsolete`) ou dont le
    /// fix / GPS est trop vieux — cause du pin fantôme « dernière position 44 min »
    /// alors qu’Oise Mobilité et les APIs véhicule ne les ont plus.
    @discardableResult
    private func pruneStaleCitywayVehicles(forcePublish: Bool = true) -> Bool {
        guard !citywayLiveVehicles.isEmpty else { return false }
        var removedKeys: [String] = []
        for (id, vehicle) in citywayLiveVehicles where VehicleLastMovedStore.shouldDropFromMap(vehicle) {
            citywayLiveVehicles.removeValue(forKey: id)
            citywayDestinationByVehicleId.removeValue(forKey: id)
            citywayJourneyByVehicleId.removeValue(forKey: id)
            citywayStopTimesByVehicleId.removeValue(forKey: id)
            citywayResolvedTripByVehicleId.removeValue(forKey: id)
            removedKeys.append(id)
            removedKeys.append(vehicle.globalMapKey)
        }
        guard !removedKeys.isEmpty || forcePublish else { return false }
        if !removedKeys.isEmpty {
            VehicleLastMovedStore.forget(keys: removedKeys)
            Task {
                await CitywaySDHPositionCache.shared.remove(
                    vehicleKeys: removedKeys,
                    networkId: route.networkId,
                    routeId: route.routeId
                )
            }
            if let selected = selectedVehicle,
               removedKeys.contains(selected.id) || removedKeys.contains(selected.vehicle.globalMapKey) {
                dismissVehicleSelection()
            }
        }
        // Republier même sans retrait : `isVeryStale` dépend de `Date()` — sans
        // nouvel upsert SwiftUI ne rappelait pas `updateUIView`, et le pin restait.
        vehicles = Array(citywayLiveVehicles.values)
        return !removedKeys.isEmpty
    }

    private func refreshVehicles() async {
        // Priorité absolue : positions Cityway SDH (push) déjà en mémoire.
        if !citywayLiveVehicles.isEmpty {
            networkHasVehicleApi = true
            citywayPreferred = true
            pruneStaleCitywayVehicles()
            let live = Array(citywayLiveVehicles.values)
            vehicles = live
            await CitywaySDHPositionCache.shared.store(
                live, networkId: route.networkId, routeId: route.routeId
            )
            applyAutoSelectVehicleIfNeeded()
            await refreshVehicleTypes(for: live)
            return
        }

        let cachePreferred = await CitywaySDHPositionCache.shared.isPreferred(
            networkId: route.networkId, routeId: route.routeId
        )
        // Seulement si vraiment Cityway (pas un seed GTFS-RT / resolve Amétis).
        let preferred = (citywayPreferred && citywayResolvedLineId != nil) || cachePreferred
        if preferred {
            let snap = await CitywaySDHPositionCache.shared.snapshot(
                networkId: route.networkId, routeId: route.routeId
            )
            if !snap.isEmpty {
                vehicles = snap
                networkHasVehicleApi = true
                applyAutoSelectVehicleIfNeeded()
                await refreshVehicleTypes(for: snap)
                return
            }
            // Attente SDH : ne pas peindre GTFS-RT (évite saut à la reconnexion).
            let waiting = await CitywaySDHPositionCache.shared.shouldWaitForSDH(
                networkId: route.networkId, routeId: route.routeId
            )
            if waiting || (citywayResolvedLineId != nil && citywayVehicleTask != nil) {
                return
            }
        }

        // Déterminer une seule fois si le réseau expose une API véhicule (GPS).
        if networkHasVehicleApi == nil {
            networkHasVehicleApi = await VehicleRealtimeService.hasVehicleApi(networkId: route.networkId)
        }

        let onRoute: [ActiveVehiclePosition]
        if networkHasVehicleApi == false {
            // Réseau SANS API véhicule → positions APPROXIMATIVES via horaires temps réel.
            onRoute = await VehicleRealtimeService.fetchApproximateVehiclePositions(
                networkId: route.networkId,
                routeId: route.routeId
            )
        } else {
            var fetched = await VehicleRealtimeService.fetchVehiclePositions(networkId: route.networkId)
            if fetched.isEmpty {
                fetched = (try? await SupabaseService.shared.fetchActiveVehicles(networkId: route.networkId, minutesAgo: 5)) ?? []
            }
            onRoute = fetched.filter { item in
                let routeMatch = SupabaseService.routeIdsMatch(item.routeId, route.routeId)
                let tripMatch: Bool = {
                    guard let tripId = item.tripId, let currentTripId, !tripId.isEmpty else { return false }
                    return SupabaseService.tripIdsMatch(tripId, currentTripId)
                }()
                return routeMatch || tripMatch
            }
        }
        // Ne pas écraser une rafale SDH arrivée pendant le fetch lent.
        if !citywayLiveVehicles.isEmpty {
            vehicles = Array(citywayLiveVehicles.values)
        } else if !onRoute.isEmpty {
            vehicles = onRoute
        }
        // Fetch vide (proxy lent / rate-limit) → garder les pins déjà affichés.
        applyAutoSelectVehicleIfNeeded()
        await refreshVehicleTypes(for: vehicles)
    }

    private func refreshVehicleTypes(for onRoute: [ActiveVehiclePosition]) async {
        // Batch-fetch vehicle types from Supabase (like bus-connect vehicleTypesMap).
        // Les véhicules approximatifs ont un id synthétique (`approx_…`) sans fiche → on les ignore.
        let newIds = onRoute.compactMap(\.vehicleId).filter {
            !$0.hasPrefix("approx_") && !vehicleTypesMap.keys.contains($0)
        }
        if !newIds.isEmpty {
            let types = await SupabaseService.shared.fetchVehicleTypes(
                networkId: route.networkId, vehicleIds: newIds
            )
            vehicleTypesMap.merge(types) { _, new in new }
        }
    }

    /// Sélectionne automatiquement le véhicule du trajet courant (bouton bus vert).
    private func applyAutoSelectVehicleIfNeeded() {
        guard autoSelectVehicle,
              let tripId = currentTripId,
              !tripId.isEmpty,
              autoSelectedTripId != tripId else { return }

        let vehicle = vehicles.first(where: { item in
            guard let itemTripId = item.tripId, !itemTripId.isEmpty else { return false }
            return SupabaseService.tripIdsMatch(itemTripId, tripId)
        }) ?? {
            guard let initial = initialVehicle,
                  let initialTripId = initial.tripId,
                  SupabaseService.tripIdsMatch(initialTripId, tripId) else { return nil }
            return initial
        }()

        guard let vehicle, let coordinate = vehicle.coordinate else { return }
        focusOnVehicle(vehicle, coordinate: coordinate)
    }

    private func focusMapOnSelectedVehicle(_ vehicle: ActiveVehiclePosition) {
        guard let coordinate = vehicle.coordinate else { return }
        mapFocusPreserveSpan = false
        mapCenterSpanMeters = Self.vehicleFocusSpanMeters
        mapFocusGeneration += 1
        centerOnCoordinate = coordinate
    }

    /// Pan léger vers le bus sans re-zoomer (évite les sauts à chaque push Cityway).
    private func followMapOnSelectedVehicle(_ coordinate: CLLocationCoordinate2D) {
        if let prev = centerOnCoordinate {
            let from = CLLocation(latitude: prev.latitude, longitude: prev.longitude)
            let to = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            if from.distance(from: to) < Self.vehicleFollowMoveThresholdMeters {
                centerOnCoordinate = coordinate
                return
            }
        }
        mapFocusPreserveSpan = true
        mapFocusGeneration += 1
        centerOnCoordinate = coordinate
    }

    private func focusOnVehicle(_ vehicle: ActiveVehiclePosition, coordinate: CLLocationCoordinate2D) {
        guard let tripId = currentTripId, !tripId.isEmpty else { return }

        autoSelectedTripId = tripId
        selectedStop = nil
        selectedStopCity = nil
        selectedStopConnections = []
        nearbyStops = []
        selectedVehicle = SelectedRouteVehicle(vehicle)
        selectedPanelCourseKey = nil
        focusMapOnSelectedVehicle(vehicle)
        Task { await loadSelectedVehicleDetails(vehicle) }
    }

    private func selectedVehicleCourseKey(for vehicle: ActiveVehiclePosition) -> String {
        let gtfs = citywayResolvedTripByVehicleId[vehicle.id]
            ?? vehicle.tripId?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? ""
        let vj = citywayJourneyByVehicleId[vehicle.id].map(String.init) ?? ""
        return "\(vehicle.id)|\(gtfs)|\(vj)"
    }

    /// StopTimeList Server R pour un bus — plusieurs clés (id / vehicleId / mapKey).
    private func citywayStopTimes(for vehicle: ActiveVehiclePosition) -> [CitywaySDHStopTime] {
        if let list = citywayStopTimesByVehicleId[vehicle.id], !list.isEmpty { return list }
        if let vid = vehicle.vehicleId, let list = citywayStopTimesByVehicleId[vid], !list.isEmpty {
            return list
        }
        if let list = citywayStopTimesByVehicleId[vehicle.globalMapKey], !list.isEmpty {
            return list
        }
        return citywayStopTimesByVehicleId[vehicle.id] ?? []
    }

    /// Conserve une StopTimeList non vide quand un push GPS arrive sans liste.
    private func storeCitywayStopTimes(
        _ list: [CitywaySDHStopTime],
        for vehicle: ActiveVehiclePosition,
        previousJourneyId: Int?,
        newJourneyId: Int?
    ) {
        let keys = [vehicle.id, vehicle.vehicleId, vehicle.globalMapKey]
            .compactMap { raw -> String? in
                guard let raw, !raw.isEmpty else { return nil }
                return raw
            }
        let uniqueKeys = Array(Set(keys))
        if !list.isEmpty {
            for key in uniqueKeys {
                citywayStopTimesByVehicleId[key] = list
            }
            return
        }
        // Nouvelle course sans liste encore → oublier l’ancienne.
        if let previousJourneyId, let newJourneyId, previousJourneyId != newJourneyId {
            for key in uniqueKeys {
                citywayStopTimesByVehicleId.removeValue(forKey: key)
            }
        }
        // Sinon : garder la liste déjà en cache.
    }

    private func loadSelectedVehicleDetails(
        _ vehicle: ActiveVehiclePosition,
        preserveStopsUntilLoaded: Bool = false
    ) async {
        selectedPanelLoadGeneration += 1
        let loadId = selectedPanelLoadGeneration

        let tripId = vehicle.tripId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let routeId = vehicle.routeId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? vehicle.routeId!
            : route.routeId
        // Cityway SDH uniquement : un trip_id numérique GTFS-RT (TBM…) n’est PAS
        // un VJourneyId. Sinon on ignore le trip du flux et le panneau colle un
        // mauvais départ via GPS / départ imminent.
        // `citywayPreferred` seul ne suffit pas : il peut être vrai pendant le
        // resolve (cache) avant un no-op Amétis/TBM.
        let citywayActive = citywayResolvedLineId != nil
            || citywayJourneyByVehicleId[vehicle.id] != nil
        let vJourneyId = citywayJourneyByVehicleId[vehicle.id]
            ?? (citywayActive ? Int(tripId) : nil)
        let looksLikeVJourney = CitywaySDHVehicleMatching.looksLikeCitywayVJourneyId(
            tripId, citywayActive: citywayActive
        )
        // Les retards de la timeline sont ceux de la course affichée : ne les
        // appliquer qu'à un bus réellement rattaché à cette course.
        let canSeedTimelineRealtime: Bool = {
            if GTFSAppSource.isEnabled(networkId: route.networkId) { return false }
            guard initialRealtime != nil, let currentTripId else { return false }
            if let resolved = citywayResolvedTripByVehicleId[vehicle.id] {
                return SupabaseService.tripIdsMatch(currentTripId, resolved)
            }
            if !tripId.isEmpty, !looksLikeVJourney {
                return SupabaseService.tripIdsMatch(currentTripId, tripId)
            }
            return false
        }()

        // Seed immédiat (0 réseau) : StopTimeList + coords carte / timeline GTFS.
        // Évite les points noirs qui n’apparaissent qu’après get_available_trips.
        let immediate = immediateStopsForSelectedVehicle(vehicle)
        if !preserveStopsUntilLoaded {
            if !immediate.isEmpty {
                selectedVehicleStops = immediate.rows
                // Carte : pas de seed StopTimeList tronquée (flash badge
                // d’arrêt intermédiaire type Berthe Fouchère). allStops reste
                // jusqu’au trip GTFS complet.
                let mapped = mapStops(from: immediate.rows)
                if immediate.isFullTrip || isCompleteTripSeedForMap(mapped) {
                    await applySelectedTripMapOverlay(
                        stops: immediate.rows,
                        tripShapes: [],
                        isFullTrip: immediate.isFullTrip
                    )
                }
            } else {
                selectedVehicleStops = []
                selectedVehicleRealtime = nil
            }
        }
        if canSeedTimelineRealtime {
            selectedVehicleRealtime = Self.sanitizedRealtime(initialRealtime, stops: selectedVehicleStops)
        } else if !preserveStopsUntilLoaded, immediate.isEmpty {
            selectedVehicleRealtime = nil
        }
        selectedVehicleDetails = nil
        // Seed déjà affiché → pas de « Chargement… » bloquant le footer.
        vehiclePanelLoading = immediate.isEmpty
        defer {
            if loadId == selectedPanelLoadGeneration {
                vehiclePanelLoading = false
            }
        }

        async let detailsTask: VehicleDetails? = {
            guard let vid = vehicle.vehicleId, !vid.isEmpty else { return nil }
            return await SupabaseService.shared.fetchVehicleDetails(
                networkId: route.networkId, vehicleId: vid)
        }()

        var stops = await fetchStopsForSelectedVehicle(
            vehicle: vehicle,
            tripId: tripId,
            looksLikeVJourney: looksLikeVJourney,
            vJourneyId: vJourneyId,
            routeId: routeId
        )

        // 1er clic trop tôt (StopTimeList absente / push GPS seul) → poll court
        // jusqu’à ce qu’un full update arrive (évite « Aucun arrêt » + attendre 15 s).
        // Seed GTFS déjà utile → ne pas poller ~3 s pour un fetch vide.
        if stops.isEmpty, loadId == selectedPanelLoadGeneration, immediate.isEmpty {
            for _ in 0..<5 {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard loadId == selectedPanelLoadGeneration else { return }
                let live = vehicles.first(where: { $0.id == vehicle.id }) ?? vehicle
                let liveTrip = live.tripId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? tripId
                let liveVj = citywayJourneyByVehicleId[live.id] ?? vJourneyId
                let liveLooks = CitywaySDHVehicleMatching.looksLikeCitywayVJourneyId(
                    liveTrip, citywayActive: citywayActive
                )
                let hasList = citywayStopTimes(for: live).count >= 2
                let hasResolved = citywayResolvedTripByVehicleId[live.id] != nil
                // Continuer à essayer fetchJourneyStops même sans liste.
                stops = await fetchStopsForSelectedVehicle(
                    vehicle: live,
                    tripId: liveTrip,
                    looksLikeVJourney: liveLooks || looksLikeVJourney,
                    vJourneyId: liveVj,
                    routeId: routeId
                )
                if !stops.isEmpty { break }
                if !hasList && !hasResolved && liveVj == nil { break }
            }
        }

        guard loadId == selectedPanelLoadGeneration else { return }

        // Preferer GTFS (coords + stop_id) ; garder le seed immédiat si fetch vide.
        if stops.isEmpty, !immediate.isEmpty {
            stops = immediate
        }
        // Arrêts connus → lever le spinner avant shape / RT (souvent 1–3 s).
        if !stops.isEmpty, loadId == selectedPanelLoadGeneration {
            vehiclePanelLoading = false
        }

        // Afficher / noircir les arrêts dès que la liste GTFS est là — avant shape/RT.
        if !stops.isEmpty || !preserveStopsUntilLoaded {
            selectedVehicleStops = stops.rows
            await applySelectedTripMapOverlay(
                stops: stops.rows,
                tripShapes: [],
                isFullTrip: stops.isFullTrip
            )
        }

        let scheduledForRT = stops.rows.map { row -> StopTimeEntry in
            StopTimeEntry(
                stopId: row.stopId,
                arrivalTime: nil,
                departureTime: row.scheduledTime,
                stopSequence: row.sequence,
                stops: StopInfo(
                    stopId: row.stopId,
                    stopName: row.stopName,
                    city: row.city,
                    stopDesc: row.stopDesc,
                    stopLat: row.lat,
                    stopLon: row.lon
                )
            )
        }

        let resolvedGtfs = citywayResolvedTripByVehicleId[vehicle.id]
            ?? (looksLikeVJourney ? nil : tripId)
        let shapeTripId = resolvedGtfs ?? tripId
        async let shapeTask: [[CLLocationCoordinate2D]] = {
            if !shapeTripId.isEmpty {
                let shapes = await SupabaseService.shared.fetchTripShape(
                    networkId: route.networkId,
                    tripId: shapeTripId,
                    routeId: routeId,
                    routeShortName: route.routeShortName
                )
                if !shapes.isEmpty { return shapes }
            }
            return []
        }()
        async let realtimeTask: TripRealtimeSnapshot? = {
            guard !routeId.isEmpty else { return nil }
            let rtTripId = resolvedGtfs ?? (looksLikeVJourney ? nil : vehicle.tripId)
            guard let rtTripId, !rtTripId.isEmpty else { return nil }
            do {
                if try await GTFSAppSource.resolve(networkId: route.networkId) {
                    return await PublishedGTFSMapRealtime.snapshot(networkId: route.networkId, tripId: rtTripId, stops: scheduledForRT)
                }
            } catch { return nil }
            return await VehicleRealtimeService.fetchTripRealtime(
                networkId: route.networkId,
                routeId: routeId,
                tripId: rtTripId,
                scheduledStopTimes: scheduledForRT
            )
        }()

        let (tripShapes, details, rt) = await (shapeTask, detailsTask, realtimeTask)
        guard loadId == selectedPanelLoadGeneration else { return }

        selectedVehicleDetails = details
        selectedVehicleRealtime = Self.sanitizedRealtime(
            rt ?? (canSeedTimelineRealtime ? initialRealtime : selectedVehicleRealtime),
            stops: selectedVehicleStops
        )
        selectedPanelCourseKey = selectedVehicleCourseKey(for: vehicle)
        if !tripShapes.isEmpty {
            await applySelectedTripMapOverlay(
                stops: selectedVehicleStops,
                tripShapes: tripShapes,
                isFullTrip: selectedTripStopsAreFullTrip
            )
        } else {
            // Fetch terminé vide : Directions uniquement si le réseau n’a pas de shapes GTFS (ILE).
            await applySelectedTripMapOverlay(
                stops: selectedVehicleStops,
                tripShapes: [],
                allowDirectionsFallback: true,
                isFullTrip: selectedTripStopsAreFullTrip
            )
        }
    }

    /// Minutes depuis minuit → `HH:mm` (logs de résolution).
    private static func hhmm(_ minutes: Int) -> String {
        String(format: "%02d:%02d", (minutes / 60) % 24, minutes % 60)
    }

    /// Arrêts d’une course + si la liste couvre le trajet entier. La
    /// `StopTimeList` Server R ne contient que les arrêts restants : son 1er
    /// élément n’est pas le départ de la course.
    private struct VehicleTripStops {
        var rows: [VehicleStopRow]
        var isFullTrip: Bool

        static let none = VehicleTripStops(rows: [], isFullTrip: false)
        var isEmpty: Bool { rows.isEmpty }
    }

    /// Arrêts affichés au tap bus sans attendre RPC / fetchTripStopTimes.
    private func immediateStopsForSelectedVehicle(_ vehicle: ActiveVehiclePosition) -> VehicleTripStops {
        guard !GTFSAppSource.isEnabled(networkId: route.networkId) else { return .none }
        let tripId = vehicle.tripId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolved = citywayResolvedTripByVehicleId[vehicle.id]
        let list = citywayStopTimes(for: vehicle)
        let cal = Calendar.current
        let now = Date()
        let wallNow = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        // Ne pas seeder une course lointaine : sinon la modal affiche « DÉPART DANS
        // 200 MIN » le temps du fetch, avant de se corriger.
        // Ni une course déjà largement partie (fiche ◀ ▶ d'il y a 40 min).
        let timelineDepartureOK: Bool = {
            guard let dep = CitywaySDHVehicleMatching.gtfsMinutes(
                stopTimes.first?.departureTime ?? stopTimes.first?.arrivalTime
            ) else { return false }
            return dep >= wallNow - 10 && dep <= wallNow + 60
        }()
        // Seed avec la course affichée uniquement si ce bus y est rattaché : sinon on
        // montrait le trajet choisi avec suivant/précédent dans la timeline, et non
        // celui du bus cliqué.
        if let currentTripId, !stopTimes.isEmpty, timelineDepartureOK {
            let timelineRows = { VehicleTripStops(
                rows: stopTimes.map { VehicleStopRow(stopTime: $0) },
                isFullTrip: true
            ) }
            if let resolved, SupabaseService.tripIdsMatch(resolved, currentTripId) {
                return timelineRows()
            }
            if !tripId.isEmpty, SupabaseService.tripIdsMatch(tripId, currentTripId) {
                return timelineRows()
            }
        }
        // Course Server R annoncée bien plus tard : ne pas seeder la modal avec
        // ses horaires (sinon « DÉPART DANS 200+ MIN » sur un bus en service).
        guard !CitywaySDHVehicleMatching.stopTimeListStartsFarInFuture(list) else { return .none }
        let hints = coordinateHintsForCitywayStops()
        return VehicleTripStops(
            rows: CitywaySDHVehicleMatching.vehicleStopRows(from: list, coordinateHints: hints),
            isFullTrip: false
        )
    }

    private func coordinateHintsForCitywayStops() -> [CitywaySDHVehicleMatching.StopCoordinateHint] {
        var hints: [CitywaySDHVehicleMatching.StopCoordinateHint] = []
        hints.reserveCapacity(allStops.count + stopTimes.count)
        for stop in allStops {
            hints.append(.init(
                stopId: stop.stopId,
                stopName: stop.stopName,
                lat: stop.stopLat,
                lon: stop.stopLon
            ))
        }
        for entry in stopTimes {
            guard let lat = entry.stops?.stopLat, let lon = entry.stops?.stopLon else { continue }
            hints.append(.init(
                stopId: entry.stopId,
                stopName: entry.displayName,
                lat: lat,
                lon: lon
            ))
        }
        return hints
    }

    /// Arrêts GTFS (BDD) pour la modal véhicule — jamais les horaires Cityway.
    private func fetchStopsForSelectedVehicle(
        vehicle: ActiveVehiclePosition,
        tripId: String,
        looksLikeVJourney: Bool,
        vJourneyId: Int?,
        routeId: String
    ) async -> VehicleTripStops {
        do {
            if try await GTFSAppSource.resolve(networkId: route.networkId) {
                guard let trip = try await GTFSAppDataService.shared.lookupTrip(networkId: route.networkId, tripId: tripId),
                      trip.routeId == routeId else { return .none }
                let rows = try await GTFSAppDataService.shared.tripStopTimes(networkId: route.networkId, tripId: trip.tripId)
                return VehicleTripStops(rows: rows.map { VehicleStopRow(stopTime: $0) }, isFullTrip: true)
            }
        } catch { return .none }

        let dest = citywayStopTimes(for: vehicle).last?.stopPointName
        let gtfsTripId = await resolveGtfsTripIdForVehiclePanel(
            vehicle: vehicle,
            tripId: tripId,
            looksLikeVJourney: looksLikeVJourney,
            vJourneyId: vJourneyId,
            routeId: routeId,
            destinationHint: dest
        )

        if let gtfsTripId, let currentTripId,
           SupabaseService.tripIdsMatch(gtfsTripId, currentTripId),
           !stopTimes.isEmpty {
            return VehicleTripStops(
                rows: stopTimes.map { VehicleStopRow(stopTime: $0) },
                isFullTrip: true
            )
        }
        if let gtfsTripId, !gtfsTripId.isEmpty {
            let rows = await SupabaseService.shared.fetchTripStopTimes(
                networkId: route.networkId,
                tripId: gtfsTripId,
                routeId: routeId
            )
            if !rows.isEmpty { return VehicleTripStops(rows: rows, isFullTrip: true) }
        }
        // Interim : Aimed du StopTimeList Server R (course live) — jusqu’au
        // match GTFS. Évite « Aucun arrêt disponible » au terminus / 1er clic.
        // Jamais une course annoncée à +1 h alors que le bus roule (faux « DÉPART DANS … »).
        let list = citywayStopTimes(for: vehicle)
        if !CitywaySDHVehicleMatching.stopTimeListStartsFarInFuture(list) {
            let fromList = CitywaySDHVehicleMatching.vehicleStopRows(
                from: list,
                coordinateHints: coordinateHintsForCitywayStops()
            )
            if fromList.count >= 2 {
                return VehicleTripStops(rows: fromList, isFullTrip: false)
            }
        }
        // Structure Cityway sans heures (GPS / carte), uniquement si GTFS indisponible.
        if let vJourneyId {
            let base = citywayResolvedBaseURL ?? CitywayService.defaultBaseUrl
            let fetched = await CitywaySDHTripIdResolver.shared.fetchJourneyStops(
                vJourneyId: vJourneyId, baseURL: base
            )
            if !fetched.isEmpty {
                let rows = fetched.map { row in
                    VehicleStopRow(
                        sequence: row.sequence,
                        stopId: row.stopId,
                        stopName: row.stopName,
                        stopDesc: row.stopDesc,
                        city: row.city,
                        lat: row.lat,
                        lon: row.lon,
                        scheduledTime: ""
                    )
                }
                return VehicleTripStops(rows: rows, isFullTrip: true)
            }
        }
        return .none
    }

    /// Résout le trip_id GTFS (BDD) pour le panneau véhicule.
    private func resolveGtfsTripIdForVehiclePanel(
        vehicle: ActiveVehiclePosition,
        tripId: String,
        looksLikeVJourney: Bool,
        vJourneyId: Int?,
        routeId: String,
        destinationHint: String? = nil
    ) async -> String? {
        do {
            if try await GTFSAppSource.resolve(networkId: route.networkId) {
                guard let trip = try await GTFSAppDataService.shared.lookupTrip(networkId: route.networkId, tripId: tripId),
                      trip.routeId == routeId else { return nil }
                return trip.tripId
            }
        } catch { return nil }

        let dateStr = DateFormatter.yyyyMMdd.string(from: selectedDate)
        let rpcDow = Calendar.current.component(.weekday, from: selectedDate) - 1
        var trips: [AvailableTrip] = []
        for dir in [0, 1] {
            if let rows: [AvailableTrip] = try? await SupabaseService.shared.rpc(
                "get_available_trips",
                params: [
                    "p_network_id": route.networkId,
                    "p_route_id": routeId,
                    "p_direction_id": String(dir),
                    "p_current_date": dateStr,
                    "p_day_of_week": String(rpcDow)
                ],
                order: nil
            ) {
                trips.append(contentsOf: rows)
            }
        }
        // Un même trip_id existe sur plusieurs réseaux (31272 part à 13:45 sur
        // TRIO 3 et à 14:19 sur AXO) : sans ce garde-fou on lit les horaires du
        // mauvais réseau et le bus se retrouve sur une course étrangère.
        let wantedNetwork = SupabaseService.normalizedNetworkId(route.networkId)
        trips = trips.filter { trip in
            guard let net = trip.networkId else { return true }
            return SupabaseService.normalizedNetworkId(net) == wantedNetwork
        }

        let list = citywayStopTimes(for: vehicle)
        let stopCoords = citywayStopCoordinateIndex
        let now = Date()
        let claimedByOthers = Set(
            citywayResolvedTripByVehicleId
                .filter { $0.key != vehicle.id }
                .map(\.value)
        )

        // GTFS-RT / SIRI pur (TBM / Lignes d'Azur…) : le `trip_id` du flux est
        // l’affectation officielle. Ne pas le jeter parce qu’il est numérique
        // (faux VJourney) ni le remplacer par GPS / départ imminent le long de
        // la course *affichée*. Sur Cityway, on garde les filets Aimed /
        // VJourney plus bas — un sticky GTFS peut y être faux.
        //
        // Important : ne jamais prendre `trips.first(where: tripIdsMatch)` —
        // un match flou ambigu (ex. IDs Lignes d'Azur tronqués sur `18:04`)
        // collait une course au hasard.
        let citywayActive = citywayResolvedLineId != nil
        if !citywayActive, !tripId.isEmpty {
            let canonical = SupabaseService.canonicalTripId(
                for: tripId,
                among: trips.map(\.tripId)
            ) ?? tripId
            #if DEBUG
            print("""
            🚌 \(vehicle.vehicleLabel ?? vehicle.id) → trip \(canonical) \
            via trip_id du flux véhicule (GTFS-RT / SIRI) ✓
            """)
            #endif
            citywayResolvedTripByVehicleId[vehicle.id] = canonical
            return canonical
        }

        // Server R pousse la course de 17:xx alors qu'il est 13:xx : les Aimed sont
        // inutilisables, seule la position GPS dit quelle course il assure vraiment.
        func activeTripByGps() -> String? {
            CitywaySDHVehicleMatching.matchActiveTripByGpsProgress(
                trips: trips,
                routeStopTimes: stopTimes,
                vehicleCoordinate: vehicle.coordinate,
                vehicleDirectionId: vehicle.directionId,
                excludingTripIds: claimedByOthers,
                now: now
            )
        }

        let cal = Calendar.current
        let wallNow = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)

        func departureMinutes(of gtfs: String) -> Int? {
            let dep = trips.first(where: {
                SupabaseService.tripIdsMatch($0.tripId, gtfs)
            })?.departureMinutes
            return dep == Int.max ? nil : dep
        }

        /// Une course de la même direction est-elle en cours ou sur le point de
        /// partir, et encore libre ? Alors annoncer un départ dans 2–4 h est faux.
        func hasImminentAlternative(to gtfs: String) -> Bool {
            trips.contains { trip in
                guard !SupabaseService.tripIdsMatch(trip.tripId, gtfs) else { return false }
                guard !claimedByOthers.contains(where: {
                    SupabaseService.tripIdsMatch($0, trip.tripId)
                }) else { return false }
                if let vDir = vehicle.directionId, let tDir = trip.directionId, vDir != tDir {
                    return false
                }
                let dep = trip.departureMinutes
                guard dep != Int.max else { return false }
                return dep >= wallNow - 120 && dep <= wallNow + 30
            }
        }

        /// Distance du bus au terminus de départ du sens affiché. `nil` si inconnue.
        let metersFromStartTerminus: CLLocationDistance? = {
            guard let coord = vehicle.coordinate,
                  let first = stopTimes.first,
                  let lat = first.stops?.stopLat,
                  let lon = first.stops?.stopLon
            else { return nil }
            return CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                .distance(from: CLLocation(latitude: lat, longitude: lon))
        }()

        /// Écarte une course qui n'a pas encore démarré quand le bus est déjà loin
        /// de son terminus de départ : un bus qui attend (ou rejoint) son service
        /// est à son terminus, jamais en pleine ligne. Ne juge jamais une course en
        /// cours ou imminente — la timeline et Server R peuvent légitimement
        /// pointer une course qui démarre dans quelques minutes.
        ///
        /// Écarte aussi une course **déjà partie** quand le bus est encore au
        /// quai, qu'une autre part bientôt, et que Server R ne raconte plus cette
        /// course (RCR71 collé à 13:48 alors qu'il attend 14:33).
        func accept(_ gtfs: String, via method: String) -> String? {
            let dep = departureMinutes(of: gtfs)
            let notStartedYet = dep.map { $0 > wallNow + 15 } ?? false
            let departedLongAgo = dep.map { $0 < wallNow - 20 } ?? false
            let awayFromTerminus = (metersFromStartTerminus ?? 0) > 900
            let atStartTerminus = (metersFromStartTerminus ?? .greatestFiniteMagnitude) < 500
            let hasAlt = hasImminentAlternative(to: gtfs)
            // StopTimeList encore alignée sur CE départ (retard au quai OK) ?
            let listStillDescribesTrip: Bool = {
                guard let dep else { return true }
                guard let aimed = list.first?.aimedDate else { return false }
                let aimedMins = cal.component(.hour, from: aimed) * 60
                    + cal.component(.minute, from: aimed)
                // 1er Aimed dans la fenêtre de la course (départ → +3 h).
                return aimedMins >= dep - 5 && aimedMins <= dep + 180
            }()
            let rejectFutureAway = notStartedYet && awayFromTerminus && hasAlt
            let rejectStaleAtBay = departedLongAgo && atStartTerminus && hasAlt
                && !listStillDescribesTrip
            let ok = !rejectFutureAway && !rejectStaleAtBay
            #if DEBUG
            let reason: String = {
                if rejectStaleAtBay { return "✗ rejeté (ancienne course, bus au prochain départ)" }
                if rejectFutureAway { return "✗ rejeté (course non démarrée, bus déjà en ligne)" }
                return "✓"
            }()
            print("""
            🚌 \(vehicle.vehicleLabel ?? vehicle.id) \
            vj=\(vJourneyId.map(String.init) ?? "-") \
            aimed1=\(list.first?.aimedTime ?? "-") \
            d(terminus)=\(metersFromStartTerminus.map { String(Int($0)) + "m" } ?? "?") \
            → trip \(gtfs) (départ \(dep.map(Self.hhmm) ?? "?")) \
            via \(method) \(reason)
            """)
            #endif
            guard ok else { return nil }
            citywayResolvedTripByVehicleId[vehicle.id] = gtfs
            return gtfs
        }

        // Le réseau publie lui-même le trip_id du véhicule dans son flux GTFS-RT :
        // aucune heuristique ne peut faire mieux qu'une affectation explicite.
        if let official = await GtfsRtVehicleTripIndex.shared.tripId(
            networkId: route.networkId,
            vehicleLabel: vehicle.vehicleLabel,
            vehicleId: vehicle.vehicleId
        ), trips.contains(where: { SupabaseService.tripIdsMatch($0.tripId, official) }) {
            #if DEBUG
            print("""
            🚌 \(vehicle.vehicleLabel ?? vehicle.id) → trip \(official) \
            via flux GTFS-RT du réseau (affectation officielle) ✓
            """)
            #endif
            citywayResolvedTripByVehicleId[vehicle.id] = official
            return official
        }

        // La course affichée dans la timeline ne vaut que si CE bus y est rattaché.
        // L'appliquer parce que la carte a été ouverte depuis la timeline collait au
        // bus le trajet sélectionné avec suivant/précédent, au lieu du sien.
        if let currentTripId, !currentTripId.isEmpty, !tripId.isEmpty,
           !looksLikeVJourney,
           SupabaseService.tripIdsMatch(currentTripId, tripId),
           let ok = accept(currentTripId, via: "course affichée (bus déjà rattaché)") {
            return ok
        }

        // Bus qui rejoint son terminus pour prendre son service (sortie de dépôt,
        // hors tracé) : Server R peut encore annoncer un service bien plus tard.
        // La course qui part maintenant depuis ce terminus est la bonne.
        func imminentDepartureTrip() -> String? {
            guard let distance = metersFromStartTerminus, distance < 2_000 else { return nil }
            return trips
                .filter { trip in
                    guard !claimedByOthers.contains(where: {
                        SupabaseService.tripIdsMatch($0, trip.tripId)
                    }) else { return false }
                    if let vDir = vehicle.directionId, let tDir = trip.directionId, vDir != tDir {
                        return false
                    }
                    let dep = trip.departureMinutes
                    return dep != Int.max && dep >= wallNow - 10 && dep <= wallNow + 30
                }
                .min { abs($0.departureMinutes - wallNow) < abs($1.departureMinutes - wallNow) }?
                .tripId
        }

        // Source de vérité Cityway : le VJourneyId identifie la course dans la grille
        // (heure de départ au terminus). Nos trips GTFS ont la même heure de départ.
        //
        // À faire AVANT tout match sur `StopTimeList` : celle-ci ne contient que les
        // arrêts *restants*, donc son 1er Aimed est le prochain arrêt et non le
        // départ de la course (source des rattachements sur une mauvaise course).
        if let vJourneyId, let lineId = citywayResolvedLineId, !trips.isEmpty {
            let base = citywayResolvedBaseURL ?? CitywayService.defaultBaseUrl
            if let gtfs = await CitywaySDHTripIdResolver.shared.resolveGtfsTripId(
                vJourneyId: vJourneyId,
                lineId: lineId,
                baseURL: base,
                networkId: route.networkId,
                trips: trips,
                date: selectedDate,
                vehicleDirectionId: vehicle.directionId
            ) {
                if let ok = accept(gtfs, via: "index Cityway VJourneyId → départ") {
                    return ok
                }
                // Course Cityway trop lointaine **ou déjà partie** : ce bus prend
                // (ou attend) son service maintenant au terminus.
                if let soon = imminentDepartureTrip(),
                   let ok = accept(soon, via: "départ imminent depuis le terminus") {
                    return ok
                }
            }
        }

        // Bus au quai + départ imminent : seulement si le sticky / trip stampé
        // décrit une course déjà caduque (sinon on vole une course en retard).
        if let distance = metersFromStartTerminus, distance < 500,
           let soon = imminentDepartureTrip() {
            let sticky = citywayResolvedTripByVehicleId[vehicle.id]
                ?? (!looksLikeVJourney && !tripId.isEmpty ? tripId : nil)
            let stickyDep = sticky.flatMap { departureMinutes(of: $0) }
            let stickyStale = stickyDep.map { $0 < wallNow - 20 } ?? true
            let stickyListOk: Bool = {
                guard let stickyDep else { return false }
                guard let aimed = list.first?.aimedDate else { return false }
                let aimedMins = cal.component(.hour, from: aimed) * 60
                    + cal.component(.minute, from: aimed)
                return aimedMins >= stickyDep - 5 && aimedMins <= stickyDep + 180
            }()
            if sticky == nil || (stickyStale && !stickyListOk),
               let ok = accept(soon, via: "priorité départ imminent (au quai)") {
                return ok
            }
        }

        // trip_id déjà stampé GTFS : le garder sauf s’il est un départ lointain
        // absurde pour ce bus (sticky / reconcile raté → « DÉPART DANS 200+ MIN »).
        if !tripId.isEmpty, !looksLikeVJourney {
            let dep = trips.first(where: {
                SupabaseService.tripIdsMatch($0.tripId, tripId)
            })?.departureMinutes
            let farFuture = CitywaySDHVehicleMatching.isImplausibleFarFutureDepartureTrip(
                stopTimeList: list,
                vehicleCoordinate: vehicle.coordinate,
                stopCoordinatesByNormalizedName: stopCoords,
                tripDepartureMinutes: dep,
                now: now
            )
            if !farFuture, let ok = accept(tripId, via: "trip déjà stampé") {
                return ok
            }
            citywayResolvedTripByVehicleId.removeValue(forKey: vehicle.id)
            if let gtfs = activeTripByGps(), let ok = accept(gtfs, via: "GPS (trip stampé écarté)") {
                return ok
            }
        }

        // trip_id = courses GTFS BDD. Server R StopTimeList (Aimed) → match.
        // Exclure les courses déjà collées à un *autre* bus (2 véhicules collés).
        let dest = destinationHint
            ?? list.last?.stopPointName?.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trips.isEmpty,
           let gtfs = CitywaySDHVehicleMatching.matchGtfsTripId(
            stopTimeList: list,
            trips: trips,
            vehicleDirectionId: vehicle.directionId,
            destination: dest,
            now: now,
            excludingTripIds: claimedByOthers,
            vehicleCoordinate: vehicle.coordinate,
            stopCoordinatesByNormalizedName: stopCoords
           ), let ok = accept(gtfs, via: "Aimed StopTimeList ↔ horaires GTFS") {
            return ok
        }

        if let currentTripId, !currentTripId.isEmpty, !stopTimes.isEmpty, !list.isEmpty,
           !CitywaySDHVehicleMatching.isImplausibleOppositeTerminusTrip(
            stopTimeList: list,
            vehicleCoordinate: vehicle.coordinate,
            stopCoordinatesByNormalizedName: stopCoords,
            now: now
           ),
           !CitywaySDHVehicleMatching.isImplausibleFarFutureDepartureTrip(
            stopTimeList: list,
            vehicleCoordinate: vehicle.coordinate,
            stopCoordinatesByNormalizedName: stopCoords,
            now: now
           ),
           CitywaySDHVehicleMatching.stopTimeListMatchesStops(list, stops: stopTimes),
           let ok = accept(currentTripId, via: "course affichée (arrêts alignés)") {
            return ok
        }

        // Rien de fiable côté Server R : la position sur le parcours reste exploitable.
        if let gtfs = activeTripByGps(), let ok = accept(gtfs, via: "GPS (dernier recours)") {
            return ok
        }
        if let soon = imminentDepartureTrip(),
           let ok = accept(soon, via: "départ imminent depuis le terminus") {
            return ok
        }
        return nil
    }

    private func mapStops(from rows: [VehicleStopRow]) -> [MapStopItem] {
        rows.compactMap { row in
            guard let lat = row.lat, let lon = row.lon else { return nil }
            return MapStopItem(
                stopId: row.stopId ?? "",
                stopName: row.stopName,
                city: row.city,
                stopLat: lat,
                stopLon: lon,
                stopSequence: row.sequence,
                cityIsExplicit: GTFSAppSource.isEnabled(networkId: route.networkId)
            )
        }
    }

    private func primeSelectedTripMapOverlay(for vehicle: ActiveVehiclePosition) {
        let immediate = immediateStopsForSelectedVehicle(vehicle)
        let mapped = mapStops(from: immediate.rows)
        let keepsDeparture = mapped.count == immediate.rows.count
        if (immediate.isFullTrip && keepsDeparture) || isCompleteTripSeedForMap(mapped) {
            selectedTripStops = mapped
            selectedTripStopsAreFullTrip = immediate.isFullTrip && keepsDeparture
        } else if let tripId = vehicle.tripId,
                  let currentTripId,
                  SupabaseService.tripIdsMatch(currentTripId, tripId),
                  !stopTimes.isEmpty {
            // Course affichée dans la timeline : trip GTFS complet.
            let fromTimeline = Self.mapStops(from: stopTimes)
            selectedTripStops = fromTimeline
            selectedTripStopsAreFullTrip = fromTimeline.count == stopTimes.count
        } else {
            // StopTimeList tronquée / inconnue : garder allStops (pas de flash badges).
            selectedTripStops = []
            selectedTripStopsAreFullTrip = false
        }
        selectedTripShapes = []
        selectedTripShapeMatcher = nil
    }

    private func applySelectedTripMapOverlay(
        stops: [VehicleStopRow],
        tripShapes: [[CLLocationCoordinate2D]],
        allowDirectionsFallback: Bool = false,
        isFullTrip: Bool = false
    ) async {
        let tripStops = mapStops(from: stops)
        guard !tripStops.isEmpty else {
            // Interim sans coords : ne pas effacer l’overlay / allStops déjà visibles.
            return
        }
        selectedTripStops = tripStops
        // Un arrêt sans coordonnées disparaît de la carte : si c'est le premier,
        // la liste ne commence plus au départ de la course.
        selectedTripStopsAreFullTrip = isFullTrip && tripStops.count == stops.count
        if !tripShapes.isEmpty {
            // Nouveau tracé (1er load ou Directions → GTFS) : oublier une
            // abscisse trop ambitieuse, sinon le plancher anti-recul garde
            // Pont Royal / Verdun « franchis ».
            let shapesChanged = selectedTripShapes.isEmpty
                || selectedTripShapes.first?.count != tripShapes.first?.count
            if shapesChanged, let vehicle = liveSelectedVehicle {
                let tripId = citywayResolvedTripByVehicleId[vehicle.id]
                    ?? vehicle.tripId?.trimmingCharacters(in: .whitespacesAndNewlines)
                    ?? ""
                if !tripId.isEmpty {
                    TripShapeProgressStore.forget(
                        vehicleKey: vehicle.globalMapKey,
                        tripId: tripId
                    )
                }
            }
            selectedTripShapes = tripShapes
            rebuildSelectedTripShapeMatcher(stops: stops, shapes: tripShapes)
            return
        }
        // Pendant le fetch BDD : ne pas appeler Mapbox. `selectedTripShapes` vide
        // → `mapDisplayShapes` garde le tracé RPC déjà affiché (évite le flash Directions → GTFS).
        guard allowDirectionsFallback,
              selectedTripShapes.isEmpty,
              tripStops.count >= 2,
              RouteShapeGenerator.usesGeneratedShapes(networkId: route.networkId)
        else { return }

        let generation = selectedPanelLoadGeneration
        let stopCoords = tripStops.map(\.coordinate)
        let generated = await RouteShapeGenerator.generateFromCoordinates(stopCoords)
        // Un autre bus / un shape GTFS a pu arriver pendant Mapbox.
        guard generation == selectedPanelLoadGeneration, selectedTripShapes.isEmpty else { return }
        selectedTripShapes = [generated.count >= 2 ? generated : stopCoords]
        rebuildSelectedTripShapeMatcher(stops: stops, shapes: selectedTripShapes)
    }

    /// Indexe les arrêts du bus sélectionné sur son tracé : c'est ce qui permet
    /// aux pastilles de la carte et à la mini-timeline de dire « franchi » sur la
    /// distance réellement parcourue, et non sur les droites entre arrêts.
    private func rebuildSelectedTripShapeMatcher(
        stops: [VehicleStopRow],
        shapes: [[CLLocationCoordinate2D]]
    ) {
        guard !shapes.isEmpty, stops.count >= 2 else {
            selectedTripShapeMatcher = nil
            refreshSelectedVehicleProgress()
            return
        }
        let coords: [CLLocationCoordinate2D?] = stops.map { row in
            guard let lat = row.lat, let lon = row.lon else { return nil }
            return CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
        selectedTripShapeMatcher = TripShapeMatcher.best(shapes: shapes, stops: coords)
        refreshSelectedVehicleProgress()
    }

    private func clearSelectedTripMapOverlay() {
        selectedTripStops = []
        selectedTripStopsAreFullTrip = false
        selectedTripShapes = []
        selectedTripShapeMatcher = nil
        cachedSelectedShapeFix = nil
        cachedMapPassedStopIds = []
        cachedMapPassedTripKey = ""
    }

    /// Matcher **uniquement** sur le tracé de la course sélectionnée.
    ///
    /// Ne surtout pas retomber sur le tracé ligne (`shapes`) : sur l’A (aller-
    /// retour / branches), ce polyline place Pont Royal / Verdun « derrière » le
    /// bus alors qu’ils sont encore devant sur la course — la fiche horaires,
    /// elle, charge le shape trip et reste juste.
    private func ensureSelectedTripShapeMatcher() {
        if let matcher = selectedTripShapeMatcher,
           matcher.stopCount == selectedVehicleStops.count {
            return
        }
        guard !selectedTripShapes.isEmpty, selectedVehicleStops.count >= 2 else {
            selectedTripShapeMatcher = nil
            return
        }
        let coords: [CLLocationCoordinate2D?] = selectedVehicleStops.map { row in
            guard let lat = row.lat, let lon = row.lon else { return nil }
            return CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
        selectedTripShapeMatcher = TripShapeMatcher.best(
            shapes: selectedTripShapes,
            stops: coords
        )
    }

    /// Recalcule l'abscisse du bus et les pastilles noires. Mémorise la
    /// progression pour départager aller/retour — sans ça la carte replaçait le
    /// bus sur le segment montant et laissait blancs des arrêts déjà desservis
    /// (alors que `TimetableView` les grisait correctement).
    private func refreshSelectedVehicleProgress() {
        guard selectedVehicle != nil,
              let vehicle = liveSelectedVehicle,
              !selectedVehicleStops.isEmpty else {
            if cachedSelectedShapeFix != nil { cachedSelectedShapeFix = nil }
            if !cachedMapPassedStopIds.isEmpty { cachedMapPassedStopIds = [] }
            cachedMapPassedTripKey = ""
            return
        }

        // Pastilles carte = course du bus (mêmes `stopId-sequence` que le calcul).
        // Ne jamais coller une StopTimeList tronquée (1er = prochain arrêt).
        if selectedTripStops.isEmpty {
            let mapped = mapStops(from: selectedVehicleStops)
            if isCompleteTripSeedForMap(mapped) {
                selectedTripStops = mapped
                selectedTripStopsAreFullTrip = false
            }
        }

        ensureSelectedTripShapeMatcher()

        let tripId = citywayResolvedTripByVehicleId[vehicle.id]
            ?? vehicle.tripId?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? ""
        let tripKey = "\(vehicle.id)|\(tripId)"

        let fix: TripShapeFix? = {
            guard let matcher = selectedTripShapeMatcher,
                  matcher.stopCount == selectedVehicleStops.count,
                  let coord = vehicle.coordinate else { return nil }
            return matcher.fix(
                for: coord,
                expected: matcher.expectation(
                    vehicleKey: vehicle.globalMapKey,
                    tripId: tripId
                )
            )
        }()
        cachedSelectedShapeFix = fix

        // Trajet pas encore commencé : aucun arrêt passé.
        if isSelectedTripNotStarted {
            cachedMapPassedStopIds = []
            cachedMapPassedTripKey = tripKey
            return
        }

        if let fix, !tripId.isEmpty {
            let previous = TripShapeProgressStore.entry(
                vehicleKey: vehicle.globalMapKey, tripId: tripId
            )?.offset
            TripShapeProgressStore.remember(
                offset: fix.offset,
                servedStopFloor: fix.servedStopFloor,
                vehicleKey: vehicle.globalMapKey,
                tripId: tripId,
                allowFloorRetreat: previous.map { fix.offset + 80 < $0 } ?? false
            )
        }

        let anchored = VehicleInfoPanel.anchoredVehicle(
            vehicle,
            stops: selectedVehicleStops,
            stopTimeList: citywayStopTimes(for: vehicle),
            realtime: selectedVehicleRealtime
        )

        // Course terminée (terminus + retard + 60 s) : toutes les pastilles
        // noires, comme la timeline du panneau / TimetableView.
        if Self.isSelectedTripPastScheduledEnd(
            stops: selectedVehicleStops,
            realtime: selectedVehicleRealtime
        ) {
            var all = Set<String>()
            for stop in selectedVehicleStops {
                guard let stopId = stop.stopId, !stopId.isEmpty else { continue }
                all.insert("\(stopId)-\(stop.sequence)")
            }
            replaceMapPassedIds(all, tripKey: tripKey)
            return
        }

        // Même règle que le panneau / TimetableView : `hasPassed` du tracé
        // prime. Pas d'union index agressive (offsets non monotones → pastilles
        // noires devant le bus). Pas d'expansion par stopId seul.
        let passed: Set<String>
        if let fix, fix.matches(stopCount: selectedVehicleStops.count) {
            passed = Self.mapPassedIdsFromShape(
                stops: selectedVehicleStops,
                fix: fix,
                vehicle: anchored
            )
        } else {
            passed = Self.mapPassedIdsFromAnchor(
                stops: selectedVehicleStops,
                vehicle: anchored,
                realtime: selectedVehicleRealtime
            )
        }

        // Plancher léger : on ne retire un noir que s'il n'est plus dans le
        // calcul **et** qu'il est devant le prochain arrêt (corrige un saut
        // GPS trop ambitieux). Derrière le bus, on garde le noir.
        commitMapPassedIds(passed, tripKey: tripKey, stops: selectedVehicleStops, fix: fix)
    }

    /// Pastilles via abscisse tracé (`hasPassed`), plafonnées par le GPS réel
    /// pour ne pas noircir devant l'icône bus quand le matching avance trop.
    private static func mapPassedIdsFromShape(
        stops: [VehicleStopRow],
        fix: TripShapeFix,
        vehicle: ActiveVehiclePosition
    ) -> Set<String> {
        let rawTarget = fix.nextStopIndex ?? stops.count
        // Bus encore au poteau du précédent → ne pas noircir cet arrêt.
        let shapeTarget: Int = {
            guard rawTarget > 0,
                  let prev = stops[safe: rawTarget - 1],
                  let coord = vehicle.coordinate,
                  let lat = prev.lat, let lon = prev.lon else { return rawTarget }
            let d = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                .distance(from: CLLocation(latitude: lat, longitude: lon))
            if d < 40 { return rawTarget - 1 }
            return rawTarget
        }()

        // Plafond GPS : l'arrêt le plus proche du bus (à vol d'oiseau) borne
        // les noirs — le tracé peut snaper trop loin sur un demi-tour.
        let gpsCap = mapGpsPassedCapIndex(stops: stops, vehicle: vehicle)
        let target = min(shapeTarget, gpsCap ?? shapeTarget)

        var passed = Set<String>()
        for idx in stops.indices {
            guard let stop = stops[safe: idx],
                  let stopId = stop.stopId, !stopId.isEmpty else { continue }
            // Jamais devant le plafond GPS / shape.
            guard target > 0, idx < target else { continue }
            if let shapePassed = fix.hasPassed(stopIndex: idx) {
                if shapePassed { passed.insert("\(stopId)-\(stop.sequence)") }
                continue
            }
            // Pas d'abscisse → repli index sous le plafond.
            passed.insert("\(stopId)-\(stop.sequence)")
        }
        return passed
    }

    /// Index max exclusif pour les pastilles noires selon le GPS (arrêt le
    /// plus proche). `nil` si GPS inconnu.
    private static func mapGpsPassedCapIndex(
        stops: [VehicleStopRow],
        vehicle: ActiveVehiclePosition
    ) -> Int? {
        guard let coord = vehicle.coordinate else { return nil }
        let loc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        var best: (idx: Int, dist: CLLocationDistance)?
        for (idx, stop) in stops.enumerated() {
            guard let lat = stop.lat, let lon = stop.lon else { continue }
            let d = loc.distance(from: CLLocation(latitude: lat, longitude: lon))
            if best.map({ d < $0.dist }) ?? true {
                best = (idx, d)
            }
        }
        guard let best else { return nil }
        // Encore collé à l'arrêt → cet index n'est pas passé.
        if best.dist < 40 { return best.idx }
        // En approche / entre deux : on peut noircir jusqu'à best (exclus si
        // on n'a pas clairement quitté), ou best+1 si on a quitté le poteau
        // vers le suivant.
        if VehicleInfoPanel.hasLeftStop(best.idx, stops: stops, coordinate: coord) {
            return min(best.idx + 1, stops.count)
        }
        return best.idx
    }

    /// Sans tracé : index ancré + `stopPassedOnTrip` (pas d'OR agressif).
    private static func mapPassedIdsFromAnchor(
        stops: [VehicleStopRow],
        vehicle: ActiveVehiclePosition,
        realtime: TripRealtimeSnapshot?
    ) -> Set<String> {
        let target = mapFallbackTargetIndex(stops: stops, vehicle: vehicle, realtime: realtime)
        var passed = Set<String>()
        for (idx, stop) in stops.enumerated() {
            guard let stopId = stop.stopId, !stopId.isEmpty else { continue }
            let byIndex = target > 0 && idx < target
            let byLogic = VehicleInfoPanel.stopPassedOnTrip(
                stop,
                stops: stops,
                vehicle: vehicle,
                realtime: realtime,
                shapeFix: nil
            )
            // Les deux doivent être d'accord — évite de noircir un arrêt futur
            // sur un Order Server R en avance.
            if byIndex && byLogic {
                passed.insert("\(stopId)-\(stop.sequence)")
            }
        }
        return passed
    }

    /// Remplace le cache (changement de course / trajet fini).
    private func replaceMapPassedIds(_ ids: Set<String>, tripKey: String) {
        cachedMapPassedTripKey = tripKey
        cachedMapPassedStopIds = ids
    }

    /// Met à jour les pastilles avec un plancher anti-recul **borné** :
    /// on conserve un noir seulement s'il reste derrière le prochain arrêt.
    private func commitMapPassedIds(
        _ newlyPassed: Set<String>,
        tripKey: String,
        stops: [VehicleStopRow],
        fix: TripShapeFix?
    ) {
        if cachedMapPassedTripKey != tripKey {
            cachedMapPassedTripKey = tripKey
            cachedMapPassedStopIds = newlyPassed
            return
        }

        let target = fix?.nextStopIndex ?? newlyPassed.count
        var merged = newlyPassed
        // Garder les noirs précédents uniquement s'ils sont encore « derrière »
        // le prochain arrêt courant (index < target).
        if target > 0 {
            for prev in cachedMapPassedStopIds where !merged.contains(prev) {
                guard let idx = stops.firstIndex(where: {
                    guard let sid = $0.stopId, !sid.isEmpty else { return false }
                    return "\(sid)-\($0.sequence)" == prev
                }) else { continue }
                if idx < target {
                    merged.insert(prev)
                }
            }
        }
        cachedMapPassedStopIds = merged
    }

    /// Terminus (+ retard arrêt/trip) dépassé de plus de 60 s — réf. TimetableView
    /// `isCurrentTripPastScheduledEnd` (retard inclus : +15 min ne termine pas trop tôt).
    private static func isSelectedTripPastScheduledEnd(
        stops: [VehicleStopRow],
        realtime: TripRealtimeSnapshot?
    ) -> Bool {
        guard let last = stops.last,
              let base = last.scheduledDepartureDate(referenceDate: Date())
        else { return false }
        let delayMin: Int = {
            if let stopDelay = realtime?.stopOnlyDelayMinutes(
                stopId: last.stopId,
                stopSequence: last.sequence
            ), stopDelay != 0 {
                return stopDelay
            }
            return realtime?.tripDelayMinutes ?? 0
        }()
        let effectiveEnd = base.addingTimeInterval(Double(delayMin * 60))
        return Date().timeIntervalSince(effectiveEnd) > 60
    }

    /// Index cible sans tracé : séquence ancrée, sinon premier non passé.
    private static func mapFallbackTargetIndex(
        stops: [VehicleStopRow],
        vehicle: ActiveVehiclePosition,
        realtime: TripRealtimeSnapshot?
    ) -> Int {
        if let seq = vehicle.stopSequence,
           let idx = stops.firstIndex(where: { $0.sequence == seq }) {
            return idx
        }
        if let vid = vehicle.stopId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !vid.isEmpty,
           let idx = stops.firstIndex(where: { ($0.stopId ?? "") == vid }) {
            return idx
        }
        if let idx = stops.firstIndex(where: {
            !VehicleInfoPanel.stopPassedOnTrip(
                $0,
                stops: stops,
                vehicle: vehicle,
                realtime: realtime,
                shapeFix: nil
            )
        }) {
            return idx
        }
        return stops.count
    }

    /// Aligné Android `isVehicleStopPassedOnTrip` / timeline horaires GPS-first.
    private func isVehicleStopPassed(
        _ stop: VehicleStopRow,
        vehicle: ActiveVehiclePosition,
        shapeFix: TripShapeFix?
    ) -> Bool {
        VehicleInfoPanel.stopPassedOnTrip(
            stop,
            stops: selectedVehicleStops,
            vehicle: vehicle,
            realtime: selectedVehicleRealtime,
            shapeFix: shapeFix
        )
    }

    private func vehicleDelayMinutes(at stop: VehicleStopRow) -> Int? {
        if let sid = stop.stopId, let d = selectedVehicleRealtime?.delayByStopId[sid] { return d }
        return selectedVehicleRealtime?.delayByStopSequence[stop.sequence]
            ?? selectedVehicleRealtime?.tripDelayMinutes
    }

    /// Ville affichée comme dans la timeline (`TimetableViewModel.cityLabel`).
    private func cityFor(_ stop: MapStopItem) -> String? {
        // 1. Propagation sur la course courante (StopTimeEntry inclut stopDesc)
        if let idx = stopTimes.firstIndex(where: { ($0.stopId ?? "") == stop.stopId }),
           let city = TimetableStopCity.propagated(for: stopTimes)[idx] {
            return city
        }
        // 2. Propagation sur tous les arrêts visibles sur la carte (city depuis l'API)
        if let city = TimetableStopCity.label(for: stop, in: allStops) {
            return city
        }
        // 3. Propagation sur les arrêts ordonnés du trip le plus long
        return TimetableStopCity.label(for: stop, in: tripStopsForCity)
    }

    private func stopSelectionFooter(_ stop: MapStopItem) -> some View {
        let accent = route.badgeColor.darken(by: 0.12)
        let city = selectedStopCity
        let isSuppressed = mapNotServedStopIds.contains(stop.stopId)
            || mapNotServedStopOccurrences.contains(.init(stopId: stop.stopId, sequence: stop.stopSequence))

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(stop.stopName)
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(accent)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)

                    if let city, !city.isEmpty, city != stop.stopName {
                        Text(city)
                            .font(.system(size: 11).italic())
                            .foregroundStyle(Color(.tertiaryLabel))
                            .lineLimit(1)
                    }

                    if isSuppressed {
                        Text("Arrêt non desservi")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color.red)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.red.opacity(0.12))
                            .padding(.top, 4)
                    }

                    if !selectedStopConnections.isEmpty {
                        RouteMapConnectionBadgesRow(connections: selectedStopConnections)
                            .padding(.top, 6)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button(action: dismissStopSelection) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                        .background(Color(.systemGray5).opacity(0.75), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Fermer")
            }

            Button {
                guard !stop.stopId.isEmpty else { return }
                showStopSchedule = true
            } label: {
                Text("Voir les horaires")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(accent.readableTextColor)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(accent)
            }
            .buttonStyle(.plain)
            .disabled(stop.stopId.isEmpty)
            .padding(.top, 16)
            .accessibilityLabel("Voir les horaires")
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.systemBackground).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color(.separator))
                .frame(height: 1 / UIScreen.main.scale)
        }
    }

    private func dismissStopSelection() {
        withAnimation(.spring(response: 0.3)) {
            selectedStop = nil
            selectedStopCity = nil
            selectedStopConnections = []
        }
    }

    private func dismissVehicleSelection() {
        withAnimation(.spring(response: 0.3)) {
            selectedVehicle = nil
            vehicleStopsSheet = nil
            clearSelectedTripMapOverlay()
        }
    }

    private func loadSelectedStopDetails(_ stop: MapStopItem) async {
        if selectedStopCity == nil {
            let rpcCity: String? = try? await SupabaseService.shared.rpcOne(
                "get_city_at_point",
                params: ["p_lat": stop.stopLat, "p_lon": stop.stopLon]
            )
            if selectedStop?.id == stop.id,
               let city = rpcCity, !city.isEmpty, city != stop.stopName {
                selectedStopCity = city
            }
        }

        let connections = await fetchStopConnections(for: stop.stopId)
        mergeMapConnections([stop.stopId: connections])
        if selectedStop?.id == stop.id {
            selectedStopConnections = connections
        }
    }

    private func fetchStopConnections(for stopId: String) async -> [StopConnectionLine] {
        do {
            if try await GTFSAppSource.resolve(networkId: route.networkId) {
                let rows = try await GTFSAppDataService.shared.stopRoutes(networkId: route.networkId, stopId: stopId)
                return BusRouteDisplaySort.sortedForDisplay(rows.filter { BusRouteDisplaySort.isRouteVisible($0) && $0.routeId != route.routeId })
                    .map { StopConnectionLine(routeId: $0.routeId, displayName: $0.routeShortName ?? $0.routeId, routeColorHex: $0.routeColor) }
            }
        } catch { return [] }
        struct RouteRow: Decodable {
            let routeId: String?
            let routeShortName: String?
            let routeColor: String?
            let routeType: Int?
            let routeLongName: String?
            let routeDesc: String?
        }
        guard !stopId.isEmpty,
              let rows: [RouteRow] = try? await SupabaseService.shared.rpc(
                "stopmap_get_routes",
                params: ["p_network_id": route.networkId, "p_stop_id": stopId]
              ) else { return [] }

        var seen = Set<String>()
        return rows.compactMap { row -> StopConnectionLine? in
            guard let routeId = row.routeId, !routeId.isEmpty else { return nil }
            if routeId == route.routeId { return nil }

            let haystack = [row.routeShortName, row.routeLongName, row.routeDesc]
                .compactMap { $0?.folding(options: .diacriticInsensitive, locale: .current).lowercased() }
                .joined(separator: " ")
            let isOnDemand = row.routeType == 715
                || haystack.contains("transport a la demande")
                || haystack.contains("transport à la demande")
                || haystack.contains("tad")
            if isOnDemand { return nil }

            let name = (row.routeShortName?.isEmpty == false ? (row.routeShortName ?? routeId) : routeId)
            if name.count > 8 { return nil }
            guard seen.insert(routeId).inserted else { return nil }
            return StopConnectionLine(
                routeId: routeId,
                displayName: name,
                routeColorHex: row.routeColor
            )
        }
        .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    private func vehicleSelectionFooterCloseButton() -> some View {
        Button(action: dismissVehicleSelection) {
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
                .background(Color(.systemGray5).opacity(0.75), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Fermer")
    }

    private func vehicleDepotDestination(for vehicle: ActiveVehiclePosition) -> String? {
        CitywayDepotDestination.name(from: citywayDestinationByVehicleId[vehicle.id]
            ?? citywayStopTimes(for: vehicle).last?.stopPointName)
    }

    private func vehicleDestinationName(for vehicle: ActiveVehiclePosition) -> String {
        if let depot = vehicleDepotDestination(for: vehicle) { return depot }
        if let lastStop = selectedVehicleStops.last?.stopName, !lastStop.isEmpty {
            return lastStop
        }
        if let tripId = vehicle.tripId,
           let currentTripId,
           SupabaseService.tripIdsMatch(tripId, currentTripId),
           !directionName.isEmpty {
            return directionName
        }
        if vehiclePanelLoading { return "…" }
        if !directionName.isEmpty { return directionName }
        return "…"
    }

    /// Le trajet du vehicle selectionne n'a pas encore commence (pause terminus).
    private var isSelectedTripNotStarted: Bool {
        guard let firstStop = selectedVehicleStops.first,
              let dep = firstStop.scheduledDepartureDate(referenceDate: Date()) else { return false }
        let delayMin = selectedVehicleRealtime?.tripDelayMinutes ?? 0
        let effective = dep.addingTimeInterval(Double(delayMin * 60))
        guard Date() < effective else { return false }
        // Départ annoncé loin alors que le bus est ailleurs sur la ligne : course
        // mal rattachée, ne pas afficher de compte à rebours de départ.
        if effective.timeIntervalSinceNow > 3_600,
           let coord = liveSelectedVehicle?.coordinate,
           let lat = firstStop.lat, let lon = firstStop.lon {
            let d = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                .distance(from: CLLocation(latitude: lat, longitude: lon))
            if d > 400 { return false }
        }
        return true
    }

    /// Minutes avant le 1er départ (théorique + retard trip) pour le badge.
    private var selectedTripMinutesUntilDeparture: Int? {
        Self.minutesUntilFirstDeparture(
            stops: selectedVehicleStops,
            tripDelayMinutes: selectedVehicleRealtime?.tripDelayMinutes ?? 0
        )
    }

    static func minutesUntilFirstDeparture(
        stops: [VehicleStopRow],
        tripDelayMinutes: Int,
        now: Date = Date()
    ) -> Int? {
        guard let first = stops.first,
              let dep = first.scheduledDepartureDate(referenceDate: now) else { return nil }
        let effective = dep.addingTimeInterval(Double(tripDelayMinutes * 60))
        let mins = Int(ceil(effective.timeIntervalSince(now) / 60.0))
        return mins
    }

    /// Retire les pics de retard API aberrants avant affichage / plafond timeline.
    /// Partagé avec le plan interactif (`NetworkInteractiveMapView`).
    static func sanitizedRealtime(
        _ snapshot: TripRealtimeSnapshot?,
        stops: [VehicleStopRow]
    ) -> TripRealtimeSnapshot? {
        guard let snapshot else { return nil }
        if snapshot.sourceName == "IDFM GTFS-RT" {
            return snapshot.isFresh() ? snapshot : nil
        }
        guard !stops.isEmpty else { return snapshot }
        var bySeq = snapshot.delayByStopSequence
        var byId = snapshot.delayByStopId
        let trip = TripRealtimeDelaySanitizer.sanitize(
            delayByStopSequence: &bySeq,
            delayByStopId: &byId,
            vehicleStops: stops,
            tripDelayMinutes: snapshot.tripDelayMinutes,
            skippedStopSequences: Set(
                snapshot.skippedByStopSequence.compactMap { $0.value ? $0.key : nil }
            ),
            skippedStopIds: Set(
                snapshot.skippedByStopId.compactMap { $0.value ? $0.key : nil }
            )
        )
        return TripRealtimeSnapshot(
            tripDelayMinutes: trip,
            delayByStopId: byId,
            delayByStopSequence: bySeq,
            skippedByStopId: snapshot.skippedByStopId,
            skippedByStopSequence: snapshot.skippedByStopSequence,
            tripCanceled: snapshot.tripCanceled, observedAt: snapshot.observedAt, sourceName: snapshot.sourceName,
            expiresAt: snapshot.expiresAt,
            arrivalDelayByStopId: snapshot.arrivalDelayByStopId,
            arrivalDelayByStopSequence: snapshot.arrivalDelayByStopSequence
        )
    }

    /// Nom d'arrêt courant pour le badge « à l'arrêt » (séquence / stop_id / Server R / GPS).
    private func vehicleAtStopName(for vehicle: ActiveVehiclePosition) -> String? {
        let raw = vehicle.currentStatus?.uppercased() ?? ""
        let isStopped = raw.contains("STOPPED_AT") || raw == "STOPPED" || raw == "1"
        guard isStopped else { return nil }

        // Boucle : avant départ, collé au 1er arrêt (Départ) pas à Arrivée.
        if isSelectedTripNotStarted,
           let first = selectedVehicleStops.first,
           !first.stopName.isEmpty,
           let coord = vehicle.coordinate,
           let lat = first.lat, let lon = first.lon {
            let d = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                .distance(from: CLLocation(latitude: lat, longitude: lon))
            if d < 150 { return first.stopName }
        }

        // Même ordre que `panelAtStopName` : le GPS d'abord. Les séquences Server R
        // et GTFS n'ont pas la même base (la `StopTimeList` ne contient que les
        // arrêts restants), donc y chercher `stopSequence` désignait un arrêt situé
        // plus loin sur le trajet (« Longue Haye » au lieu de « Vivaldi »).
        let loc = vehicle.coordinate.map {
            CLLocation(latitude: $0.latitude, longitude: $0.longitude)
        }
        if let loc {
            var best: (name: String, d: CLLocationDistance)?
            func consider(_ name: String, _ lat: Double?, _ lon: Double?) {
                guard let lat, let lon, !name.isEmpty else { return }
                let d = loc.distance(from: CLLocation(latitude: lat, longitude: lon))
                if d < 150, best == nil || d < best!.d { best = (name, d) }
            }
            for stop in selectedVehicleStops { consider(stop.stopName, stop.lat, stop.lon) }
            // Arrêts de la ligne en repli : la modal peut encore être en chargement.
            if best == nil {
                for stop in allStops { consider(stop.stopName, stop.stopLat, stop.stopLon) }
            }
            if let best { return best.name }
        }
        // Nom Server R : le 1er élément de `StopTimeList` est le prochain arrêt dès
        // que l'arrêt courant en a été retiré — ne l'annoncer que si le bus s'y
        // trouve vraiment, sinon le badge nommait l'arrêt suivant.
        if let name = citywayStopTimes(for: vehicle).first?.stopPointName?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty {
            let normalized = CitywaySDHTimelineAnchor.normalizeStopName(name)
            let known = allStops.first {
                CitywaySDHTimelineAnchor.normalizeStopName($0.stopName) == normalized
            }
            if let loc, let known {
                let d = loc.distance(
                    from: CLLocation(latitude: known.stopLat, longitude: known.stopLon)
                )
                if d < 200 { return name }
            } else {
                return name
            }
        }
        if let seq = vehicle.stopSequence,
           let hit = selectedVehicleStops.first(where: { $0.sequence == seq }),
           !hit.stopName.isEmpty {
            return hit.stopName
        }
        if let sid = vehicle.stopId?.trimmingCharacters(in: .whitespacesAndNewlines), !sid.isEmpty,
           let hit = selectedVehicleStops.first(where: {
               guard let id = $0.stopId else { return false }
               return id == sid || id.hasSuffix(sid) || sid.hasSuffix(id)
           }),
           !hit.stopName.isEmpty {
            return hit.stopName
        }
        return nil
    }

    private func vehicleSelectionFooter(_ vehicle: ActiveVehiclePosition) -> some View {
        // `badgeColor` est déjà la couleur ligne officielle — pas de darken supplémentaire.
        let accent = route.badgeColor
        let destination = vehicleDestinationName(for: vehicle)
        let isDepot = vehicleDepotDestination(for: vehicle) != nil
        let vehicleLabel = vehicle.vehicleLabel ?? vehicle.vehicleId
        let brand = selectedVehicleDetails?.brandModelLabel

        return VStack(alignment: .leading, spacing: 0) {
            // Haut — infos véhicule + MAJ à part
            HStack(alignment: .top, spacing: 10) {
                LinesRouteBadge(
                    label: IDFMTransportSource.matches(route.networkId)
                        ? IDFMTransportSource.badgeLabel(for: route) : route.displayName,
                    backgroundColor: accent,
                    textColor: accent.readableTextColor,
                    mode: IDFMTransportSource.badgeMode(for: route)
                )

                VStack(alignment: .leading, spacing: 2) {
                    if let brand {
                        Text(brand)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(Color(.label))
                            .lineLimit(1)
                    } else if vehiclePanelLoading {
                        Text("Chargement…")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Color(.tertiaryLabel))
                    } else if vehicleLabel == nil {
                        Text("Véhicule")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(Color(.label))
                    }

                    if let vehicleLabel {
                        VehicleNumberBadge(number: vehicleLabel)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                vehicleSelectionFooterCloseButton()
            }

            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("Vers")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color(.secondaryLabel))
                Text(destination.uppercased(with: Locale(identifier: "fr_FR")))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color(.label))
                    .lineLimit(2)
                    .minimumScaleFactor(0.88)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 14)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Destination \(destination)")

            VStack(alignment: .leading, spacing: 6) {
                if !isDepot {
                    HStack(spacing: 8) {
                        VehicleMotionStatusBadge(
                            vehicle: vehicle,
                            atStopName: vehicleAtStopName(for: vehicle),
                            tripNotStarted: isSelectedTripNotStarted,
                            minutesUntilDeparture: selectedTripMinutesUntilDeparture
                        )
                        if RouteShapeProximity.shouldShowDeviationBadge(
                            coordinate: vehicle.coordinate,
                            shapes: mapDisplayShapes,
                            vehicle: vehicle,
                            stops: selectedVehicleStops
                        ) {
                            VehicleDeviationBadge()
                        }
                        Spacer(minLength: 0)
                    }
                }
                VehicleLastPositionBadge(vehicle: vehicle, capsule: false)
            }
            .padding(.top, 10)

            if !isDepot {
                Button {
                    guard let selection = selectedVehicle else { return }
                    // Cache déjà chaud : la sheet lit `cachedSelectedShapeFix` sans
                    // reprojeter le tracé au moment du tap.
                    vehicleStopsSheet = selection
                    // Si le 1er load a raté (terminus / trip pas encore résolu), relancer.
                    if selectedVehicleStops.isEmpty, !vehiclePanelLoading,
                       let vehicle = liveSelectedVehicle {
                        Task { await loadSelectedVehicleDetails(vehicle) }
                    }
                } label: {
                    ZStack {
                        Text("VOIR LE TRAJET")
                            .font(.system(size: 17, weight: .bold))
                            .frame(maxWidth: .infinity)
                        HStack {
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 14, weight: .bold))
                        }
                    }
                    .foregroundStyle(accent.readableTextColor)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
                    .background(accent)
                }
                .buttonStyle(.plain)
                .padding(.top, 16)
                .accessibilityLabel("Voir le trajet")
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.systemBackground).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color(.separator))
                .frame(height: 1 / UIScreen.main.scale)
        }
    }

    private func focusOnUserLocation() {
        if !CLLocationManager.locationServicesEnabled() {
            locationHelpAlert = .servicesDisabled
            return
        }

        switch locationService.authorizationStatus {
        case .denied, .restricted:
            locationHelpAlert = .denied
            return
        case .notDetermined:
            // Dialogue système iOS — recentrer dès l’acceptation.
            pendingUserLocationCenter = true
            locationService.requestWhenInUseAuthorizationIfNeeded()
            return
        case .authorizedWhenInUse, .authorizedAlways:
            break
        @unknown default:
            break
        }

        locationService.startUpdating()

        if let userLocation = locationService.location {
            pendingUserLocationCenter = false
            centerMapOnUserLocation(userLocation)
        } else {
            // 1er fix async — recentrer dès que la position arrive.
            pendingUserLocationCenter = true
            locationService.requestSingleLocation()
        }
    }

    private func centerMapOnUserLocation(_ userLocation: CLLocation) {
        let userCoordinate = userLocation.coordinate
        mapFocusPreserveSpan = false
        mapCenterSpanMeters = Self.userLocationSpanMeters
        mapFocusGeneration += 1
        centerOnCoordinate = userCoordinate

        let nearest = allStops
            .map { stop -> NearbyMapStop in
                let stopLoc = CLLocation(latitude: stop.stopLat, longitude: stop.stopLon)
                return NearbyMapStop(stop: stop, distance: stopLoc.distance(from: userLocation))
            }
            .sorted { $0.distance < $1.distance }
            .prefix(5)

        withAnimation(.easeInOut(duration: 0.2)) {
            selectedStop = nil
            selectedStopCity = nil
            selectedStopConnections = []
            selectedVehicle = nil
            vehicleStopsSheet = nil
            clearSelectedTripMapOverlay()
            nearbyStops = Array(nearest)
        }
    }

    private func formatDistance(_ value: CLLocationDistance) -> String {
        if value < 1000 {
            return "\(Int(value.rounded())) m"
        }
        return String(format: "%.1f km", value / 1000)
    }
}

private enum LocationHelpAlert {
    case servicesDisabled
    case denied

    var title: String {
        switch self {
        case .servicesDisabled: return "GPS désactivé"
        case .denied: return "Localisation refusée"
        }
    }

    var message: String {
        switch self {
        case .servicesDisabled:
            return "Activez les services de localisation dans Réglages pour vous positionner sur la carte."
        case .denied:
            return "Vous avez refusé l’accès à votre position. Autorisez-le dans Réglages pour vous localiser sur la carte."
        }
    }
}

struct NearbyMapStop: Identifiable {
    var id: String { stop.id }
    let stop: MapStopItem
    let distance: CLLocationDistance
}

// MARK: - Connection badges (flat, réf. Bus Connect RN)

struct RouteMapConnectionBadgesRow: View {
    let connections: [StopConnectionLine]
    var maxBadges: Int = 8

    var body: some View {
        let shown = Array(connections.prefix(maxBadges))
        let extra = max(0, connections.count - shown.count)

        // Mini carrés — réf. BusConnect-RN `ConnectionBadge` mini + min width.
        RouteMapConnectionFlowLayout(spacing: 3) {
            ForEach(shown) { line in
                Text(line.displayName)
                    .font(.system(size: 8, weight: .bold, design: .rounded))
                    .foregroundStyle(line.badgeTextColor)
                    .padding(.horizontal, 3)
                    .padding(.vertical, 0)
                    .frame(minWidth: 20, minHeight: 12)
                    .background(line.badgeColor, in: Rectangle())
            }
            if extra > 0 {
                Text("+\(extra)")
                    .font(.system(size: 8, weight: .bold, design: .rounded))
                    .foregroundStyle(Color(.secondaryLabel))
                    .padding(.horizontal, 3)
                    .padding(.vertical, 0)
                    .frame(minWidth: 20, minHeight: 12)
                    .background(Color(.tertiarySystemFill), in: Rectangle())
            }
        }
    }
}

struct RouteMapConnectionFlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = computeRows(proposal: proposal, subviews: subviews)
        let height = rows.map { row in
            row.map { subviews[$0].sizeThatFits(.unspecified).height }.max() ?? 0
        }
        .reduce(0) { $0 + $1 } + max(0, CGFloat(rows.count - 1)) * spacing
        return CGSize(width: proposal.width ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = computeRows(proposal: proposal, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            let heights = row.map { subviews[$0].sizeThatFits(.unspecified).height }
            let rowHeight = heights.max() ?? 0
            var x = bounds.minX
            for index in row {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (rowHeight - size.height) / 2),
                    proposal: ProposedViewSize(size)
                )
                x += size.width + spacing
            }
            y += rowHeight + spacing
        }
    }

    private func computeRows(proposal: ProposedViewSize, subviews: Subviews) -> [[Int]] {
        let maxWidth = proposal.width ?? .infinity
        var rows: [[Int]] = [[]]
        var x: CGFloat = 0
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            if !rows[rows.count - 1].isEmpty, x + size.width > maxWidth {
                rows.append([])
                x = 0
            }
            rows[rows.count - 1].append(index)
            x += size.width + spacing
        }
        return rows
    }
}

// MARK: - UIViewRepresentable

struct BusRouteMapView: UIViewRepresentable {
    /// Interpolation linéaire entre deux positions (comme plan interactif ligne, ~2 s).
    private static let vehiclePositionAnimationDuration: TimeInterval = 2.0

    let stops: [MapStopItem]
    /// Rangs, dans `stops`, des arrêts affichés en terminus (gros point + badge).
    let terminusStopIndices: Set<Int>
    let shapes: [[CLLocationCoordinate2D]]
    let bootstrapCoordinates: [CLLocationCoordinate2D]
    let vehicles: [ActiveVehiclePosition]
    let vehicleTypesMap: [String: String]
    let routeColor: Color
    let routeType: Int
    let selectedStopId: String?
    let selectedVehicleId: String?
    let passedStopIds: Set<String>
    let suppressedStopIds: Set<String>
    let suppressedStopOccurrences: Set<PublishedGTFSMapSuppression.Occurrence>
    let disruptionSkippedStops: OiseMobDisruptionSkippedStops
    var connectionsByStopId: [String: [StopConnectionLine]] = [:]
    let centerOnCoordinate: CLLocationCoordinate2D?
    var centerRegionSpanMeters: CLLocationDistance = 1100
    var mapFocusGeneration: Int = 0
    /// Si vrai, recentrage sans `setRegion` (conserve le zoom utilisateur).
    var mapFocusPreserveSpan: Bool = false
    var mapCenterBottomInset: CGFloat = 0
    var mapFocusPointY: CGFloat? = nil
    var zoomToken: Int = 0
    var zoomIn: Bool = true
    let onSelectStop: (MapStopItem) -> Void
    let onSelectVehicle: (ActiveVehiclePosition) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(routeColor: routeColor,
                    onSelectStop: onSelectStop, onSelectVehicle: onSelectVehicle)
    }

    func makeUIView(context: Context) -> MKMapView {
        context.coordinator.isMapLive = true
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsUserLocation = true
        map.showsCompass = true
        map.pointOfInterestFilter = .excludingAll
        map.mapType = .mutedStandard

        // Pas d’annotations ici : updateUIView les ajoute après layout (freeze iOS 18).
        let bootstrap = bootstrapCoordinates
        let focusGeneration = mapFocusGeneration
        let spanMeters = centerRegionSpanMeters
        let bottomInset = mapCenterBottomInset
        let focusPointY = mapFocusPointY
        let centerTarget = centerOnCoordinate

        DispatchQueue.main.async {
            guard map.delegate === context.coordinator, context.coordinator.isMapLive else { return }
            if let target = centerTarget {
                context.coordinator.performProgrammaticRegionChange(on: map) {
                    context.coordinator.center(
                        on: target,
                        mapView: map,
                        bottomInset: bottomInset,
                        focusPointY: focusPointY,
                        spanMeters: spanMeters,
                        animated: false
                    )
                }
                context.coordinator.didApplyInitialCamera = true
                context.coordinator.lastMapFocusGeneration = focusGeneration
            } else if !bootstrap.isEmpty, !context.coordinator.didApplyInitialCamera {
                context.coordinator.performProgrammaticRegionChange(on: map) {
                    MapCameraFit.apply(to: map, coordinates: bootstrap)
                }
                context.coordinator.didApplyInitialCamera = true
            }
        }
        context.coordinator.weakMapView = map
        context.coordinator.selectedVehicleId = selectedVehicleId
        context.coordinator.startHeadingUpdates()
        return map
    }

    static func dismantleUIView(_ uiView: MKMapView, coordinator: Coordinator) {
        coordinator.isMapLive = false
        coordinator.cancelPendingWork()
        uiView.delegate = nil
    }

    private var hasExplicitMapFocus: Bool {
        // Véhicule sélectionné : ne pas `fitRegion` quand le tracé du trajet arrive
        // (sinon la carte saute pour cadrer toute la ligne).
        centerOnCoordinate != nil || mapFocusGeneration > 0 || selectedVehicleId != nil
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        guard context.coordinator.isMapLive else { return }
        // Layout pas prêt : rejouer plus tard (sinon pins absents jusqu’à un geste).
        guard map.bounds.width > 1, map.bounds.height > 1 else {
            context.coordinator.scheduleBoundsRetry {
                self.updateUIView(map, context: context)
            }
            return
        }
        context.coordinator.cancelBoundsRetry()

        context.coordinator.selectedVehicleId = selectedVehicleId
        context.coordinator.selectedStopId = selectedStopId
        context.coordinator.passedStopIds = passedStopIds
        context.coordinator.suppressedStopIds = suppressedStopIds
        context.coordinator.suppressedStopOccurrences = suppressedStopOccurrences
        context.coordinator.disruptionSkippedStops = disruptionSkippedStops
        context.coordinator.connectionsByStopId = connectionsByStopId

        let shapesKey = Self.syncKey(for: shapes)
        if shapesKey != context.coordinator.lastShapesSyncKey {
            context.coordinator.lastShapesSyncKey = shapesKey
            if shapes.isEmpty {
                map.removeOverlays(map.overlays)
            } else {
                drawShapes(on: map)
                // Uniquement le 1er cadrage — pas de re-fit au dismiss bus
                // (retour overlay trajet → ligne complète = dézoom indésirable).
                if !context.coordinator.didApplyInitialCamera && !hasExplicitMapFocus {
                    context.coordinator.performProgrammaticRegionChange(on: map) {
                        fitRegion(on: map)
                    }
                    context.coordinator.didApplyInitialCamera = true
                }
            }
        }

        let stopsKey = Self.syncKey(for: stops)
        let terminusKey = terminusStopIndices.sorted().map(String.init).joined(separator: ",")
        if stopsKey != context.coordinator.lastStopsSyncKey
            || terminusKey != context.coordinator.lastTerminusSyncKey {
            context.coordinator.lastStopsSyncKey = stopsKey
            context.coordinator.lastTerminusSyncKey = terminusKey
            if stops.isEmpty {
                map.removeAnnotations(map.annotations.filter { $0 is BusStopAnnotation })
            } else {
                addAnnotations(to: map)
                if !context.coordinator.didApplyInitialCamera && !hasExplicitMapFocus {
                    context.coordinator.performProgrammaticRegionChange(on: map) {
                        fitRegion(on: map)
                    }
                    context.coordinator.didApplyInitialCamera = true
                }
                context.coordinator.scheduleDeferredLabelDensity(on: map)
            }
        }

        context.coordinator.scheduleStopViewSync(on: map)
        syncVehicleAnnotations(on: map)

        if zoomToken != context.coordinator.lastZoomToken {
            context.coordinator.lastZoomToken = zoomToken
            context.coordinator.zoom(map, zoomIn: zoomIn)
        }

        if let target = centerOnCoordinate {
            let generationChanged = mapFocusGeneration != context.coordinator.lastMapFocusGeneration
            let previousInset = context.coordinator.lastCenterBottomInset
            let insetIncreased = mapCenterBottomInset - previousInset > 8
            let focusPointAppeared = mapFocusPointY != nil && context.coordinator.lastFocusPointY == nil
            // Recentrer seulement à l’ouverture sheet / focus explicite.
            // Fermer la modal (inset qui redescend) = ne rien faire à la caméra.
            let shouldCenter = generationChanged || insetIncreased || focusPointAppeared
            if shouldCenter {
                let preserveSpan = mapFocusPreserveSpan
                    || ((insetIncreased || focusPointAppeared) && !generationChanged)
                context.coordinator.performProgrammaticRegionChange(on: map) {
                    context.coordinator.center(
                        on: target,
                        mapView: map,
                        bottomInset: mapCenterBottomInset,
                        focusPointY: mapFocusPointY,
                        spanMeters: preserveSpan ? nil : centerRegionSpanMeters,
                        animated: true
                    )
                }
                context.coordinator.lastMapFocusGeneration = mapFocusGeneration
            } else if abs(previousInset - mapCenterBottomInset) > 0.5
                        || context.coordinator.lastFocusPointY != mapFocusPointY {
                context.coordinator.lastCenterBottomInset = mapCenterBottomInset
                context.coordinator.lastFocusPointY = mapFocusPointY
            }
        }
    }

    private func syncVehicleAnnotations(on map: MKMapView) {
        let coordinator = map.delegate as? BusRouteMapView.Coordinator
        let freshVehicles = vehicles.filter { !VehicleLastMovedStore.shouldDropFromMap($0) }
        let syncKey = coordinator?.vehicleSyncKey(
            for: freshVehicles,
            selectedVehicleId: selectedVehicleId,
            vehicleTypesMap: vehicleTypesMap,
            routeType: routeType
        ) ?? ""
        if syncKey == coordinator?.lastVehicleSyncKey { return }
        coordinator?.lastVehicleSyncKey = syncKey

        let existing = map.annotations.compactMap { $0 as? ActiveVehicleAnnotation }
        var existingById: [String: ActiveVehicleAnnotation] = Dictionary(uniqueKeysWithValues: existing.map { ($0.vehicle.id, $0) })
        let targetIds = Set(freshVehicles.map(\.id))

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for annotation in existing where !targetIds.contains(annotation.vehicle.id) {
            map.removeAnnotation(annotation)
        }
        CATransaction.commit()

        for vehicle in freshVehicles {
            guard let coordinate = vehicle.coordinate else { continue }

            // 1) Server R / GTFS-RT d’abord (flèche = bearing feed).
            var bearing: Double? = vehicle.bearing
            let hasFeedBearing = bearing != nil

            // 2) Sinon bearing depuis le déplacement GPS.
            if bearing == nil, let prev = coordinator?.previousPositions[vehicle.id] {
                let dLat = abs(coordinate.latitude - prev.latitude)
                let dLon = abs(coordinate.longitude - prev.longitude)
                if dLat + dLon > BearingUtils.minDistanceForBearing {
                    bearing = BearingUtils.calculateBearing(
                        fromLat: prev.latitude, fromLon: prev.longitude,
                        toLat: coordinate.latitude, toLon: coordinate.longitude
                    )
                }
            }

            // 3) Fallback: bearing from route shape
            if bearing == nil, !shapes.isEmpty {
                bearing = BearingUtils.getBearingFromShape(coordinate.latitude, coordinate.longitude, shapes: shapes)
            }

            // 4) Stabiliser les flips ~180° seulement pour un bearing *dérivé*
            //    (ne jamais écraser le Bearing Server R / GTFS-RT).
            if !hasFeedBearing, let current = bearing, let prevB = coordinator?.previousBearings[vehicle.id] {
                let delta = BearingUtils.shortestAngleDelta(from: prevB, to: current)
                let movedLittle: Bool = {
                    guard let prev = coordinator?.previousPositions[vehicle.id] else { return false }
                    let dLat = abs(coordinate.latitude - prev.latitude)
                    let dLon = abs(coordinate.longitude - prev.longitude)
                    return dLat + dLon <= BearingUtils.minDistanceForBearing
                }()
                if delta > 120, movedLittle {
                    bearing = prevB
                }
            } else if bearing == nil {
                bearing = coordinator?.previousBearings[vehicle.id]
            }

            coordinator?.previousPositions[vehicle.id] = coordinate
            if let bearing { coordinator?.previousBearings[vehicle.id] = bearing }

            // Resolve vehicle type — même helper que le plan interactif lignes.
            let vType = VehicleIconType.mapMarkerTypeString(
                vehicle: vehicle,
                vehicleTypesMap: vehicleTypesMap,
                routeType: routeType
            )

            if let annotation = existingById[vehicle.id] {
                annotation.vehicle = vehicle
                annotation.resolvedBearing = bearing
                annotation.resolvedVehicleType = vType
                let coordChanged = annotation.coordinate.latitude != coordinate.latitude
                    || annotation.coordinate.longitude != coordinate.longitude
                if coordChanged {
                    UIView.animate(
                        withDuration: Self.vehiclePositionAnimationDuration,
                        delay: 0,
                        options: [.curveLinear, .beginFromCurrentState, .allowUserInteraction],
                        animations: { annotation.coordinate = coordinate },
                        completion: nil
                    )
                }
            } else {
                let annotation = ActiveVehicleAnnotation(vehicle: vehicle, coordinate: coordinate)
                annotation.resolvedBearing = bearing
                annotation.resolvedVehicleType = vType
                map.addAnnotation(annotation)
            }
            existingById[vehicle.id] = nil
        }

        coordinator?.scheduleDeferredVehicleViewRefresh(on: map)
    }

    private static let terminusAnnotationZPosition: CGFloat = 15_000
    private static let vehicleAnnotationZPosition: CGFloat = 20_000

    /// Au-dessus des arrêts normaux (`.min`) mais sous le véhicule (`.max`),
    /// pour que le bus reste toujours devant les points terminus.
    fileprivate static let terminusZPriority = MKAnnotationViewZPriority(
        rawValue: (MKAnnotationViewZPriority.min.rawValue + MKAnnotationViewZPriority.max.rawValue) / 2
    )

    private func raiseVehicleAnnotations(on map: MKMapView) {
        for annotation in map.annotations {
            guard let busAnn = annotation as? BusStopAnnotation,
                  !busAnn.isTerminus,
                  let view = map.view(for: busAnn) as? BusStopAnnotationView else { continue }
            view.displayPriority = .defaultLow
            view.collisionMode = .none
            view.zPriority = .min
            view.layer.zPosition = 0
        }
        raiseTerminusAnnotations(on: map)
        for annotation in map.annotations {
            guard annotation is ActiveVehicleAnnotation,
                  let view = map.view(for: annotation) else { continue }
            view.displayPriority = .required
            view.collisionMode = .none
            view.zPriority = .max
            view.layer.zPosition = Self.vehicleAnnotationZPosition
            Self.promoteAnnotationViewToFront(view, on: map)
        }
    }

    private func raiseTerminusAnnotations(on map: MKMapView) {
        for annotation in map.annotations {
            guard let stopAnn = annotation as? BusStopAnnotation, stopAnn.isTerminus,
                  let view = map.view(for: stopAnn) as? BusStopAnnotationView else { continue }
            view.isHidden = false
            view.alpha = 1
            view.displayPriority = .defaultHigh
            view.collisionMode = .none
            view.zPriority = Self.terminusZPriority
            view.layer.zPosition = Self.terminusAnnotationZPosition
            view.ensureTerminusBadgeVisible()
            view.liftTerminusBadgeAboveStopCircle()
            Self.promoteAnnotationViewToFront(view, on: map)
        }
    }

    private func addAnnotations(to map: MKMapView) {
        guard !stops.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        map.removeAnnotations(map.annotations.filter { $0 is BusStopAnnotation })

        var annotations: [BusStopAnnotation] = []
        annotations.reserveCapacity(stops.count)
        for (i, stop) in stops.enumerated() {
            let isTerm = terminusStopIndices.contains(i)
            let ann = BusStopAnnotation(
                stopItem: stop,
                coordinate: stop.coordinate,
                isTerminus: isTerm,
                isFirst: i == 0
            )
            if isTerm {
                let neighbor: MapStopItem? = i == 0
                    ? stops[safe: 1]
                    : (i == stops.count - 1 ? stops[safe: stops.count - 2] : nil)
                if let nb = neighbor {
                    let dLon = nb.stopLon - stop.stopLon
                    let dLat = nb.stopLat - stop.stopLat
                    let routeX = CGFloat(dLon)
                    let routeY = CGFloat(-dLat)
                    let len = hypot(routeX, routeY)
                    if len > 1e-9 {
                        var perpX = -routeY / len
                        var perpY = routeX / len
                        if perpY > 0 { perpX = -perpX; perpY = -perpY }
                        ann.badgeDirection = CGPoint(x: perpX, y: perpY)
                    } else {
                        ann.badgeDirection = CGPoint(x: 0, y: -1)
                    }
                }
            }
            annotations.append(ann)
        }
        map.addAnnotations(annotations)
        CATransaction.commit()
    }

    private func drawShapes(on map: MKMapView) {
        map.removeOverlays(map.overlays)
        var overlays: [MKOverlay] = []
        overlays.reserveCapacity(shapes.count * 2)
        for coords in shapes where coords.count > 1 {
            let outline = TaggedPolyline(isBorder: true,  coordinates: coords, count: coords.count)
            let fill    = TaggedPolyline(isBorder: false, coordinates: coords, count: coords.count)
            overlays.append(outline)
            overlays.append(fill)
        }
        if !overlays.isEmpty {
            map.addOverlays(overlays, level: .aboveLabels)
        }
    }

    private func fitRegion(on map: MKMapView) {
        let coords: [CLLocationCoordinate2D]
        if !shapes.isEmpty {
            coords = shapes.flatMap { $0 }
        } else if !stops.isEmpty {
            coords = stops.map(\.coordinate)
        } else {
            coords = bootstrapCoordinates
        }
        MapCameraFit.apply(to: map, coordinates: MapCameraFit.compactCoordinates(coords))
    }

    private static func syncKey(for stops: [MapStopItem]) -> String {
        stops.map { "\($0.stopId):\($0.stopSequence)" }.joined(separator: "|")
    }

    private static func syncKey(for shapes: [[CLLocationCoordinate2D]]) -> String {
        shapes.enumerated().map { index, segment in
            let first = segment.first.map { "\($0.latitude),\($0.longitude)" } ?? ""
            let last = segment.last.map { "\($0.latitude),\($0.longitude)" } ?? ""
            return "\(index):\(segment.count):\(first):\(last)"
        }.joined(separator: "|")
    }

    /// Remonte la vue d’annotation (et ses ancêtres) au-dessus des autres repères MapKit.
    fileprivate static func promoteAnnotationViewToFront(_ view: MKAnnotationView, on mapView: MKMapView) {
        var current: UIView = view
        while let parent = current.superview, parent !== mapView {
            parent.bringSubviewToFront(current)
            current = parent
        }
        mapView.bringSubviewToFront(current)
    }

    // MARK: - Coordinator

    // MARK: User location puck (blue dot + heading cone)

    final class UserLocationAnnotationView: MKAnnotationView {
        static let reuseID = "UserLocation"

        private let canvasSize: CGFloat = 100
        private let dotDiameter: CGFloat = 20
        private let coneLength: CGFloat = 50
        private let coneHalfAngleDeg: CGFloat = 20

        private let coneGradientLayer = CAGradientLayer()
        private let coneMaskLayer = CAShapeLayer()
        private let dotBorderLayer = CAShapeLayer()
        private let dotFillLayer = CAShapeLayer()

        override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
            super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
            canShowCallout = false
            isUserInteractionEnabled = false
            displayPriority = .required
            backgroundColor = .clear

            let s = canvasSize
            frame = CGRect(x: 0, y: 0, width: s, height: s)
            centerOffset = .zero

            let cx = s / 2
            let cy = s / 2
            let halfAngle = coneHalfAngleDeg * CGFloat.pi / 180

            // Triangle pointing up (north = default)
            let conePath = UIBezierPath()
            conePath.move(to: CGPoint(x: cx, y: cy))
            conePath.addLine(to: CGPoint(x: cx - coneLength * sin(halfAngle),
                                          y: cy - coneLength * cos(halfAngle)))
            conePath.addLine(to: CGPoint(x: cx + coneLength * sin(halfAngle),
                                          y: cy - coneLength * cos(halfAngle)))
            conePath.close()

            // Gradient: transparent at dot → blue at base
            coneGradientLayer.type = .axial
            coneGradientLayer.colors = [
                UIColor.systemBlue.withAlphaComponent(0).cgColor,
                UIColor.systemBlue.withAlphaComponent(0.32).cgColor
            ]
            coneGradientLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
            coneGradientLayer.endPoint   = CGPoint(x: 0.5, y: 0)
            coneGradientLayer.frame      = CGRect(x: 0, y: 0, width: s, height: s)
            coneGradientLayer.isHidden   = true

            coneMaskLayer.path      = conePath.cgPath
            coneMaskLayer.fillColor = UIColor.black.cgColor
            coneMaskLayer.frame     = CGRect(x: 0, y: 0, width: s, height: s)
            coneGradientLayer.mask  = coneMaskLayer
            layer.addSublayer(coneGradientLayer)

            // White border with shadow
            let borderR    = dotDiameter / 2 + 2.5
            let borderPath = UIBezierPath(ovalIn: CGRect(x: cx - borderR, y: cy - borderR,
                                                         width: borderR * 2, height: borderR * 2))
            dotBorderLayer.path         = borderPath.cgPath
            dotBorderLayer.fillColor    = UIColor.white.cgColor
            dotBorderLayer.shadowColor  = UIColor.black.cgColor
            dotBorderLayer.shadowOpacity = 0.22
            dotBorderLayer.shadowRadius  = 4
            dotBorderLayer.shadowOffset  = CGSize(width: 0, height: 1)
            layer.addSublayer(dotBorderLayer)

            // Blue fill
            let dotR    = dotDiameter / 2
            let dotPath = UIBezierPath(ovalIn: CGRect(x: cx - dotR, y: cy - dotR,
                                                      width: dotR * 2, height: dotR * 2))
            dotFillLayer.path      = dotPath.cgPath
            dotFillLayer.fillColor = UIColor.systemBlue.cgColor
            layer.addSublayer(dotFillLayer)
        }

        required init?(coder: NSCoder) { fatalError() }

        /// Appeler à chaque changement de cap ou de rotation de carte.
        func update(deviceHeading: CLLocationDirection?, mapHeading: CLLocationDirection) {
            if let h = deviceHeading, h >= 0 {
                coneGradientLayer.isHidden = false
                let angle = CGFloat((h - mapHeading) * .pi / 180)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                coneGradientLayer.transform = CATransform3DMakeRotation(angle, 0, 0, 1)
                CATransaction.commit()
            } else {
                coneGradientLayer.isHidden = true
            }
        }

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }
    }

    class Coordinator: NSObject, MKMapViewDelegate, CLLocationManagerDelegate {
        let routeColor: Color
        let onSelectStop: (MapStopItem) -> Void
        let onSelectVehicle: (ActiveVehiclePosition) -> Void
        var lastCenterCoordinate: CLLocationCoordinate2D? = nil
        var lastMapFocusGeneration: Int = 0
        var lastCenterBottomInset: CGFloat = 0
        var lastFocusPointY: CGFloat? = nil
        var didApplyInitialCamera = false

        func center(
            on coordinate: CLLocationCoordinate2D,
            mapView: MKMapView,
            bottomInset: CGFloat,
            focusPointY: CGFloat?,
            spanMeters: CLLocationDistance?,
            animated: Bool
        ) {
            // Zoom explicite uniquement si demandé — sinon on garde le niveau actuel.
            if let spanMeters {
                let zoom = max(350, spanMeters)
                let region = MKCoordinateRegion(
                    center: coordinate,
                    latitudinalMeters: zoom,
                    longitudinalMeters: zoom
                )
                mapView.setRegion(region, animated: false)
            }

            let targetY = focusPointY ?? max(
                mapView.bounds.midY,
                (mapView.bounds.height - bottomInset) / 2
            )
            let targetPoint = CGPoint(x: mapView.bounds.midX, y: targetY)
            let coordinatePoint = mapView.convert(coordinate, toPointTo: mapView)
            let deltaX = coordinatePoint.x - targetPoint.x
            let deltaY = coordinatePoint.y - targetPoint.y
            let currentCenterPoint = mapView.convert(mapView.centerCoordinate, toPointTo: mapView)
            let adjustedCenterPoint = CGPoint(
                x: currentCenterPoint.x + deltaX,
                y: currentCenterPoint.y + deltaY
            )
            let adjustedCenter = mapView.convert(adjustedCenterPoint, toCoordinateFrom: mapView)
            mapView.setCenter(adjustedCenter, animated: animated)

            lastCenterCoordinate = coordinate
            lastCenterBottomInset = bottomInset
            lastFocusPointY = focusPointY
        }
        var previousPositions: [String: CLLocationCoordinate2D] = [:]
        var previousBearings: [String: Double] = [:]
        var currentMapHeading: Double = 0
        var lastVehicleSyncKey = ""
        var lastSyncedConnectionsKey = ""
        var selectedVehicleId: String? = nil
        var selectedStopId: String? = nil
        var passedStopIds: Set<String> = []
        var suppressedStopIds: Set<String> = []
        var suppressedStopOccurrences: Set<PublishedGTFSMapSuppression.Occurrence> = []
        var disruptionSkippedStops: OiseMobDisruptionSkippedStops = .empty
        var connectionsByStopId: [String: [StopConnectionLine]] = [:]
        var lastStopsSyncKey = ""
        private var isApplyingProgrammaticRegion = false
        private var isMapRegionChanging = false
        private var pendingHeadingRefresh = false
        var isMapLive = true
        private var stopViewSyncWorkItem: DispatchWorkItem?
        private var vehicleViewSyncWorkItem: DispatchWorkItem?
        private var boundsRetryWorkItem: DispatchWorkItem?
        private var regionIdleWorkItem: DispatchWorkItem?
        private var lastSyncedSelectedStopId: String?
        private var lastSyncedPassedStopIdsKey = ""
        private var lastSyncedSuppressedStopIdsKey = ""
        private static let regionIdleDelay: TimeInterval = 0.16

        func isStopSuppressed(_ stop: MapStopItem) -> Bool {
            suppressedStopIds.contains(stop.stopId)
                || suppressedStopOccurrences.contains(.init(stopId: stop.stopId, sequence: stop.stopSequence))
                || disruptionSkippedStops.matches(stopId: stop.stopId, stopName: stop.stopName)
        }
        var lastTerminusSyncKey = ""
        var lastShapesSyncKey = ""
        var lastZoomToken: Int = 0

        private let headingManager = CLLocationManager()
        private var deviceHeading: CLLocationDirection? = nil
        private var headingRefreshWorkItem: DispatchWorkItem?
        private var labelDensityWorkItem: DispatchWorkItem?
        weak var weakMapView: MKMapView? = nil

        private var canTouchAnnotationViews: Bool {
            isMapLive && !isMapRegionChanging && !isApplyingProgrammaticRegion
        }

        func cancelPendingWork() {
            isMapLive = false
            stopViewSyncWorkItem?.cancel()
            vehicleViewSyncWorkItem?.cancel()
            boundsRetryWorkItem?.cancel()
            regionIdleWorkItem?.cancel()
            headingRefreshWorkItem?.cancel()
            labelDensityWorkItem?.cancel()
            stopViewSyncWorkItem = nil
            vehicleViewSyncWorkItem = nil
            boundsRetryWorkItem = nil
            regionIdleWorkItem = nil
            headingRefreshWorkItem = nil
            labelDensityWorkItem = nil
            pendingHeadingRefresh = false
        }

        func scheduleBoundsRetry(_ block: @escaping () -> Void) {
            boundsRetryWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.isMapLive else { return }
                block()
            }
            boundsRetryWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
        }

        func cancelBoundsRetry() {
            boundsRetryWorkItem?.cancel()
            boundsRetryWorkItem = nil
        }

        func vehicleSyncKey(
            for vehicles: [ActiveVehiclePosition],
            selectedVehicleId: String?,
            vehicleTypesMap: [String: String],
            routeType: Int
        ) -> String {
            let base = vehicles.map { vehicle in
                let lat = vehicle.coordinate?.latitude ?? 0
                let lon = vehicle.coordinate?.longitude ?? 0
                let vType = VehicleIconType.mapMarkerTypeString(
                    vehicle: vehicle,
                    vehicleTypesMap: vehicleTypesMap,
                    routeType: routeType
                )
                return "\(vehicle.id)|\(lat)|\(lon)|\(vehicle.bearing ?? -1)|\(vType)"
            }.joined(separator: ";")
            return "\(base)|sel:\(selectedVehicleId ?? "")"
        }

        init(routeColor: Color,
             onSelectStop: @escaping (MapStopItem) -> Void,
             onSelectVehicle: @escaping (ActiveVehiclePosition) -> Void) {
            self.routeColor = routeColor
            self.onSelectStop = onSelectStop
            self.onSelectVehicle = onSelectVehicle
            super.init()
            headingManager.delegate = self
        }

        func startHeadingUpdates() {
            guard CLLocationManager.headingAvailable() else { return }
            headingManager.startUpdatingHeading()
        }

        func performProgrammaticRegionChange(on map: MKMapView, _ block: () -> Void) {
            isApplyingProgrammaticRegion = true
            isMapRegionChanging = true
            regionIdleWorkItem?.cancel()
            block()
            scheduleRegionIdle(on: map)
        }

        private func scheduleRegionIdle(on mapView: MKMapView) {
            regionIdleWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self, weak mapView] in
                guard let self, let mapView, self.isMapLive else { return }
                let stillGesturing = mapView.gestureRecognizers?.contains {
                    $0.state == .began || $0.state == .changed
                } ?? false
                if stillGesturing {
                    self.scheduleRegionIdle(on: mapView)
                    return
                }
                self.isApplyingProgrammaticRegion = false
                self.isMapRegionChanging = false
                if self.pendingHeadingRefresh {
                    self.scheduleDeferredRegionRefresh()
                }
            }
            regionIdleWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.regionIdleDelay, execute: work)
        }

        func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
            isMapRegionChanging = true
            regionIdleWorkItem?.cancel()
            headingRefreshWorkItem?.cancel()
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            // iOS 18 : ne pas clear isMapRegionChanging ici — view(for:) trop tôt fige l’UI.
            let heading = mapView.camera.heading
            if abs(heading - currentMapHeading) > 0.5 {
                currentMapHeading = heading
                pendingHeadingRefresh = true
            }
            scheduleRegionIdle(on: mapView)
        }

        func scheduleStopViewSync(on mapView: MKMapView) {
            let passedKey = passedStopIds.sorted().joined(separator: ",")
            let suppressedKey = suppressedStopIds.sorted().joined(separator: ",")
                + "|" + suppressedStopOccurrences.map { "\($0.stopId.utf8.count):\($0.stopId):\($0.sequence)" }.sorted().joined(separator: "|")
                + "|"
                + disruptionSkippedStops.skippedStopIds.sorted().joined(separator: ",")
                + "|"
                + disruptionSkippedStops.skippedNames.sorted().joined(separator: ",")
            let connectionsKey = connectionsByStopId
                .keys.sorted()
                .map { key in
                    let names = (connectionsByStopId[key] ?? []).map(\.displayName).joined(separator: ",")
                    return "\(key):\(names)"
                }
                .joined(separator: "|")
            guard selectedStopId != lastSyncedSelectedStopId
                || passedKey != lastSyncedPassedStopIdsKey
                || suppressedKey != lastSyncedSuppressedStopIdsKey
                || connectionsKey != lastSyncedConnectionsKey else { return }

            stopViewSyncWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self, weak mapView] in
                guard let self, let mapView, self.isMapLive else { return }
                guard self.canTouchAnnotationViews else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.regionIdleDelay) {
                        self.scheduleStopViewSync(on: mapView)
                    }
                    return
                }
                self.applyStopViewSync(on: mapView)
                self.lastSyncedSelectedStopId = self.selectedStopId
                self.lastSyncedPassedStopIdsKey = passedKey
                self.lastSyncedSuppressedStopIdsKey = suppressedKey
                self.lastSyncedConnectionsKey = connectionsKey
            }
            stopViewSyncWorkItem = work
            DispatchQueue.main.async(execute: work)
        }

        private func applyStopViewSync(on mapView: MKMapView) {
            for ann in mapView.annotations {
                guard let busAnn = ann as? BusStopAnnotation,
                      let view = mapView.view(for: busAnn) as? BusStopAnnotationView else { continue }
                if busAnn.isTerminus {
                    let connections = connectionsByStopId[busAnn.stopItem.stopId] ?? []
                    view.updateConnections(connections)
                }
                let sel = busAnn.stopItem.id == selectedStopId
                if view.isSelectedStop != sel { view.updateSelection(isSelected: sel) }
                let passed = passedStopIds.contains(busAnn.stopItem.id)
                if view.isPassedStop != passed { view.updatePassed(isPassed: passed) }
                let suppressed = isStopSuppressed(busAnn.stopItem)
                if view.isSuppressedStop != suppressed { view.updateSuppressed(isSuppressed: suppressed) }
            }
        }

        func scheduleDeferredVehicleViewRefresh(on mapView: MKMapView) {
            guard isMapLive else { return }
            vehicleViewSyncWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self, weak mapView] in
                guard let self, let mapView, self.isMapLive else { return }
                guard self.canTouchAnnotationViews else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.regionIdleDelay) {
                        self.scheduleDeferredVehicleViewRefresh(on: mapView)
                    }
                    return
                }
                let uiColor = UIColor(self.routeColor)
                let textColor = uiColor.isDarkForContrast ? UIColor.white : UIColor.black
                for annotation in mapView.annotations {
                    guard let vehicleAnn = annotation as? ActiveVehicleAnnotation,
                          let view = mapView.view(for: vehicleAnn) as? VehicleAnnotationView else { continue }
                    view.configure(
                        color: uiColor,
                        textColor: textColor,
                        vehicleType: vehicleAnn.resolvedVehicleType,
                        bearing: vehicleAnn.resolvedBearing,
                        mapHeading: self.currentMapHeading,
                        prominent: vehicleAnn.vehicle.id == self.selectedVehicleId
                    )
                    view.displayPriority = .required
                    view.zPriority = .max
                    view.layer.zPosition = BusRouteMapView.vehicleAnnotationZPosition
                    BusRouteMapView.promoteAnnotationViewToFront(view, on: mapView)
                }
            }
            vehicleViewSyncWorkItem = work
            DispatchQueue.main.async(execute: work)
        }

        func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
            guard newHeading.headingAccuracy >= 0 else { return }
            deviceHeading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
            scheduleDeferredRegionRefresh()
        }

        func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
            // Requis iOS 18 — heading / location failures.
        }

        private func refreshUserLocationView() {
            guard let mapView = weakMapView else { return }
            for ann in mapView.annotations where ann is MKUserLocation {
                if let view = mapView.view(for: ann) as? UserLocationAnnotationView {
                    view.update(deviceHeading: deviceHeading, mapHeading: currentMapHeading)
                }
            }
        }

        /// MapKit iOS 18 : ne jamais appeler `view(for:)` pendant / juste après un changement de région.
        private func scheduleDeferredRegionRefresh() {
            guard isMapLive, let mapView = weakMapView else { return }
            pendingHeadingRefresh = true
            guard canTouchAnnotationViews else { return }
            headingRefreshWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self, weak mapView] in
                guard let self, let mapView, self.isMapLive else { return }
                guard self.canTouchAnnotationViews else { return }
                self.pendingHeadingRefresh = false
                self.applyDeferredHeadingUpdates(on: mapView)
            }
            headingRefreshWorkItem = work
            DispatchQueue.main.async(execute: work)
        }

        private func applyDeferredHeadingUpdates(on mapView: MKMapView) {
            guard canTouchAnnotationViews else {
                pendingHeadingRefresh = true
                return
            }
            let heading = currentMapHeading
            let uiColor = UIColor(routeColor)
            let textColor = uiColor.isDarkForContrast ? UIColor.white : UIColor.black
            for annotation in mapView.annotations {
                guard let vehicleAnn = annotation as? ActiveVehicleAnnotation,
                      let view = mapView.view(for: vehicleAnn) as? VehicleAnnotationView else { continue }
                view.configure(
                    color: uiColor,
                    textColor: textColor,
                    vehicleType: vehicleAnn.resolvedVehicleType,
                    bearing: vehicleAnn.resolvedBearing,
                    mapHeading: heading,
                    prominent: vehicleAnn.vehicle.id == selectedVehicleId
                )
            }
            refreshUserLocationView()
        }

        func scheduleDeferredLabelDensity(on mapView: MKMapView) {
            guard isMapLive else { return }
            labelDensityWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self, weak mapView] in
                guard let self, let mapView, self.isMapLive else { return }
                guard self.canTouchAnnotationViews else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.regionIdleDelay) {
                        self.scheduleDeferredLabelDensity(on: mapView)
                    }
                    return
                }
                self.scheduleDeferredVehicleViewRefresh(on: mapView)
            }
            labelDensityWorkItem = work
            DispatchQueue.main.async(execute: work)
        }

        func zoom(_ mapView: MKMapView, zoomIn: Bool) {
            let factor = zoomIn ? 0.5 : 2.0
            var region = mapView.region
            region.span.latitudeDelta = min(max(region.span.latitudeDelta * factor, 0.0005), 120)
            region.span.longitudeDelta = min(max(region.span.longitudeDelta * factor, 0.0005), 120)
            performProgrammaticRegionChange(on: mapView) {
                mapView.setRegion(region, animated: true)
            }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let tagged = overlay as? TaggedPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let r = MKPolylineRenderer(polyline: tagged)
            r.lineCap = .round; r.lineJoin = .round
            if tagged.isBorder {
                r.strokeColor = .white
                r.lineWidth = 8
            } else {
                r.strokeColor = UIColor(routeColor)
                r.lineWidth = 5
            }
            return r
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if annotation is MKUserLocation {
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: UserLocationAnnotationView.reuseID) as? UserLocationAnnotationView)
                    ?? UserLocationAnnotationView(annotation: annotation, reuseIdentifier: UserLocationAnnotationView.reuseID)
                view.update(deviceHeading: deviceHeading, mapHeading: currentMapHeading)
                return view
            }
            if let vehicleAnnotation = annotation as? ActiveVehicleAnnotation {
                let id = "ActiveVehicle"
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? VehicleAnnotationView)
                    ?? VehicleAnnotationView(annotation: vehicleAnnotation, reuseIdentifier: id)
                view.annotation = vehicleAnnotation
                let uiColor = UIColor(routeColor)
                let textColor = uiColor.isDarkForContrast ? UIColor.white : UIColor.black
                view.configure(
                    color: uiColor,
                    textColor: textColor,
                    vehicleType: vehicleAnnotation.resolvedVehicleType,
                    bearing: vehicleAnnotation.resolvedBearing,
                    mapHeading: currentMapHeading,
                    prominent: vehicleAnnotation.vehicle.id == selectedVehicleId
                )
                view.displayPriority = .required
                view.zPriority = .max
                view.layer.zPosition = BusRouteMapView.vehicleAnnotationZPosition
                return view
            }
            guard let busAnn = annotation as? BusStopAnnotation else { return nil }
            let id = "BusStop"
            let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? BusStopAnnotationView)
                ?? BusStopAnnotationView(annotation: busAnn, reuseIdentifier: id)
            let isPassed = passedStopIds.contains(busAnn.stopItem.id)
            let isSuppressed = isStopSuppressed(busAnn.stopItem)
            let connections = busAnn.isTerminus
                ? (connectionsByStopId[busAnn.stopItem.stopId] ?? [])
                : []
            view.configure(
                stop: busAnn.stopItem,
                isTerminus: busAnn.isTerminus,
                isFirst: busAnn.isFirst,
                color: routeColor,
                badgeDirection: busAnn.badgeDirection,
                isPassed: isPassed,
                isSuppressed: isSuppressed,
                connections: connections
            )
            view.alpha = 1
            view.collisionMode = .none
            if busAnn.isTerminus {
                view.displayPriority = .defaultHigh
                view.zPriority = BusRouteMapView.terminusZPriority
                view.layer.zPosition = BusRouteMapView.terminusAnnotationZPosition
            } else {
                view.displayPriority = .defaultLow
                view.zPriority = .min
                view.layer.zPosition = 0
            }
            return view
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            mapView.deselectAnnotation(view.annotation, animated: false)
            if let vehicleView = view as? VehicleAnnotationView,
               let vehicleAnn = vehicleView.annotation as? ActiveVehicleAnnotation {
                onSelectVehicle(vehicleAnn.vehicle)
                return
            }
            guard let v = view as? BusStopAnnotationView, let stop = v.stopItem else { return }
            onSelectStop(stop)
        }

        func mapView(_ mapView: MKMapView, didAdd views: [MKAnnotationView]) {
            for view in views {
                if let busAnn = view.annotation as? BusStopAnnotation {
                    view.isHidden = false
                    if busAnn.isTerminus {
                        view.displayPriority = .defaultHigh
                        view.collisionMode = .none
                        view.zPriority = BusRouteMapView.terminusZPriority
                        view.layer.zPosition = BusRouteMapView.terminusAnnotationZPosition
                        if let stopView = view as? BusStopAnnotationView {
                            stopView.ensureTerminusBadgeVisible()
                            stopView.liftTerminusBadgeAboveStopCircle()
                        }
                        continue
                    }
                    view.displayPriority = .defaultLow
                    view.collisionMode = .none
                    view.zPriority = .min
                    view.layer.zPosition = 0
                    continue
                }
                guard view.annotation is ActiveVehicleAnnotation else { continue }
                view.displayPriority = .required
                view.collisionMode = .none
                view.zPriority = .max
                view.layer.zPosition = BusRouteMapView.vehicleAnnotationZPosition
                mapView.bringSubviewToFront(view)
            }
        }

        private func raiseVehicleAnnotations(on mapView: MKMapView) {
            for annotation in mapView.annotations {
                guard let busAnn = annotation as? BusStopAnnotation,
                      !busAnn.isTerminus,
                      let view = mapView.view(for: busAnn) as? BusStopAnnotationView else { continue }
                view.displayPriority = .defaultLow
                view.collisionMode = .none
                view.zPriority = .min
                view.layer.zPosition = 0
            }
            raiseTerminusAnnotations(on: mapView)
            for annotation in mapView.annotations {
                guard annotation is ActiveVehicleAnnotation,
                      let view = mapView.view(for: annotation) else { continue }
                view.displayPriority = .required
                view.collisionMode = .none
                view.zPriority = .max
                view.layer.zPosition = BusRouteMapView.vehicleAnnotationZPosition
                BusRouteMapView.promoteAnnotationViewToFront(view, on: mapView)
            }
        }

        private func raiseTerminusAnnotations(on mapView: MKMapView) {
            for annotation in mapView.annotations {
                guard let stopAnn = annotation as? BusStopAnnotation, stopAnn.isTerminus,
                      let view = mapView.view(for: annotation) as? BusStopAnnotationView else { continue }
                view.isHidden = false
                view.alpha = 1
                view.displayPriority = .defaultHigh
                view.collisionMode = .none
                view.zPriority = BusRouteMapView.terminusZPriority
                view.layer.zPosition = BusRouteMapView.terminusAnnotationZPosition
                view.ensureTerminusBadgeVisible()
                view.liftTerminusBadgeAboveStopCircle()
                BusRouteMapView.promoteAnnotationViewToFront(view, on: mapView)
            }
        }
    }
}

// MARK: - Tagged polyline

class TaggedPolyline: MKPolyline {
    var isBorder = false
    convenience init(isBorder: Bool, coordinates: [CLLocationCoordinate2D], count: Int) {
        self.init(coordinates: coordinates, count: count)
        self.isBorder = isBorder
    }
}

// MARK: - Annotation model

class BusStopAnnotation: NSObject, MKAnnotation {
    let stopItem: MapStopItem
    let coordinate: CLLocationCoordinate2D
    let isTerminus: Bool
    let isFirst: Bool
    /// Direction (screen space) where the badge should be placed, away from the route.
    /// (−1,−1) = upper-left, (1,−1) = upper-right, etc.
    var badgeDirection: CGPoint = CGPoint(x: 1, y: -1)
    init(stopItem: MapStopItem, coordinate: CLLocationCoordinate2D, isTerminus: Bool, isFirst: Bool) {
        self.stopItem = stopItem
        self.coordinate = coordinate
        self.isTerminus = isTerminus
        self.isFirst = isFirst
    }
}

final class ActiveVehicleAnnotation: NSObject, MKAnnotation {
    var vehicle: ActiveVehiclePosition
    dynamic var coordinate: CLLocationCoordinate2D
    var resolvedBearing: Double?
    var resolvedVehicleType: String = "bus"
    var routeColor: Color = .blue

    init(vehicle: ActiveVehiclePosition, coordinate: CLLocationCoordinate2D) {
        self.vehicle = vehicle
        self.coordinate = coordinate
        super.init()
    }
}

// MARK: - Annotation view

class BusStopAnnotationView: MKAnnotationView {
    var stopItem: MapStopItem?
    var isSelectedStop = false
    var isPassedStop = false
    var isSuppressedStop = false
    private var isTerminus = false
    private var isFirstTerminus = false
    private var connections: [StopConnectionLine] = []
    private var badgeDirection = CGPoint(x: 1, y: -1)
    private var circleSize: CGFloat = 16
    private var routeUIColor: UIColor = .label

    private let circle = UIView()
    /// Croix blanche sur pastille rouge : « ce bus ne s'arrête pas ici ».
    private let notServedIcon = UIImageView()
    private let nameLabel = UILabel()
    private let terminusBadge = TerminusCalloutView()
    private let leaderLine = CAShapeLayer()

    private static let suppressionRed = UIColor(red: 220 / 255, green: 38 / 255, blue: 38 / 255, alpha: 1)

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = false
        clipsToBounds = false

        leaderLine.fillColor = nil
        leaderLine.lineCap = .round
        layer.addSublayer(leaderLine)

        addSubview(circle)
        notServedIcon.contentMode = .scaleAspectFit
        notServedIcon.isHidden = true
        addSubview(notServedIcon)
        addSubview(terminusBadge)
        hideTerminusBadge()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        stopItem = nil
        isTerminus = false
        isFirstTerminus = false
        isSelectedStop = false
        isPassedStop = false
        isSuppressedStop = false
        connections = []
        hideTerminusBadge()
        nameLabel.alpha = 0
        notServedIcon.isHidden = true
        circle.transform = .identity
        layer.zPosition = 0
    }

    private func hideTerminusBadge() {
        terminusBadge.alpha = 0
        terminusBadge.isHidden = true
        leaderLine.path = nil
    }

    func configure(stop: MapStopItem, isTerminus: Bool, isFirst: Bool = false, color: Color,
                   badgeDirection: CGPoint = CGPoint(x: 1, y: -1),
                   isPassed: Bool = false,
                   isSuppressed: Bool = false,
                   connections: [StopConnectionLine] = []) {
        stopItem = stop
        self.isTerminus = isTerminus
        isFirstTerminus = isFirst
        self.connections = connections
        self.badgeDirection = badgeDirection
        isPassedStop = isPassed
        isSuppressedStop = isSuppressed
        let uiColor = UIColor(color)
        routeUIColor = uiColor
        let size: CGFloat = isTerminus ? 24 : 16
        circleSize = size
        let pad: CGFloat = 3

        frame.size = CGSize(width: size + pad * 2, height: size + pad * 2)
        circle.frame = CGRect(x: pad, y: pad, width: size, height: size)
        circle.layer.cornerRadius = size / 2
        applyStopAppearance(color: uiColor, isTerminus: isTerminus)
        circle.layer.shadowColor = UIColor.black.cgColor
        circle.layer.shadowRadius = 2
        circle.layer.shadowOpacity = 0.2
        circle.layer.shadowOffset = CGSize(width: 0, height: 1)
        layer.zPosition = 0

        let iconPointSize: CGFloat = isTerminus ? 12 : 9
        notServedIcon.image = UIImage(
            systemName: "xmark",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: iconPointSize, weight: .heavy)
        )
        notServedIcon.tintColor = .white
        notServedIcon.frame = circle.frame
        notServedIcon.isHidden = !isSuppressed

        if isTerminus {
            nameLabel.alpha = 0
            terminusBadge.isHidden = false
            terminusBadge.configure(stopName: stop.stopName, connections: connections)
            terminusBadge.sizeToFit()
            layoutTerminusBadge()
            centerOffset = .zero
        } else {
            hideTerminusBadge()
            nameLabel.alpha = 0
            centerOffset = .zero
        }
    }

    func ensureTerminusBadgeVisible() {
        guard isTerminus else { return }
        terminusBadge.alpha = 1
        terminusBadge.isHidden = false
    }

    /// Badge terminus au-dessus du cercle d’arrêt (z-order global géré par raiseTerminusAnnotations).
    func liftTerminusBadgeAboveStopCircle() {
        guard isTerminus else { return }
        ensureTerminusBadgeVisible()
        bringSubviewToFront(terminusBadge)
        leaderLine.removeFromSuperlayer()
        layer.insertSublayer(leaderLine, at: 0)
        terminusBadge.layer.zPosition = 100
        circle.layer.zPosition = 0
    }

    func updateConnections(_ newConnections: [StopConnectionLine]) {
        guard isTerminus, let stop = stopItem else { return }
        guard newConnections != connections else { return }
        connections = newConnections
        terminusBadge.configure(stopName: stop.stopName, connections: newConnections)
        terminusBadge.sizeToFit()
        layoutTerminusBadge()
    }

    /// Marge au-delà du contour blanc du tracé (lineWidth 8) pour que la carte ne le touche pas.
    private static let terminusRouteClearance: CGFloat = 18
    private static let terminusBadgeGap: CGFloat = 18

    private func layoutTerminusBadge() {
        let bW = terminusBadge.frame.width
        let bH = terminusBadge.frame.height
        let r = circleSize / 2
        let cx = circle.frame.midX
        let cy = circle.frame.midY
        let dir = badgeDirection
        let dirLen = hypot(dir.x, dir.y)
        let ndx = dirLen > 0.001 ? dir.x / dirLen : 0
        let ndy = dirLen > 0.001 ? dir.y / dirLen : -1
        let halfExtent = max(bW, bH) / 2
        let offset = r + Self.terminusBadgeGap + halfExtent + Self.terminusRouteClearance

        let badgeCX = cx + ndx * offset
        let badgeCY = cy + ndy * offset
        terminusBadge.frame.origin = CGPoint(x: badgeCX - bW / 2, y: badgeCY - bH / 2)
        terminusBadge.alpha = 1
        terminusBadge.isHidden = false
        terminusBadge.layer.zPosition = 100
        circle.layer.zPosition = 0

        if let uiColor = circle.layer.borderColor.map({ UIColor(cgColor: $0) }) {
            leaderLine.strokeColor = uiColor.withAlphaComponent(0.5).cgColor
        }
        leaderLine.lineWidth = 1.5

        let badgeRect = terminusBadge.frame
        let nearX = max(badgeRect.minX, min(cx, badgeRect.maxX))
        let nearY = max(badgeRect.minY, min(cy, badgeRect.maxY))
        let path = UIBezierPath()
        path.move(to: CGPoint(x: cx, y: cy))
        path.addLine(to: CGPoint(x: nearX, y: nearY))
        leaderLine.path = path.cgPath
    }

    func setNameVisible(_ visible: Bool, animated: Bool) {
        guard !isTerminus else { return }
        let target: CGFloat = visible ? 1 : 0
        if animated { UIView.animate(withDuration: 0.2) { self.nameLabel.alpha = target } }
        else { nameLabel.alpha = target }
    }

    func updateSelection(isSelected: Bool) {
        isSelectedStop = isSelected
        UIView.animate(withDuration: 0.2) {
            self.circle.transform = isSelected ? CGAffineTransform(scaleX: 1.3, y: 1.3) : .identity
            self.layer.zPosition = 0
        }
    }

    func updatePassed(isPassed: Bool) {
        guard isPassedStop != isPassed, !isSuppressedStop else { return }
        isPassedStop = isPassed
        UIView.animate(withDuration: 0.2) {
            self.applyStopAppearance(color: self.routeUIColor, isTerminus: self.isTerminus)
        }
    }

    func updateSuppressed(isSuppressed: Bool) {
        guard isSuppressedStop != isSuppressed else { return }
        isSuppressedStop = isSuppressed
        UIView.animate(withDuration: 0.2) {
            self.applyStopAppearance(color: self.routeUIColor, isTerminus: self.isTerminus)
            self.notServedIcon.isHidden = !isSuppressed
        }
    }

    private func applyStopAppearance(color: UIColor, isTerminus: Bool) {
        if isSuppressedStop {
            circle.backgroundColor = Self.suppressionRed
            circle.layer.borderColor = Self.suppressionRed.cgColor
            circle.layer.borderWidth = 0
            notServedIcon.isHidden = false
            return
        }
        notServedIcon.isHidden = true
        circle.backgroundColor = isPassedStop ? .black : .white
        circle.layer.borderColor = color.cgColor
        circle.layer.borderWidth = isTerminus ? 4 : 2
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if isTerminus {
            let circleHit = bounds.insetBy(dx: -14, dy: -14)
            let badgeHit = terminusBadge.frame.insetBy(dx: -6, dy: -6)
            return circleHit.contains(point) || badgeHit.contains(point)
        }
        return bounds.insetBy(dx: -14, dy: -14).contains(point)
    }
}

final class UserLocationService: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var location: CLLocation?
    @Published var authorizationStatus: CLAuthorizationStatus

    private let manager = CLLocationManager()

    override init() {
        authorizationStatus = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        if authorizationStatus == .authorizedWhenInUse || authorizationStatus == .authorizedAlways {
            location = manager.location
        }
    }

    func requestWhenInUseAuthorizationIfNeeded() {
        if authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
    }

    func startUpdating() {
        guard authorizationStatus == .authorizedWhenInUse || authorizationStatus == .authorizedAlways else { return }
        manager.startUpdatingLocation()
    }

    func requestSingleLocation() {
        requestWhenInUseAuthorizationIfNeeded()
        guard authorizationStatus == .authorizedWhenInUse || authorizationStatus == .authorizedAlways else { return }
        manager.requestLocation()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorizationStatus = manager.authorizationStatus
        startUpdating()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        location = locations.last
    }

    /// Requis iOS 18+ dès que le delegate est posé (`requestLocation` / updates).
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Pas de crash — denial / timeout / indisponible GPS.
        #if DEBUG
        print("UserLocationService: \(error.localizedDescription)")
        #endif
    }
}

// MARK: - Terminus callout

/// Badge terminus — nom + correspondances en gros carrés (réf. BusConnect-RN `RouteMapTerminusMarker`).
/// Pas de préfixe « Vers » / « Départ » / « Arrivée ».
class TerminusCalloutView: UIView {
    private let card = UIView()
    private let nameLabel = UILabel()
    private let connectionsContainer = UIView()
    private let arrowLayer = CAShapeLayer()

    private static let maxConnectionBadges = 6
    private static let maxNameW: CGFloat = 120
    private static let hPad: CGFloat = 8
    private static let vPad: CGFloat = 6
    private static let badgeSpacing: CGFloat = 3
    /// Mini + min width — réf. BusConnect-RN `ConnectionBadge` mini.
    private static let badgeMinW: CGFloat = 20
    private static let badgeMinH: CGFloat = 12

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        arrowLayer.shadowColor = UIColor.black.cgColor
        arrowLayer.shadowRadius = 2
        arrowLayer.shadowOpacity = 0.12
        arrowLayer.shadowOffset = CGSize(width: 0, height: -1)
        layer.addSublayer(arrowLayer)

        card.backgroundColor = .systemBackground
        card.layer.cornerRadius = 8
        card.layer.shadowColor = UIColor.black.cgColor
        card.layer.shadowRadius = 5
        card.layer.shadowOpacity = 0.16
        card.layer.shadowOffset = CGSize(width: 0, height: 2)
        addSubview(card)

        nameLabel.font = .systemFont(ofSize: 11.5, weight: .semibold)
        nameLabel.textColor = .label
        nameLabel.numberOfLines = 2
        card.addSubview(nameLabel)
        card.addSubview(connectionsContainer)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(stopName: String, connections: [StopConnectionLine] = []) {
        nameLabel.text = stopName

        let maxNameW = Self.maxNameW
        let hPad = Self.hPad
        let vPad = Self.vPad

        nameLabel.frame.size = CGSize(width: maxNameW, height: 0)
        nameLabel.sizeToFit()
        let nameW = min(nameLabel.frame.width, maxNameW)
        let nameH = nameLabel.frame.height

        let badgesSize = layoutConnectionBadges(connections, maxWidth: maxNameW)
        let badgesW = connectionsContainer.isHidden ? 0 : badgesSize.width
        let badgesH = connectionsContainer.isHidden ? 0 : badgesSize.height

        let contentW = max(nameW, badgesW, 48)
        let gap: CGFloat = connectionsContainer.isHidden ? 0 : 4
        let cardW = hPad + contentW + hPad
        let cardH = vPad + nameH + gap + badgesH + vPad

        nameLabel.frame = CGRect(x: hPad, y: vPad, width: contentW, height: nameH)
        if !connectionsContainer.isHidden {
            connectionsContainer.frame = CGRect(
                x: hPad,
                y: vPad + nameH + gap,
                width: badgesW,
                height: badgesH
            )
        }

        arrowLayer.path = nil
        card.frame = CGRect(x: 0, y: 0, width: cardW, height: cardH)
        frame.size = CGSize(width: cardW, height: cardH)
    }

    @discardableResult
    private func layoutConnectionBadges(_ connections: [StopConnectionLine], maxWidth: CGFloat) -> CGSize {
        connectionsContainer.subviews.forEach { $0.removeFromSuperview() }

        let shown = Array(connections.prefix(Self.maxConnectionBadges))
        let extra = max(0, connections.count - shown.count)
        guard !shown.isEmpty else {
            connectionsContainer.isHidden = true
            return .zero
        }
        connectionsContainer.isHidden = false

        var items: [(text: String, bg: UIColor, fg: UIColor)] = shown.map {
            (text: $0.displayName, bg: UIColor($0.badgeColor), fg: UIColor($0.badgeTextColor))
        }
        if extra > 0 {
            items.append((text: "+\(extra)", bg: .tertiarySystemFill, fg: .secondaryLabel))
        }

        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowH: CGFloat = 0
        var maxRowW: CGFloat = 0

        for item in items {
            let badge = Self.makeSquareBadge(text: item.text, background: item.bg, foreground: item.fg)
            let size = badge.bounds.size
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowH + Self.badgeSpacing
                rowH = 0
            }
            badge.frame.origin = CGPoint(x: x, y: y)
            connectionsContainer.addSubview(badge)
            x += size.width + Self.badgeSpacing
            rowH = max(rowH, size.height)
            maxRowW = max(maxRowW, x - Self.badgeSpacing)
        }

        return CGSize(width: maxRowW, height: y + rowH)
    }

    /// Mini carré plat — réf. BusConnect-RN `ConnectionBadge` mini.
    private static func makeSquareBadge(text: String, background: UIColor, foreground: UIColor) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 8, weight: .bold)
        label.textColor = foreground
        label.textAlignment = .center
        label.backgroundColor = background
        label.layer.cornerRadius = 0
        label.clipsToBounds = true

        let hPad: CGFloat = 3
        let textW = ceil((text as NSString).size(withAttributes: [.font: label.font as Any]).width)
        let width = max(badgeMinW, textW + hPad * 2)
        label.bounds = CGRect(x: 0, y: 0, width: width, height: badgeMinH)
        return label
    }
}

private extension UIColor {
    var isDarkForContrast: Bool {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        guard getRed(&r, green: &g, blue: &b, alpha: &a) else { return false }
        let luminance = (0.299 * r + 0.587 * g + 0.114 * b)
        return luminance < 0.53
    }
}

private extension ActiveVehiclePosition {
    var glyphText: String {
        if let label = vehicleLabel, !label.isEmpty {
            return String(label.prefix(2)).uppercased()
        }
        if let id = vehicleId, !id.isEmpty {
            return String(id.prefix(2)).uppercased()
        }
        return "B"
    }
}

// MARK: - Bearing calculation

/// Proximité GPS ↔ polyline GTFS (détection déviation hors tracé).
enum RouteShapeProximity {
    /// Au-delà → bus considéré hors shape (GPS bus ~10–30 m + marge shape).
    static let deviationThresholdMeters: CLLocationDistance = 100
    /// Zone « encore au départ » : dépôt / approche du 1er arrêt — pas de badge DÉVIATION.
    static let firstStopGraceMeters: CLLocationDistance = 150

    static func isDeviating(
        coordinate: CLLocationCoordinate2D?,
        shapes: [[CLLocationCoordinate2D]],
        threshold: CLLocationDistance = deviationThresholdMeters
    ) -> Bool {
        guard let coordinate, !shapes.isEmpty else { return false }
        guard let distance = minDistanceMeters(from: coordinate, to: shapes) else { return false }
        return distance > threshold
    }

    /// Badge DÉVIATION : hors shape **et** trajet engagé (pas dépôt / pas 1er arrêt).
    static func shouldShowDeviationBadge(
        coordinate: CLLocationCoordinate2D?,
        shapes: [[CLLocationCoordinate2D]],
        vehicle: ActiveVehiclePosition,
        stops: [VehicleStopRow],
        threshold: CLLocationDistance = deviationThresholdMeters
    ) -> Bool {
        guard isDeviating(coordinate: coordinate, shapes: shapes, threshold: threshold) else {
            return false
        }
        // Sans arrêts GTFS : souvent sortie de dépôt → ne pas afficher.
        guard let first = stops.first else { return false }

        if let seq = vehicle.stopSequence, seq <= first.sequence {
            return false
        }

        // GPS prioritaire : physiquement encore au 1er arret (pause terminus /
        // depot) => pas engage sur le trajet, quelle que soit la sequence
        // annoncee. Doit passer AVANT le raccourci `stopId` ci-dessous, sinon un
        // ancrage errone sur un homonyme plus loin declenche un faux badge.
        if let coordinate, let lat = first.lat, let lon = first.lon {
            let vehicleLoc = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            let firstDist = vehicleLoc.distance(from: CLLocation(latitude: lat, longitude: lon))
            if firstDist < firstStopGraceMeters { return false }

            var nearestIdx = 0
            var nearestD = firstDist
            for (i, stop) in stops.enumerated() {
                guard let slat = stop.lat, let slon = stop.lon else { continue }
                let d = vehicleLoc.distance(from: CLLocation(latitude: slat, longitude: slon))
                if d < nearestD {
                    nearestD = d
                    nearestIdx = i
                }
            }
            if nearestIdx == 0 { return false }
        }

        if let sid = vehicle.stopId?.trimmingCharacters(in: .whitespacesAndNewlines), !sid.isEmpty,
           let firstId = first.stopId, stopIdsMatch(firstId, sid) {
            return false
        }

        return true
    }

    private static func stopIdsMatch(_ a: String, _ b: String) -> Bool {
        a == b || a.hasSuffix(b) || b.hasSuffix(a)
            || a.hasSuffix(":\(b)") || b.hasSuffix(":\(a)")
    }

    static func minDistanceMeters(
        from coordinate: CLLocationCoordinate2D,
        to shapes: [[CLLocationCoordinate2D]]
    ) -> CLLocationDistance? {
        let point = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        var best: CLLocationDistance?
        for coords in shapes where coords.count >= 2 {
            for i in 0..<(coords.count - 1) {
                let d = distanceToSegment(point: point, a: coords[i], b: coords[i + 1])
                if best == nil || d < best! { best = d }
            }
        }
        return best
    }

    /// Distance point → segment (projection clampée), approximation locale en mètres.
    private static func distanceToSegment(
        point: CLLocation,
        a: CLLocationCoordinate2D,
        b: CLLocationCoordinate2D
    ) -> CLLocationDistance {
        let lat0 = (a.latitude + b.latitude) * .pi / 360
        let mLat = 111_132.0
        let mLon = 111_320.0 * cos(lat0)

        let ax = a.longitude * mLon
        let ay = a.latitude * mLat
        let bx = b.longitude * mLon
        let by = b.latitude * mLat
        let px = point.coordinate.longitude * mLon
        let py = point.coordinate.latitude * mLat

        let abx = bx - ax
        let aby = by - ay
        let ab2 = abx * abx + aby * aby
        guard ab2 > 1 else {
            return point.distance(from: CLLocation(latitude: a.latitude, longitude: a.longitude))
        }

        let t = max(0, min(1, ((px - ax) * abx + (py - ay) * aby) / ab2))
        let clat = (ay + t * aby) / mLat
        let clon = (ax + t * abx) / mLon
        return point.distance(from: CLLocation(latitude: clat, longitude: clon))
    }
}

enum BearingUtils {
    /// Déplacement min (degrés lat+lon) pour recalculer un cap depuis la trajectoire.
    static let minDistanceForBearing: Double = 0.00005

    /// Calculates bearing (direction in degrees, 0=North, 90=East, 180=South, 270=West)
    /// between two geographic coordinates.
    static func calculateBearing(fromLat: Double, fromLon: Double, toLat: Double, toLon: Double) -> Double {
        let lat1 = fromLat * .pi / 180
        let lat2 = toLat * .pi / 180
        let deltaLon = (toLon - fromLon) * .pi / 180

        let y = sin(deltaLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(deltaLon)

        let bearing = atan2(y, x) * 180 / .pi
        return (bearing + 360).truncatingRemainder(dividingBy: 360)
    }

    /// Plus petit écart angulaire (0…180) entre deux caps.
    static func shortestAngleDelta(from: Double, to: Double) -> Double {
        let raw = abs(to - from).truncatingRemainder(dividingBy: 360)
        return raw > 180 ? 360 - raw : raw
    }

    /// Finds the closest point on a polyline shape and returns the bearing toward the next segment.
    static func getBearingFromShape(_ lat: Double, _ lon: Double, shapes: [[CLLocationCoordinate2D]]) -> Double? {
        var bestDist = Double.greatestFiniteMagnitude
        var bestBearing: Double?

        for coords in shapes where coords.count >= 2 {
            for i in 0..<coords.count {
                let dx = coords[i].latitude - lat
                let dy = coords[i].longitude - lon
                let dist = dx * dx + dy * dy
                if dist < bestDist {
                    bestDist = dist
                    let nextIdx = min(i + 1, coords.count - 1)
                    if nextIdx != i {
                        bestBearing = calculateBearing(
                            fromLat: coords[i].latitude, fromLon: coords[i].longitude,
                            toLat: coords[nextIdx].latitude, toLon: coords[nextIdx].longitude
                        )
                    } else if i > 0 {
                        bestBearing = calculateBearing(
                            fromLat: coords[i - 1].latitude, fromLon: coords[i - 1].longitude,
                            toLat: coords[i].latitude, toLon: coords[i].longitude
                        )
                    }
                }
            }
        }
        return bestBearing
    }
}

// MARK: - Vehicle type resolution (mirrors bus-connect normalizeType)

enum VehicleIconType: String {
    case bus, navette, tram, metro, train, ferry

    /// Asset Font Awesome `FaShuttleVan` (aligné bus-connect / react-icons).
    static let shuttleVanAssetName = "shuttle-van"

    var usesShuttleVanAsset: Bool { self == .navette }

    /// Nom préféré du SF Symbol (peut ne pas exister sur la version iOS courante).
    var sfSymbolName: String {
        switch self {
        case .bus:     return "bus.fill"
        case .navette: return "minibus.fill"   // SF Symbols 5 / iOS 17+
        case .tram:    return "tram.fill"
        case .metro:   return "tram.fill.tunnel"
        case .train:   return "train.side.front.car"
        case .ferry:   return "ferry.fill"
        }
    }

    /// Fallback toujours présent sur toutes les versions iOS supportées.
    var sfSymbolFallback: String {
        switch self {
        case .navette: return "bus.fill"
        default:       return sfSymbolName
        }
    }

    /// Résout le nom de symbole effectivement disponible sur la version iOS courante
    /// (utile pour SwiftUI `Image(systemName:)` qui ne peut pas faire de fallback).
    var resolvedSymbolName: String {
        if UIImage(systemName: sfSymbolName) != nil { return sfSymbolName }
        return sfSymbolFallback
    }

    /// Icône bitmap pour les marqueurs carte (navette = asset FaShuttleVan, sinon SF Symbol).
    func uiImage(textColor: UIColor, pointSize: CGFloat) -> UIImage? {
        if usesShuttleVanAsset {
            return Self.shuttleVanUIImage(textColor: textColor, height: pointSize * 0.85)
        }
        let symConfig = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
        let rawSym = UIImage(systemName: sfSymbolName, withConfiguration: symConfig)
            ?? UIImage(systemName: sfSymbolFallback, withConfiguration: symConfig)
        return rawSym?.withTintColor(textColor, renderingMode: .alwaysOriginal)
    }

    private static func shuttleVanUIImage(textColor: UIColor, height: CGFloat) -> UIImage? {
        guard let base = UIImage(named: shuttleVanAssetName)?.withRenderingMode(.alwaysTemplate) else {
            return nil
        }
        let aspect = base.size.width / max(base.size.height, 1)
        let targetSize = CGSize(width: height * aspect, height: height)
        let tinted = base.withTintColor(textColor, renderingMode: .alwaysOriginal)
        let format = UIGraphicsImageRendererFormat()
        format.scale = UIScreen.main.scale
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { _ in
            tinted.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }

    /// From GTFS route_type (fallback only)
    init(routeType: Int) {
        switch routeType {
        case 0:   self = .tram
        case 1:   self = .metro
        case 2:   self = .train
        case 4:   self = .ferry
        case 715: self = .navette
        default:  self = .bus
        }
    }

    /// From vehicle_details.vehicle_type string (primary, like bus-connect normalizeType)
    init(typeString: String) {
        switch typeString.lowercased() {
        case "navette", "shuttle":          self = .navette
        case "metro", "métro", "subway":    self = .metro
        case "tram", "tramway":             self = .tram
        case "train":                       self = .train
        case "bateau", "boat", "ferry":     self = .ferry
        default:                            self = .bus
        }
    }

    /// Type d’icône pour marqueurs carte.
    /// `vehicle_details` prime (y compris `bus` sur une ligne libellée navette / 715) ;
    /// sinon repli sur `routeType` GTFS / heuristique (715 → navette).
    /// Un `bus` en BDD n’écrase pas tram / métro / train / ferry.
    static func mapMarkerTypeString(
        vehicle: ActiveVehiclePosition,
        vehicleTypesMap: [String: String],
        routeType: Int
    ) -> String {
        if let vehicleId = vehicle.vehicleId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !vehicleId.isEmpty,
           let detailType = vehicleTypesMap[vehicleId],
           !detailType.isEmpty {
            let fromDetails = VehicleIconType(typeString: detailType)
            let fromRoute = VehicleIconType(routeType: routeType)
            if fromDetails != .bus { return fromDetails.rawValue }
            if fromRoute == .navette || fromRoute == .bus {
                return Self.bus.rawValue
            }
        }
        return Self(routeType: routeType).rawValue
    }
}

/// Icône véhicule SwiftUI — navette via asset FaShuttleVan, sinon SF Symbol.
struct VehicleTypeIcon: View {
    let iconType: VehicleIconType
    var size: CGFloat = 14
    var color: Color = .primary

    var body: some View {
        Group {
            if iconType.usesShuttleVanAsset {
                Image(VehicleIconType.shuttleVanAssetName)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size * 1.15, height: size * 0.85)
            } else {
                Image(systemName: iconType.resolvedSymbolName)
                    .font(.system(size: size, weight: .bold))
            }
        }
        .foregroundStyle(color)
    }
}

// MARK: - Custom vehicle annotation view
// Exact port of bus-connect map.js DOM marker style:
//   - circle 44pt + 3pt white border + drop shadow (z: above arrow)
//   - arrow SVG 34pt: path "M12 2 L22 22 L12 17 L2 22 Z", black fill + white stroke 2pt
//   - arrow centered on same anchor, offset outward by circleRadius + 2, rotated to bearing
//   - arrow behind circle in z-order

final class VehicleAnnotationView: MKAnnotationView {

    private let circleSize: CGFloat = 36
    private let arrowRenderSize: CGFloat = 27
    private let canvasSize: CGFloat = 74
    private let compactCircleSize: CGFloat = 24
    private let compactArrowSize: CGFloat = 18
    private let compactCanvasSize: CGFloat = 50
    /// Marge autour de l’icône pour le halo de sélection.
    private let selectionCanvasSize: CGFloat = 110

    private let haloImageView = UIImageView()
    private let arrowImageView = UIImageView()
    private let circleImageView = UIImageView()

    private var lastBearing: Double?
    private var lastMapHeading: Double = 0
    private var activeCircleSize: CGFloat = 36
    private var activeArrowSize: CGFloat = 27
    private var activeCanvasSize: CGFloat = 74
    private var lastConfigKey: String = ""
    private var lastHaloColor: UIColor = .clear

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = false
        frame = CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize)
        centerOffset = .zero
        backgroundColor = .clear
        layer.zPosition = 20_000
        displayPriority = .required
        collisionMode = .none
        zPriority = .max

        let cx = canvasSize / 2
        let cy = canvasSize / 2

        haloImageView.frame = CGRect(x: 0, y: 0, width: selectionCanvasSize, height: selectionCanvasSize)
        haloImageView.contentMode = .scaleAspectFit
        haloImageView.isHidden = true
        haloImageView.alpha = 0
        addSubview(haloImageView)

        // Arrow — behind circle
        arrowImageView.frame = CGRect(
            x: cx - arrowRenderSize / 2,
            y: cy - arrowRenderSize / 2,
            width: arrowRenderSize,
            height: arrowRenderSize
        )
        arrowImageView.image = Self.makeArrowImage(size: arrowRenderSize)
        arrowImageView.contentMode = .scaleAspectFit
        addSubview(arrowImageView)

        // Circle + icon drawn as a single composed UIImage — most reliable in MKAnnotationView
        circleImageView.frame = CGRect(x: cx - circleSize / 2, y: cy - circleSize / 2,
                                       width: circleSize, height: circleSize)
        circleImageView.contentMode = .scaleAspectFit
        circleImageView.layer.shadowColor = UIColor.black.cgColor
        circleImageView.layer.shadowOpacity = 0.3
        circleImageView.layer.shadowRadius = 8
        circleImageView.layer.shadowOffset = CGSize(width: 0, height: 2)
        addSubview(circleImageView)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(
        color: UIColor,
        textColor: UIColor,
        vehicleType: String,
        bearing: Double?,
        mapHeading: Double,
        compact: Bool = false,
        prominent: Bool = false
    ) {
        let configKey = Self.makeConfigKey(
            color: color, textColor: textColor,
            vehicleType: vehicleType, compact: compact, prominent: prominent
        )
        lastBearing = bearing
        lastMapHeading = mapHeading

        // Reconfiguration uniquement si quelque chose change (couleur, type, taille).
        // Sinon on ne touche pas à l'image / aux frames — sinon MapKit anime la vue vers
        // (0,0) pendant les pans/rotations et le bus "saute" hors écran.
        if configKey == lastConfigKey {
            updateArrow()
            return
        }
        lastConfigKey = configKey

        activeCircleSize = compact ? compactCircleSize : circleSize
        activeArrowSize = compact ? compactArrowSize : arrowRenderSize
        activeCanvasSize = prominent ? selectionCanvasSize : (compact ? compactCanvasSize : canvasSize)

        // IMPORTANT: ne pas réécrire `frame.origin` — c'est MapKit qui positionne
        // la vue à partir de `coordinate`/`centerOffset`. Réécrire le frame à (0,0)
        // provoque le bug "icône en haut à gauche" + animation de rétrécissement.
        UIView.performWithoutAnimation {
            bounds = CGRect(x: 0, y: 0, width: activeCanvasSize, height: activeCanvasSize)

            let cx = activeCanvasSize / 2
            let cy = activeCanvasSize / 2

            haloImageView.isHidden = !prominent
            if prominent {
                haloImageView.frame = CGRect(
                    x: cx - selectionCanvasSize / 2,
                    y: cy - selectionCanvasSize / 2,
                    width: selectionCanvasSize,
                    height: selectionCanvasSize
                )
                if lastHaloColor != color {
                    lastHaloColor = color
                    haloImageView.image = Self.makeSelectionHaloImage(color: color, size: selectionCanvasSize)
                }
                haloImageView.alpha = 1
            } else {
                haloImageView.alpha = 0
            }

            circleImageView.frame = CGRect(
                x: cx - activeCircleSize / 2,
                y: cy - activeCircleSize / 2,
                width: activeCircleSize,
                height: activeCircleSize
            )
            circleImageView.layer.shadowOpacity = prominent ? 0.34 : (compact ? 0.18 : 0.28)
            circleImageView.layer.shadowRadius = prominent ? 6 : (compact ? 3 : 6)

            let iconType = VehicleIconType(typeString: vehicleType)
            circleImageView.image = Self.makeCircleImage(
                color: color,
                textColor: textColor,
                iconType: iconType,
                size: activeCircleSize,
                borderWidth: prominent ? 3.5 : (compact ? 2 : 2.5)
            )

            arrowImageView.image = Self.makeArrowImage(size: activeArrowSize)
            arrowImageView.bounds = CGRect(x: 0, y: 0, width: activeArrowSize, height: activeArrowSize)
        }
        updateSelectionPulse(prominent: prominent)
        updateArrow()
    }

    private func updateSelectionPulse(prominent: Bool) {
        haloImageView.layer.removeAnimation(forKey: "selectionPulse")
        guard prominent else { return }

        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.94
        scale.toValue = 1.06
        scale.duration = 1.35
        scale.autoreverses = true
        scale.repeatCount = .infinity
        scale.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.72
        fade.toValue = 1.0
        fade.duration = 1.35
        fade.autoreverses = true
        fade.repeatCount = .infinity
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)

        haloImageView.layer.add(scale, forKey: "selectionPulse")
        haloImageView.layer.add(fade, forKey: "selectionPulseOpacity")
    }

    /// Halo concentrique autour du véhicule sélectionné.
    private static func makeSelectionHaloImage(color: UIColor, size: CGFloat) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
        return renderer.image { _ in
            let center = CGPoint(x: size / 2, y: size / 2)
            let rings: [(radiusFactor: CGFloat, alpha: CGFloat, lineWidth: CGFloat)] = [
                (0.46, 0.10, 0),
                (0.38, 0.16, 0),
                (0.30, 0.24, 1.5),
            ]
            for ring in rings {
                let radius = size * ring.radiusFactor / 2
                let rect = CGRect(
                    x: center.x - radius,
                    y: center.y - radius,
                    width: radius * 2,
                    height: radius * 2
                )
                if ring.lineWidth > 0 {
                    color.withAlphaComponent(ring.alpha).setStroke()
                    let path = UIBezierPath(ovalIn: rect)
                    path.lineWidth = ring.lineWidth
                    path.stroke()
                } else {
                    color.withAlphaComponent(ring.alpha).setFill()
                    UIBezierPath(ovalIn: rect).fill()
                }
            }
        }
    }

    /// Met à jour uniquement le cap (bearing) et l'orientation carte sans toucher au reste.
    func updateBearing(_ bearing: Double?, mapHeading: Double) {
        lastBearing = bearing
        lastMapHeading = mapHeading
        updateArrow()
    }

    private static func makeConfigKey(
        color: UIColor, textColor: UIColor,
        vehicleType: String, compact: Bool, prominent: Bool
    ) -> String {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        color.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        textColor.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return "\(Int(r1*255)),\(Int(g1*255)),\(Int(b1*255)),\(Int(a1*255))|\(Int(r2*255)),\(Int(g2*255)),\(Int(b2*255)),\(Int(a2*255))|\(vehicleType)|\(compact ? 1 : 0)|\(prominent ? 1 : 0)"
    }

    /// Draws the filled circle + white border + SF Symbol icon in a single bitmap.
    /// Using Core Graphics directly avoids all UIView/tintColor propagation issues in MKAnnotationView.
    private static func makeCircleImage(color: UIColor, textColor: UIColor,
                                        iconType: VehicleIconType, size: CGFloat,
                                        borderWidth: CGFloat = 3) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
        return renderer.image { _ in
            let gc = UIGraphicsGetCurrentContext()!
            let bounds = CGRect(x: 0, y: 0, width: size, height: size)

            gc.setFillColor(UIColor.white.cgColor)
            gc.fillEllipse(in: bounds)

            gc.setFillColor(color.cgColor)
            gc.fillEllipse(in: bounds.insetBy(dx: borderWidth, dy: borderWidth))

            let ptSize = size * 0.38
            if let sym = iconType.uiImage(textColor: textColor, pointSize: ptSize) {
                let iw = sym.size.width, ih = sym.size.height
                sym.draw(in: CGRect(x: (size - iw) / 2, y: (size - ih) / 2, width: iw, height: ih))
            }
        }
    }

    private func updateArrow() {
        guard let bearing = lastBearing else {
            arrowImageView.isHidden = true
            return
        }
        arrowImageView.isHidden = false

        let arrowDistance = activeCircleSize / 2 + (activeCircleSize <= 30 ? 1.5 : 2)
        let effectiveAngle = (bearing - lastMapHeading) * .pi / 180
        let cx = activeCanvasSize / 2, cy = activeCanvasSize / 2
        let offsetX = CGFloat(sin(effectiveAngle)) * arrowDistance
        let offsetY = -CGFloat(cos(effectiveAngle)) * arrowDistance

        arrowImageView.center = CGPoint(x: cx + offsetX, y: cy + offsetY)
        arrowImageView.transform = CGAffineTransform(rotationAngle: effectiveAngle)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -10, dy: -10).contains(point)
    }

    // Arrow: "M12 2 L22 22 L12 17 L2 22 Z" — black fill with white border
    private static func makeArrowImage(size: CGFloat) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
        return renderer.image { ctx in
            let gc = ctx.cgContext
            let scale = size / 24.0

            let arrowPath = CGMutablePath()
            arrowPath.move(to:    CGPoint(x: 12 * scale, y: 2  * scale))
            arrowPath.addLine(to: CGPoint(x: 22 * scale, y: 22 * scale))
            arrowPath.addLine(to: CGPoint(x: 12 * scale, y: 17 * scale))
            arrowPath.addLine(to: CGPoint(x: 2  * scale, y: 22 * scale))
            arrowPath.closeSubpath()

            gc.saveGState()
            gc.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 4,
                         color: UIColor.black.withAlphaComponent(0.5).cgColor)
            gc.setLineWidth(5 * scale)
            gc.setLineJoin(.round)
            gc.setStrokeColor(UIColor.white.cgColor)
            gc.addPath(arrowPath)
            gc.strokePath()
            gc.restoreGState()

            gc.setFillColor(UIColor.black.cgColor)
            gc.addPath(arrowPath)
            gc.fillPath()
        }
    }
}

// MARK: - Sheet style modifier (presentationBackground / cornerRadius iOS 16.4+)

private struct VehiclePanelSheetStyle: ViewModifier {
    let bg: Color
    func body(content: Content) -> some View {
        if #available(iOS 16.4, *) {
            content
                .presentationBackground(bg)
                .presentationCornerRadius(24)
        } else {
            content
        }
    }
}

// MARK: - Bus indicator for vehicle timeline panel

private struct VehicleTimelineBusIndicator: View {
    let lineColor: Color
    let iconType: VehicleIconType
    static let circleSize: CGFloat = 26
    private static let arrowSize: CGFloat = 5

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle()
                    .fill(lineColor)
                    .frame(width: Self.circleSize, height: Self.circleSize)
                    .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 2))
                VehicleTypeIcon(
                    iconType: iconType,
                    size: 11,
                    color: lineColor.readableTextColor
                )
            }
            Triangle()
                .fill(lineColor)
                .frame(width: 8, height: Self.arrowSize)
        }
        .shadow(color: lineColor.opacity(0.35), radius: 4)
    }
}

// MARK: - Badge « Dernière position il y a… » (tick 1 s, reset uniquement si le bus bouge)

/// Petit badge numéro véhicule — fond transport + contour gris (pas de préfixe « n° »).
struct VehicleNumberBadge: View {
    let number: String

    var body: some View {
        Text(number)
            .font(.system(size: 10, weight: .bold, design: .rounded))
            .foregroundStyle(Color(.secondaryLabel))
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Color(.secondarySystemGroupedBackground), in: Rectangle())
            .overlay(
                Rectangle()
                    .strokeBorder(Color(.separator).opacity(0.55), lineWidth: 1)
            )
            .accessibilityLabel("Véhicule \(number)")
    }
}

/// Carte carrée statut véhicule —
/// trajet pas commencé → vert « DÉPART DANS X MIN » (même à l'arrêt),
/// sinon `STOPPED_AT` → rouge (alterne « À L'ARRÊT » / nom),
/// sinon bleu « VÉHICULE EN MOUVEMENT ».
/// Largeur = texte courant uniquement (s’allonge / se réduit à chaque alternance).
struct VehicleMotionStatusBadge: View {
    let vehicle: ActiveVehiclePosition
    /// Nom de l'arrêt courant quand `STOPPED_AT` — alterne avec « À L'ARRÊT ».
    var atStopName: String? = nil
    var compact: Bool = false
    /// Le trajet associé n'a pas encore commencé (bus en pause terminus).
    var tripNotStarted: Bool = false
    /// Minutes avant le 1er départ théorique (+ retard) — affiché à la place de « EN ATTENTE ».
    var minutesUntilDeparture: Int? = nil
    /// Force l'état « à l'arrêt » quand l'ancrage GPS place le bus sur un arrêt
    /// alors que le flux brut ne le déclare pas encore (aligne badge et timeline).
    var atStop: Bool = false

    @State private var showStopName = false
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion

    private var isStopped: Bool {
        if atStop { return true }
        let raw = vehicle.currentStatus?.uppercased() ?? ""
        return raw.contains("STOPPED_AT") || raw == "STOPPED" || raw == "1"
    }

    private var resolvedStopName: String? {
        let name = atStopName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !name.isEmpty else { return nil }
        return name.uppercased(with: Locale(identifier: "fr_FR"))
    }

    private var accent: Color {
        // Trajet pas commencé : toujours vert (compte à rebours), même à l'arrêt.
        if tripNotStarted { return .green }
        if isStopped { return .red }
        return .blue
    }

    /// Libellé « départ dans X min » (trajet pas encore commencé).
    private var departureCountdownLabel: String {
        guard let minutes = minutesUntilDeparture else { return "DÉPART BIENTÔT" }
        if minutes <= 0 { return "DÉPART IMMINENT" }
        if minutes == 1 { return "DÉPART DANS 1 MIN" }
        return "DÉPART DANS \(minutes) MIN"
    }

    /// Trajet non commencé → compte à rebours (même à l'arrêt).
    /// Sinon « À L'ARRÊT » / nom, sinon « VÉHICULE EN MOUVEMENT ».
    private var label: String {
        if tripNotStarted { return departureCountdownLabel }
        if isStopped {
            if showStopName, let resolvedStopName { return resolvedStopName }
            return "À L'ARRÊT"
        }
        return "VÉHICULE EN MOUVEMENT"
    }

    private var alternationKey: String {
        "\(vehicle.id)|\(isStopped)|\(tripNotStarted)|\(resolvedStopName ?? "")|\(minutesUntilDeparture.map(String.init) ?? "")"
    }

    var body: some View {
        Text(label)
            .font(compact ? .system(size: 11, weight: .bold) : .system(size: 10, weight: .bold))
            .foregroundStyle(accent)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .padding(.horizontal, compact ? 8 : 7)
            .padding(.vertical, compact ? 5 : 4)
            .background(accent.opacity(0.12), in: Rectangle())
            // Largeur intrinsèque du libellé affiché — pas d’étirement HStack.
            .fixedSize()
            .id(label)
            .transition(.opacity)
            .animation(
                accessibilityReduceMotion ? nil : .easeInOut(duration: 0.28),
                value: label
            )
            .accessibilityLabel(
                tripNotStarted
                    ? accessibilityDepartureLabel
                    : isStopped
                        ? (atStopName.map { "À l'arrêt à \($0)" } ?? "Véhicule à l'arrêt")
                        : "Véhicule en mouvement"
            )
            .task(id: alternationKey) {
                showStopName = false
                // Pas d'alternance pendant le compte à rebours départ.
                guard !tripNotStarted, isStopped, resolvedStopName != nil else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 2_400_000_000)
                    if Task.isCancelled { break }
                    if accessibilityReduceMotion {
                        showStopName.toggle()
                    } else {
                        withAnimation(.easeInOut(duration: 0.28)) {
                            showStopName.toggle()
                        }
                    }
                }
            }
    }

    private var accessibilityDepartureLabel: String {
        guard let minutes = minutesUntilDeparture else {
            return "Départ bientôt"
        }
        if minutes <= 0 { return "Départ imminent" }
        if minutes == 1 { return "Départ dans 1 minute" }
        return "Départ dans \(minutes) minutes"
    }
}

/// Badge hors tracé GTFS — fond rouge, texte noir.
struct VehicleDeviationBadge: View {
    var compact: Bool = false

    var body: some View {
        Text("DÉVIATION")
            .font(compact ? .system(size: 11, weight: .bold) : .system(size: 10, weight: .bold))
            .foregroundStyle(.black)
            .lineLimit(1)
            .padding(.horizontal, compact ? 9 : 8)
            .padding(.vertical, compact ? 5 : 4)
            .background(Color.red, in: Rectangle())
            .accessibilityLabel("Véhicule en déviation")
    }
}

/// Chrono badge : `RecordedAtTime` Server R uniquement (via `VehicleLastMovedStore`).
/// Jamais `Date()` — la 1ʳᵉ ouverture doit montrer l’âge réel du feed.

struct VehicleLastPositionBadge: View {
    let vehicle: ActiveVehiclePosition
    var font: Font = .system(size: 10, weight: .medium)
    var capsule: Bool = true
    /// Libellés courts (« Il y a 9 s ») pour headers compacts.
    var compact: Bool = false

    @State private var lastMovedAt: Date?
    @State private var lastLat: Double?
    @State private var lastLon: Double?

    init(
        vehicle: ActiveVehiclePosition,
        font: Font = .system(size: 10, weight: .medium),
        capsule: Bool = true,
        compact: Bool = false
    ) {
        self.vehicle = vehicle
        self.font = font
        self.capsule = capsule
        self.compact = compact
        // Seed synchrone — évite le flash « Temps réel » / « Live » au 1er frame.
        let seed = Self.initialSeed(from: vehicle)
        _lastMovedAt = State(initialValue: seed.movedAt)
        _lastLat = State(initialValue: seed.lat)
        _lastLon = State(initialValue: seed.lon)
    }

    private var pillColor: Color {
        vehicle.isApproximate ? .orange : .green
    }

    private var clockKey: String { vehicle.globalMapKey }

    /// Empreinte position (~1 m) — déclenche le reset dès que le feed bouge.
    private var positionKey: String {
        guard let c = vehicle.coordinate else { return "nil|\(clockKey)" }
        return String(format: "%.5f,%.5f|%@", c.latitude, c.longitude, clockKey)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: compact ? 5 : 4) {
                Circle().fill(pillColor).frame(width: compact ? 6 : 5, height: compact ? 6 : 5)
                Text(label(at: context.date))
                    .font(compact ? .system(size: 11, weight: .semibold) : font)
                    .foregroundStyle(pillColor)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .padding(.horizontal, compact ? 9 : 8)
            .padding(.vertical, compact ? 5 : 4)
            .background {
                // Carré (comme le badge ligne) — plus de capsule arrondie.
                if capsule {
                    Rectangle().fill(pillColor.opacity(0.12))
                } else {
                    pillColor.opacity(0.1)
                }
            }
            // Re-check chaque seconde (plus fiable que onChange seul sur le sheet).
            .onChange(of: context.date) { _ in
                syncLastMoved(from: vehicle, forceSeed: false)
            }
        }
        .onAppear { syncLastMoved(from: vehicle, forceSeed: true) }
        .onChange(of: clockKey) { _ in
            let seed = Self.initialSeed(from: vehicle)
            lastMovedAt = seed.movedAt
            lastLat = seed.lat
            lastLon = seed.lon
            syncLastMoved(from: vehicle, forceSeed: true)
        }
        .onChange(of: positionKey) { _ in
            syncLastMoved(from: vehicle, forceSeed: false)
        }
    }

    private func label(at now: Date) -> String {
        if vehicle.isApproximate {
            return compact ? "Approx." : "Position approximative"
        }
        // Fallback synchrone si l’état n’est pas encore peuplé (pas « Temps réel »).
        let movedAt = lastMovedAt
            ?? VehicleLastMovedStore.feedDate(from: vehicle)
            ?? VehicleLastMovedStore.entry(for: vehicle.globalMapKey)?.movedAt
            ?? vehicle.elapsedSeconds.map { now.addingTimeInterval(-TimeInterval($0)) }
        guard let movedAt else {
            return compact ? "À l'instant" : "Dernière position à l'instant"
        }
        let elapsed = max(0, Int(now.timeIntervalSince(movedAt)))
        if compact {
            if elapsed < 2 { return "À l'instant" }
            if elapsed < 60 { return "Il y a \(elapsed) s" }
            if elapsed < 3600 { return "Il y a \(max(1, elapsed / 60)) min" }
            return "Il y a \(max(1, elapsed / 3600)) h"
        }
        if elapsed < 2 { return "Dernière position à l'instant" }
        if elapsed < 60 { return "Dernière position il y a \(elapsed) s" }
        if elapsed < 3600 {
            let mins = max(1, elapsed / 60)
            return "Dernière position il y a \(mins) min"
        }
        let hours = max(1, elapsed / 3600)
        return "Dernière position il y a \(hours) h"
    }

    /// Seed avant le 1er paint (store timeline / `RecordedAtTime`).
    private static func initialSeed(
        from vehicle: ActiveVehiclePosition
    ) -> (movedAt: Date?, lat: Double?, lon: Double?) {
        VehicleLastMovedStore.observe(vehicle)
        let key = vehicle.globalMapKey
        if let coord = vehicle.coordinate {
            return (
                seedDate(from: vehicle, key: key, coord: coord),
                coord.latitude,
                coord.longitude
            )
        }
        let movedAt = VehicleLastMovedStore.entry(for: key)?.movedAt
            ?? VehicleLastMovedStore.feedDate(from: vehicle)
        return (movedAt, nil, nil)
    }

    private func syncLastMoved(from vehicle: ActiveVehiclePosition, forceSeed: Bool) {
        // Toujours pousser le feed Server R dans le store (timeline peut avoir
        // observé avant l’ouverture badge).
        VehicleLastMovedStore.observe(vehicle)

        let key = vehicle.globalMapKey

        // Adopter le store si vide, ou si la flotte a déjà vu un vrai déplacement
        // (≥ 5 m) que ce badge n’a pas encore pris en compte.
        if let stored = VehicleLastMovedStore.entry(for: key) {
            let storeMoved: Bool = {
                guard let prevLat = lastLat, let prevLon = lastLon else { return true }
                let prev = CLLocation(latitude: prevLat, longitude: prevLon)
                let next = CLLocation(latitude: stored.lat, longitude: stored.lon)
                return prev.distance(from: next) >= VehicleLastMovedStore.moveThresholdMeters
            }()
            if lastMovedAt == nil || (storeMoved && stored.movedAt > (lastMovedAt ?? .distantPast)) {
                lastMovedAt = stored.movedAt
                lastLat = stored.lat
                lastLon = stored.lon
            }
        }

        guard let coord = vehicle.coordinate else {
            if lastMovedAt == nil {
                lastMovedAt = VehicleLastMovedStore.entry(for: key)?.movedAt
                    ?? VehicleLastMovedStore.feedDate(from: vehicle)
            }
            return
        }

        if let prevLat = lastLat, let prevLon = lastLon {
            let prev = CLLocation(latitude: prevLat, longitude: prevLon)
            let next = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
            if prev.distance(from: next) < VehicleLastMovedStore.moveThresholdMeters {
                // Même GPS : chrono continue. Re-seed si 1er passage sans stamp
                // (Server R arrive après l’ouverture de la modal).
                if lastMovedAt == nil {
                    lastMovedAt = Self.seedDate(from: vehicle, key: key, coord: coord)
                }
                return
            }
            // GPS a bougé → reset à maintenant. `RecordedAtTime` Server R a
            // souvent déjà ~15–20 s de retard → sinon le badge reste à « 18 s ».
            let now = Date()
            lastLat = coord.latitude
            lastLon = coord.longitude
            lastMovedAt = now
            VehicleLastMovedStore.remember(
                key: key, movedAt: now, lat: coord.latitude, lon: coord.longitude
            )
            return
        }

        lastLat = coord.latitude
        lastLon = coord.longitude
        if forceSeed || lastMovedAt == nil {
            lastMovedAt = Self.seedDate(from: vehicle, key: key, coord: coord)
        }
    }

    /// Store partagé (même GPS) ou `RecordedAtTime` brut — jamais `Date()`.
    private static func seedDate(
        from vehicle: ActiveVehiclePosition,
        key: String,
        coord: CLLocationCoordinate2D
    ) -> Date? {
        if let stored = VehicleLastMovedStore.restoredMovedAt(for: key, coord: coord) {
            return stored
        }
        if let feed = VehicleLastMovedStore.feedDate(from: vehicle) {
            return feed
        }
        return VehicleLastMovedStore.entry(for: key)?.movedAt
    }
}

// MARK: - Vehicle info panel (bottom sheet, timeline style)

struct VehicleInfoPanel: View {
    let vehicle: ActiveVehiclePosition
    let stops: [VehicleStopRow]
    let details: VehicleDetails?
    let realtime: TripRealtimeSnapshot?
    let isLoading: Bool
    let routeColor: Color
    let routeShortName: String
    let routeLongName: String?
    let routeType: Int
    let vehicleTypesMap: [String: String]
    /// StopTimeList Cityway (optionnel) — plafonne l’ancre avec Server R sans sauter le GPS.
    var citywayStopTimes: [CitywaySDHStopTime]? = nil
    /// Position du bus sur le tracé GTFS (optionnelle). Quand elle est fournie,
    /// elle prime sur toute la géométrie « droite entre deux arrêts » : c'est la
    /// seule qui distingue deux passages au même endroit et qui ne déclare un
    /// arrêt franchi que si le bus l'a dépassé sur la route.
    var shapeFix: TripShapeFix? = nil
    /// Trip id GTFS pour `TripShapeProgressStore` (Cityway résolu prioritaire).
    var shapeProgressTripId: String? = nil

    @State private var panelDetent: PresentationDetent = .medium
    /// Plancher anti-recul icône / enrich (aligné timeline horaires + Android).
    @State private var stickyStopIndex: Int = 0
    @State private var stickyProgress: Double = 0
    /// Séquences déjà franchies — remplies hors du body pour que l’ouverture
    /// de « Voir le trajet » ne recalcule pas la géométrie à chaque rangée.
    @State private var cachedPassedSequences: Set<Int> = []
    @State private var passedCacheReady = false
    /// Villes précalculées (évite de rescaner toute la liste à chaque rangée).
    @State private var cachedPropagatedCities: [Int: String] = [:]
    @Environment(\.colorScheme) private var colorScheme

    /// Snapshot sans pics de retard aberrants (ex. +31 isolé).
    private var sanitizedRealtime: TripRealtimeSnapshot? {
        RouteMapView.sanitizedRealtime(realtime, stops: stops)
    }

    private let timeColumnWidth: CGFloat = 52
    private let dotColumnWidth: CGFloat = 32
    /// Marge après la colonne heure — identique dans les rangées et le fond timeline.
    private let timeColumnTrailing: CGFloat = 8
    /// Espacement HStack entre colonne heure et colonne point — identique partout pour aligner ligne / pastilles.
    private let rowHStackSpacing: CGFloat = 6
    /// Largeur jusqu’au début de la colonne des points (sans le `spacing` du HStack).
    private var timelineGutterWidth: CGFloat { timeColumnWidth + timeColumnTrailing }

    /// Marge latérale du contenu timeline (heures / trait / textes) — le fond de ligne courante est pleine largeur au-delà de cette marge.
    private let timelineHorizontalInset: CGFloat = 16
    /// Hauteur fixe par rangée — permet LazyVStack + Y bus sans GeometryReader
    /// (sinon 80+ rangées + PreferenceKey = scroll qui rame).
    private static let timelineRowHeight: CGFloat = 76
    private static let timelineContentTopInset: CGFloat = 8
    private static let timelineDotCenterInRow: CGFloat = 28

    private var vehicleIconType: VehicleIconType {
        VehicleIconType(typeString: VehicleIconType.mapMarkerTypeString(
            vehicle: vehicle,
            vehicleTypesMap: vehicleTypesMap,
            routeType: routeType
        ))
    }

    /// Shows last stop name once loaded, falls back to routeLongName while loading.
    private var destination: String {
        if let last = stops.last { return last.stopName }
        return routeLongName ?? ""
    }

    /// Véhicule ancré GPS / Server R (même logique que la timeline Timetable).
    private var anchored: ActiveVehiclePosition {
        Self.anchoredVehicle(
            vehicle,
            stops: stops,
            stopTimeList: citywayStopTimes,
            realtime: sanitizedRealtime,
            minStopIndex: stickyStopIndex
        )
    }

    /// Tracé exploitable pour la liste d'arrêts affichée.
    private var activeShapeFix: TripShapeFix? {
        guard let shapeFix, shapeFix.matches(stopCount: stops.count) else { return nil }
        return shapeFix
    }

    /// Met à jour le plancher sticky hors du body SwiftUI (anti téléport).
    private func ratchetStickyFromAnchor() {
        // Avec le tracé, l'abscisse curviligne progresse déjà de façon monotone :
        // le plancher sticky ne ferait que figer l'icône en cas d'erreur. Il est
        // remis à zéro car il a pu être posé avant l'arrivée du tracé.
        if let fix = activeShapeFix {
            if stickyProgress != 0 { stickyProgress = 0 }
            if stickyStopIndex != 0 { stickyStopIndex = 0 }
            rememberShapeProgress(fix)
            warmPassedCache(using: fix)
            return
        }
        let enriched = anchored
        if let seq = enriched.stopSequence,
           let idx = stops.firstIndex(where: { $0.sequence == seq }),
           let coord = enriched.coordinate,
           let lat = stops[idx].lat, let lon = stops[idx].lon {
            let d = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                .distance(from: CLLocation(latitude: lat, longitude: lon))
            if d < 250 {
                stickyStopIndex = max(stickyStopIndex, idx)
            }
        }
        // Progression icône (1× / tick véhicule, pas à chaque redraw).
        if let raw = rawBusTimelineProgress() {
            let next = min(raw, stickyProgress + 1.15)
            stickyProgress = max(stickyProgress, next)
            // Relâchement drive-by / fantôme : raw nettement derrière.
            if raw + 1.0 < stickyProgress {
                stickyProgress = raw
            }
        }
        warmPassedCache(using: nil)
    }

    /// Mémorise l'abscisse du bus : la fiche horaires et la carte partagent ce
    /// point de repère pour départager deux projections possibles, et il survit à
    /// la fermeture du panneau.
    private func rememberShapeProgress(_ fix: TripShapeFix) {
        guard isTripStarted else { return }
        let tripId = (shapeProgressTripId ?? vehicle.tripId)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !tripId.isEmpty else { return }
        let previous = TripShapeProgressStore.entry(
            vehicleKey: vehicle.globalMapKey, tripId: tripId
        )?.offset
        TripShapeProgressStore.remember(
            offset: fix.offset,
            servedStopFloor: fix.servedStopFloor,
            vehicleKey: vehicle.globalMapKey,
            tripId: tripId,
            allowFloorRetreat: previous.map { fix.offset + 80 < $0 } ?? false
        )
    }

    /// Progression brute index + fraction (GPS), sans plancher.
    private func rawBusTimelineProgress() -> Double? {
        guard isTripStarted, let currIdx = currentStopIndex else { return nil }
        if currIdx >= stops.count { return Double(stops.count - 1) }
        // À quai → pile sur le dot (comme TimetableView). Le tracé peut
        // projeter quelques mètres après le poteau (route vs quai) : si on
        // applique `stopProgress` en premier, l'icône avance alors que le
        // badge dit encore « à l'arrêt ».
        if vehicleIsParkedAtTarget(currIdx) { return Double(currIdx) }
        // Fraction mesurée sur la route quand le tracé est connu, bornée au
        // segment visé (la marge de franchissement peut le dépasser un peu).
        if let progress = activeShapeFix?.stopProgress {
            return min(max(progress, Double(max(0, currIdx - 1))), Double(currIdx))
        }
        guard currIdx > 0 else { return 0 }
        return Double(currIdx - 1) + gpsProgressToward(currIdx)
    }

    /// Fraction 0…1 sur le segment (currIdx-1 → currIdx).
    private func gpsProgressToward(_ currIdx: Int) -> Double {
        guard currIdx > 0, currIdx < stops.count,
              let coord = anchored.coordinate,
              let aLat = stops[currIdx - 1].lat, let aLon = stops[currIdx - 1].lon,
              let bLat = stops[currIdx].lat, let bLon = stops[currIdx].lon
        else { return 0.5 }
        let a = CLLocation(latitude: aLat, longitude: aLon)
        let b = CLLocation(latitude: bLat, longitude: bLon)
        let seg = a.distance(from: b)
        guard seg > 1 else { return 0.5 }
        let v = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        let remaining = v.distance(from: b)
        return max(0, min(1, (seg - remaining) / seg))
    }

    /// Ancre la séquence véhicule sur le GPS (et plafonne avec Server R).
    static func anchoredVehicle(
        _ vehicle: ActiveVehiclePosition,
        stops: [VehicleStopRow],
        stopTimeList: [CitywaySDHStopTime]? = nil,
        realtime: TripRealtimeSnapshot? = nil,
        minStopIndex: Int = 0
    ) -> ActiveVehiclePosition {
        guard !stops.isEmpty else { return vehicle }
        let entries = stops.map { row -> StopTimeEntry in
            StopTimeEntry(
                stopId: row.stopId,
                arrivalTime: nil,
                departureTime: row.scheduledTime,
                stopSequence: row.sequence,
                stops: StopInfo(
                    stopId: row.stopId,
                    stopName: row.stopName,
                    city: row.city,
                    stopDesc: row.stopDesc,
                    stopLat: row.lat,
                    stopLon: row.lon
                )
            )
        }
        return CitywaySDHVehicleMatching.enrichWithNearestStop(
            vehicle,
            stops: entries,
            stopTimeList: stopTimeList,
            minStopIndex: minStopIndex,
            delayMinutesForStop: { entry in
                realtime?.stopOnlyDelayMinutes(
                    stopId: entry.stopId,
                    stopSequence: entry.stopSequence
                ) ?? 0
            }
        )
    }

    // MARK: Stop state helpers (aligné Android `isVehicleStopPassedOnTrip`)

    /// Un arret encore loin dans le futur ne peut pas avoir ete desservi, meme si
    /// la sequence vehicule le pretend (homonymes, Order Server R en avance).
    private func isStopDue(_ stop: VehicleStopRow) -> Bool {
        Self.isStopDue(stop, stops: stops, realtime: sanitizedRealtime)
    }

    /// Progression alignée `TimetableView.isStopPassed` : même index cible que
    /// l'icône (pas un `hasPassed` isolé qui pouvait diverger du panneau).
    private func isStopPassed(_ stop: VehicleStopRow) -> Bool {
        guard isTripStarted else { return false }
        // Course finie : tout grisé + trait plein, sans GPS (réf. TimetableView).
        if isTripFinished { return true }
        guard let stopIdx = stops.firstIndex(where: { $0.id == stop.id }) else { return false }

        if let target = currentStopIndex {
            if target == 0 { return false }
            let stopped = vehicleIsParkedAtTarget(target)
            if let targetSeq = stops[safe: target]?.sequence {
                if stopped { return stop.sequence < targetSeq }
                if let previousSeq = stops[safe: target - 1]?.sequence {
                    return stop.sequence <= previousSeq
                }
            }
            return stopped ? stopIdx < target : stopIdx <= target - 1
        }

        if passedCacheReady {
            return cachedPassedSequences.contains(stop.sequence)
        }
        return Self.stopPassedOnTrip(
            stop,
            stops: stops,
            vehicle: anchored,
            realtime: sanitizedRealtime,
            shapeFix: activeShapeFix
        )
    }

    private func vehicleIsParkedAtTarget(_ target: Int) -> Bool {
        guard let stop = stops[safe: target], let coord = vehicle.coordinate,
              let lat = stop.lat, let lon = stop.lon else {
            return isVehicleStoppedAtCurrentStop
        }
        // Déjà repartí le long du trajet → plus à quai (même encore proche
        // à vol d'oiseau juste après le départ).
        if Self.hasLeftStop(target, stops: stops, coordinate: coord) {
            return false
        }
        let d = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
            .distance(from: CLLocation(latitude: lat, longitude: lon))
        // 40 m = TimetableView / StopSchedule (chaussée Server R vs quai).
        if d < 40 { return true }
        return isVehicleStoppedAtCurrentStop && d <= 120
    }

    private func warmPassedCache(using fix: TripShapeFix?) {
        guard isTripStarted else {
            if !cachedPassedSequences.isEmpty { cachedPassedSequences = [] }
            if passedCacheReady { passedCacheReady = false }
            return
        }
        let vehicle = anchored
        var passed = Set<Int>()
        passed.reserveCapacity(stops.count)
        for stop in stops {
            if Self.stopPassedOnTrip(
                stop,
                stops: stops,
                vehicle: vehicle,
                realtime: sanitizedRealtime,
                shapeFix: fix ?? activeShapeFix
            ) {
                passed.insert(stop.sequence)
            }
        }
        cachedPassedSequences = passed
        passedCacheReady = true
    }

    /// Indice du prochain arrêt (icône + distances) — GPS / ancre, pas Order seul.
    private var currentStopIndex: Int? {
        guard !stops.isEmpty else { return nil }
        if !isTripStarted { return 0 }
        // Trajet terminé : plus d'arrêt « courant » / distances GPS.
        if isTripFinished { return nil }

        // Tracé de la course → l'abscisse tranche (ne pas plafonner en pleine
        // ligne : ça retenait l'icône avant Juillet/Gare). Filet uniquement
        // sur le terminus trop tôt (pause quai / course future).
        // Filet chaussée vs poteau (Server R) : rester à quai si le GPS / statut
        // le disent encore, même si le tracé a déjà « dépassé » de quelques m.
        if let fix = activeShapeFix {
            let shapeIdx = fix.nextStopIndex ?? (stops.count - 1)
            let parkedIdx: Int = {
                if shapeIdx > 0, vehicleIsParkedAtTarget(shapeIdx - 1) {
                    return shapeIdx - 1
                }
                if vehicleIsParkedAtTarget(shapeIdx) {
                    return shapeIdx
                }
                return shapeIdx
            }()
            if parkedIdx >= stops.count - 1 {
                return scheduleCappedIndex(parkedIdx)
            }
            return parkedIdx
        }

        let v = anchored
        if let seq = v.stopSequence,
           let idx = stops.firstIndex(where: { $0.sequence == seq }) {
            // STOPPED_AT encore affiché alors que le GPS a déjà repartí.
            if let coord = v.coordinate,
               Self.hasLeftStop(idx, stops: stops, coordinate: coord) {
                return scheduleCappedIndex(min(idx + 1, stops.count - 1))
            }
            return scheduleCappedIndex(idx)
        }
        let vid = v.stopId?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let vid, !vid.isEmpty,
           let idx = stops.firstIndex(where: { ($0.stopId ?? "") == vid }) {
            return scheduleCappedIndex(idx)
        }
        if let idx = stops.firstIndex(where: { !isStopPassed($0) }) {
            return idx
        }
        return stops.count
    }

    /// Shared with map dots (`mapPassedStopIds`).
    static func stopPassedOnTrip(
        _ stop: VehicleStopRow,
        stops: [VehicleStopRow],
        vehicle: ActiveVehiclePosition,
        realtime: TripRealtimeSnapshot?,
        shapeFix: TripShapeFix? = nil
    ) -> Bool {
        guard let stopIdx = stops.firstIndex(where: { $0.id == stop.id }) else { return false }
        if realtime?.isStopSkipped(stopId: stop.stopId, stopSequence: stop.sequence) == true {
            return false
        }

        // Tracé de la **course** (pas le repli ligne) → l'abscisse fait foi.
        // Ne plus exiger `isStopDue` : ce filet bloquait les arrêts déjà
        // franchis quand l'horaire retardé était encore « devant », et
        // contredisait TimetableView / le 2ᵉ passage sans arrêt.
        if let shapeFix, shapeFix.matches(stopCount: stops.count),
           let passed = shapeFix.hasPassed(stopIndex: stopIdx) {
            return passed
        }

        let atStopMeters: CLLocationDistance = 40
        let snapMeters: CLLocationDistance = 60

        if let coord = vehicle.coordinate,
           let lat = stop.lat, let lon = stop.lon {
            let d = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                .distance(from: CLLocation(latitude: lat, longitude: lon))
            if d < atStopMeters {
                let stoppedHere: Bool = {
                    let raw = vehicle.currentStatus?.uppercased() ?? ""
                    let feed = raw.contains("STOPPED_AT") || raw == "STOPPED" || raw == "1"
                    guard feed else { return false }
                    if let seq = vehicle.stopSequence { return stop.sequence == seq }
                    if let vid = vehicle.stopId?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !vid.isEmpty {
                        return (stop.stopId ?? "") == vid
                    }
                    return true
                }()
                if stoppedHere { return false }
                return hasLeftStop(stopIdx, stops: stops, coordinate: coord)
            }
        }

        let seqIdx: Int? = vehicle.stopSequence.flatMap { seq in
            stops.firstIndex(where: { $0.sequence == seq })
        }
        let gpsApproach: Int? = {
            guard let coord = vehicle.coordinate else { return nil }
            var best: (idx: Int, dist: CLLocationDistance)?
            for (i, s) in stops.enumerated() {
                guard let lat = s.lat, let lon = s.lon else { continue }
                let d = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                    .distance(from: CLLocation(latitude: lat, longitude: lon))
                if best.map({ d < $0.dist }) ?? true {
                    best = (i, d)
                }
            }
            guard let best, best.dist <= snapMeters else {
                // Projection segment → prochain arrêt.
                return gpsApproachFromProjection(coordinate: coord, stops: stops)
            }
            return best.idx
        }()

        if let coord = vehicle.coordinate {
            let leftThis = hasLeftStop(stopIdx, stops: stops, coordinate: coord)
            if let gps = gpsApproach, stopIdx >= gps {
                return leftThis
            }
            if let nearest = gpsApproach,
               let nLat = stops[nearest].lat, let nLon = stops[nearest].lon {
                let dN = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                    .distance(from: CLLocation(latitude: nLat, longitude: nLon))
                if dN <= snapMeters {
                    if stopIdx > nearest { return false }
                    if stopIdx == nearest { return leftThis }
                }
            }
            if let gps = gpsApproach, let seq = seqIdx, seq > gps {
                // Order / stop_sequence en avance sur le GPS (drive-by Hôpital).
                return stopIdx < gps
            }
        }

        if let vehicleSeq = vehicle.stopSequence,
           isStopDue(stop, stops: stops, realtime: realtime) {
            if let seq = seqIdx, let coord = vehicle.coordinate,
               let lat = stops[seq].lat, let lon = stops[seq].lon {
                let dSeq = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                    .distance(from: CLLocation(latitude: lat, longitude: lon))
                if dSeq > 200 {
                    // Seq trop loin → ne pas faire confiance ; pas d’horaire seul.
                    return false
                }
                if hasLeftStop(seq, stops: stops, coordinate: coord) {
                    return stopIdx <= seq
                }
            }
            return stop.sequence < vehicleSeq
        }

        if let vid = vehicle.stopId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !vid.isEmpty,
           let currentIdx = stops.firstIndex(where: { ($0.stopId ?? "") == vid }) {
            return stopIdx < currentIdx
        }
        // Bus connecté : jamais « passé » sur la seule base de l’heure.
        return false
    }

    private static func isStopDue(
        _ stop: VehicleStopRow,
        stops: [VehicleStopRow],
        realtime: TripRealtimeSnapshot?
    ) -> Bool {
        guard let dep = stop.scheduledDepartureDate(referenceDate: Date()) else { return true }
        let delayMin = realtime?.stopOnlyDelayMinutes(
            stopId: stop.stopId,
            stopSequence: stop.sequence
        ) ?? 0
        let effective = dep.addingTimeInterval(Double(delayMin * 60))
        if effective.timeIntervalSinceNow <= Self.scheduleAheadTolerance {
            return true
        }
        guard dep.timeIntervalSinceNow <= Self.scheduleAheadTolerance,
              let idx = stops.firstIndex(where: { $0.id == stop.id })
        else { return false }
        let end = min(idx + 4, stops.count - 1)
        guard end > idx else { return false }
        for k in (idx + 1)...end {
            let later = stops[k]
            guard let depK = later.scheduledDepartureDate(referenceDate: Date()) else { continue }
            let delayK = realtime?.stopOnlyDelayMinutes(
                stopId: later.stopId,
                stopSequence: later.sequence
            ) ?? 0
            if depK.addingTimeInterval(Double(delayK * 60)).timeIntervalSinceNow
                <= Self.scheduleAheadTolerance {
                return true
            }
            if depK.timeIntervalSinceNow > Self.scheduleAheadTolerance { return false }
        }
        return false
    }

    fileprivate static func hasLeftStop(
        _ index: Int,
        stops: [VehicleStopRow],
        coordinate: CLLocationCoordinate2D
    ) -> Bool {
        guard index >= 0, index < stops.count - 1,
              let fromLat = stops[index].lat, let fromLon = stops[index].lon,
              let toLat = stops[index + 1].lat, let toLon = stops[index + 1].lon
        else { return false }
        let from = CLLocation(latitude: fromLat, longitude: fromLon)
        let to = CLLocation(latitude: toLat, longitude: toLon)
        let segment = from.distance(from: to)
        guard segment > 1 else { return false }
        let vehicleLoc = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let dFrom = vehicleLoc.distance(from: from)
        let dTo = vehicleLoc.distance(from: to)
        let past = (segment * segment + dFrom * dFrom - dTo * dTo) / (2 * segment)
        return past >= 15
    }

    private static func gpsApproachFromProjection(
        coordinate: CLLocationCoordinate2D,
        stops: [VehicleStopRow]
    ) -> Int? {
        guard stops.count >= 2 else { return stops.isEmpty ? nil : 0 }
        let vehicleLoc = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        var best: (index: Int, lateral: CLLocationDistance)?
        for i in 0..<(stops.count - 1) {
            guard let aLat = stops[i].lat, let aLon = stops[i].lon,
                  let bLat = stops[i + 1].lat, let bLon = stops[i + 1].lon else { continue }
            let a = CLLocation(latitude: aLat, longitude: aLon)
            let b = CLLocation(latitude: bLat, longitude: bLon)
            let seg = a.distance(from: b)
            guard seg > 1 else { continue }
            let da = vehicleLoc.distance(from: a)
            let db = vehicleLoc.distance(from: b)
            let lateral = max(0, da + db - seg)
            if best.map({ lateral < $0.lateral }) ?? true {
                best = (i, lateral)
            }
        }
        guard let best else { return 0 }
        return best.index + 1
    }

    /// Avance max toleree sur l'horaire (aligne sur `CitywaySDHTimelineAnchor`).
    private static let scheduleAheadTolerance: TimeInterval = 180
    /// Heure annoncee deja depassee de plus de 2 min → prevision perimee
    /// (en deca, un simple temps d'arret au poteau ne doit pas repeindre le badge).
    private static let announcedTimeStaleTolerance: TimeInterval = 120

    /// Ramene un index d'ancrage au dernier arret plausible d'apres l'horaire.
    /// Garde le GPS prioritaire quand le bus est colle a l'arret vise — sauf
    /// terminus d’arrivée trop tôt (boucle Départ≈Arrivée *ou* sens unique
    /// avec bus déjà au quai d’une course future).
    private func scheduleCappedIndex(_ idx: Int) -> Int {
        guard let target = stops[safe: idx], !isStopDue(target) else { return idx }
        let atLast = idx == stops.count - 1
        let dueCount = stops.filter { isStopDue($0) }.count
        let earlyCeiling = dueCount < max(2, stops.count / 2)
        if atLast, earlyCeiling {
            guard let capped = stops.lastIndex(where: { isStopDue($0) }) else { return 0 }
            return min(capped + 1, idx)
        }
        if let vCoord = vehicle.coordinate, let lat = target.lat, let lon = target.lon {
            let d = CLLocation(latitude: vCoord.latitude, longitude: vCoord.longitude)
                .distance(from: CLLocation(latitude: lat, longitude: lon))
            if d < 40, !isLoopTerminusFalsePositive(candidateIndex: idx, vehicleCoord: vCoord) {
                return idx
            }
        }
        guard let capped = stops.lastIndex(where: { isStopDue($0) }) else { return 0 }
        return min(capped + 1, idx)
    }

    /// C1 Creil etc. : GPS près d’Arrivée alors que l’horaire n’autorise pas
    /// encore le terminus → ne pas scroller / highlighter Arrivée.
    private func isLoopTerminusFalsePositive(
        candidateIndex: Int,
        vehicleCoord: CLLocationCoordinate2D
    ) -> Bool {
        guard stops.count >= 3, candidateIndex == stops.count - 1 else { return false }
        let dueCount = stops.filter { isStopDue($0) }.count
        guard dueCount < max(2, stops.count / 2) else { return false }
        if let first = stops.first, let flat = first.lat, let flon = first.lon,
           let last = stops.last, let llat = last.lat, let llon = last.lon {
            let firstLoc = CLLocation(latitude: flat, longitude: flon)
            let lastLoc = CLLocation(latitude: llat, longitude: llon)
            let vLoc = CLLocation(latitude: vehicleCoord.latitude, longitude: vehicleCoord.longitude)
            if firstLoc.distance(from: lastLoc) < 150, vLoc.distance(from: firstLoc) < 120 {
                return true
            }
        }
        // Sens unique Nogent→Gare : déjà à Arrivée avant le début de course.
        return dueCount <= 1
    }

    /// Le trajet a commencé (heure du 1er arrêt atteinte) — même logique que TimetableViewModel.isCurrentTripStarted.
    /// Évite de montrer le bus « en transit » sur un trajet futur (pause terminus).
    private var isTripStarted: Bool {
        guard let firstStop = stops.first else { return true }
        guard let dep = firstStop.scheduledDepartureDate(referenceDate: Date()) else { return true }
        let delayMin = sanitizedRealtime?.tripDelayMinutes ?? 0
        let effective = dep.addingTimeInterval(Double(delayMin * 60))
        return Date() >= effective
    }

    /// Retard pour juger la fin de course — réf. TUM `isCurrentTripPastScheduledEnd` :
    /// mesure propre du terminus, sinon retard trip. Un +15 min ne termine pas
    /// la course tant que terminus+15 n'est pas dépassé.
    private var terminusDelayMinutes: Int {
        guard let last = stops.last else {
            return sanitizedRealtime?.tripDelayMinutes ?? 0
        }
        if let stopDelay = sanitizedRealtime?.stopOnlyDelayMinutes(
            stopId: last.stopId,
            stopSequence: last.sequence
        ), stopDelay != 0 {
            return stopDelay
        }
        return sanitizedRealtime?.tripDelayMinutes ?? 0
    }

    /// Course terminée (terminus + retard + 60 s) — réf. TimetableView
    /// `isCurrentTripFinished` / Android timeline.
    private var isTripFinished: Bool {
        guard !stops.isEmpty, let last = stops.last else { return false }
        guard let base = last.scheduledDepartureDate(referenceDate: Date()) else { return false }
        let effectiveEnd = base.addingTimeInterval(Double(terminusDelayMinutes * 60))
        return Date().timeIntervalSince(effectiveEnd) > 60
    }

    /// Aligné sur la logique `isBusAtStop` de TimetableView (statuts GTFS-RT variés).
    private var isVehicleStoppedAtCurrentStop: Bool {
        let raw = anchored.currentStatus?.uppercased() ?? ""
        return raw.contains("STOPPED_AT") || raw == "STOPPED" || raw == "1"
    }

    /// Retard plancher imposé par la progression réelle : le bus n'a pas encore
    /// desservi `currentStopIndex`, la course a donc au moins ce retard.
    private var progressionDelayFloorMinutes: Int {
        guard isTripStarted,
              let idx = currentStopIndex,
              let stop = stops[safe: idx],
              let dep = stop.scheduledDepartureDate(referenceDate: Date())
        else { return 0 }
        let late = Date().timeIntervalSince(dep) / 60
        guard late > 1, late <= 120 else { return 0 }
        return Int(late.rounded(.down))
    }

    /// Un arrêt encore à desservir ne peut pas être annoncé dans le passé.
    /// Server R laisse souvent `Expected == Aimed` en aval du bus (retard pas
    /// encore propagé) : l'arrêt s'affichait « à l'heure » avec une heure plus
    /// tôt que celle de l'arrêt où se trouve le bus. Une mesure opérateur plus
    /// forte et une prévision encore à venir restent intactes.
    private func announcedDelayFloor(_ delay: Int, for stop: VehicleStopRow) -> Int {
        guard let dep = stop.scheduledDepartureDate(referenceDate: Date()) else { return delay }
        let announced = dep.addingTimeInterval(Double(delay * 60))
        guard Date().timeIntervalSince(announced) > Self.announcedTimeStaleTolerance else {
            return delay
        }
        let sinceScheduled = Date().timeIntervalSince(dep) / 60
        guard sinceScheduled > 0, sinceScheduled <= 120 else { return delay }
        return max(delay, max(Int(sinceScheduled.rounded(.down)), progressionDelayFloorMinutes))
    }

    private func delayAt(stop: VehicleStopRow) -> Int? {
        if isStopRealtimeSkipped(stop) { return nil }
        let tripDelay = sanitizedRealtime?.tripDelayMinutes
        let passed = isStopPassed(stop)
        func floored(_ delay: Int) -> Int {
            passed ? delay : announcedDelayFloor(delay, for: stop)
        }

        if let sid = stop.stopId, let delays = sanitizedRealtime?.delayByStopId {
            if let d = delays[sid] { return floored(d) }
            // GTFS-RT parfois préfixé (agency:stopId) vs stop_id BDD.
            if let match = delays.first(where: { key, _ in
                key == sid || key.hasSuffix(sid) || sid.hasSuffix(key)
                    || key.hasSuffix(":\(sid)") || sid.hasSuffix(":\(key)")
            }) {
                return floored(match.value)
            }
        }
        if let seqDelay = sanitizedRealtime?.delayByStopSequence[stop.sequence] {
            return floored(seqDelay)
        }
        // Pas de mesure d'arrêt : ne pas coller le retard trip sur un passé (KO2).
        if passed { return tripDelay == nil ? nil : 0 }
        return tripDelay.map { floored($0) }
    }

    private func isStopRealtimeSkipped(_ stop: VehicleStopRow) -> Bool {
        sanitizedRealtime?.isStopSkipped(stopId: stop.stopId, stopSequence: stop.sequence) == true
    }

    /// Distance label from vehicle to stop ("103 m" / "1.2 km").
    /// Only for future stops when vehicle coordinate is known.
    private func distanceLabel(for stop: VehicleStopRow, index: Int) -> String? {
        guard isTripStarted, !isTripFinished else { return nil }
        guard let currIdx = currentStopIndex, index >= currIdx else { return nil }
        guard let vCoord = vehicle.coordinate else { return nil }
        guard let sLat = stop.lat, let sLon = stop.lon else { return nil }

        // Compute distance along remaining path (sum of segment lengths)
        let meters = pathDistance(from: vCoord, to: index)
            ?? CLLocation(latitude: vCoord.latitude, longitude: vCoord.longitude)
               .distance(from: CLLocation(latitude: sLat, longitude: sLon))

        guard meters.isFinite, meters >= 0 else { return nil }
        if meters < 1000 { return "\(Int(meters.rounded())) m" }
        return String(format: "%.1f km", meters / 1000)
    }

    /// Sums straight-line segment lengths from vehicle to target stop index.
    private func pathDistance(from vehicleCoord: CLLocationCoordinate2D, to targetIdx: Int) -> CLLocationDistance? {
        guard let currIdx = currentStopIndex, targetIdx > currIdx else { return nil }
        let vLoc = CLLocation(latitude: vehicleCoord.latitude, longitude: vehicleCoord.longitude)
        var total: CLLocationDistance = 0
        for i in currIdx..<targetIdx {
            guard let a = (i == currIdx ? vehicleCoord : stops[safe: i - 1].flatMap { s in s.lat.flatMap { lat in s.lon.map { lon in CLLocationCoordinate2D(latitude: lat, longitude: lon) } } }),
                  let bStop = stops[safe: i],
                  let bLat = bStop.lat, let bLon = bStop.lon else { continue }
            let aLoc = i == currIdx ? vLoc : CLLocation(latitude: a.latitude, longitude: a.longitude)
            let bLoc = CLLocation(latitude: bLat, longitude: bLon)
            total += aLoc.distance(from: bLoc)
        }
        // Add last segment
        if let tStop = stops[safe: targetIdx], let tLat = tStop.lat, let tLon = tStop.lon {
            let prevIdx = targetIdx - 1
            if let pStop = stops[safe: prevIdx], let pLat = pStop.lat, let pLon = pStop.lon {
                total += CLLocation(latitude: pLat, longitude: pLon)
                    .distance(from: CLLocation(latitude: tLat, longitude: tLon))
            }
        }
        return total > 0 ? total : nil
    }

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            // Drag handle + close button row
            ZStack {
                Capsule()
                    .fill(Color(.tertiaryLabel).opacity(0.55))
                    .frame(width: 36, height: 4)

                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Color(.secondaryLabel))
                            .frame(width: 28, height: 28)
                            .background(Color(.secondarySystemFill), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Fermer")
                }
                .padding(.horizontal, 16)
            }
            .padding(.top, 10)
            .padding(.bottom, 8)

            headerSection
                .padding(.horizontal, 20)
                .padding(.bottom, 16)

            Divider()

            // Timeline
            timelineSection
        }
        .presentationDetents([.medium, .large], selection: $panelDetent)
        .presentationDragIndicator(.hidden)
        .modifier(VehiclePanelSheetStyle(bg: Color(.systemBackground)))
    }

    // MARK: Header

    /// Nom de l'arrêt où le bus est physiquement arrêté, pour l'alternance du badge.
    /// Ordre : trajet pas commencé → 1er arrêt si GPS proche (évite Arrivée/Départ
    /// collés) → GPS collé à un arrêt → nom Server R → séquence / stop_id.
    private var panelAtStopName: String? {
        let raw = vehicle.currentStatus?.uppercased() ?? ""
        let stopped = raw.contains("STOPPED_AT") || raw == "STOPPED" || raw == "1"
        guard stopped || isVehicleStoppedAtCurrentStop else { return nil }

        // Boucle C1/C2 : Arrivée et Départ sont à quelques mètres — avant le
        // départ, le bus est sur Départ (index 0), pas sur Arrivée (dernier).
        if !isTripStarted,
           let first = stops.first,
           !first.stopName.isEmpty,
           let coord = vehicle.coordinate,
           let lat = first.lat, let lon = first.lon {
            let d = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                .distance(from: CLLocation(latitude: lat, longitude: lon))
            if d < 150 { return first.stopName }
        }

        if let coord = vehicle.coordinate {
            let loc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
            var candidates: [(name: String, d: CLLocationDistance, index: Int)] = []
            for (idx, stop) in stops.enumerated() {
                guard let lat = stop.lat, let lon = stop.lon, !stop.stopName.isEmpty else { continue }
                let d = loc.distance(from: CLLocation(latitude: lat, longitude: lon))
                if d < 80 {
                    candidates.append((stop.stopName, d, idx))
                }
            }
            if !candidates.isEmpty {
                // Si deux arrêts proches (Arrivée/Départ), préférer l'index courant.
                let preferredIdx = currentStopIndex ?? 0
                if let preferred = candidates.first(where: { $0.index == preferredIdx }) {
                    return preferred.name
                }
                return candidates.min(by: { $0.d < $1.d })?.name
            }
        }
        // `StopTimeList` commence au prochain arrêt dès que l'arrêt courant en est
        // retiré : ne nommer cet arrêt que si le bus y est effectivement.
        if let name = citywayStopTimes?.first?.stopPointName?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty {
            let normalized = CitywaySDHTimelineAnchor.normalizeStopName(name)
            let known = stops.first {
                CitywaySDHTimelineAnchor.normalizeStopName($0.stopName) == normalized
            }
            if let coord = vehicle.coordinate, let known, let lat = known.lat, let lon = known.lon {
                let d = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                    .distance(from: CLLocation(latitude: lat, longitude: lon))
                if d < 200 { return name }
            } else {
                return name
            }
        }
        let anchoredVehicle = anchored
        for seq in [anchoredVehicle.stopSequence, vehicle.stopSequence].compactMap({ $0 }) {
            if let hit = stops.first(where: { $0.sequence == seq }), !hit.stopName.isEmpty {
                return hit.stopName
            }
        }
        let ids = [anchoredVehicle.stopId, vehicle.stopId]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        for sid in ids {
            if let hit = stops.first(where: {
                guard let id = $0.stopId else { return false }
                return id == sid || id.hasSuffix(sid) || sid.hasSuffix(id)
            }), !hit.stopName.isEmpty {
                return hit.stopName
            }
        }
        return nil
    }

    private var headerSection: some View {
        let vid = vehicle.vehicleLabel ?? vehicle.vehicleId
        let brand = details?.brandModelLabel

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                LinesRouteBadge(
                    label: routeShortName,
                    backgroundColor: routeColor,
                    textColor: routeColor.readableTextColor
                )

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    if isTripFinished {
                        Text("TRAJET TERMINÉ")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Color(.tertiaryLabel))
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color(.tertiaryLabel).opacity(0.14), in: Rectangle())
                            .accessibilityLabel("Trajet terminé")
                    } else {
                        VehicleLastPositionBadge(vehicle: vehicle, compact: true)
                        VehicleMotionStatusBadge(
                            vehicle: vehicle,
                            atStopName: panelAtStopName,
                            compact: true,
                            tripNotStarted: !isTripStarted,
                            minutesUntilDeparture: RouteMapView.minutesUntilFirstDeparture(
                                stops: stops,
                                tripDelayMinutes: sanitizedRealtime?.tripDelayMinutes ?? 0
                            ),
                            atStop: isVehicleStoppedAtCurrentStop
                        )
                    }
                }
            }

            if !destination.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("vers")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color(.secondaryLabel))
                    Text(destination.uppercased(with: Locale(identifier: "fr_FR")))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color(.label))
                        .lineLimit(2)
                        .minimumScaleFactor(0.88)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Destination \(destination)")
            }

            if vid != nil || brand != nil {
                HStack(spacing: 6) {
                    if let vid {
                        VehicleNumberBadge(number: vid)
                    }
                    if let brand {
                        Text(brand)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color(.tertiaryLabel))
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    // MARK: Bus position Y on timeline

    /// Centre Y du dot à l'index donné (repère contenu timeline).
    private func dotCenterY(for index: Int) -> CGFloat {
        Self.timelineContentTopInset
            + CGFloat(index) * Self.timelineRowHeight
            + Self.timelineDotCenterInRow
    }

    /// Y of the bus icon in the timeline content.
    /// GPS progress sur le segment (aligné Android / TimetableView), avec plancher sticky.
    /// `nil` si trajet terminé (plus de position GPS — réf. TimetableView).
    private var busPositionY: CGFloat? {
        guard !stops.isEmpty else { return nil }
        guard isTripStarted, !isTripFinished else { return nil }
        let n = stops.count
        let progress: Double = {
            let raw = rawBusTimelineProgress() ?? 0
            // Lecture seule du sticky (mis à jour dans ratchetStickyFromAnchor).
            return max(raw, stickyProgress)
        }()
        let maxP = Double(max(0, n - 1))
        let p = max(0, min(progress, maxP))
        let idx = min(Int(p.rounded(.down)), n - 1)
        let frac = p - Double(idx)
        if frac < 0.05 || idx >= n - 1 {
            return dotCenterY(for: idx)
        }
        let y0 = dotCenterY(for: idx)
        let y1 = dotCenterY(for: idx + 1)
        return y0 + (y1 - y0) * CGFloat(frac)
    }

    // MARK: Timeline

    @ViewBuilder
    private var timelineSection: some View {
        if isLoading {
            VStack(spacing: 10) {
                ProgressView().tint(routeColor)
                Text("Chargement du trajet…")
                    .font(.caption)
                    .foregroundStyle(Color(.secondaryLabel))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if stops.isEmpty {
            VStack(spacing: 8) {
                VehicleTypeIcon(
                    iconType: vehicleIconType,
                    size: 28,
                    color: Color(.tertiaryLabel)
                )
                Text("Aucun arrêt disponible")
                    .font(.callout)
                    .foregroundStyle(Color(.secondaryLabel))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(stops.enumerated()), id: \.element.id) { idx, stop in
                            vehicleStopRow(stop: stop, index: idx)
                                .frame(height: Self.timelineRowHeight, alignment: .top)
                        }
                    }
                    .background(timelineLineBackground)
                    .overlay(busIndicatorOverlay)
                    .padding(.top, Self.timelineContentTopInset)
                    .padding(.bottom, 40)
                }
                .onAppear {
                    cachedPropagatedCities = Self.buildPropagatedCities(stops: stops)
                    ratchetStickyFromAnchor()
                    scrollToCurrentStop(proxy: proxy)
                }
                .onChange(of: vehicle.id) { _ in
                    stickyStopIndex = 0
                    stickyProgress = 0
                    passedCacheReady = false
                    cachedPassedSequences = []
                    cachedPropagatedCities = Self.buildPropagatedCities(stops: stops)
                    ratchetStickyFromAnchor()
                    scrollToCurrentStop(proxy: proxy)
                }
                .onChange(of: stops.count) { _ in
                    stickyStopIndex = 0
                    stickyProgress = 0
                    passedCacheReady = false
                    cachedPassedSequences = []
                    cachedPropagatedCities = Self.buildPropagatedCities(stops: stops)
                    ratchetStickyFromAnchor()
                    scrollToCurrentStop(proxy: proxy)
                }
                .onChange(of: vehicleProgressTick) { _ in
                    ratchetStickyFromAnchor()
                }
            }
        }
    }

    /// Tick GPS regroupé (évite 2× onChange lat/lon → 2 rebuilds).
    private var vehicleProgressTick: String {
        let lat = vehicle.latitude.map { String(format: "%.5f", $0) } ?? ""
        let lon = vehicle.longitude.map { String(format: "%.5f", $0) } ?? ""
        return "\(lat)|\(lon)|\(vehicle.stopSequence.map(String.init) ?? "")"
    }

    private func scrollToCurrentStop(proxy: ScrollViewProxy) {
        let targetIdx: Int = {
            if isTripFinished { return max(0, stops.count - 1) }
            return currentStopIndex ?? 0
        }()
        guard targetIdx < stops.count else { return }
        let targetId = stops[targetIdx].id
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            withAnimation(.easeInOut(duration: 0.45)) {
                proxy.scrollTo(targetId, anchor: .center)
            }
        }
    }

    // MARK: Line background (Y calculés — pas de PreferenceKey)

    @ViewBuilder
    private var timelineLineBackground: some View {
        let firstY = dotCenterY(for: 0)
        let lastY = dotCenterY(for: max(0, stops.count - 1))
        if lastY > firstY {
            HStack(alignment: .top, spacing: rowHStackSpacing) {
                Color.clear.frame(width: timelineGutterWidth)
                ZStack(alignment: .top) {
                    // Gray line (full)
                    Rectangle()
                        .fill(Color(.separator).opacity(0.5))
                        .frame(width: 2, height: lastY - firstY)
                        .offset(y: firstY)

                    // Colored line : jusqu'au bus, ou trait plein si trajet terminé
                    // (réf. TimetableView `progressLineEndY` / Android isTripFinished).
                    if let endY = timelineColoredEndY(firstY: firstY, lastY: lastY) {
                        Rectangle()
                            .fill(routeColor)
                            .frame(width: 2, height: max(0, endY - firstY))
                            .offset(y: firstY)
                            .animation(.easeInOut(duration: 0.4), value: endY)
                    }
                }
                .frame(width: dotColumnWidth)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, timelineHorizontalInset)
        }
    }

    /// Fin du trait coloré — bus GPS, ou dernier arrêt si course terminée.
    private func timelineColoredEndY(firstY: CGFloat, lastY: CGFloat) -> CGFloat? {
        if isTripFinished { return lastY }
        if let busY = busPositionY, busY > firstY { return min(busY, lastY) }
        // Hors GPS : dernier arrêt passé (cache), comme TimetableView.
        if passedCacheReady, let maxSeq = cachedPassedSequences.max(),
           let idx = stops.lastIndex(where: { $0.sequence == maxSeq }) {
            let y = dotCenterY(for: idx)
            if y > firstY { return min(y, lastY) }
        }
        return nil
    }

    // MARK: Bus indicator overlay (TimelineBusIndicator adapted for dark)

    @ViewBuilder
    private var busIndicatorOverlay: some View {
        if let busY = busPositionY {
            HStack(alignment: .top, spacing: rowHStackSpacing) {
                Color.clear.frame(width: timelineGutterWidth)
                ZStack(alignment: .top) {
                    VehicleTimelineBusIndicator(lineColor: routeColor, iconType: vehicleIconType)
                        .offset(y: busY - VehicleTimelineBusIndicator.circleSize / 2)
                        .animation(.easeInOut(duration: 0.38), value: busY)
                }
                .frame(width: dotColumnWidth)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, timelineHorizontalInset)
            .allowsHitTesting(false)
        }
    }

    // MARK: Stop row (TimetableView style, light + delay)

    @ViewBuilder
    private func vehicleStopRow(stop: VehicleStopRow, index: Int) -> some View {
        let isFirst   = index == 0
        let isLast    = index == stops.count - 1
        let isCurrent = currentStopIndex == index
        let isPast    = isStopPassed(stop)
        let dotSize: CGFloat = (isFirst || isLast) ? 16 : 12
        /// Contour **intérieur** : même centre géométrique qu’un disque plein (évite le décalage visuel de `.stroke()`).
        let dotBorderWidth: CGFloat = (isFirst || isLast) ? 4.5 : 2.5
        let delay     = delayAt(stop: stop)
        let isSkipped = isStopRealtimeSkipped(stop)
        /// La distance / « À l'arrêt » est en overlay : éviter que le nom chevauche le bloc à droite.
        let hasDistanceOverlay: Bool = {
            guard !isPast, !isSkipped else { return false }
            if isCurrent && isVehicleStoppedAtCurrentStop { return true }
            if let t = distanceLabel(for: stop, index: index), Self.parseDistance(t) != nil { return true }
            return false
        }()
        /// Contour des pastilles (noir en clair, clair en sombre) — passés et à venir.
        let dotOutline: Color = colorScheme == .dark ? Color.white.opacity(0.9) : Color.black

        ZStack(alignment: .leading) {
            if isCurrent {
                Rectangle()
                    .fill(routeColor.opacity(0.032))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack(alignment: .top, spacing: rowHStackSpacing) {
            // Time column — passés : horaire léger + badge seulement si retard/avance
            VStack(alignment: .trailing, spacing: 3) {
                if isPast {
                    if let delay {
                        if delay != 0 {
                            // Passé + retard/avance : temps réel (comme à venir) + théorique barré, atténué
                            Text(stop.displayTimeWithDelay(delay))
                                .font(.system(size: 14, weight: .bold, design: .monospaced))
                                .foregroundStyle(delay > 0 ? Color.red : Color.orange)
                                .opacity(0.62)
                            Text(stop.displayTime)
                                .font(.system(size: 11, design: .monospaced))
                                .strikethrough(true, color: Color(.tertiaryLabel).opacity(0.75))
                                .foregroundStyle(Color(.tertiaryLabel))
                                .opacity(0.55)
                            delayBadge(delay)
                                .opacity(0.85)
                        } else {
                            // Passé, à l'heure (TR) : vert, sans barré (comme à venir)
                            Text(stop.displayTime)
                                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Color.green)
                                .opacity(0.78)
                        }
                    } else {
                        // Passé sans donnée temps réel : horaire prévu barré
                        Text(stop.displayTime)
                            .font(.system(size: 14, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color(.label))
                            .opacity(0.42)
                            .strikethrough(true, color: Color(.tertiaryLabel).opacity(0.75))
                    }
                } else if let delay {
                    if delay != 0 {
                        // Late or early: realtime time in red/orange + strikethrough scheduled
                        Text(stop.displayTimeWithDelay(delay))
                            .font(.system(size: 14, weight: .bold, design: .monospaced))
                            .foregroundStyle(delay > 0 ? Color.red : Color.orange)
                        Text(stop.displayTime)
                            .font(.system(size: 11, design: .monospaced))
                            .strikethrough()
                            .foregroundStyle(Color(.tertiaryLabel))
                    } else {
                        // On time → green (no badge needed, like TimetableView)
                        Text(stop.displayTime)
                            .font(.system(size: 14, weight: isCurrent ? .black : .semibold, design: .monospaced))
                            .foregroundStyle(Color.green)
                    }
                    if delay != 0 {
                        delayBadge(delay)
                    }
                } else {
                    // No RT data
                    Text(stop.displayTime)
                        .font(.system(size: 14,
                                      weight: isCurrent ? .black : .semibold,
                                      design: .monospaced))
                        .foregroundStyle(Color(.label))
                }
            }
            .frame(width: timeColumnWidth, alignment: .trailing)
            .padding(.top, (isFirst || isLast) ? 20 : 16)
            .padding(.trailing, timeColumnTrailing)
            .padding(.bottom, isCurrent ? 4 : 0)

            // Dot column — pastilles centrées sur la colonne (32 pt) pour coïncider avec le trait vertical
            VStack(spacing: 0) {
                Color.clear.frame(height: 20)
                ZStack {
                    if isPast {
                        // Passé : intérieur couleur de ligne, contour noir
                        Circle()
                            .fill(routeColor)
                            .frame(width: dotSize, height: dotSize)
                        Circle()
                            .strokeBorder(dotOutline, lineWidth: dotBorderWidth)
                            .frame(width: dotSize, height: dotSize)
                    } else {
                        // À venir / courant / prochain : intérieur blanc (fond), contour noir — pas d’anneau couleur ligne
                        Circle()
                            .fill(Color(.systemBackground))
                            .frame(width: dotSize, height: dotSize)
                        Circle()
                            .strokeBorder(dotOutline, lineWidth: dotBorderWidth)
                            .frame(width: dotSize, height: dotSize)
                    }
                }
                .frame(width: dotColumnWidth, height: dotSize)
                Spacer(minLength: 0)
            }
            .frame(width: dotColumnWidth)
            .frame(maxHeight: .infinity, alignment: .top)

            // Stop info — atténué si passé (pastilles hors de cette opacité, comme TimetableView).
            VStack(alignment: .leading, spacing: 3) {
                Text(stop.stopName)
                    .font(.system(size: 14, weight: isCurrent ? .semibold : .regular))
                    .foregroundStyle(isPast || isSkipped ? Color(.secondaryLabel) : Color(.label))
                    .strikethrough(isSkipped, color: Color.red.opacity(0.55))
                    .lineLimit(1)

                if isSkipped {
                    Text("Non desservi")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.red)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.red.opacity(0.12), in: Rectangle())
                }

                if let city = cachedPropagatedCities[index] {
                    Text(city)
                        .font(.caption2.italic())
                        .foregroundStyle(Color(.label))
                        .lineLimit(1)
                }
            }
            .padding(.leading, 12)
            .padding(.top, (isFirst || isLast) ? 16 : 13)
            .padding(.bottom, isLast ? (isCurrent ? 10 : 0) : (isCurrent ? 10 : 6))
            .padding(.trailing, hasDistanceOverlay ? 78 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(isPast ? 0.4 : 1)

            }
            .overlay(alignment: Alignment(horizontal: .trailing, vertical: .center)) {
                Group {
                    if isCurrent && isVehicleStoppedAtCurrentStop {
                        Text("À l'arrêt")
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .foregroundStyle(Color(.label))
                            .lineLimit(2)
                            .minimumScaleFactor(0.85)
                            .multilineTextAlignment(.trailing)
                    } else if !isPast, let distText = distanceLabel(for: stop, index: index),
                              let (dValue, dUnit) = Self.parseDistance(distText) {
                        VStack(alignment: .center, spacing: 2) {
                            Text(dValue)
                                .font(.system(size: 17, weight: .bold, design: .rounded))
                                .foregroundStyle(Color(.label))
                                .lineLimit(1)
                                .multilineTextAlignment(.center)
                                .contentTransition(.numericText(countsDown: true))
                            Text(dUnit)
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(Color(.secondaryLabel))
                                .lineLimit(1)
                                .multilineTextAlignment(.center)
                                .contentTransition(.interpolate)
                        }
                        .animation(.easeInOut(duration: 0.2), value: distText)
                    }
                }
                .padding(.trailing, 12)
            }
            .padding(.horizontal, timelineHorizontalInset)
            .padding(.top, isCurrent ? 8 : 0)
            .padding(.bottom, isCurrent ? 14 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .id(stop.id)
    }

    /// Builds a city label for every stop index by:
    /// 1. Using `stopDesc` if available
    /// 2. Splitting "Ville - NomArrêt" (common French GTFS format)
    /// 3. Propagating the last known city forward so intermediate stops get one too.
    private static func buildPropagatedCities(stops: [VehicleStopRow]) -> [Int: String] {
        var direct: [Int: String] = [:]
        for (i, stop) in stops.enumerated() {
            // 1. Champ `city` (table stops) — la source de ville la plus fiable.
            if let city = stop.city, !city.isEmpty, city.lowercased() != stop.stopName.lowercased() {
                direct[i] = city
                continue
            }
            // 2. Format GTFS "Ville - NomArrêt" → on extrait la ville.
            let parts = stop.stopName.components(separatedBy: " - ")
            if parts.count >= 2 {
                let city = parts[0].trimmingCharacters(in: .whitespaces)
                if city.count > 1 {
                    direct[i] = city
                    continue
                }
            }
            // 3. `stopDesc` en dernier recours, et UNIQUEMENT si ça ressemble à une
            //    ville (pas une adresse) : on écarte les libellés contenant un numéro.
            if let desc = stop.stopDesc?.trimmingCharacters(in: .whitespacesAndNewlines),
               !desc.isEmpty, desc != stop.stopName,
               desc.rangeOfCharacter(from: .decimalDigits) == nil {
                direct[i] = desc
            }
        }
        // Forward-propagate: once a city is known, use it for subsequent stops
        var result: [Int: String] = [:]
        var lastCity: String? = nil
        for i in stops.indices {
            if let c = direct[i] { lastCity = c }
            if let c = lastCity { result[i] = c }
        }
        return result
    }

    /// Splits "103 m" → ("103", "mètres") or "1.2 km" → ("1.2", "km") — same as TimetableView.
    static func parseDistance(_ text: String) -> (value: String, unit: String)? {
        let parts = text.components(separatedBy: " ")
        guard parts.count == 2 else { return nil }
        let unit = parts[1] == "m" ? "mètres" : parts[1]
        return (parts[0], unit)
    }

    private func delayBadge(_ delay: Int) -> some View {
        let (label, bg, fg): (String, Color, Color) = delay > 0
            ? ("+\(delay) min", Color.red.opacity(0.1), .red)
            : delay < 0
                ? ("\(delay) min", Color.orange.opacity(0.12), .orange)
                : ("À l'heure", Color.green.opacity(0.12), .green)
        return Text(label)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(fg)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(bg, in: Rectangle())
            .fixedSize()
    }
}

// MARK: - Array safe subscript (file-local; `safe` n’est pas visible hors TimetableView / SupabaseService)

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

/// Preserve individual visits when a looping trip serves the same stop twice.
enum PublishedGTFSMapSuppression {
    struct Occurrence: Hashable {
        let stopId: String
        let sequence: Int
    }
    struct Result {
        var stopIds: Set<String> = []
        var occurrences: Set<Occurrence> = []
    }
    static func load(networkId: String, tripId: String, selectedDate: Date,
                     liveStops: [StopTimeEntry]?, now: Date = Date()) async throws -> Result {
        let date: Date
        if let liveStops {
            guard let activeDate = try await PublishedGTFSMapRealtime.serviceDate(networkId: networkId,
                tripId: tripId, stops: liveStops, now: now) else { return Result() }
            date = activeDate
        } else { date = selectedDate }
        let day = GTFSAppSource.serviceDateString(on: date)
        let rows: [ManualStopSuppression] = try await SupabaseService.shared.fetch(from: "manual_stop_suppressions",
            query: ["network_id": "eq.\(networkId)", "trip_id": "eq.\(tripId)",
                    "date_from": "lte.\(day)", "date_to": "gte.\(day)"],
            select: "id,network_id,trip_id,stop_id,stop_sequence,date_from,date_to,reason,description,affected_stops_names")
        var result = Result()
        for row in rows where row.networkId == networkId && row.tripId == tripId {
            if let sequence = row.stopSequence {
                result.occurrences.insert(.init(stopId: row.stopId, sequence: sequence))
            } else { result.stopIds.insert(row.stopId) }
        }
        return result
    }
}
