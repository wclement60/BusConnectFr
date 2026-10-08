import SwiftUI
import MapKit
import CoreLocation

struct NetworkRouteShapeDisplay: Identifiable {
    let id: String
    let routeId: String
    let name: String
    let longName: String
    let color: Color
    let polylines: [[CLLocationCoordinate2D]]
}

// MARK: - Main view

struct NetworkInteractiveMapView: View {
    let network: BusNetwork
    let routes: [BusRoute]

    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var vm: NetworkInteractiveMapViewModel
    @StateObject private var locationService = UserLocationService()
    @State private var showFilters = false
    @State private var showStops = true
    @State private var lineSearch = ""
    @State private var selectedStop: BusStop?
    @State private var selectedStopCity: String?
    @State private var selectedStopConnections: [StopConnectionLine] = []
    @State private var showStopSchedule = false
    @State private var selectedVehicle: ActiveVehiclePosition?
    @State private var vehicleStopsSheet: ActiveVehiclePosition?
    @State private var selectedVehicleStops: [VehicleStopRow] = []
    @State private var selectedVehicleDetails: VehicleDetails?
    @State private var selectedVehicleRealtime: TripRealtimeSnapshot?
    @State private var vehiclePanelLoading = false
    /// Clé course affichée (`vehicleId|gtfsTripId|vJourneyId`) — recharge au terminus.
    @State private var selectedPanelCourseKey: String? = nil
    /// Incrémente à chaque load — ignore les résultats obsolètes (double tap / push).
    @State private var selectedPanelLoadGeneration: Int = 0
    @State private var fitTrigger = UUID()
    @State private var stopsRevision = 0
    @State private var centerOnCoordinate: CLLocationCoordinate2D?
    @State private var mapCenterSpanMeters: CLLocationDistance = 1100
    @State private var mapFocusGeneration = 0
    @State private var zoomToken = 0
    @State private var zoomIn = true
    /// MKMapView monté après la transition de navigation (sinon freeze iOS 18 au push).
    @State private var isMapSurfaceReady = false

    private static let vehicleFocusSpanMeters: CLLocationDistance = 420
    private static let userLocationSpanMeters: CLLocationDistance = 1100

    init(network: BusNetwork, routes: [BusRoute]) {
        self.network = network
        self.routes = routes
        _vm = StateObject(wrappedValue: NetworkInteractiveMapViewModel(networkId: network.networkId, routes: routes))
    }

    private var filteredLineShapes: [NetworkRouteShapeDisplay] {
        // Liste issue des routes (dispo immédiatement) — pas des tracés chargés.
        guard !lineSearch.isEmpty else { return vm.lineFilterItems }
        let q = lineSearch.folding(options: .diacriticInsensitive, locale: .current).lowercased()
        return vm.lineFilterItems.filter {
            [$0.name, $0.longName]
                .contains { $0.folding(options: .diacriticInsensitive, locale: .current).lowercased().contains(q) }
        }
    }

    /// Évite de passer des milliers de coordonnées à MapKit pour le cadrage initial (iOS 18).
    private var mapBootstrapCoordinates: [CLLocationCoordinate2D] {
        MapCameraFit.compactCoordinates(vm.allStops.map(\.coordinate))
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            if isMapSurfaceReady, !vm.allStops.isEmpty {
                NetworkMultiRouteMapView(
                    networkId: network.networkId,
                    routeShapes: vm.visibleRouteShapesCache,
                    stops: vm.mapStops,
                    bootstrapCoordinates: mapBootstrapCoordinates,
                    showStops: showStops,
                    useStopClustering: vm.useStopClustering,
                    selectedRoutesKey: vm.selectedRoutesKey,
                    mapStopsKey: vm.mapStopsKey,
                    selectedStopId: selectedStop?.id,
                    selectedVehicleId: selectedVehicle?.globalMapKey,
                    vehicles: vm.visibleVehiclesCache,
                    vehicleColors: vm.vehicleRouteColorLookup,
                    vehicleTypesMap: vm.vehicleTypesMap,
                    vehicleRouteTypes: vm.vehicleRouteTypeLookup,
                    vehicleIconTypes: vm.vehicleIconTypesByMapKey,
                    vehicleIconTypesRevision: vm.vehicleIconTypesRevision,
                    stopsRevision: stopsRevision,
                    fitTrigger: fitTrigger,
                    centerOnCoordinate: centerOnCoordinate,
                    centerRegionSpanMeters: mapCenterSpanMeters,
                    mapFocusGeneration: mapFocusGeneration,
                    zoomToken: zoomToken,
                    zoomIn: zoomIn,
                    vehiclesRevision: vm.vehiclesRevision
                ) { stop in
                    vehicleStopsSheet = nil
                    selectedVehicle = nil
                    withAnimation(.spring(response: 0.3)) {
                        selectedStop = stop
                        selectedStopCity = nil
                        selectedStopConnections = []
                    }
                    Task { await loadSelectedStopDetails(stop) }
                } onSelectVehicle: { vehicle in
                    withAnimation(.spring(response: 0.3)) {
                        selectedStop = nil
                        selectedStopCity = nil
                        selectedStopConnections = []
                        vehicleStopsSheet = nil
                        selectedPanelCourseKey = nil
                        selectedVehicle = vehicle
                        focusMapOnSelectedVehicle(vehicle)
                        // Seed sync (comme RouteMapView) — jamais une course lointaine.
                        let seed = immediateStopsForSelectedVehicle(vehicle)
                        selectedVehicleStops = seed
                        if seed.isEmpty { selectedVehicleRealtime = nil }
                    }
                    Task { await loadVehicleDetails(vehicle) }
                }
                .ignoresSafeArea()
            } else {
                Color(.systemGroupedBackground)
                    .ignoresSafeArea()
            }

            VStack(spacing: 0) {
                if showFilters {
                    lineFilterPanel
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                Spacer()
            }

            VStack {
                Spacer()
                HStack {
                    Spacer()
                    VStack(spacing: 10) {
                        mapZoomControls
                        mapUserLocationButton
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)

            if vm.isLoading {
                ProgressView(vm.loadingStep.isEmpty ? "Chargement…" : vm.loadingStep)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 30)
            } else if let error = vm.error, vm.allStops.isEmpty {
                errorOverlay(error)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text("Plan interactif")
                        .font(.subheadline.weight(.semibold))
                    if !vm.loadingStep.isEmpty {
                        Text(vm.loadingStep)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else if !vm.allStops.isEmpty {
                        Text(vm.statusSubtitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else if vm.isLoading {
                        Text("Chargement…")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        showStops.toggle()
                        if !showStops { dismissStopSelection() }
                    }
                } label: {
                    Image(systemName: showStops ? "mappin.circle.fill" : "mappin.slash.circle")
                }
                .accessibilityLabel(showStops ? "Masquer les arrêts" : "Afficher les arrêts")

                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { showFilters.toggle() }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle\(showFilters ? ".fill" : "")")
                }
                .accessibilityLabel("Filtrer les lignes")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let stop = selectedStop {
                stopSelectionFooter(stop)
            } else if let vehicle = liveVehicle(selectedVehicle) {
                vehicleSelectionFooter(vehicle)
            }
        }
        .navigationDestination(isPresented: $showStopSchedule) {
            if let stop = selectedStop {
                StopScheduleView(
                    stopId: stop.stopId,
                    stopName: stop.stopName,
                    city: selectedStopCity,
                    networkId: network.networkId,
                    stopLat: stop.stopLat,
                    stopLon: stop.stopLon,
                    collocatedStops: collocatedStopsForSchedule(stop)
                )
            }
        }
        .sheet(item: $vehicleStopsSheet) { snapVehicle in
            let liveVehicle = self.liveVehicle(snapVehicle) ?? snapVehicle
            VehicleInfoPanel(
                vehicle: liveVehicle,
                stops: selectedVehicleStops,
                details: selectedVehicleDetails,
                realtime: selectedVehicleRealtime,
                isLoading: vehiclePanelLoading,
                routeColor: routeColor(for: liveVehicle),
                routeShortName: routeShortName(for: liveVehicle),
                routeLongName: routeLongName(for: liveVehicle),
                routeType: routeType(for: liveVehicle),
                vehicleTypesMap: vm.vehicleTypesMap,
                citywayStopTimes: vm.citywayStopTimes(for: liveVehicle)
            )
        }
        .onChange(of: vehicleStopsSheet?.globalMapKey) { sheetKey in
            guard sheetKey != nil, let vehicle = liveVehicle(selectedVehicle) else { return }
            focusMapOnSelectedVehicle(vehicle)
        }
        // Pousse la position live dans le footer / modal (chrono partagé via VehicleLastMovedStore).
        .onChange(of: vm.vehiclesRevision) { _ in
            if let selected = selectedVehicle, let live = liveVehicle(selected) {
                let previousKey = selectedPanelCourseKey
                selectedVehicle = live
                if vehicleDepotDestination(for: live) != nil {
                    vehicleStopsSheet = nil
                } else if vehicleStopsSheet != nil {
                    vehicleStopsSheet = live
                }
                // Au terminus Server R change VJourney / trip_id → recharger (comme RouteMapView).
                let courseKey = selectedVehicleCourseKey(for: live)
                let courseChanged = previousKey != courseKey
                let selectedEmpty = selectedVehicleStops.isEmpty && !vehiclePanelLoading
                let hasUsableList = (vm.citywayStopTimes(for: live) ?? []).count >= 2
                let hasResolved = vm.resolvedGtfsTripId(for: live) != nil
                if courseChanged
                    || (selectedEmpty && (hasUsableList || hasResolved || vehicleStopsSheet != nil)),
                   !vehiclePanelLoading {
                    Task {
                        await loadVehicleDetails(
                            live,
                            preserveStopsUntilLoaded: !selectedVehicleStops.isEmpty && courseChanged
                        )
                    }
                }
            }
        }
        .task {
            // 1) Finir le push nav  2) charger  3) monter la carte une fois les arrêts prêts.
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            await vm.load()
            guard !Task.isCancelled else { return }
            // Index local du réseau (instantané) — pas le fetch France entière.
            CollocatedStopsIndex.shared.mergeStops(
                vm.allStops.map {
                    BusStop(
                        stopId: $0.stopId,
                        networkId: network.networkId,
                        stopName: $0.stopName,
                        stopLat: $0.stopLat,
                        stopLon: $0.stopLon,
                        stopCode: nil,
                        locationType: nil,
                        parentStation: nil,
                        city: $0.city
                    )
                }
            )
            isMapSurfaceReady = true
            // Laisser MKMapView finir son layout avant d’exiger les pins.
            await Task.yield()
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            stopsRevision += 1
            await vm.startVehicleRefreshLoop()
        }
        .onReceive(NotificationCenter.default.publisher(for: .gtfsPublishedDataDidChange)) { event in
            guard (event.object as? String) == nil || event.object as? String == network.networkId else { return }
            selectedPanelLoadGeneration &+= 1
            selectedVehicleStops = []
            selectedVehicleRealtime = nil
            selectedStopConnections = []
            Task {
                await vm.load(force: true)
                stopsRevision += 1
                if let stop = selectedStop { await loadSelectedStopDetails(stop) }
                if let vehicle = liveVehicle(selectedVehicle) { await loadVehicleDetails(vehicle) }
            }
        }
        .task(priority: .utility) {
            // Précharge multi-réseaux en fond — n’bloque jamais « Voir les horaires ».
            await CollocatedStopsIndex.shared.ensureLoaded()
        }
        .onDisappear {
            // Garde le snapshot SDH en cache (réouverture sans flash GTFS-RT).
            vm.stopVehicleRefreshLoop()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                vm.stopVehicleRefreshLoop()
                Task { await vm.startVehicleRefreshLoop() }
            }
        }
        .onChange(of: vm.selectedRouteIds) { _ in
            fitTrigger = UUID()
            dismissStopSelection()
            dismissVehicleSelection()
            stopsRevision += 1
            Task {
                await vm.syncCitywayVehicleTracking()
                await vm.refreshVehiclesNow()
            }
        }
        .onChange(of: vm.mapStopsKey) { _ in
            stopsRevision += 1
        }
        .onChange(of: showStops) { isVisible in
            stopsRevision += 1
            if !isVisible { dismissStopSelection() }
        }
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

    private func focusMapOnSelectedVehicle(_ vehicle: ActiveVehiclePosition) {
        guard let coordinate = vehicle.coordinate else { return }
        mapCenterSpanMeters = Self.vehicleFocusSpanMeters
        mapFocusGeneration += 1
        centerOnCoordinate = coordinate
    }

    private func focusOnUserLocation() {
        locationService.requestWhenInUseAuthorizationIfNeeded()
        locationService.startUpdating()
        guard let userLocation = locationService.location else { return }
        mapCenterSpanMeters = Self.userLocationSpanMeters
        centerOnCoordinate = userLocation.coordinate
        mapFocusGeneration += 1
        withAnimation(.easeInOut(duration: 0.2)) {
            dismissStopSelection()
            dismissVehicleSelection()
        }
    }

    private func liveVehicle(_ vehicle: ActiveVehiclePosition?) -> ActiveVehiclePosition? {
        guard let vehicle else { return nil }
        return vm.visibleVehiclesCache.first { $0.globalMapKey == vehicle.globalMapKey } ?? vehicle
    }

    private func routeColor(for vehicle: ActiveVehiclePosition) -> Color {
        let raw = vehicle.routeId ?? ""
        return vm.vehicleRouteColorLookup[raw] ?? vm.routeColors[raw] ?? .purple
    }

    private func routeShapes(for vehicle: ActiveVehiclePosition) -> [[CLLocationCoordinate2D]] {
        let raw = vehicle.routeId ?? ""
        if let shape = vm.routeShapeDisplays.first(where: { $0.routeId == raw }),
           !shape.polylines.isEmpty {
            return shape.polylines
        }
        // Repli : match court / long name Cityway → routeId.
        if let match = vm.routeShapeDisplays.first(where: {
            !$0.polylines.isEmpty && (
                $0.routeId.caseInsensitiveCompare(raw) == .orderedSame
                || $0.name.caseInsensitiveCompare(raw) == .orderedSame
            )
        }) {
            return match.polylines
        }
        return []
    }

    private func routeShortName(for vehicle: ActiveVehiclePosition) -> String {
        let raw = vehicle.routeId ?? ""
        return vm.routeNames[raw] ?? raw
    }

    private func routeLongName(for vehicle: ActiveVehiclePosition) -> String? {
        let raw = vehicle.routeId ?? ""
        return vm.routeLongNames[raw]
    }

    private func routeType(for vehicle: ActiveVehiclePosition) -> Int {
        vm.resolvedRouteType(for: vehicle)
    }

    private func vehicleDepotDestination(for vehicle: ActiveVehiclePosition) -> String? {
        CitywayDepotDestination.name(from: vm.citywayExplicitDestination(for: vehicle)
            ?? vm.citywayDestination(for: vehicle))
    }

    /// Préfère la Destination Server R si la liste d’arrêts est tronquée
    /// (StopTimeList mid-route dont le dernier ≠ terminus annoncé).
    private func vehicleDestinationName(for vehicle: ActiveVehiclePosition) -> String {
        if let depot = vehicleDepotDestination(for: vehicle) { return depot }
        let citywayDest = vm.citywayExplicitDestination(for: vehicle)
            ?? vm.citywayDestination(for: vehicle)
        if let lastStop = selectedVehicleStops.last?.stopName, !lastStop.isEmpty {
            if let citywayDest, !citywayDest.isEmpty,
               !Self.stopNamesMatch(citywayDest, lastStop) {
                return citywayDest
            }
            return lastStop
        }
        if let citywayDest, !citywayDest.isEmpty {
            return citywayDest
        }
        if vehiclePanelLoading { return "…" }
        if let raw = vehicle.routeId, let longName = vm.routeLongNames[raw], !longName.isEmpty {
            return longName
        }
        return "…"
    }

    private static func stopNamesMatch(_ a: String, _ b: String) -> Bool {
        let na = CitywaySDHTimelineAnchor.normalizeStopName(a)
        let nb = CitywaySDHTimelineAnchor.normalizeStopName(b)
        guard !na.isEmpty, !nb.isEmpty else { return false }
        return na == nb || na.contains(nb) || nb.contains(na)
    }

    /// Le trajet du vehicle selectionne n'a pas encore commence (pause terminus).
    private var isSelectedTripNotStarted: Bool {
        guard let firstStop = selectedVehicleStops.first,
              let dep = firstStop.scheduledDepartureDate(referenceDate: Date()) else { return false }
        let delayMin = selectedVehicleRealtime?.tripDelayMinutes ?? 0
        let effective = dep.addingTimeInterval(Double(delayMin * 60))
        return Date() < effective
    }

    private var selectedTripMinutesUntilDeparture: Int? {
        RouteMapView.minutesUntilFirstDeparture(
            stops: selectedVehicleStops,
            tripDelayMinutes: selectedVehicleRealtime?.tripDelayMinutes ?? 0
        )
    }

    /// Nom d'arrêt courant pour le badge « à l'arrêt » — aligné RouteMapView (GPS d'abord).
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

        // GPS d'abord : StopTimeList / GTFS n'ont pas la même base de séquence.
        let loc = vehicle.coordinate.map {
            CLLocation(latitude: $0.latitude, longitude: $0.longitude)
        }
        if let loc {
            var best: (name: String, d: CLLocationDistance)?
            for stop in selectedVehicleStops {
                guard let lat = stop.lat, let lon = stop.lon, !stop.stopName.isEmpty else { continue }
                let d = loc.distance(from: CLLocation(latitude: lat, longitude: lon))
                if d < 150, best == nil || d < best!.d {
                    best = (stop.stopName, d)
                }
            }
            if let best { return best.name }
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
        if let name = vm.citywayNextStopName(for: vehicle), !name.isEmpty {
            return name
        }
        return nil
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
            selectedPanelCourseKey = nil
            selectedVehicleStops = []
            selectedVehicleRealtime = nil
            selectedVehicleDetails = nil
        }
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

    /// Footer véhicule — même layout que `RouteMapView.vehicleSelectionFooter`.
    private func vehicleSelectionFooter(_ vehicle: ActiveVehiclePosition) -> some View {
        // Couleur ligne telle quelle (`badgeColor`) — pas de darken supplémentaire.
        let accent = routeColor(for: vehicle)
        let destination = vehicleDestinationName(for: vehicle)
        let isDepot = vehicleDepotDestination(for: vehicle) != nil
        let vehicleLabel = vehicle.vehicleLabel ?? vehicle.vehicleId
        let brand = selectedVehicleDetails?.brandModelLabel
        let shortName = routeShortName(for: vehicle)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                LinesRouteBadge(
                    label: shortName,
                    backgroundColor: accent,
                    textColor: accent.readableTextColor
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
                            shapes: routeShapes(for: vehicle),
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
                    guard let vehicle = liveVehicle(selectedVehicle) else { return }
                    vehicleStopsSheet = vehicle
                    // Si le 1er load a raté (terminus / trip pas encore résolu), relancer.
                    if selectedVehicleStops.isEmpty, !vehiclePanelLoading {
                        Task { await loadVehicleDetails(vehicle) }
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

    private var lineFilterPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: vm.selectedRouteIds.isEmpty ? "mappin.and.ellipse" : "bus.fill")
                    .foregroundStyle(.purple)
                Text(vm.filterHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.purple.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))

            HStack {
                Text("\(vm.selectedRouteIds.count) / \(vm.routeShapeCount) lignes")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(vm.selectedRouteIds.isEmpty ? "Tout sélectionner" : "Tout désélectionner") {
                    vm.toggleAllRoutes()
                }
                .font(.caption.weight(.semibold))
            }

            TextField("Rechercher une ligne…", text: $lineSearch)
                .textFieldStyle(.roundedBorder)
                .font(.subheadline)

            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(filteredLineShapes) { shape in
                        lineFilterRow(shape)
                    }
                }
            }
            .frame(maxHeight: 200)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    private func lineFilterRow(_ shape: NetworkRouteShapeDisplay) -> some View {
        let isSelected = vm.selectedRouteIds.contains(shape.routeId)
        return Button {
            vm.toggleRoute(shape.routeId)
        } label: {
            HStack(spacing: 10) {
                Text(shape.name)
                    .font(.caption.bold())
                    .foregroundStyle(shape.color.readableTextColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(shape.color, in: Rectangle())
                    .frame(minWidth: 44)

                Text(shape.longName)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: isSelected ? "eye.fill" : "eye.slash")
                    .font(.caption)
                    .foregroundStyle(isSelected ? Color.purple : Color(.tertiaryLabel))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(isSelected ? Color.purple.opacity(0.1) : Color(.secondarySystemGroupedBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(isSelected ? Color.purple.opacity(0.35) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func collocatedStopsForSchedule(_ stop: BusStop) -> [BusStop]? {
        let group = CollocatedStopsIndex.shared.collocatedStops(for: stop)
        if group.count > 1 || Set(group.map(\.networkId)).count > 1 {
            return group
        }
        return nil
    }

    /// Footer arrêt — même layout que `RouteMapView.stopSelectionFooter`.
    private func stopSelectionFooter(_ stop: BusStop) -> some View {
        let accent = Color.purple.darken(by: 0.12)
        let city = selectedStopCity
        let group = CollocatedStopsIndex.shared.collocatedStops(for: stop)
        let isMulti = group.count > 1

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
                    } else if isMulti {
                        Text("\(group.count) arrêts à cet emplacement")
                            .font(.system(size: 11).italic())
                            .foregroundStyle(Color(.tertiaryLabel))
                            .lineLimit(1)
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

    private func loadSelectedStopDetails(_ stop: BusStop) async {
        let rpcCity: String? = try? await SupabaseService.shared.rpcOne(
            "get_city_at_point",
            params: ["p_lat": stop.stopLat, "p_lon": stop.stopLon]
        )
        if selectedStop?.id == stop.id,
           let city = rpcCity, !city.isEmpty, city != stop.stopName {
            selectedStopCity = city
        }

        let connections = await fetchStopConnections(for: stop.stopId)
        if selectedStop?.id == stop.id {
            selectedStopConnections = connections
        }
    }

    private func fetchStopConnections(for stopId: String) async -> [StopConnectionLine] {
        do {
            if try await GTFSAppSource.resolve(networkId: network.networkId) {
                let rows = try await GTFSAppDataService.shared.stopRoutes(networkId: network.networkId, stopId: stopId)
                return BusRouteDisplaySort.sortedForDisplay(rows.filter { BusRouteDisplaySort.isRouteVisible($0) })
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
                params: ["p_network_id": network.networkId, "p_stop_id": stopId]
              ) else { return [] }

        var seen = Set<String>()
        return rows.compactMap { row -> StopConnectionLine? in
            guard let routeId = row.routeId, !routeId.isEmpty else { return nil }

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

    private func errorOverlay(_ message: String) -> some View {
        VStack(spacing: 10) {
            Text(message)
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Réessayer") {
                Task {
                    await vm.load(force: true)
                    fitTrigger = UUID()
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(.purple)
            .controlSize(.small)
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 24)
        .padding(.bottom, 40)
    }

    private func selectedVehicleCourseKey(for vehicle: ActiveVehiclePosition) -> String {
        let gtfs = vm.resolvedGtfsTripId(for: vehicle)
            ?? vehicle.tripId?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? ""
        let vj = vm.citywayJourneyId(for: vehicle).map(String.init) ?? ""
        return "\(vehicle.id)|\(gtfs)|\(vj)"
    }

    /// Chargement timeline véhicule — aligné `RouteMapView.loadSelectedVehicleDetails`.
    /// Priorité : horaires GTFS BDD (pas de fusion Aimed / GetVehicleJourneyStops).
    private func loadVehicleDetails(
        _ vehicle: ActiveVehiclePosition,
        preserveStopsUntilLoaded: Bool = false
    ) async {
        selectedPanelLoadGeneration += 1
        let loadId = selectedPanelLoadGeneration

        let live = liveVehicle(vehicle) ?? vehicle
        let tripId = live.tripId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var routeId = live.routeId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if routeId.isEmpty {
            if vm.selectedRouteIds.count == 1, let only = vm.selectedRouteIds.first {
                routeId = only
            } else if let first = vm.selectedRouteIds.sorted().first {
                routeId = first
            }
        }
        let citywayActive = vm.citywayJourneyId(for: live) != nil
            || vm.citywayLineId(forRouteId: routeId) != nil
        let vJourneyId = vm.citywayJourneyId(for: live)
            ?? (citywayActive ? Int(tripId) : nil)
        let looksLikeVJourney = CitywaySDHVehicleMatching.looksLikeCitywayVJourneyId(
            tripId, citywayActive: citywayActive
        )

        // Seed immédiat (0 réseau) — comme RouteMapView.
        let immediate = immediateStopsForSelectedVehicle(live)
        if !preserveStopsUntilLoaded {
            if !immediate.isEmpty {
                selectedVehicleStops = immediate
            } else {
                selectedVehicleStops = []
                selectedVehicleRealtime = nil
            }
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
            guard let vid = live.vehicleId, !vid.isEmpty else { return nil }
            return await SupabaseService.shared.fetchVehicleDetails(
                networkId: network.networkId, vehicleId: vid)
        }()

        var stops = await fetchStopsForSelectedVehicle(
            vehicle: live,
            tripId: tripId,
            looksLikeVJourney: looksLikeVJourney,
            vJourneyId: vJourneyId,
            routeId: routeId
        )

        // 1er clic trop tôt → poll court (comme RouteMapView).
        if stops.isEmpty, loadId == selectedPanelLoadGeneration, immediate.isEmpty {
            for _ in 0..<5 {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard loadId == selectedPanelLoadGeneration else { return }
                let refreshed = liveVehicle(vehicle) ?? vehicle
                let liveTrip = refreshed.tripId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? tripId
                let liveVj = vm.citywayJourneyId(for: refreshed) ?? vJourneyId
                let liveLooks = CitywaySDHVehicleMatching.looksLikeCitywayVJourneyId(
                    liveTrip, citywayActive: citywayActive
                )
                let hasList = (vm.citywayStopTimes(for: refreshed) ?? []).count >= 2
                let hasResolved = vm.resolvedGtfsTripId(for: refreshed) != nil
                stops = await fetchStopsForSelectedVehicle(
                    vehicle: refreshed,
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

        if stops.isEmpty, !immediate.isEmpty {
            stops = immediate
        }
        if !stops.isEmpty, loadId == selectedPanelLoadGeneration {
            vehiclePanelLoading = false
        }
        if !stops.isEmpty || !preserveStopsUntilLoaded {
            selectedVehicleStops = stops
        }

        let scheduledForRT = stops.map { row -> StopTimeEntry in
            StopTimeEntry(
                stopId: row.stopId,
                arrivalTime: nil,
                departureTime: row.scheduledTime.isEmpty ? nil : row.scheduledTime,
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

        let resolvedGtfs = vm.resolvedGtfsTripId(for: live)
            ?? (looksLikeVJourney ? nil : tripId)
        async let realtimeTask: TripRealtimeSnapshot? = {
            let rtTripId = resolvedGtfs ?? (looksLikeVJourney ? nil : live.tripId)
            return await fetchVehicleTripRealtime(
                routeId: routeId,
                tripId: rtTripId,
                scheduledStopTimes: scheduledForRT
            )
        }()

        let (details, rt) = await (detailsTask, realtimeTask)
        guard loadId == selectedPanelLoadGeneration else { return }

        selectedVehicleDetails = details
        selectedVehicleRealtime = RouteMapView.sanitizedRealtime(
            rt ?? selectedVehicleRealtime,
            stops: selectedVehicleStops
        )
        selectedPanelCourseKey = selectedVehicleCourseKey(for: live)
    }

    /// Arrêts GTFS (BDD) pour la modal véhicule — aligné RouteMapView.
    /// Jamais de fusion Aimed / GetVehicleJourneyStops qui « génère » des horaires.
    private func fetchStopsForSelectedVehicle(
        vehicle: ActiveVehiclePosition,
        tripId: String,
        looksLikeVJourney: Bool,
        vJourneyId: Int?,
        routeId: String
    ) async -> [VehicleStopRow] {
        do {
            if try await GTFSAppSource.resolve(networkId: network.networkId) {
                guard let trip = try await GTFSAppDataService.shared.lookupTrip(networkId: network.networkId, tripId: tripId),
                      trip.routeId == routeId else { return [] }
                let rows = try await GTFSAppDataService.shared.tripStopTimes(networkId: network.networkId, tripId: trip.tripId)
                return rows.map { VehicleStopRow(stopTime: $0) }
            }
        } catch { return [] }

        let list = vm.citywayStopTimes(for: vehicle) ?? []
        let dest = vm.citywayExplicitDestination(for: vehicle)
            ?? list.last?.stopPointName
        let gtfsTripId = await vm.resolveGtfsTripId(
            for: vehicle,
            tripId: tripId,
            looksLikeVJourney: looksLikeVJourney,
            vJourneyId: vJourneyId,
            routeId: routeId,
            destinationHint: dest
        )

        if let gtfsTripId, !gtfsTripId.isEmpty {
            let rows = await SupabaseService.shared.fetchTripStopTimes(
                networkId: network.networkId,
                tripId: gtfsTripId,
                routeId: routeId.isEmpty ? nil : routeId
            )
            if !rows.isEmpty { return rows }
        }

        // Interim : Aimed du StopTimeList Server R — jusqu’au match GTFS.
        // Jamais une course annoncée à +1 h alors que le bus roule.
        if !CitywaySDHVehicleMatching.stopTimeListStartsFarInFuture(list) {
            let fromList = CitywaySDHVehicleMatching.vehicleStopRows(
                from: list,
                coordinateHints: coordinateHintsForInteractiveMap()
            )
            if fromList.count >= 2 { return fromList }
        }

        // Structure Cityway sans heures (GPS / carte), uniquement si GTFS indisponible.
        if let vJourneyId {
            let base = vm.citywayBaseURL ?? CitywayService.defaultBaseUrl
            let fetched = await CitywaySDHTripIdResolver.shared.fetchJourneyStops(
                vJourneyId: vJourneyId, baseURL: base
            )
            if !fetched.isEmpty {
                return fetched.map { row in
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
            }
        }
        return []
    }

    /// Arrêts au tap bus sans attendre RPC / fetchTripStopTimes (comme RouteMapView).
    private func immediateStopsForSelectedVehicle(_ vehicle: ActiveVehiclePosition) -> [VehicleStopRow] {
        guard !GTFSAppSource.isEnabled(networkId: network.networkId) else { return [] }
        let list = vm.citywayStopTimes(for: vehicle) ?? []
        // Course Server R annoncée bien plus tard : ne pas seeder « DÉPART DANS 200+ MIN ».
        guard !CitywaySDHVehicleMatching.stopTimeListStartsFarInFuture(list) else { return [] }
        return CitywaySDHVehicleMatching.vehicleStopRows(
            from: list,
            coordinateHints: coordinateHintsForInteractiveMap()
        )
    }

    private func coordinateHintsForInteractiveMap() -> [CitywaySDHVehicleMatching.StopCoordinateHint] {
        vm.mapStops.map {
            .init(stopId: $0.stopId, stopName: $0.stopName, lat: $0.stopLat, lon: $0.stopLon)
        }
    }

    /// Retards GTFS-RT pour la modale — essaie le trip résolu puis un scan
    /// `tripIdsMatch` (IDs feed parfois préfixés autrement que la BDD).
    private func fetchVehicleTripRealtime(
        routeId: String,
        tripId: String?,
        scheduledStopTimes: [StopTimeEntry]
    ) async -> TripRealtimeSnapshot? {
        guard let tripId, !tripId.isEmpty else { return nil }
        do {
            if try await GTFSAppSource.resolve(networkId: network.networkId) {
                return await PublishedGTFSMapRealtime.snapshot(networkId: network.networkId, tripId: tripId, stops: scheduledStopTimes)
            }
        } catch { return nil }
        let effectiveRoute = routeId.isEmpty
            ? (vm.selectedRouteIds.sorted().first ?? "")
            : routeId
        guard !effectiveRoute.isEmpty else { return nil }

        if let snap = await VehicleRealtimeService.fetchTripRealtime(
            networkId: network.networkId,
            routeId: effectiveRoute,
            tripId: tripId,
            scheduledStopTimes: scheduledStopTimes
        ) {
            return snap
        }

        let all = await VehicleRealtimeService.fetchAllTripSnapshots(
            networkId: network.networkId,
            scheduledStopTimesByTripId: [tripId: scheduledStopTimes]
        )
        if let hit = all.first(where: { SupabaseService.tripIdsMatch($0.key, tripId) }) {
            if !scheduledStopTimes.isEmpty,
               let refined = await VehicleRealtimeService.fetchTripRealtime(
                networkId: network.networkId,
                routeId: effectiveRoute,
                tripId: hit.key,
                scheduledStopTimes: scheduledStopTimes
               ) {
                return refined
            }
            return hit.value
        }
        return nil
    }

}

// MARK: - Shape builder (hors MainActor, comme bus-connect)

private enum NetworkMapShapeBuilder {
    struct LatLon: Sendable {
        let lat: Double
        let lon: Double
    }

    struct BuiltRoute: Sendable {
        let routeId: String
        let name: String
        let longName: String
        let routeColor: String?
        let polylines: [[LatLon]]
    }

    static func build(from mapData: NetworkMapData) -> [BuiltRoute] {
        let routeInfoById = Dictionary(uniqueKeysWithValues: mapData.routes.map { ($0.routeId, $0) })
        var displays: [BuiltRoute] = []

        for link in mapData.routeShapes {
            guard let info = routeInfoById[link.routeId] else { continue }
            var polylines: [[LatLon]] = []
            for shapeId in link.shapeIds {
                guard let raw = mapData.shapes[shapeId] else { continue }
                var coords: [LatLon] = []
                coords.reserveCapacity(raw.count)
                for pair in raw {
                    guard pair.count >= 2 else { continue }
                    coords.append(LatLon(lat: pair[1], lon: pair[0]))
                }
                if coords.count >= 2 {
                    polylines.append(decimate(coords, maxPoints: 160))
                }
            }
            guard !polylines.isEmpty else { continue }
            displays.append(BuiltRoute(
                routeId: link.routeId,
                name: info.displayName,
                longName: info.routeLongName ?? info.displayName,
                routeColor: info.routeColor,
                polylines: polylines
            ))
        }

        return displays
    }

    private static func decimate(_ coords: [LatLon], maxPoints: Int) -> [LatLon] {
        guard coords.count > maxPoints, maxPoints > 1 else { return coords }
        var result: [LatLon] = []
        result.reserveCapacity(maxPoints)
        let step = Double(coords.count - 1) / Double(maxPoints - 1)
        var index = 0.0
        while result.count < maxPoints - 1 {
            result.append(coords[Int(index)])
            index += step
        }
        result.append(coords[coords.count - 1])
        return result
    }
}

// MARK: - ViewModel

@MainActor
final class NetworkInteractiveMapViewModel: ObservableObject {
    let networkId: String
    @Published private(set) var routes: [BusRoute]

    @Published var isLoading = false
    @Published var loadingStep = ""
    @Published var error: String?
    @Published var selectedRouteIds: Set<String> = []
    @Published private(set) var allStops: [NetworkMapStop] = []
    @Published private(set) var routeShapeDisplays: [NetworkRouteShapeDisplay] = []
    @Published private(set) var vehicles: [ActiveVehiclePosition] = []
    @Published var vehicleTypesMap: [String: String] = [:]
    @Published private(set) var routeColors: [String: Color] = [:]
    @Published private(set) var routeNames: [String: String] = [:]
    @Published private(set) var routeLongNames: [String: String] = [:]
    @Published private(set) var mapStops: [NetworkMapStop] = []
    @Published private(set) var mapStopsKey: String = ""
    @Published private(set) var selectedRoutesKey: String = ""
    @Published private(set) var visibleRouteShapesCache: [NetworkRouteShapeDisplay] = []
    @Published private(set) var visibleVehiclesCache: [ActiveVehiclePosition] = []
    @Published private(set) var vehiclesRevision = 0
    /// Couleurs indexées par GTFS route_id, nom court et libellés affichés (temps réel SIRI).
    @Published private(set) var vehicleRouteColorLookup: [String: Color] = [:]
    /// Types indexés par GTFS route_id et alias (nom court).
    @Published private(set) var vehicleRouteTypeLookup: [String: Int] = [:]
    /// Type d’icône véhicule par clé carte (navette, bus, etc.).
    @Published private(set) var vehicleIconTypesByMapKey: [String: String] = [:]
    @Published private(set) var vehicleIconTypesRevision = 0

    private var allRouteTypeAliases: [String: Int]
    private var stopRouteMapping: [String: Set<String>] = [:]
    private var nearStopsCacheKey: String = ""
    private var nearStopsCache: [NetworkMapStop] = []
    private var vehicleRefreshTask: Task<Void, Never>?
    private var vehicleTypesFetchTask: Task<Void, Never>?
    private var generatingRouteIds: Set<String> = []
    private var mapLoadGeneration = 0

    // Cityway SDH (Oise Mob) — push positions ~12–25 s, no-op hors Cityway.
    private var citywayVehicleTask: Task<Void, Never>?
    private var citywayVehicleService: CitywaySDHVehicleService?
    private var citywayLiveVehicles: [String: ActiveVehiclePosition] = [:]
    private var citywayJourneyByVehicleId: [String: Int] = [:]
    private var citywayStopTimesByVehicleId: [String: [CitywaySDHStopTime]] = [:]
    /// Destination Server R (`Destination` / dernier arrêt StopTimeList).
    private var citywayDestinationByVehicleId: [String: String] = [:]
    /// Champ `Destination` explicite du push (sans repli sur StopTimeList.last).
    private var citywayExplicitDestinationByVehicleId: [String: String] = [:]
    /// VJourney → trip GTFS (modale timeline plan interactif).
    private var citywayResolvedTripByVehicleId: [String: String] = [:]
    private var citywayLineIdToRouteId: [Int: String] = [:]
    private(set) var citywayBaseURL: String?
    private var citywayJoinedKey: String = ""

    /// Nombre de lignes sélectionnables (pas les tracés déjà téléchargés).
    var routeShapeCount: Int { activeRoutes.count }
    /// Cluster uniquement sans filtre de ligne (réseau entier).
    /// Dès qu’une ou plusieurs lignes sont sélectionnées, afficher les arrêts un par un.
    var useStopClustering: Bool {
        selectedRouteIds.isEmpty && mapStops.count > 60
    }

    private var activeRoutes: [BusRoute] {
        routes.filter { $0.etat != 0 && $0.etat != 2 }
    }

    /// Lignes du filtre : metadata locale, polylines seulement si déjà chargées.
    var lineFilterItems: [NetworkRouteShapeDisplay] {
        let loaded = Dictionary(uniqueKeysWithValues: routeShapeDisplays.map { ($0.routeId, $0) })
        let items = activeRoutes.map { route -> NetworkRouteShapeDisplay in
            if let existing = loaded[route.routeId] { return existing }
            return NetworkRouteShapeDisplay(
                id: route.routeId,
                routeId: route.routeId,
                name: route.displayName,
                longName: route.routeLongName ?? route.displayName,
                color: route.badgeColor,
                polylines: []
            )
        }
        return sortRouteShapeDisplays(items)
    }

    var routeTypes: [String: Int] {
        Dictionary(uniqueKeysWithValues: routes.map { ($0.routeId, $0.routeType) })
    }

    func accentColor(forStopId stopId: String) -> Color {
        if let routeIds = stopRouteMapping[stopId] {
            for routeId in selectedRouteIds.sorted() {
                if routeIds.contains(routeId), let color = routeColors[routeId] { return color }
            }
            if let anyRoute = routeIds.first, let color = routeColors[anyRoute] { return color }
        }
        if selectedRouteIds.count == 1, let only = selectedRouteIds.first, let color = routeColors[only] {
            return color
        }
        return Color(red: 0.545, green: 0.361, blue: 0.965)
    }

    var statusSubtitle: String {
        if selectedRouteIds.isEmpty {
            return "\(allStops.count) arrêts"
        }
        return "\(selectedRouteIds.count) ligne\(selectedRouteIds.count > 1 ? "s" : "") • \(visibleVehiclesCache.count) bus"
    }

    var filterHint: String {
        if selectedRouteIds.isEmpty {
            return "Tous les \(allStops.count) arrêts (groupés). Sélectionnez des lignes pour voir les tracés et les bus."
        }
        return "\(mapStops.count) arrêt\(mapStops.count > 1 ? "s" : "") de la ligne • \(visibleVehiclesCache.count) bus en temps réel"
    }

    init(networkId: String, routes: [BusRoute]) {
        self.networkId = networkId
        self.routes = routes
        self.allRouteTypeAliases = Self.buildRouteTypeAliases(routes: routes)
        // Couleurs / noms tout de suite — sans télécharger les tracés (freeze iOS 18).
        self.routeColors = Dictionary(uniqueKeysWithValues: routes.map { ($0.routeId, $0.badgeColor) })
        self.routeNames = Dictionary(uniqueKeysWithValues: routes.map { ($0.routeId, $0.displayName) })
        self.routeLongNames = Dictionary(uniqueKeysWithValues: routes.map {
            ($0.routeId, $0.routeLongName ?? $0.displayName)
        })
    }

    private static func buildRouteTypeAliases(routes: [BusRoute]) -> [String: Int] {
        var types: [String: Int] = [:]
        for route in routes {
            let resolvedType = route.iconRouteType
            types[route.routeId] = resolvedType
            if let short = route.routeShortName, !short.isEmpty {
                types[short] = resolvedType
            }
            types[route.displayName] = resolvedType
            if let long = route.routeLongName, !long.isEmpty {
                types[long] = resolvedType
            }
        }
        return types
    }

    /// Temps réel : le `routeId` véhicule peut être un nom court SIRI — on ne retient que les lignes cochées.
    private func canonicalRouteId(forVehicleRouteId raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if selectedRouteIds.contains(trimmed) { return trimmed }

        for routeId in selectedRouteIds {
            // Astrobus : shortId feed (`513177…`) ↔ GTFS `ATOUMOD036:Line:…:LOC`.
            if SupabaseService.routeIdsMatch(trimmed, routeId) { return routeId }
            if routeNames[routeId]?.caseInsensitiveCompare(trimmed) == .orderedSame { return routeId }
            if let shape = routeShapeDisplays.first(where: { $0.routeId == routeId }),
               shape.name.caseInsensitiveCompare(trimmed) == .orderedSame {
                return routeId
            }
            if let route = routes.first(where: { $0.routeId == routeId }) {
                if route.displayName.caseInsensitiveCompare(trimmed) == .orderedSame { return routeId }
                if let short = route.routeShortName, short.caseInsensitiveCompare(trimmed) == .orderedSame {
                    return routeId
                }
            }
        }
        return nil
    }

    private func vehicleMatchesSelection(_ vehicle: ActiveVehiclePosition) -> Bool {
        guard let raw = vehicle.routeId?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        return canonicalRouteId(forVehicleRouteId: raw) != nil
    }

    private func rebuildVehicleRouteLookups() {
        var colors: [String: Color] = [:]
        var types: [String: Int] = [:]
        for routeId in selectedRouteIds {
            guard let color = routeColors[routeId] else { continue }
            let routeType: Int = if let route = routes.first(where: { $0.routeId == routeId }) {
                route.iconRouteType
            } else {
                allRouteTypeAliases[routeId] ?? routeTypes[routeId] ?? 3
            }
            colors[routeId] = color
            types[routeId] = routeType
            if let name = routeNames[routeId], !name.isEmpty {
                colors[name] = color
                types[name] = routeType
            }
            if let route = routes.first(where: { $0.routeId == routeId }) {
                colors[route.displayName] = color
                types[route.displayName] = routeType
                if let short = route.routeShortName, !short.isEmpty {
                    colors[short] = color
                    types[short] = routeType
                }
                if let long = route.routeLongName, !long.isEmpty {
                    types[long] = routeType
                }
            }
        }
        vehicleRouteColorLookup = colors
        vehicleRouteTypeLookup = types
    }

    private func stopsForSelectedRoutes() -> [NetworkMapStop] {
        guard !selectedRouteIds.isEmpty else { return allStops }

        if !stopRouteMapping.isEmpty {
            return allStops.filter { stop in
                guard let routeIds = stopRouteMapping[stop.stopId] else { return false }
                return routeIds.contains(where: selectedRouteIds.contains)
            }
        }

        return cachedStopsNearRoutes()
    }

    func rebuildMapContent() {
        selectedRoutesKey = selectedRouteIds.sorted().joined(separator: ",")

        visibleRouteShapesCache = selectedRouteIds.isEmpty
            ? []
            : routeShapeDisplays.filter { selectedRouteIds.contains($0.routeId) }

        // Sans ligne sélectionnée : tous les arrêts du réseau (groupés).
        // Les tracés restent en lazy-load à la sélection (c’était ça le freeze iOS 18).
        if selectedRouteIds.isEmpty {
            mapStops = allStops
        } else {
            mapStops = stopsForSelectedRoutes()
        }

        let routeKey = selectedRoutesKey
        mapStopsKey = "\(routeKey)#\(mapStops.count)#\(mapStops.first?.stopId ?? "")#\(mapStops.last?.stopId ?? "")"

        if selectedRouteIds.isEmpty {
            visibleVehiclesCache = []
        } else {
            visibleVehiclesCache = vehicles.filter { vehicleMatchesSelection($0) }
        }
        rebuildVehicleRouteLookups()
        refreshVehicleIconTypes()
    }

    func resolvedRouteType(for vehicle: ActiveVehiclePosition) -> Int {
        // Comme RouteMapView : une ligne cochée → son type, sans attendre vehicle_details.
        if selectedRouteIds.count == 1, let only = selectedRouteIds.first {
            if let route = routes.first(where: { $0.routeId == only }) {
                return route.iconRouteType
            }
            return allRouteTypeAliases[only] ?? routeTypes[only] ?? 3
        }

        guard let raw = vehicle.routeId?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return 3
        }
        if let routeType = allRouteTypeAliases[raw] { return routeType }
        if let routeType = vehicleRouteTypeLookup[raw] { return routeType }
        if let match = allRouteTypeAliases.first(where: {
            $0.key.compare(raw, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) {
            return match.value
        }
        if let match = vehicleRouteTypeLookup.first(where: {
            $0.key.compare(raw, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) {
            return match.value
        }
        if let canonical = canonicalRouteId(forVehicleRouteId: raw),
           let route = routes.first(where: { $0.routeId == canonical }) {
            return route.iconRouteType
        }
        if let canonical = canonicalRouteId(forVehicleRouteId: raw) {
            return allRouteTypeAliases[canonical] ?? routeTypes[canonical] ?? 3
        }
        return 3
    }

    func resolvedVehicleIconType(for vehicle: ActiveVehiclePosition) -> String {
        VehicleIconType.mapMarkerTypeString(
            vehicle: vehicle,
            vehicleTypesMap: vehicleTypesMap,
            routeType: resolvedRouteType(for: vehicle)
        )
    }

    private func refreshVehicleIconTypes() {
        vehicleIconTypesByMapKey = Dictionary(
            uniqueKeysWithValues: visibleVehiclesCache.map { ($0.globalMapKey, resolvedVehicleIconType(for: $0)) }
        )
        vehicleIconTypesRevision += 1
    }

    private func sortRouteShapeDisplays(_ displays: [NetworkRouteShapeDisplay]) -> [NetworkRouteShapeDisplay] {
        let routeById = Dictionary(uniqueKeysWithValues: routes.map { ($0.routeId, $0) })
        return displays.sorted { a, b in
            switch (routeById[a.routeId], routeById[b.routeId]) {
            case let (ra?, rb?):
                return BusRouteDisplaySort.areInIncreasingOrder(ra, rb)
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return BusRouteDisplaySort.compareLineLabels(a.name, b.name)
            }
        }
    }

    func load(force: Bool = false) async {
        mapLoadGeneration &+= 1
        let generation = mapLoadGeneration
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) {
                let current = try await GTFSAppDataService.shared.routes(networkId: networkId)
                guard generation == mapLoadGeneration else { return }
                routes = BusRouteDisplaySort.sortedForDisplay(current.filter(BusRouteDisplaySort.isRouteVisible))
                allRouteTypeAliases = Self.buildRouteTypeAliases(routes: routes)
                routeColors = Dictionary(uniqueKeysWithValues: routes.map { ($0.routeId, $0.badgeColor) })
                routeNames = Dictionary(uniqueKeysWithValues: routes.map { ($0.routeId, $0.displayName) })
                routeLongNames = Dictionary(uniqueKeysWithValues: routes.map { ($0.routeId, $0.routeLongName ?? $0.displayName) })
                selectedRouteIds.formIntersection(Set(routes.map(\.routeId)))
            }
        }
        catch {
            guard generation == mapLoadGeneration else { return }
            self.error = error.localizedDescription
            isLoading = false
            return
        }
        guard !Task.isCancelled, generation == mapLoadGeneration else { return }
        if !force, !allStops.isEmpty { return }
        if force {
            routeShapeDisplays = []
            generatingRouteIds = []
            stopRouteMapping = [:]
            nearStopsCacheKey = ""
            nearStopsCache = []
            citywayResolvedTripByVehicleId = [:]
        }

        // Cache mémoire sans spinner (préchargé depuis LinesView).
        if !force,
           let cached = await SupabaseService.shared.cachedNetworkMapData(networkId: networkId),
           !cached.stops.isEmpty {
            guard !Task.isCancelled, generation == mapLoadGeneration else { return }
            applyLoadedMapData(cached)
            return
        }

        isLoading = true
        error = nil
        loadingStep = "Chargement…"

        if let stops = try? await SupabaseService.shared.fetchNetworkMapStops(networkId: networkId),
           !stops.isEmpty {
            guard !Task.isCancelled, generation == mapLoadGeneration else { return }
            allStops = stops
            rebuildMapContent()
            isLoading = false
            loadingStep = ""
            Task(priority: .utility) { await loadFullNetworkMapData(force: force, generation: generation) }
            return
        }

        await loadFullNetworkMapData(force: force, generation: generation)
    }

    private func loadFullNetworkMapData(force: Bool, generation: Int) async {
        do {
            let mapData = try await SupabaseService.shared.fetchNetworkMapData(
                networkId: networkId,
                forceRefresh: force
            )
            guard !Task.isCancelled, generation == mapLoadGeneration else { return }
            applyLoadedMapData(mapData)
        } catch {
            guard !Task.isCancelled, generation == mapLoadGeneration else { return }
            print("⚠️ Network map:", error.localizedDescription)
            guard allStops.isEmpty else { return }
            isLoading = false
            loadingStep = ""
            self.error = "Impossible de charger le plan. Vérifiez votre connexion."
        }
    }

    private func applyLoadedMapData(_ mapData: NetworkMapData) {
        allStops = mapData.stops
        rebuildMapContent()
        isLoading = false
        loadingStep = ""
        // Mapping arrêts→lignes en fond. Pas de préchargement de tous les tracés
        // (c’était le freeze iOS 18) — les shapes arrivent à la sélection d’une ligne.
        startBackgroundStopRouteMapping()
    }

    /// Mapping arrêts→lignes seulement (léger). Les tracés arrivent via `loadShapeForRoute`.
    private func startBackgroundStopRouteMapping() {
        let generation = mapLoadGeneration
        Task { [networkId] in
            let mapping = await SupabaseService.shared.fetchStopRouteMapping(networkId: networkId)
            guard !Task.isCancelled else { return }
            guard generation == mapLoadGeneration else { return }
            stopRouteMapping = mapping
            if !selectedRouteIds.isEmpty {
                rebuildMapContent()
            }
        }
    }

    private func syncRouteShapeMetadata(from displays: [NetworkRouteShapeDisplay]) {
        routeColors = Dictionary(uniqueKeysWithValues: displays.map { ($0.routeId, $0.color) })
        routeNames = Dictionary(uniqueKeysWithValues: displays.map { ($0.routeId, $0.name) })
        routeLongNames = Dictionary(uniqueKeysWithValues: displays.map { ($0.routeId, $0.longName) })
    }

    func toggleRoute(_ routeId: String) {
        if selectedRouteIds.contains(routeId) {
            selectedRouteIds.remove(routeId)
            rebuildMapContent()
            return
        }

        selectedRouteIds.insert(routeId)
        rebuildMapContent()

        let hasShape = routeShapeDisplays.contains { $0.routeId == routeId && !$0.polylines.isEmpty }
        if !hasShape {
            Task { await loadShapeForRoute(routeId) }
        }
    }

    func toggleAllRoutes() {
        if selectedRouteIds.isEmpty {
            let activeRouteIds = Set(activeRoutes.map(\.routeId))
            selectedRouteIds = activeRouteIds
            rebuildMapContent()
            // Une ligne à la fois — jamais N Tasks parallèles (freeze iOS 18).
            Task { await loadMissingShapesSequentially(for: activeRouteIds) }
        } else {
            selectedRouteIds.removeAll()
            rebuildMapContent()
        }
    }

    private func loadMissingShapesSequentially(for routeIds: Set<String>) async {
        let missing = routeIds.sorted().filter { routeId in
            !routeShapeDisplays.contains(where: { $0.routeId == routeId })
        }
        for routeId in missing {
            guard selectedRouteIds.contains(routeId) else { return }
            await loadShapeForRoute(routeId)
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
    }

    private func loadShapeForRoute(_ routeId: String) async {
        guard !generatingRouteIds.contains(routeId) else { return }
        guard !routeShapeDisplays.contains(where: { $0.routeId == routeId && !$0.polylines.isEmpty }) else {
            return
        }
        let generation = mapLoadGeneration
        generatingRouteIds.insert(routeId)
        defer { if generation == mapLoadGeneration { generatingRouteIds.remove(routeId) } }

        let route = routes.first { $0.routeId == routeId }
        loadingStep = "Tracé \(route?.displayName ?? "")…"

        let networkId = self.networkId
        let shortName = route?.routeShortName
        let polylines: [[CLLocationCoordinate2D]] = await Task.detached(priority: .utility) {
            do {
                if try await GTFSAppSource.resolve(networkId: networkId) {
                    return try await GTFSAppDataService.shared.routeShapes(networkId: networkId, routeId: routeId)
                }
            } catch { return [] }
            if let fetched = try? await SupabaseService.shared.fetchRouteShapes(
                networkId: networkId,
                routeId: routeId,
                routeShortName: shortName
            ), !fetched.isEmpty {
                return fetched
            }
            if ManualNetworkShapes.usesManualShapes(networkId: networkId) {
                let manual = ManualNetworkShapes.routeShapes(
                    networkId: networkId,
                    routeShortName: shortName
                )
                if !manual.isEmpty { return manual }
            }
            return await RouteShapeGenerator.generateShapesForRoute(
                networkId: networkId,
                routeId: routeId
            )
        }.value

        guard !Task.isCancelled, generation == mapLoadGeneration else { return }
        loadingStep = ""
        guard !polylines.isEmpty else { return }

        let display = NetworkRouteShapeDisplay(
            id: routeId,
            routeId: routeId,
            name: route?.displayName ?? routeNames[routeId] ?? routeId,
            longName: route?.routeLongName ?? routeLongNames[routeId] ?? routeId,
            color: route?.badgeColor ?? routeColors[routeId] ?? .blue,
            polylines: polylines
        )
        if let idx = routeShapeDisplays.firstIndex(where: { $0.routeId == routeId }) {
            routeShapeDisplays[idx] = display
        } else {
            routeShapeDisplays.append(display)
        }
        routeShapeDisplays = sortRouteShapeDisplays(routeShapeDisplays)
        syncRouteShapeMetadata(from: routeShapeDisplays)
        rebuildMapContent()
    }

    func startVehicleRefreshLoop() async {
        await syncCitywayVehicleTracking()
        guard vehicleRefreshTask == nil else { return }
        vehicleRefreshTask = Task {
            while !Task.isCancelled {
                await refreshVehicles()
                try? await Task.sleep(nanoseconds: 15_000_000_000)
            }
        }
    }

    func stopVehicleRefreshLoop() {
        vehicleRefreshTask?.cancel()
        vehicleRefreshTask = nil
        vehicleTypesFetchTask?.cancel()
        vehicleTypesFetchTask = nil
        // Ne pas vider le cache SDH : réouverture carte sans repasser par GTFS-RT.
        stopCitywayVehicleTracking(clearLive: false)
    }

    func refreshVehiclesNow() async {
        await refreshVehicles()
    }

    func citywayJourneyId(for vehicle: ActiveVehiclePosition) -> Int? {
        citywayJourneyByVehicleId[vehicle.id]
            ?? citywayJourneyByVehicleId[vehicle.globalMapKey]
            ?? vehicle.tripId.flatMap(Int.init)
    }

    func citywayLineId(forRouteId routeId: String) -> Int? {
        citywayLineIdToRouteId.first(where: { $0.value == routeId })?.key
    }

    func citywayStopTimes(for vehicle: ActiveVehiclePosition) -> [CitywaySDHStopTime]? {
        if let list = citywayStopTimesByVehicleId[vehicle.id], !list.isEmpty { return list }
        if let list = citywayStopTimesByVehicleId[vehicle.globalMapKey], !list.isEmpty { return list }
        if let vid = vehicle.vehicleId, let list = citywayStopTimesByVehicleId[vid], !list.isEmpty {
            return list
        }
        return citywayStopTimesByVehicleId[vehicle.id]
    }

    /// Conserve une StopTimeList non vide face aux pushes GPS sans liste.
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
        if let previousJourneyId, let newJourneyId, previousJourneyId != newJourneyId {
            for key in uniqueKeys {
                citywayStopTimesByVehicleId.removeValue(forKey: key)
            }
        }
    }

    func citywayDestination(for vehicle: ActiveVehiclePosition) -> String? {
        if let d = citywayDestinationByVehicleId[vehicle.id] ?? citywayDestinationByVehicleId[vehicle.globalMapKey],
           !d.isEmpty {
            return d
        }
        if let last = citywayStopTimes(for: vehicle)?.last?.stopPointName?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !last.isEmpty {
            return last
        }
        return nil
    }

    /// Uniquement le champ `Destination` du push Server R (pas le dernier de StopTimeList).
    func citywayExplicitDestination(for vehicle: ActiveVehiclePosition) -> String? {
        if let d = citywayExplicitDestinationByVehicleId[vehicle.id]
            ?? citywayExplicitDestinationByVehicleId[vehicle.globalMapKey],
           !d.isEmpty {
            return d
        }
        return nil
    }

    /// Prochain / courant Server R (`StopTimeList.first`) — utile pour badge « à l'arrêt ».
    func citywayNextStopName(for vehicle: ActiveVehiclePosition) -> String? {
        guard let name = citywayStopTimes(for: vehicle)?.first?.stopPointName?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return nil }
        return name
    }

    func resolvedGtfsTripId(for vehicle: ActiveVehiclePosition) -> String? {
        citywayResolvedTripByVehicleId[vehicle.id]
            ?? citywayResolvedTripByVehicleId[vehicle.globalMapKey]
    }

    /// Résout VJourney / trip Cityway → trip_id GTFS pour horaires + retards (modale).
    /// Aligné `RouteMapView.resolveGtfsTripIdForVehiclePanel` (accept / far-future / VJourney).
    func resolveGtfsTripId(
        for vehicle: ActiveVehiclePosition,
        tripId: String,
        looksLikeVJourney: Bool,
        vJourneyId: Int?,
        routeId: String,
        bypassCache: Bool = false,
        destinationHint: String? = nil
    ) async -> String? {
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) {
                guard let trip = try await GTFSAppDataService.shared.lookupTrip(networkId: networkId, tripId: tripId),
                      trip.routeId == routeId else { return nil }
                return trip.tripId
            }
        } catch { return nil }

        let stopCoords = CitywaySDHVehicleMatching.stopCoordinatesByNormalizedName(
            names: allStops.map { ($0.stopName, $0.stopLat, $0.stopLon) }
        )
        let list = citywayStopTimes(for: vehicle) ?? []
        let now = Date()

        if !bypassCache, let known = citywayResolvedTripByVehicleId[vehicle.id] {
            let implausibleOpposite = CitywaySDHVehicleMatching.isImplausibleOppositeTerminusTrip(
                stopTimeList: list,
                vehicleCoordinate: vehicle.coordinate,
                stopCoordinatesByNormalizedName: stopCoords,
                now: now
            )
            let implausibleFarFuture = CitywaySDHVehicleMatching.isImplausibleFarFutureDepartureTrip(
                stopTimeList: list,
                vehicleCoordinate: vehicle.coordinate,
                stopCoordinatesByNormalizedName: stopCoords,
                now: now
            )
            if implausibleOpposite || implausibleFarFuture {
                citywayResolvedTripByVehicleId.removeValue(forKey: vehicle.id)
            } else {
                return known
            }
        }

        // Hors Cityway (TBM / GTFS-RT) : le trip_id du flux fait foi.
        let citywayActiveForRoute = citywayLineIdToRouteId.contains(where: { $0.value == routeId })
            || citywayJourneyByVehicleId[vehicle.id] != nil
        if !citywayActiveForRoute, !tripId.isEmpty {
            citywayResolvedTripByVehicleId[vehicle.id] = tripId
            return tripId
        }
        guard !routeId.isEmpty else { return nil }

        let dateStr = DateFormatter.yyyyMMdd.string(from: now)
        let rpcDow = Calendar.current.component(.weekday, from: now) - 1
        var trips: [AvailableTrip] = []
        for dir in [0, 1] {
            if let rows: [AvailableTrip] = try? await SupabaseService.shared.rpc(
                "get_available_trips",
                params: [
                    "p_network_id": networkId,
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

        let wantedNetwork = SupabaseService.normalizedNetworkId(networkId)
        trips = trips.filter { trip in
            guard let net = trip.networkId else { return true }
            return SupabaseService.normalizedNetworkId(net) == wantedNetwork
        }

        let explicitDest = citywayExplicitDestination(for: vehicle)
        let listLast = list.last?.stopPointName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let listTruncated: Bool = {
            guard let explicitDest, let listLast,
                  !explicitDest.isEmpty, !listLast.isEmpty
            else { return false }
            let a = CitywaySDHTimelineAnchor.normalizeStopName(explicitDest)
            let b = CitywaySDHTimelineAnchor.normalizeStopName(listLast)
            return a != b && !a.contains(b) && !b.contains(a)
        }()
        let destination = destinationHint
            ?? explicitDest
            ?? (listTruncated ? nil : listLast)
            ?? citywayDestination(for: vehicle)
        let claimedByOthers = Set(
            citywayResolvedTripByVehicleId
                .filter { $0.key != vehicle.id }
                .map(\.value)
        )

        let cal = Calendar.current
        let wallNow = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)

        func departureMinutes(of gtfs: String) -> Int? {
            let dep = trips.first(where: {
                SupabaseService.tripIdsMatch($0.tripId, gtfs)
            })?.departureMinutes
            return dep == Int.max ? nil : dep
        }

        /// Distance au 1er arrêt annoncé (StopTimeList / carte) — proxy terminus départ.
        let metersFromStartTerminus: CLLocationDistance? = {
            guard let coord = vehicle.coordinate,
                  let firstName = list.first?.stopPointName,
                  let firstCoord = CitywaySDHVehicleMatching.coordinate(
                    forStopName: firstName,
                    in: stopCoords
                  )
            else { return nil }
            return CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                .distance(from: CLLocation(latitude: firstCoord.latitude, longitude: firstCoord.longitude))
        }()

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

        func accept(_ gtfs: String) -> String? {
            let dep = departureMinutes(of: gtfs)
            let notStartedYet = dep.map { $0 > wallNow + 15 } ?? false
            let departedLongAgo = dep.map { $0 < wallNow - 20 } ?? false
            let awayFromTerminus = (metersFromStartTerminus ?? 0) > 900
            let atStartTerminus = (metersFromStartTerminus ?? .greatestFiniteMagnitude) < 500
            let hasAlt = hasImminentAlternative(to: gtfs)
            let listStillDescribesTrip: Bool = {
                guard let dep else { return true }
                guard let aimed = list.first?.aimedDate else { return false }
                let aimedMins = cal.component(.hour, from: aimed) * 60
                    + cal.component(.minute, from: aimed)
                return aimedMins >= dep - 5 && aimedMins <= dep + 180
            }()
            let rejectFutureAway = notStartedYet && awayFromTerminus && hasAlt
            let rejectStaleAtBay = departedLongAgo && atStartTerminus && hasAlt
                && !listStillDescribesTrip
            guard !rejectFutureAway, !rejectStaleAtBay else { return nil }
            rememberCitywayGtfsTrip(vehicleId: vehicle.id, gtfsTripId: gtfs)
            return gtfs
        }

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

        // Affectation officielle GTFS-RT du réseau.
        if let official = await GtfsRtVehicleTripIndex.shared.tripId(
            networkId: networkId,
            vehicleLabel: vehicle.vehicleLabel,
            vehicleId: vehicle.vehicleId
        ), trips.contains(where: { SupabaseService.tripIdsMatch($0.tripId, official) }) {
            rememberCitywayGtfsTrip(vehicleId: vehicle.id, gtfsTripId: official)
            return official
        }

        // VJourneyId → départ grille Cityway → course GTFS (avant StopTimeList mid-route).
        if let vJourneyId,
           let lineId = citywayLineIdToRouteId.first(where: { $0.value == routeId })?.key,
           !trips.isEmpty {
            let base = citywayBaseURL ?? CitywayService.defaultBaseUrl
            let freeTrips = trips.filter { trip in
                !claimedByOthers.contains(where: { SupabaseService.tripIdsMatch($0, trip.tripId) })
            }
            if let gtfs = await CitywaySDHTripIdResolver.shared.resolveGtfsTripId(
                vJourneyId: vJourneyId,
                lineId: lineId,
                baseURL: base,
                networkId: networkId,
                trips: freeTrips,
                vehicleDirectionId: vehicle.directionId
            ) {
                if let ok = accept(gtfs) { return ok }
                if let soon = imminentDepartureTrip(), let ok = accept(soon) { return ok }
            }
        }

        // Bus au quai + départ imminent.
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
               let ok = accept(soon) {
                return ok
            }
        }

        // trip_id déjà stampé GTFS — sauf départ lointain absurde.
        if !tripId.isEmpty, !looksLikeVJourney {
            let dep = departureMinutes(of: tripId)
            let farFuture = CitywaySDHVehicleMatching.isImplausibleFarFutureDepartureTrip(
                stopTimeList: list,
                vehicleCoordinate: vehicle.coordinate,
                stopCoordinatesByNormalizedName: stopCoords,
                tripDepartureMinutes: dep,
                now: now
            )
            if !farFuture, let ok = accept(tripId) {
                return ok
            }
            citywayResolvedTripByVehicleId.removeValue(forKey: vehicle.id)
        }

        // StopTimeList tronquée : ne pas coller une course courte via Aimed last.
        if listTruncated {
            if let soon = imminentDepartureTrip(), let ok = accept(soon) { return ok }
            return nil
        }

        if !trips.isEmpty,
           let gtfs = CitywaySDHVehicleMatching.matchGtfsTripId(
            stopTimeList: list,
            trips: trips,
            vehicleDirectionId: vehicle.directionId,
            destination: destination,
            now: now,
            excludingTripIds: claimedByOthers,
            vehicleCoordinate: vehicle.coordinate,
            stopCoordinatesByNormalizedName: stopCoords
           ), let ok = accept(gtfs) {
            return ok
        }

        if let soon = imminentDepartureTrip(), let ok = accept(soon) {
            return ok
        }
        return nil
    }

    @MainActor
    private func rememberCitywayGtfsTrip(vehicleId: String, gtfsTripId: String) {
        citywayResolvedTripByVehicleId[vehicleId] = gtfsTripId
        if let live = citywayLiveVehicles[vehicleId] {
            citywayLiveVehicles[vehicleId] = CitywaySDHVehicleMatching.withTripId(
                live, gtfsTripId, directionId: live.directionId
            )
        }
    }

    /// Souscription SignalR Cityway pour les lignes sélectionnées (no-op Amétis / Ilévia).
    func syncCitywayVehicleTracking() async {
        do { if try await GTFSAppSource.resolve(networkId: networkId) { return } }
        catch { return }
        let selected = selectedRouteIds
        guard !selected.isEmpty else {
            stopCitywayVehicleTracking()
            return
        }

        var lineToRoute: [Int: String] = [:]
        var baseURL: String?
        for routeId in selected.sorted() {
            guard let route = routes.first(where: { $0.routeId == routeId }) else { continue }
            let shortName = route.routeShortName ?? route.routeId
            guard let resolved = await CitywaySDHLineResolver.resolve(
                networkId: networkId,
                routeShortName: shortName,
                routeId: routeId
            ) else { continue }
            // Éviter A et B sur le même LineId Cityway (dernier gagne → bus B en badge A).
            if let existing = lineToRoute[resolved.lineId], existing != routeId {
                #if DEBUG
                print("⚠️ Cityway SDH: LineId \(resolved.lineId) déjà mappé à \(existing), ignore \(routeId)")
                #endif
                continue
            }
            lineToRoute[resolved.lineId] = routeId
            baseURL = resolved.baseURL
        }

        let joinKey = lineToRoute.keys.sorted().map(String.init).joined(separator: ",")
        if lineToRoute.isEmpty {
            stopCitywayVehicleTracking()
            return
        }
        // Déjà connecté sur le même set de lignes.
        if joinKey == citywayJoinedKey, citywayVehicleTask != nil { return }

        await CitywaySDHPositionCache.shared.markPreferred(networkId: networkId, routeId: nil)
        // Seed snapshot réseau si dispo (évite flash GTFS-RT à la sélection ligne).
        let snap = await CitywaySDHPositionCache.shared.snapshot(networkId: networkId, routeId: nil)
        if !snap.isEmpty, citywayLiveVehicles.isEmpty {
            let filtered = snap.filter { v in
                guard let rid = v.routeId, !rid.isEmpty else { return false }
                return selected.contains(rid)
            }
            if !filtered.isEmpty {
                await ensureVehicleTypesLoaded(for: filtered)
                await MainActor.run {
                    vehicles = filtered
                    rebuildMapContent()
                    vehiclesRevision += 1
                }
            }
        }

        stopCitywayVehicleTracking(clearLive: false)
        citywayLineIdToRouteId = lineToRoute
        citywayBaseURL = baseURL ?? CitywayService.defaultBaseUrl
        citywayJoinedKey = joinKey

        let queries = lineToRoute.keys.sorted().flatMap { lineId in
            ["#lineId:\(lineId):1", "#lineId:\(lineId):2"]
        }
        let resolvedBase = citywayBaseURL ?? CitywayService.defaultBaseUrl

        citywayVehicleTask = Task { [weak self] in
            guard let self else { return }
            // Warmup en parallèle — ne bloque plus le Join / burst flotte.
            Task {
                for (lineId, _) in lineToRoute {
                    await CitywaySDHTripIdResolver.shared.warmup(lineId: lineId, baseURL: resolvedBase)
                }
            }
            let service = CitywaySDHVehicleService(baseURL: resolvedBase)
            await MainActor.run { self.citywayVehicleService = service }
            let stream = service.subscribe(queries: queries)
            for await event in stream {
                guard !Task.isCancelled else { break }
                await self.handleCitywayVehicleEvent(event)
            }
        }
    }

    private func stopCitywayVehicleTracking(clearLive: Bool = true) {
        citywayVehicleTask?.cancel()
        citywayVehicleTask = nil
        let service = citywayVehicleService
        citywayVehicleService = nil
        if clearLive {
            citywayLiveVehicles = [:]
            citywayJourneyByVehicleId = [:]
            citywayStopTimesByVehicleId = [:]
            citywayDestinationByVehicleId = [:]
            citywayExplicitDestinationByVehicleId = [:]
            citywayResolvedTripByVehicleId = [:]
            citywayLineIdToRouteId = [:]
            citywayBaseURL = nil
            citywayJoinedKey = ""
        }
        if let service {
            Task { await service.disconnect() }
        }
    }

    /// Rattache un push SDH à la bonne `route_id` GTFS.
    /// Priorité : LineNumber → LineId channel/JSON → seule ligne sélectionnée.
    /// (LineNumber d’abord : évite C1 qui partageait un mauvais LineId avec la B.)
    private func resolveCitywayRouteId(for event: CitywaySDHVehicleEvent) -> String? {
        let payload = event.payload
        if let number = payload.lineNumber?.trimmingCharacters(in: .whitespacesAndNewlines),
           !number.isEmpty {
            let match = routes.first(where: { route in
                guard selectedRouteIds.contains(route.routeId) else { return false }
                let short = (route.routeShortName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return short.caseInsensitiveCompare(number) == .orderedSame
            })
            if let match { return match.routeId }
            // Numéro connu mais hors sélection → ne pas tomber sur une autre ligne.
            if routes.contains(where: {
                ($0.routeShortName ?? "").caseInsensitiveCompare(number) == .orderedSame
            }) {
                return nil
            }
        }
        if let lineId = event.effectiveLineId, let mapped = citywayLineIdToRouteId[lineId] {
            return mapped
        }
        if selectedRouteIds.count == 1 { return selectedRouteIds.first }
        return nil
    }

    @MainActor
    private func handleCitywayVehicleEvent(_ event: CitywaySDHVehicleEvent) async {
        switch event {
        case .upsert(let payload, _):
            guard let routeId = resolveCitywayRouteId(for: event),
                  var vehicle = payload.toActiveVehiclePosition(
                    networkId: networkId,
                    routeId: routeId
                  ) else { return }
            VehicleLastMovedStore.noteHeard(for: vehicle)

            if let vj = payload.vJourneyId {
                let previousVj = citywayJourneyByVehicleId[vehicle.id]
                if let previousVj, previousVj != vj {
                    citywayExplicitDestinationByVehicleId.removeValue(forKey: vehicle.id)
                    citywayDestinationByVehicleId.removeValue(forKey: vehicle.id)
                }
                citywayJourneyByVehicleId[vehicle.id] = vj
                let list = payload.stopTimeList ?? []
                // Ne pas écraser une StopTimeList connue par un push GPS vide.
                storeCitywayStopTimes(list, for: vehicle, previousJourneyId: previousVj, newJourneyId: vj)
                if let explicit = payload.destination?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !explicit.isEmpty {
                    citywayExplicitDestinationByVehicleId[vehicle.id] = explicit
                    citywayDestinationByVehicleId[vehicle.id] = explicit
                } else {
                    let dest = list.last?.stopPointName?.trimmingCharacters(in: .whitespacesAndNewlines)
                        ?? citywayStopTimes(for: vehicle)?.last?.stopPointName?
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                    if let dest, !dest.isEmpty {
                        citywayDestinationByVehicleId[vehicle.id] = dest
                    }
                }
                // GPS immédiat — resolve GTFS en fond (évite flotte « petit à petit »).
                let matchList = list.isEmpty ? (citywayStopTimes(for: vehicle) ?? []) : list
                let stopCoords = CitywaySDHVehicleMatching.stopCoordinatesByNormalizedName(
                    names: allStops.map { ($0.stopName, $0.stopLat, $0.stopLon) }
                )
                if CitywaySDHVehicleMatching.isImplausibleOppositeTerminusTrip(
                    stopTimeList: matchList,
                    vehicleCoordinate: vehicle.coordinate,
                    stopCoordinatesByNormalizedName: stopCoords
                ) {
                    citywayResolvedTripByVehicleId.removeValue(forKey: vehicle.id)
                } else if let known = citywayResolvedTripByVehicleId[vehicle.id] {
                    vehicle = CitywaySDHVehicleMatching.withTripId(
                        vehicle, known, directionId: vehicle.directionId
                    )
                }
                citywayLiveVehicles[vehicle.id] = vehicle
                let vehicleKey = vehicle.id
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    guard let live = self.citywayLiveVehicles[vehicleKey] else { return }
                    var gtfs = await self.resolveGtfsTripId(
                        for: live,
                        tripId: String(vj),
                        looksLikeVJourney: true,
                        vJourneyId: vj,
                        routeId: routeId,
                        bypassCache: false
                    )
                    if gtfs == String(vj) { gtfs = nil }
                    guard let gtfs else { return }
                    guard self.citywayLiveVehicles[vehicleKey] != nil else { return }
                    self.citywayResolvedTripByVehicleId[vehicleKey] = gtfs
                    if let current = self.citywayLiveVehicles[vehicleKey] {
                        self.citywayLiveVehicles[vehicleKey] = CitywaySDHVehicleMatching.withTripId(
                            current, gtfs, directionId: current.directionId
                        )
                        self.publishCitywayVehicles()
                    }
                }
            } else {
                if let explicit = payload.destination?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !explicit.isEmpty {
                    citywayExplicitDestinationByVehicleId[vehicle.id] = explicit
                    citywayDestinationByVehicleId[vehicle.id] = explicit
                } else if let dest = payload.stopTimeList?.last?.stopPointName?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                   !dest.isEmpty {
                    citywayDestinationByVehicleId[vehicle.id] = dest
                }
                // Push sans VJourney : si StopTimeList présente, la stocker quand même.
                if let list = payload.stopTimeList, !list.isEmpty {
                    storeCitywayStopTimes(list, for: vehicle, previousJourneyId: nil, newJourneyId: nil)
                }
                citywayLiveVehicles[vehicle.id] = vehicle
            }
            reassignExclusiveCitywayTripIds()

        case .obsolete(let payload, _):
            if let routeId = resolveCitywayRouteId(for: event),
               let vehicle = payload.toActiveVehiclePosition(networkId: networkId, routeId: routeId) {
                citywayLiveVehicles.removeValue(forKey: vehicle.id)
                citywayJourneyByVehicleId.removeValue(forKey: vehicle.id)
                citywayStopTimesByVehicleId.removeValue(forKey: vehicle.id)
                citywayDestinationByVehicleId.removeValue(forKey: vehicle.id)
                citywayExplicitDestinationByVehicleId.removeValue(forKey: vehicle.id)
                citywayResolvedTripByVehicleId.removeValue(forKey: vehicle.id)
            } else if let ref = payload.vehicleRef, !ref.isEmpty {
                citywayLiveVehicles.removeValue(forKey: ref)
                citywayJourneyByVehicleId.removeValue(forKey: ref)
                citywayStopTimesByVehicleId.removeValue(forKey: ref)
                citywayDestinationByVehicleId.removeValue(forKey: ref)
                citywayExplicitDestinationByVehicleId.removeValue(forKey: ref)
                citywayResolvedTripByVehicleId.removeValue(forKey: ref)
            } else if let vj = payload.vJourneyId,
                      let key = citywayJourneyByVehicleId.first(where: { $0.value == vj })?.key {
                citywayLiveVehicles.removeValue(forKey: key)
                citywayJourneyByVehicleId.removeValue(forKey: key)
                citywayStopTimesByVehicleId.removeValue(forKey: key)
                citywayDestinationByVehicleId.removeValue(forKey: key)
                citywayExplicitDestinationByVehicleId.removeValue(forKey: key)
                citywayResolvedTripByVehicleId.removeValue(forKey: key)
            }
        }

        pruneStaleCitywayVehicles()
        publishCitywayVehicles()
    }

    /// Bus que Server R ne pousse plus (sans `obsolete`) ou trop vieux — aligné
    /// carte ligne / Oise Mobilité.
    @MainActor
    private func pruneStaleCitywayVehicles() {
        guard !citywayLiveVehicles.isEmpty else { return }
        var removedKeys: [String] = []
        for (id, vehicle) in citywayLiveVehicles
        where VehicleLastMovedStore.shouldDropFromMap(vehicle) {
            citywayLiveVehicles.removeValue(forKey: id)
            citywayJourneyByVehicleId.removeValue(forKey: id)
            citywayStopTimesByVehicleId.removeValue(forKey: id)
            citywayDestinationByVehicleId.removeValue(forKey: id)
            citywayExplicitDestinationByVehicleId.removeValue(forKey: id)
            citywayResolvedTripByVehicleId.removeValue(forKey: id)
            removedKeys.append(contentsOf: [id, vehicle.globalMapKey])
        }
        guard !removedKeys.isEmpty else { return }
        VehicleLastMovedStore.forget(keys: removedKeys)
        Task {
            await CitywaySDHPositionCache.shared.remove(
                vehicleKeys: removedKeys,
                networkId: networkId,
                routeId: nil
            )
        }
    }

    /// 1 trip_id = 1 bus (2 véhicules collés au terminus).
    @MainActor
    private func reassignExclusiveCitywayTripIds() {
        guard !citywayLiveVehicles.isEmpty else { return }
        let stopCoords = CitywaySDHVehicleMatching.stopCoordinatesByNormalizedName(
            names: allStops.map { ($0.stopName, $0.stopLat, $0.stopLon) }
        )
        // Lâcher d'abord les sticky terminus opposé (avant dédupe).
        for (vid, vehicle) in citywayLiveVehicles {
            let list = citywayStopTimes(for: vehicle) ?? []
            guard CitywaySDHVehicleMatching.isImplausibleOppositeTerminusTrip(
                stopTimeList: list,
                vehicleCoordinate: vehicle.coordinate,
                stopCoordinatesByNormalizedName: stopCoords
            ) else { continue }
            citywayResolvedTripByVehicleId.removeValue(forKey: vehicle.id)
            citywayResolvedTripByVehicleId.removeValue(forKey: vid)
        }
        guard citywayLiveVehicles.count >= 2 else { return }
        // Dédupe des résolutions déjà posées : si 2 bus ont le même trip_id,
        // on garde celui dont le StopTimeList est le plus riche.
        var tripOwners: [String: (vehicleId: String, score: Int)] = [:]
        for (vid, vehicle) in citywayLiveVehicles {
            guard let tid = citywayResolvedTripByVehicleId[vehicle.id] ?? citywayResolvedTripByVehicleId[vid]
            else { continue }
            let list = citywayStopTimes(for: vehicle) ?? []
            let score = list.count * 10 + (list.first?.aimedDate != nil ? 50 : 0)
            if let existing = tripOwners.first(where: { SupabaseService.tripIdsMatch($0.key, tid) }) {
                if score > existing.value.score {
                    citywayResolvedTripByVehicleId.removeValue(forKey: existing.value.vehicleId)
                    tripOwners.removeValue(forKey: existing.key)
                    tripOwners[tid] = (vehicle.id, score)
                    citywayResolvedTripByVehicleId[vehicle.id] = tid
                } else {
                    citywayResolvedTripByVehicleId.removeValue(forKey: vehicle.id)
                    citywayResolvedTripByVehicleId.removeValue(forKey: vid)
                }
            } else {
                tripOwners[tid] = (vehicle.id, score)
            }
        }
    }

    /// IDs dont l’icône dépend encore de `vehicle_details` (y compris lignes 715 / « navette »).
    private func vehicleIdsNeedingTypeFetch(in list: [ActiveVehiclePosition]) -> [String] {
        var seen = Set<String>()
        var missing: [String] = []
        for vehicle in list {
            guard let id = vehicle.vehicleId?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty, !id.hasPrefix("approx_") else { continue }
            if vehicleTypesMap.keys.contains(id) { continue }
            if seen.insert(id).inserted { missing.append(id) }
        }
        return missing
    }

    /// Charge les types manquants et marque les absents (`""` = pas en BDD → repli routeType).
    private func ensureVehicleTypesLoaded(for list: [ActiveVehiclePosition]) async {
        let missing = await MainActor.run { vehicleIdsNeedingTypeFetch(in: list) }
        guard !missing.isEmpty else { return }
        let types = await SupabaseService.shared.fetchVehicleTypes(
            networkId: networkId, vehicleIds: missing
        )
        await MainActor.run {
            vehicleTypesMap.merge(types) { _, new in new }
            for id in missing where vehicleTypesMap[id] == nil {
                // Vide = pas de fiche véhicule : garder l’icône ligne (715 → navette).
                vehicleTypesMap[id] = ""
            }
        }
    }

    @MainActor
    private func applyLiveVehicles(_ live: [ActiveVehiclePosition]) {
        vehicles = live
        rebuildMapContent()
        vehiclesRevision += 1
        VehicleLastMovedStore.observe(vehicles: live)
        Task {
            await CitywaySDHPositionCache.shared.store(live, networkId: networkId, routeId: nil)
        }
    }

    /// Publie la flotte SDH. Si le type icône n’est pas encore connu, on fetch
    /// `vehicle_details` *avant* le 1er paint (évite flash navette ↔ bus).
    @MainActor
    private func publishCitywayVehicles() {
        guard !selectedRouteIds.isEmpty else { return }
        pruneStaleCitywayVehicles()
        let live = Array(citywayLiveVehicles.values)
        let missing = vehicleIdsNeedingTypeFetch(in: live)

        if missing.isEmpty {
            applyLiveVehicles(live)
            return
        }

        // Garder les véhicules déjà typés à jour (GPS) pendant le fetch des nouveaux.
        let ready = live.filter { vehicle in
            guard let id = vehicle.vehicleId?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty, !id.hasPrefix("approx_") else { return true }
            return vehicleTypesMap.keys.contains(id)
        }
        if !ready.isEmpty {
            applyLiveVehicles(ready)
        }

        vehicleTypesFetchTask?.cancel()
        vehicleTypesFetchTask = Task { [missing] in
            let types = await SupabaseService.shared.fetchVehicleTypes(
                networkId: networkId, vehicleIds: missing
            )
            guard !Task.isCancelled else { return }
            await MainActor.run {
                vehicleTypesMap.merge(types) { _, new in new }
                for id in missing where vehicleTypesMap[id] == nil {
                    vehicleTypesMap[id] = ""
                }
                guard !selectedRouteIds.isEmpty else { return }
                applyLiveVehicles(Array(citywayLiveVehicles.values))
            }
        }
    }

    private func refreshVehicles() async {
        guard !selectedRouteIds.isEmpty else {
            stopCitywayVehicleTracking()
            if !vehicles.isEmpty {
                vehicles = []
                rebuildMapContent()
                vehiclesRevision += 1
            }
            return
        }

        // SDH déjà en mémoire → ne pas écraser avec un poll lent/vide.
        if !citywayLiveVehicles.isEmpty {
            let live = await MainActor.run { Array(citywayLiveVehicles.values) }
            await ensureVehicleTypesLoaded(for: live)
            await MainActor.run { publishCitywayVehicles() }
            return
        }

        let cachePreferred = await CitywaySDHPositionCache.shared.isPreferred(
            networkId: networkId, routeId: nil
        )
        // Uniquement si des lignes Cityway sont réellement jointes (pas Amétis / Ilévia).
        let preferred = !citywayJoinedKey.isEmpty && cachePreferred
        if preferred {
            let snap = await CitywaySDHPositionCache.shared.snapshot(networkId: networkId, routeId: nil)
            if !snap.isEmpty {
                await ensureVehicleTypesLoaded(for: snap)
                await MainActor.run {
                    vehicles = snap
                    rebuildMapContent()
                    vehiclesRevision += 1
                }
                return
            }
            let waiting = await CitywaySDHPositionCache.shared.shouldWaitForSDH(
                networkId: networkId, routeId: nil
            )
            if waiting || citywayVehicleTask != nil {
                return
            }
        }

        var fetched = await VehicleRealtimeService.fetchVehiclePositions(networkId: networkId)
        if fetched.isEmpty {
            fetched = (try? await SupabaseService.shared.fetchActiveVehicles(networkId: networkId, minutesAgo: 5)) ?? []
        }

        // Une rafale SDH a pu arriver pendant le fetch.
        if !citywayLiveVehicles.isEmpty {
            let live = await MainActor.run { Array(citywayLiveVehicles.values) }
            await ensureVehicleTypesLoaded(for: live)
            await MainActor.run { publishCitywayVehicles() }
            return
        }

        await ensureVehicleTypesLoaded(for: fetched)
        await MainActor.run {
            vehicles = fetched
            rebuildMapContent()
            vehiclesRevision += 1
        }
    }

    private func cachedStopsNearRoutes() -> [NetworkMapStop] {
        let key = selectedRouteIds.sorted().joined(separator: ",")
        if key == nearStopsCacheKey { return nearStopsCache }
        nearStopsCacheKey = key
        nearStopsCache = computeStopsNearRoutes()
        return nearStopsCache
    }

    /// Arrêts proches d'un tracé sélectionné (fallback sans mapping RPC).
    private func computeStopsNearRoutes(maxDistanceMeters: CLLocationDistance = 120) -> [NetworkMapStop] {
        let shapes = routeShapeDisplays.filter { selectedRouteIds.contains($0.routeId) }
        guard !shapes.isEmpty else { return [] }

        return allStops.filter { stop in
            let lat = stop.stopLat
            let lon = stop.stopLon
            let cosLat = cos(lat * .pi / 180)
            for shape in shapes {
                for polyline in shape.polylines {
                    for (index, coord) in polyline.enumerated() {
                        if index % 8 != 0, index != polyline.count - 1 { continue }
                        let dLat = (coord.latitude - lat) * 111_000
                        let dLon = (coord.longitude - lon) * 111_000 * cosLat
                        if hypot(dLat, dLon) <= maxDistanceMeters { return true }
                    }
                }
            }
            return false
        }
    }
}

// MARK: - Map (multi-route)

private struct NetworkMultiRouteMapView: UIViewRepresentable {
    let networkId: String
    let routeShapes: [NetworkRouteShapeDisplay]
    let stops: [NetworkMapStop]
    let bootstrapCoordinates: [CLLocationCoordinate2D]
    let showStops: Bool
    let useStopClustering: Bool
    let selectedRoutesKey: String
    let mapStopsKey: String
    let selectedStopId: String?
    let selectedVehicleId: String?
    let vehicles: [ActiveVehiclePosition]
    let vehicleColors: [String: Color]
    let vehicleTypesMap: [String: String]
    let vehicleRouteTypes: [String: Int]
    let vehicleIconTypes: [String: String]
    let vehicleIconTypesRevision: Int
    let stopsRevision: Int
    let fitTrigger: UUID
    let centerOnCoordinate: CLLocationCoordinate2D?
    let centerRegionSpanMeters: CLLocationDistance
    let mapFocusGeneration: Int
    var zoomToken: Int = 0
    var zoomIn: Bool = true
    let vehiclesRevision: Int
    let onSelectStop: (BusStop) -> Void
    let onSelectVehicle: (ActiveVehiclePosition) -> Void

    private static let userLocationSpanMeters: CLLocationDistance = 1100
    private static let vehicleFocusSpanMeters: CLLocationDistance = 420
    private static let vehiclePositionAnimationDuration: TimeInterval = 0.4

    static func vehicleSyncKey(
        for vehicles: [ActiveVehiclePosition],
        iconTypes: [String: String]
    ) -> String {
        vehicles.map { vehicle in
            let lat = vehicle.coordinate?.latitude ?? 0
            let lon = vehicle.coordinate?.longitude ?? 0
            let icon = iconTypes[vehicle.globalMapKey] ?? ""
            return "\(vehicle.globalMapKey)|\(lat)|\(lon)|\(vehicle.bearing ?? -1)|\(vehicle.timestamp ?? "")|\(icon)"
        }.sorted().joined(separator: ";")
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            networkId: networkId,
            onSelectStop: onSelectStop,
            onSelectVehicle: onSelectVehicle
        )
    }

    func makeUIView(context: Context) -> MKMapView {
        context.coordinator.isMapLive = true
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsUserLocation = true
        map.showsCompass = false
        map.pointOfInterestFilter = .excludingAll
        map.mapType = .mutedStandard
        map.register(MKMarkerAnnotationView.self, forAnnotationViewWithReuseIdentifier: Coordinator.clusterReuseID)
        map.register(MKMarkerAnnotationView.self, forAnnotationViewWithReuseIdentifier: Coordinator.scatterReuseID)
        map.register(NetworkStopDotAnnotationView.self, forAnnotationViewWithReuseIdentifier: NetworkStopDotAnnotationView.reuseID)
        if !bootstrapCoordinates.isEmpty {
            DispatchQueue.main.async {
                MapCameraFit.apply(to: map, coordinates: bootstrapCoordinates)
            }
        }
        return map
    }

    static func dismantleUIView(_ uiView: MKMapView, coordinator: Coordinator) {
        coordinator.cancelPendingWork()
        uiView.delegate = nil
        // Ne pas retirer overlays/annotations ici : MKMapView peut encore
        // avoir des command buffers Metal en vol → crash CAMetalLayer.
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.update(
            map: map,
            routeShapes: routeShapes,
            stops: stops,
            showStops: showStops,
            useStopClustering: useStopClustering,
            selectedRoutesKey: selectedRoutesKey,
            mapStopsKey: mapStopsKey,
            selectedStopId: selectedStopId,
            selectedVehicleId: selectedVehicleId,
            vehicles: vehicles,
            vehicleColors: vehicleColors,
            vehicleTypesMap: vehicleTypesMap,
            vehicleRouteTypes: vehicleRouteTypes,
            vehicleIconTypes: vehicleIconTypes,
            vehicleIconTypesRevision: vehicleIconTypesRevision,
            stopsRevision: stopsRevision,
            fitTrigger: fitTrigger,
            centerOnCoordinate: centerOnCoordinate,
            centerRegionSpanMeters: centerRegionSpanMeters,
            mapFocusGeneration: mapFocusGeneration,
            zoomToken: zoomToken,
            zoomIn: zoomIn,
            vehiclesRevision: vehiclesRevision
        )
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        static let clusterReuseID = "NetworkStopCluster"
        static let scatterReuseID = "NetworkStopScatter"
        private static let maxScatterCount = 12

        private let networkId: String
        private let onSelectStop: (BusStop) -> Void
        private let onSelectVehicle: (ActiveVehiclePosition) -> Void
        private var lastOverlayKey = ""
        private var lastStopSignature = ""
        private var lastSelectedStopId: String?
        private var lastSelectedVehicleId: String?
        private var lastVehicleKey = ""
        private var lastVehiclesRevision = -1
        private var lastVehicleIconTypesRevision = -1
        private var lastVehicleIconTypes: [String: String] = [:]
        private var lastFitTrigger: UUID?
        private var lastMapFocusGeneration = 0
        private var lastZoomToken = 0
        private var lastCenterCoordinate: CLLocationCoordinate2D?
        private var cachedAnnotations: [NetworkGroupedStopAnnotation] = []
        private var scatterAnnotations: [NetworkScatterStopAnnotation] = []
        private var scatterCircle: MKCircle?
        private var clusterStops = false
        private var lastClusterStops = false
        private var lastSelectedRoutesKey = ""
        private var previousPositions: [String: CLLocationCoordinate2D] = [:]
        private var previousBearings: [String: Double] = [:]
        private var currentMapHeading: Double = 0
        private var pendingHeadingRefresh = false
        private var isApplyingProgrammaticRegion = false
        private var isMapRegionChanging = false
        private var headingRefreshWorkItem: DispatchWorkItem?
        private var regionIdleWorkItem: DispatchWorkItem?
        private var stopSelectionWorkItem: DispatchWorkItem?
        private var updateGeneration = 0
        var isMapLive = true
        private var mapUpdateWorkItem: DispatchWorkItem?
        private var fitWorkItem: DispatchWorkItem?
        private var stopWorkItem: DispatchWorkItem?
        private var boundsRetryWorkItem: DispatchWorkItem?
        private var pendingUpdate: ((MKMapView) -> Void)?
        /// iOS 18 : MapKit reste « chaud » après regionDidChange — attendre l’idle avant view(for:).
        private static let regionIdleDelay: TimeInterval = 0.16

        init(
            networkId: String,
            onSelectStop: @escaping (BusStop) -> Void,
            onSelectVehicle: @escaping (ActiveVehiclePosition) -> Void
        ) {
            self.networkId = networkId
            self.onSelectStop = onSelectStop
            self.onSelectVehicle = onSelectVehicle
        }

        func cancelPendingWork() {
            isMapLive = false
            mapUpdateWorkItem?.cancel()
            fitWorkItem?.cancel()
            stopWorkItem?.cancel()
            headingRefreshWorkItem?.cancel()
            regionIdleWorkItem?.cancel()
            stopSelectionWorkItem?.cancel()
            boundsRetryWorkItem?.cancel()
            mapUpdateWorkItem = nil
            fitWorkItem = nil
            stopWorkItem = nil
            headingRefreshWorkItem = nil
            regionIdleWorkItem = nil
            stopSelectionWorkItem = nil
            boundsRetryWorkItem = nil
            pendingUpdate = nil
            pendingHeadingRefresh = false
            updateGeneration += 1
        }

        private var canTouchAnnotationViews: Bool {
            isMapLive && !isMapRegionChanging && !isApplyingProgrammaticRegion
        }

        private func performProgrammaticRegionChange(on map: MKMapView, _ block: () -> Void) {
            isApplyingProgrammaticRegion = true
            isMapRegionChanging = true
            regionIdleWorkItem?.cancel()
            block()
            // Idle même si MapKit n’émet pas regionDidChange (région inchangée).
            scheduleRegionIdle(on: map)
        }

        /// MapKit iOS 18 : ne jamais appeler `view(for:)` pendant / juste après un changement de région.
        private func scheduleDeferredHeadingRefresh(on mapView: MKMapView) {
            guard isMapLive else { return }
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

        private func scheduleRegionIdle(on mapView: MKMapView) {
            regionIdleWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self, weak mapView] in
                guard let self, let mapView, self.isMapLive else { return }
                // Gesture / animation encore en cours : reporter.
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
                    self.scheduleDeferredHeadingRefresh(on: mapView)
                }
            }
            regionIdleWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.regionIdleDelay, execute: work)
        }

        private func applyDeferredHeadingUpdates(on mapView: MKMapView) {
            guard canTouchAnnotationViews else {
                pendingHeadingRefresh = true
                return
            }
            let heading = currentMapHeading
            for annotation in mapView.annotations {
                guard let vehicleAnn = annotation as? ActiveVehicleAnnotation,
                      let view = mapView.view(for: vehicleAnn) as? VehicleAnnotationView else { continue }
                let uiColor = UIColor(vehicleAnn.routeColor)
                let textColor = UIColor(vehicleAnn.routeColor.readableTextColor)
                view.configure(
                    color: uiColor,
                    textColor: textColor,
                    vehicleType: vehicleAnn.resolvedVehicleType,
                    bearing: vehicleAnn.resolvedBearing,
                    mapHeading: heading,
                    prominent: vehicleAnn.vehicle.globalMapKey == lastSelectedVehicleId
                )
                view.displayPriority = .required
                view.zPriority = .max
                mapView.bringSubviewToFront(view)
            }
        }

        func update(
            map: MKMapView,
            routeShapes: [NetworkRouteShapeDisplay],
            stops: [NetworkMapStop],
            showStops: Bool,
            useStopClustering: Bool,
            selectedRoutesKey: String,
            mapStopsKey: String,
            selectedStopId: String?,
            selectedVehicleId: String?,
            vehicles: [ActiveVehiclePosition],
            vehicleColors: [String: Color],
            vehicleTypesMap: [String: String],
            vehicleRouteTypes: [String: Int],
            vehicleIconTypes: [String: String],
            vehicleIconTypesRevision: Int,
            stopsRevision: Int,
            fitTrigger: UUID,
            centerOnCoordinate: CLLocationCoordinate2D?,
            centerRegionSpanMeters: CLLocationDistance,
            mapFocusGeneration: Int,
            zoomToken: Int,
            zoomIn: Bool,
            vehiclesRevision: Int
        ) {
            guard isMapLive else { return }

            // Carte pas encore layoutée : rejouer l’update dès que possible
            // (sinon les arrêts ne s’affichent qu’après un toggle du pin).
            guard map.bounds.width > 1, map.bounds.height > 1 else {
                pendingUpdate = { [weak self] map in
                    self?.update(
                        map: map,
                        routeShapes: routeShapes,
                        stops: stops,
                        showStops: showStops,
                        useStopClustering: useStopClustering,
                        selectedRoutesKey: selectedRoutesKey,
                        mapStopsKey: mapStopsKey,
                        selectedStopId: selectedStopId,
                        selectedVehicleId: selectedVehicleId,
                        vehicles: vehicles,
                        vehicleColors: vehicleColors,
                        vehicleTypesMap: vehicleTypesMap,
                        vehicleRouteTypes: vehicleRouteTypes,
                        vehicleIconTypes: vehicleIconTypes,
                        vehicleIconTypesRevision: vehicleIconTypesRevision,
                        stopsRevision: stopsRevision,
                        fitTrigger: fitTrigger,
                        centerOnCoordinate: centerOnCoordinate,
                        centerRegionSpanMeters: centerRegionSpanMeters,
                        mapFocusGeneration: mapFocusGeneration,
                        zoomToken: zoomToken,
                        zoomIn: zoomIn,
                        vehiclesRevision: vehiclesRevision
                    )
                }
                scheduleBoundsRetry(on: map)
                return
            }
            pendingUpdate = nil
            boundsRetryWorkItem?.cancel()
            boundsRetryWorkItem = nil

            lastVehicleIconTypes = vehicleIconTypes
            if zoomToken != lastZoomToken {
                lastZoomToken = zoomToken
                zoom(map, zoomIn: zoomIn)
            }

            let overlayKey = routeShapes.map { "\($0.routeId)-\($0.polylines.count)" }.sorted().joined(separator: "|")
            let stopSignature = showStops
                ? "show-\(stopsRevision)-\(selectedRoutesKey)-\(useStopClustering)-\(mapStopsKey)"
                : "hide-\(stopsRevision)-\(selectedRoutesKey)"
            let vehicleKey = NetworkMultiRouteMapView.vehicleSyncKey(for: vehicles, iconTypes: vehicleIconTypes)
            let shouldFit = fitTrigger != lastFitTrigger

            let overlayChanged = overlayKey != lastOverlayKey
            let stopsChanged = stopSignature != lastStopSignature
            // Filet de sécu : données présentes mais aucun pin encore sur la carte.
            let needsInitialStops = showStops && !stops.isEmpty
                && map.annotations.contains(where: { $0 is NetworkGroupedStopAnnotation }) == false
            let selectionChanged = selectedStopId != lastSelectedStopId
            let vehicleSelectionChanged = selectedVehicleId != lastSelectedVehicleId
            let vehiclesChanged = vehicleKey != lastVehicleKey
                || vehiclesRevision != lastVehiclesRevision
                || vehicleIconTypesRevision != lastVehicleIconTypesRevision
            let clusterModeChanged = useStopClustering != lastClusterStops
            let routesSelectionChanged = selectedRoutesKey != lastSelectedRoutesKey

            applyMapCenter(
                on: map,
                coordinate: centerOnCoordinate,
                spanMeters: centerRegionSpanMeters,
                mapFocusGeneration: mapFocusGeneration
            )

            if vehicleSelectionChanged,
               !overlayChanged, !stopsChanged, !needsInitialStops, !selectionChanged, !vehiclesChanged, !shouldFit,
               !clusterModeChanged, !routesSelectionChanged {
                lastSelectedVehicleId = selectedVehicleId
                updateVehicleSelection(on: map, selectedVehicleId: selectedVehicleId)
                return
            }

            // Positions temps réel : sync direct sans repasser par le pipeline arrêts/overlays.
            if vehiclesChanged || vehicleSelectionChanged,
               !overlayChanged, !stopsChanged, !needsInitialStops, !selectionChanged, !shouldFit,
               !clusterModeChanged, !routesSelectionChanged {
                syncVehicles(
                    on: map,
                    vehicles: vehicles,
                    vehicleColors: vehicleColors,
                    vehicleTypesMap: vehicleTypesMap,
                    vehicleRouteTypes: vehicleRouteTypes,
                    vehicleIconTypes: vehicleIconTypes,
                    routeShapes: routeShapes,
                    selectedVehicleId: selectedVehicleId
                )
                lastVehicleKey = vehicleKey
                lastVehiclesRevision = vehiclesRevision
                lastVehicleIconTypesRevision = vehicleIconTypesRevision
                lastSelectedVehicleId = selectedVehicleId
                return
            }

            guard overlayChanged || stopsChanged || needsInitialStops || selectionChanged || vehiclesChanged || vehicleSelectionChanged || shouldFit || routesSelectionChanged else { return }

            clusterStops = useStopClustering
            lastClusterStops = useStopClustering
            lastSelectedRoutesKey = selectedRoutesKey
            updateGeneration += 1
            let generation = updateGeneration

            // Sélection arrêt seule : pas besoin de recharger toute la carte.
            if selectionChanged,
               !overlayChanged, !stopsChanged, !needsInitialStops, !vehiclesChanged, !shouldFit,
               !clusterModeChanged, !routesSelectionChanged {
                lastSelectedStopId = selectedStopId
                updateStopSelection(on: map, selectedStopId: selectedStopId)
                return
            }

            // Tracés : appliqués tout de suite (léger). Les last* ne sont mis à jour
            // qu'après application pour ne pas annuler le work différé suivant.
            if overlayChanged || routesSelectionChanged {
                stopWorkItem?.cancel()
                let applied = applyOverlays(on: map, routeShapes: routeShapes)
                if applied {
                    lastOverlayKey = overlayKey
                    lastSelectedRoutesKey = selectedRoutesKey
                } else {
                    retryOverlays(
                        on: map,
                        routeShapes: routeShapes,
                        overlayKey: overlayKey,
                        selectedRoutesKey: selectedRoutesKey
                    )
                }
            }

            if shouldFit { lastFitTrigger = fitTrigger }

            scheduleMapUpdate(
                map: map,
                generation: generation,
                routeShapes: routeShapes,
                stops: showStops ? stops : [],
                useStopClustering: useStopClustering,
                selectedStopId: selectedStopId,
                selectedVehicleId: selectedVehicleId,
                vehicles: vehicles,
                vehicleColors: vehicleColors,
                vehicleTypesMap: vehicleTypesMap,
                vehicleRouteTypes: vehicleRouteTypes,
                vehicleIconTypes: vehicleIconTypes,
                vehicleIconTypesRevision: vehicleIconTypesRevision,
                applyStops: stopsChanged || needsInitialStops || clusterModeChanged || routesSelectionChanged,
                applyVehicles: vehiclesChanged || vehicleSelectionChanged || routesSelectionChanged,
                applyFit: shouldFit,
                stopSignature: stopSignature,
                selectedStopIdForStops: selectedStopId,
                vehiclesRevision: vehiclesRevision
            )
            lastSelectedVehicleId = selectedVehicleId
        }

        private func scheduleBoundsRetry(on map: MKMapView) {
            boundsRetryWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self, weak map] in
                guard let self, let map, self.isMapLive else { return }
                if map.bounds.width > 1, map.bounds.height > 1 {
                    self.pendingUpdate?(map)
                    self.pendingUpdate = nil
                } else {
                    self.scheduleBoundsRetry(on: map)
                }
            }
            boundsRetryWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
        }

        private struct MapUpdatePayload {
            let generation: Int
            let routeShapes: [NetworkRouteShapeDisplay]
            let stops: [NetworkMapStop]
            let useStopClustering: Bool
            let selectedStopId: String?
            let selectedVehicleId: String?
            let vehicles: [ActiveVehiclePosition]
            let vehicleColors: [String: Color]
            let vehicleTypesMap: [String: String]
            let vehicleRouteTypes: [String: Int]
            let vehicleIconTypes: [String: String]
            let vehicleIconTypesRevision: Int
            let applyStops: Bool
            let applyVehicles: Bool
            let applyFit: Bool
            let stopSignature: String
            let vehiclesRevision: Int
        }

        private func scheduleMapUpdate(
            map: MKMapView,
            generation: Int,
            routeShapes: [NetworkRouteShapeDisplay],
            stops: [NetworkMapStop],
            useStopClustering: Bool,
            selectedStopId: String?,
            selectedVehicleId: String?,
            vehicles: [ActiveVehiclePosition],
            vehicleColors: [String: Color],
            vehicleTypesMap: [String: String],
            vehicleRouteTypes: [String: Int],
            vehicleIconTypes: [String: String],
            vehicleIconTypesRevision: Int,
            applyStops: Bool,
            applyVehicles: Bool,
            applyFit: Bool,
            stopSignature: String,
            selectedStopIdForStops: String?,
            vehiclesRevision: Int
        ) {
            mapUpdateWorkItem?.cancel()
            let payload = MapUpdatePayload(
                generation: generation,
                routeShapes: routeShapes,
                stops: stops,
                useStopClustering: useStopClustering,
                selectedStopId: selectedStopIdForStops,
                selectedVehicleId: selectedVehicleId,
                vehicles: vehicles,
                vehicleColors: vehicleColors,
                vehicleTypesMap: vehicleTypesMap,
                vehicleRouteTypes: vehicleRouteTypes,
                vehicleIconTypes: vehicleIconTypes,
                vehicleIconTypesRevision: vehicleIconTypesRevision,
                applyStops: applyStops,
                applyVehicles: applyVehicles,
                applyFit: applyFit,
                stopSignature: stopSignature,
                vehiclesRevision: vehiclesRevision
            )
            let work = DispatchWorkItem { [weak self, weak map] in
                guard let self, let map else { return }
                self.runMapUpdate(map: map, payload: payload)
            }
            mapUpdateWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
        }

        private func runMapUpdate(map: MKMapView, payload: MapUpdatePayload) {
            guard isMapLive, payload.generation == updateGeneration else { return }

            if payload.applyStops {
                applyStops(
                    on: map,
                    stops: payload.stops,
                    useClustering: payload.useStopClustering,
                    selectedStopId: payload.selectedStopId,
                    generation: payload.generation
                ) { [weak self, weak map] in
                    guard let self, let map, self.isMapLive, payload.generation == self.updateGeneration else { return }
                    self.lastStopSignature = payload.stopSignature
                    self.finishMapUpdate(map: map, payload: payload)
                }
            } else {
                if payload.selectedStopId != lastSelectedStopId {
                    lastSelectedStopId = payload.selectedStopId
                    updateStopSelection(on: map, selectedStopId: payload.selectedStopId)
                }
                finishMapUpdate(map: map, payload: payload)
            }
        }

        private func finishMapUpdate(map: MKMapView, payload: MapUpdatePayload) {
            guard isMapLive, payload.generation == updateGeneration else { return }

            if payload.applyVehicles {
                syncVehicles(
                    on: map,
                    vehicles: payload.vehicles,
                    vehicleColors: payload.vehicleColors,
                    vehicleTypesMap: payload.vehicleTypesMap,
                    vehicleRouteTypes: payload.vehicleRouteTypes,
                    vehicleIconTypes: payload.vehicleIconTypes,
                    routeShapes: payload.routeShapes,
                    selectedVehicleId: payload.selectedVehicleId
                )
                lastVehicleKey = NetworkMultiRouteMapView.vehicleSyncKey(
                    for: payload.vehicles,
                    iconTypes: payload.vehicleIconTypes
                )
                lastVehiclesRevision = payload.vehiclesRevision
                lastVehicleIconTypesRevision = payload.vehicleIconTypesRevision
                lastSelectedVehicleId = payload.selectedVehicleId
            }

            if payload.applyFit {
                scheduleFit(
                    on: map,
                    routeShapes: payload.routeShapes,
                    stops: payload.stops,
                    generation: payload.generation
                )
            }
        }

        private func retryOverlays(
            on map: MKMapView,
            routeShapes: [NetworkRouteShapeDisplay],
            overlayKey: String,
            selectedRoutesKey: String,
            attempt: Int = 0
        ) {
            guard attempt < 5, isMapLive else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self, weak map] in
                guard let self, let map, self.isMapLive else { return }
                guard self.lastOverlayKey != overlayKey else { return }
                if self.applyOverlays(on: map, routeShapes: routeShapes) {
                    self.lastOverlayKey = overlayKey
                    self.lastSelectedRoutesKey = selectedRoutesKey
                } else {
                    self.retryOverlays(
                        on: map,
                        routeShapes: routeShapes,
                        overlayKey: overlayKey,
                        selectedRoutesKey: selectedRoutesKey,
                        attempt: attempt + 1
                    )
                }
            }
        }

        @discardableResult
        private func applyOverlays(on map: MKMapView, routeShapes: [NetworkRouteShapeDisplay]) -> Bool {
            guard map.bounds.width > 1, map.bounds.height > 1 else { return false }
            map.removeOverlays(map.overlays)
            guard !routeShapes.isEmpty else { return true }

            var overlays: [MKOverlay] = []
            overlays.reserveCapacity(routeShapes.reduce(0) { $0 + $1.polylines.count * 2 })
            for shape in routeShapes {
                for coords in shape.polylines where coords.count > 1 {
                    let outline = ColoredRoutePolyline(routeId: shape.routeId, isBorder: true, coordinates: coords, count: coords.count)
                    outline.strokeColor = .white
                    let fill = ColoredRoutePolyline(routeId: shape.routeId, isBorder: false, coordinates: coords, count: coords.count)
                    fill.strokeColor = UIColor(shape.color)
                    overlays.append(outline)
                    overlays.append(fill)
                }
            }
            map.addOverlays(overlays, level: .aboveLabels)
            return true
        }

        private func removeAllStopAnnotations(from map: MKMapView) {
            collapseScatter(on: map)
            let toRemove = map.annotations.filter {
                $0 is NetworkGroupedStopAnnotation || $0 is MKClusterAnnotation
            }
            guard !toRemove.isEmpty else { return }
            map.removeAnnotations(toRemove)
        }

        private func collapseScatter(on map: MKMapView) {
            guard !scatterAnnotations.isEmpty || scatterCircle != nil else { return }
            if !scatterAnnotations.isEmpty {
                map.removeAnnotations(scatterAnnotations)
                scatterAnnotations = []
            }
            if let circle = scatterCircle {
                map.removeOverlay(circle)
                scatterCircle = nil
            }
        }

        /// Groupes pour les pins carte : même emplacement GPS uniquement.
        /// Le hub collocated (≤200 m, même nom) sert aux horaires, pas au placement —
        /// sinon la moyenne décale les points hors de leur lat/lon GTFS.
        private func uniqueCollocatedGroups(in memberStops: [BusStop]) -> [[BusStop]] {
            var byLocation: [String: [BusStop]] = [:]
            var order: [String] = []
            byLocation.reserveCapacity(memberStops.count)
            for stop in memberStops {
                let key = CollocatedStopsIndex.locationKey(lat: stop.stopLat, lon: stop.stopLon)
                if byLocation[key] == nil {
                    order.append(key)
                    byLocation[key] = [stop]
                } else {
                    byLocation[key]?.append(stop)
                }
            }
            return order.compactMap { byLocation[$0] }
        }

        private func stops(in cluster: MKClusterAnnotation) -> [BusStop] {
            cluster.memberAnnotations.flatMap { annotation -> [BusStop] in
                if let stopAnn = annotation as? NetworkGroupedStopAnnotation { return stopAnn.stops }
                if let scatter = annotation as? NetworkScatterStopAnnotation { return scatter.stops }
                if let nested = annotation as? MKClusterAnnotation { return stops(in: nested) }
                return []
            }
        }

        private func expandCluster(_ cluster: MKClusterAnnotation, on map: MKMapView) {
            collapseScatter(on: map)

            let memberStops = stops(in: cluster)
            guard !memberStops.isEmpty else { return }

            let groups = uniqueCollocatedGroups(in: memberStops)

            if groups.count == 1, let group = groups.first {
                onSelectStop(group[0])
                return
            }

            let sortedGroups = groups.sorted {
                ($0.first?.stopName ?? "").localizedCaseInsensitiveCompare($1.first?.stopName ?? "") == .orderedAscending
            }
            let capped = Array(sortedGroups.prefix(Self.maxScatterCount))
            let radius = scatterRadiusMeters(count: capped.count, span: map.region.span)
            let coords = scatterCoordinates(around: cluster.coordinate, count: capped.count, radiusMeters: radius)

            scatterAnnotations = zip(capped, coords).map { group, coord in
                NetworkScatterStopAnnotation(stops: group, displayCoordinate: coord)
            }
            map.addAnnotations(scatterAnnotations)

            let circle = MKCircle(center: cluster.coordinate, radius: radius * 1.15)
            scatterCircle = circle
            map.addOverlay(circle)
        }

        private func scatterRadiusMeters(count: Int, span: MKCoordinateSpan) -> Double {
            let zoomFactor = min(span.latitudeDelta, span.longitudeDelta)
            let base = max(40, min(140, zoomFactor * 9000))
            return base + Double(max(count - 2, 0)) * 6
        }

        private func scatterCoordinates(
            around center: CLLocationCoordinate2D,
            count: Int,
            radiusMeters: Double
        ) -> [CLLocationCoordinate2D] {
            guard count > 1 else { return [center] }
            let latRadians = center.latitude * .pi / 180
            let metersPerDegreeLon = 111_320 * cos(latRadians)
            let angleStep = 2 * Double.pi / Double(count)
            let startAngle = -Double.pi / 2

            return (0..<count).map { index in
                let angle = startAngle + angleStep * Double(index)
                let latOffset = radiusMeters * cos(angle) / 111_320
                let lonOffset = metersPerDegreeLon > 0 ? radiusMeters * sin(angle) / metersPerDegreeLon : 0
                return CLLocationCoordinate2D(
                    latitude: center.latitude + latOffset,
                    longitude: center.longitude + lonOffset
                )
            }
        }

        private func applyStops(
            on map: MKMapView,
            stops: [NetworkMapStop],
            useClustering: Bool,
            selectedStopId: String?,
            generation: Int,
            completion: @escaping () -> Void
        ) {
            stopWorkItem?.cancel()
            clusterStops = useClustering

            // Préparation différée : ne pas bloquer updateUIView / le push de navigation.
            let work = DispatchWorkItem { [weak self, weak map] in
                guard let self, let map, self.isMapLive, generation == self.updateGeneration else { return }

                self.collapseScatter(on: map)

                let busStops = stops.map { $0.asBusStop(networkId: self.networkId) }
                let groups = self.uniqueCollocatedGroups(in: busStops)
                let annotations = groups.map { NetworkGroupedStopAnnotation(stops: $0) }
                self.cachedAnnotations = annotations

                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.removeAllStopAnnotations(from: map)
                CATransaction.commit()

                guard self.isMapLive, generation == self.updateGeneration else { return }
                self.addStopAnnotations(on: map, annotations: annotations, generation: generation) {
                    guard self.isMapLive, generation == self.updateGeneration else { return }
                    self.lastSelectedStopId = selectedStopId
                    completion()
                }
            }
            stopWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
        }

        private func addStopAnnotations(
            on map: MKMapView,
            annotations: [NetworkGroupedStopAnnotation],
            generation: Int,
            completion: @escaping () -> Void
        ) {
            guard !annotations.isEmpty else {
                completion()
                return
            }

            // iOS 18 : batches plus petits / espacés pour le clustering de tout le réseau.
            let batchSize: Int
            let batchDelay: TimeInterval
            if #available(iOS 26, *) {
                batchSize = 80
                batchDelay = 0.016
            } else {
                batchSize = 20
                batchDelay = 0.05
            }
            func addBatch(from index: Int) {
                guard isMapLive, generation == updateGeneration else { return }
                let end = min(index + batchSize, annotations.count)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                map.addAnnotations(Array(annotations[index..<end]))
                CATransaction.commit()
                if end < annotations.count {
                    DispatchQueue.main.asyncAfter(deadline: .now() + batchDelay) {
                        addBatch(from: end)
                    }
                } else {
                    completion()
                }
            }
            addBatch(from: 0)
        }

        private func updateStopSelection(on map: MKMapView, selectedStopId: String?) {
            lastSelectedStopId = selectedStopId
            stopSelectionWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self, weak map] in
                guard let self, let map, self.isMapLive else { return }
                guard self.canTouchAnnotationViews else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.regionIdleDelay) { [weak self, weak map] in
                        guard let self, let map, self.isMapLive else { return }
                        self.updateStopSelection(on: map, selectedStopId: selectedStopId)
                    }
                    return
                }
                for annotation in map.annotations {
                    if let stopAnn = annotation as? NetworkGroupedStopAnnotation,
                       let view = map.view(for: stopAnn) as? NetworkStopDotAnnotationView {
                        let isSelected = stopAnn.stops.contains { $0.id == selectedStopId }
                        view.configure(with: stopAnn.stops, selected: isSelected)
                        continue
                    }
                    if let scatterAnn = annotation as? NetworkScatterStopAnnotation,
                       let view = map.view(for: scatterAnn) as? MKMarkerAnnotationView {
                        let isSelected = scatterAnn.stops.contains { $0.id == selectedStopId }
                        view.markerTintColor = isSelected ? .systemOrange : .systemPurple
                    }
                }
            }
            stopSelectionWorkItem = work
            DispatchQueue.main.async(execute: work)
        }

        private func scheduleFit(
            on map: MKMapView,
            routeShapes: [NetworkRouteShapeDisplay],
            stops: [NetworkMapStop],
            generation: Int
        ) {
            fitWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self, weak map] in
                guard let self, let map, self.isMapLive, generation == self.updateGeneration else { return }
                self.fitRegion(on: map, routeShapes: routeShapes, stops: stops)
            }
            fitWorkItem = work
            DispatchQueue.main.async(execute: work)
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if overlay === scatterCircle, let circle = overlay as? MKCircle {
                let renderer = MKCircleRenderer(circle: circle)
                renderer.fillColor = UIColor.systemPurple.withAlphaComponent(0.07)
                renderer.strokeColor = UIColor.systemPurple.withAlphaComponent(0.32)
                renderer.lineWidth = 1.5
                return renderer
            }
            guard let poly = overlay as? ColoredRoutePolyline else {
                return MKOverlayRenderer(overlay: overlay)
            }
            let renderer = MKPolylineRenderer(polyline: poly)
            renderer.strokeColor = poly.strokeColor
            renderer.lineCap = .round
            renderer.lineJoin = .round
            renderer.lineWidth = poly.isBorder ? 7 : 4.5
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let cluster = annotation as? MKClusterAnnotation {
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: Self.clusterReuseID, for: cluster) as! MKMarkerAnnotationView
                view.markerTintColor = .black
                view.glyphTintColor = .white
                view.glyphText = "\(cluster.memberAnnotations.count)"
                view.displayPriority = .defaultHigh
                return view
            }
            if let scatterAnn = annotation as? NetworkScatterStopAnnotation {
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: Self.scatterReuseID, for: scatterAnn) as! MKMarkerAnnotationView
                view.clusteringIdentifier = nil
                view.markerTintColor = scatterAnn.stops.count > 1 ? .systemTeal : .systemPurple
                view.glyphImage = UIImage(systemName: scatterAnn.stops.count > 1 ? "arrow.triangle.branch" : "mappin")
                view.glyphTintColor = .white
                view.displayPriority = .required
                view.canShowCallout = false
                return view
            }
            if let vehicleAnn = annotation as? ActiveVehicleAnnotation {
                let id = "NetworkVehicle"
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? VehicleAnnotationView)
                    ?? VehicleAnnotationView(annotation: vehicleAnn, reuseIdentifier: id)
                view.annotation = vehicleAnn
                let mapKey = vehicleAnn.vehicle.globalMapKey
                let iconType = lastVehicleIconTypes[mapKey] ?? vehicleAnn.resolvedVehicleType
                vehicleAnn.resolvedVehicleType = iconType
                let uiColor = UIColor(vehicleAnn.routeColor)
                let textColor = UIColor(vehicleAnn.routeColor.readableTextColor)
                view.configure(
                    color: uiColor,
                    textColor: textColor,
                    vehicleType: iconType,
                    bearing: vehicleAnn.resolvedBearing,
                    mapHeading: currentMapHeading,
                    prominent: mapKey == lastSelectedVehicleId
                )
                view.clusteringIdentifier = nil
                view.displayPriority = .required
                view.zPriority = .max
                return view
            }
            guard let stopAnn = annotation as? NetworkGroupedStopAnnotation else { return nil }
            let view = mapView.dequeueReusableAnnotationView(
                withIdentifier: NetworkStopDotAnnotationView.reuseID,
                for: stopAnn
            ) as! NetworkStopDotAnnotationView
            view.clusteringIdentifier = clusterStops ? "network-stop-cluster" : nil
            let isSelected = stopAnn.stops.contains { $0.id == lastSelectedStopId }
            view.displayPriority = isSelected ? .defaultHigh : .defaultLow
            view.zPriority = .min
            view.configure(with: stopAnn.stops, selected: isSelected)
            return view
        }

        func mapView(_ mapView: MKMapView, didAdd views: [MKAnnotationView]) {
            for view in views {
                guard view.annotation is ActiveVehicleAnnotation else { continue }
                view.displayPriority = .required
                view.zPriority = .max
                mapView.bringSubviewToFront(view)
            }
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            mapView.deselectAnnotation(view.annotation, animated: false)
            if let vehicleAnn = view.annotation as? ActiveVehicleAnnotation {
                onSelectVehicle(vehicleAnn.vehicle)
                return
            }
            if let cluster = view.annotation as? MKClusterAnnotation {
                if cluster.memberAnnotations.contains(where: { $0 is ActiveVehicleAnnotation }) {
                    var rect = MKMapRect.null
                    for member in cluster.memberAnnotations {
                        let point = MKMapPoint(member.coordinate)
                        let r = MKMapRect(x: point.x, y: point.y, width: 0, height: 0)
                        rect = rect.isNull ? r : rect.union(r)
                    }
                    if !rect.isNull {
                        performProgrammaticRegionChange(on: mapView) {
                            mapView.setVisibleMapRect(
                                rect,
                                edgePadding: UIEdgeInsets(top: 80, left: 44, bottom: 80, right: 44),
                                animated: true
                            )
                        }
                    }
                } else {
                    expandCluster(cluster, on: mapView)
                }
                return
            }
            if let scatterAnn = view.annotation as? NetworkScatterStopAnnotation {
                collapseScatter(on: mapView)
                onSelectStop(scatterAnn.primaryStop)
                return
            }
            guard let stopAnn = view.annotation as? NetworkGroupedStopAnnotation else { return }
            collapseScatter(on: mapView)
            onSelectStop(stopAnn.primaryStop)
        }

        func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
            isMapRegionChanging = true
            regionIdleWorkItem?.cancel()
            headingRefreshWorkItem?.cancel()
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            // iOS 18 : ne pas remettre isMapRegionChanging à false ici — MapKit peut encore
            // être en cours de layout ; view(for:) juste après fige l’UI.
            let heading = mapView.camera.heading
            if abs(heading - currentMapHeading) > 0.5 {
                currentMapHeading = heading
                pendingHeadingRefresh = true
            }
            scheduleRegionIdle(on: mapView)
        }

        private func applyMapCenter(
            on map: MKMapView,
            coordinate: CLLocationCoordinate2D?,
            spanMeters: CLLocationDistance,
            mapFocusGeneration: Int
        ) {
            guard let target = coordinate else { return }
            let shouldCenter: Bool
            if mapFocusGeneration != lastMapFocusGeneration {
                shouldCenter = true
            } else if let last = lastCenterCoordinate {
                shouldCenter = abs(last.latitude - target.latitude) > 0.00001
                    || abs(last.longitude - target.longitude) > 0.00001
            } else {
                shouldCenter = true
            }
            guard shouldCenter else { return }
            let region = MKCoordinateRegion(
                center: target,
                latitudinalMeters: spanMeters,
                longitudinalMeters: spanMeters
            )
            performProgrammaticRegionChange(on: map) {
                map.setRegion(region, animated: true)
            }
            lastMapFocusGeneration = mapFocusGeneration
            lastCenterCoordinate = target
        }

        private func zoom(_ map: MKMapView, zoomIn: Bool) {
            let factor = zoomIn ? 0.5 : 2.0
            var region = map.region
            region.span.latitudeDelta = min(max(region.span.latitudeDelta * factor, 0.0005), 120)
            region.span.longitudeDelta = min(max(region.span.longitudeDelta * factor, 0.0005), 120)
            performProgrammaticRegionChange(on: map) {
                map.setRegion(region, animated: true)
            }
        }

        private func updateVehicleSelection(on map: MKMapView, selectedVehicleId: String?) {
            lastSelectedVehicleId = selectedVehicleId
            scheduleDeferredHeadingRefresh(on: map)
        }

        private func syncVehicles(
            on map: MKMapView,
            vehicles: [ActiveVehiclePosition],
            vehicleColors: [String: Color],
            vehicleTypesMap: [String: String],
            vehicleRouteTypes: [String: Int],
            vehicleIconTypes: [String: String],
            routeShapes: [NetworkRouteShapeDisplay],
            selectedVehicleId: String?
        ) {
            guard isMapLive else { return }
            let fresh = vehicles.filter { !VehicleLastMovedStore.shouldDropFromMap($0) }
            let targetKeys = Set(fresh.map(\.globalMapKey))
            let existing = map.annotations.compactMap { $0 as? ActiveVehicleAnnotation }

            for ann in existing where !targetKeys.contains(ann.vehicle.globalMapKey) {
                previousPositions.removeValue(forKey: ann.vehicle.globalMapKey)
                previousBearings.removeValue(forKey: ann.vehicle.globalMapKey)
                map.removeAnnotation(ann)
            }

            let allPolylines = routeShapes.flatMap(\.polylines)
            var existingByKey: [String: ActiveVehicleAnnotation] = [:]
            for ann in map.annotations.compactMap({ $0 as? ActiveVehicleAnnotation }) {
                existingByKey[ann.vehicle.globalMapKey] = ann
            }

            for vehicle in fresh {
                guard let coordinate = vehicle.coordinate else { continue }
                let mapKey = vehicle.globalMapKey
                let rawRouteId = vehicle.routeId ?? ""
                let color = vehicleColors[rawRouteId] ?? .blue
                // 1) Server R / GTFS-RT d’abord (flèche = bearing feed).
                var bearing: Double? = vehicle.bearing
                let hasFeedBearing = bearing != nil

                // 2) Sinon bearing depuis le déplacement GPS.
                if bearing == nil, let prev = previousPositions[mapKey] {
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
                if bearing == nil, !allPolylines.isEmpty {
                    bearing = BearingUtils.getBearingFromShape(
                        coordinate.latitude, coordinate.longitude, shapes: allPolylines
                    )
                }

                // 4) Stabiliser les flips ~180° seulement pour un bearing *dérivé*
                //    (ne jamais écraser le Bearing Server R / GTFS-RT).
                if !hasFeedBearing, let current = bearing, let prevB = previousBearings[mapKey] {
                    let delta = BearingUtils.shortestAngleDelta(from: prevB, to: current)
                    let movedLittle: Bool = {
                        guard let prev = previousPositions[mapKey] else { return false }
                        let dLat = abs(coordinate.latitude - prev.latitude)
                        let dLon = abs(coordinate.longitude - prev.longitude)
                        return dLat + dLon <= BearingUtils.minDistanceForBearing
                    }()
                    if delta > 120, movedLittle {
                        bearing = prevB
                    }
                } else if bearing == nil {
                    bearing = previousBearings[mapKey]
                }

                previousPositions[mapKey] = coordinate
                if let bearing { previousBearings[mapKey] = bearing }

                // Même helper que RouteMapView : vehicle_details puis routeType (715 → navette).
                let resolvedRouteType = vehicleRouteTypes[rawRouteId]
                    ?? vehicleRouteTypes.first(where: {
                        $0.key.compare(rawRouteId, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                    })?.value
                    ?? 3
                let vType = vehicleIconTypes[mapKey]
                    ?? VehicleIconType.mapMarkerTypeString(
                        vehicle: vehicle,
                        vehicleTypesMap: vehicleTypesMap,
                        routeType: resolvedRouteType
                    )

                if let ann = existingByKey[mapKey] {
                    ann.vehicle = vehicle
                    ann.resolvedBearing = bearing
                    ann.resolvedVehicleType = vType
                    ann.routeColor = color
                    let coordChanged = ann.coordinate.latitude != coordinate.latitude
                        || ann.coordinate.longitude != coordinate.longitude
                    if coordChanged {
                        // iOS 18 : pas d’animation de coordonnée pendant un pan/zoom (freeze MapKit).
                        if canTouchAnnotationViews {
                            UIView.animate(
                                withDuration: NetworkMultiRouteMapView.vehiclePositionAnimationDuration,
                                delay: 0,
                                options: [.curveLinear, .beginFromCurrentState, .allowUserInteraction],
                                animations: { ann.coordinate = coordinate }
                            )
                        } else {
                            ann.coordinate = coordinate
                        }
                    }
                } else {
                    let ann = ActiveVehicleAnnotation(vehicle: vehicle, coordinate: coordinate)
                    ann.resolvedBearing = bearing
                    ann.resolvedVehicleType = vType
                    ann.routeColor = color
                    map.addAnnotation(ann)
                }
            }
            scheduleDeferredHeadingRefresh(on: map)
        }

        private func fitRegion(on map: MKMapView, routeShapes: [NetworkRouteShapeDisplay], stops: [NetworkMapStop]) {
            var coords: [CLLocationCoordinate2D] = []
            if !routeShapes.isEmpty {
                for shape in routeShapes {
                    for poly in shape.polylines { coords.append(contentsOf: poly) }
                }
            } else {
                coords = stops.map(\.coordinate)
            }
            // Bounding box seulement — éviter des milliers de points (freeze iOS 18).
            let fitCoords = MapCameraFit.compactCoordinates(coords)
            performProgrammaticRegionChange(on: map) {
                MapCameraFit.apply(to: map, coordinates: fitCoords)
            }
        }
    }
}

// MARK: - Stop annotations (grouped collocated stops)

private final class NetworkGroupedStopAnnotation: NSObject, MKAnnotation {
    let stops: [BusStop]
    var primaryStop: BusStop { stops[0] }
    dynamic var coordinate: CLLocationCoordinate2D

    init(stops: [BusStop]) {
        self.stops = stops
        // Toujours la lat/lon GTFS du premier arrêt — pas de moyenne qui décale le pin.
        self.coordinate = CLLocationCoordinate2D(latitude: stops[0].stopLat, longitude: stops[0].stopLon)
    }
}

private final class NetworkScatterStopAnnotation: NSObject, MKAnnotation {
    let stops: [BusStop]
    let displayCoordinate: CLLocationCoordinate2D
    var primaryStop: BusStop { stops[0] }
    var coordinate: CLLocationCoordinate2D { displayCoordinate }

    init(stops: [BusStop], displayCoordinate: CLLocationCoordinate2D) {
        self.stops = stops
        self.displayCoordinate = displayCoordinate
    }
}

private final class NetworkStopDotAnnotationView: MKAnnotationView {
    static let reuseID = "NetworkStopDot"
    private static let baseSize: CGFloat = 13
    private var stops: [BusStop] = []
    private let dot = CALayer()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = false
        displayPriority = .defaultLow
        layer.addSublayer(dot)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(with stops: [BusStop], selected: Bool) {
        self.stops = stops
        let size = selected ? Self.baseSize * 1.35 : Self.baseSize
        let frameSize = size + 10
        frame.size = CGSize(width: frameSize, height: frameSize)
        dot.frame = CGRect(x: (frameSize - size) / 2, y: (frameSize - size) / 2, width: size, height: size)
        dot.cornerRadius = size / 2
        dot.backgroundColor = UIColor.white.cgColor
        dot.borderColor = UIColor.black.cgColor
        dot.borderWidth = selected ? 2.5 : 2
        dot.shadowOpacity = 0
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -12, dy: -12).contains(point)
    }
}

// MARK: - Shared map camera

enum MapCameraFit {
    /// Réduit un nuage de points à une bbox (coins + centre) pour le cadrage MapKit.
    static func compactCoordinates(_ coordinates: [CLLocationCoordinate2D]) -> [CLLocationCoordinate2D] {
        let valid = coordinates.filter { CLLocationCoordinate2DIsValid($0) }
        guard let first = valid.first else { return [] }
        guard valid.count > 4 else { return valid }

        var minLat = first.latitude
        var maxLat = first.latitude
        var minLon = first.longitude
        var maxLon = first.longitude
        for coord in valid {
            minLat = min(minLat, coord.latitude)
            maxLat = max(maxLat, coord.latitude)
            minLon = min(minLon, coord.longitude)
            maxLon = max(maxLon, coord.longitude)
        }
        return [
            CLLocationCoordinate2D(latitude: minLat, longitude: minLon),
            CLLocationCoordinate2D(latitude: maxLat, longitude: maxLon),
            CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2)
        ]
    }

    static func apply(
        to map: MKMapView,
        coordinates: [CLLocationCoordinate2D],
        padding: UIEdgeInsets = UIEdgeInsets(top: 100, left: 44, bottom: 80, right: 44),
        animated: Bool = false
    ) {
        let valid = compactCoordinates(coordinates)
        guard !valid.isEmpty else { return }

        var rect = MKMapRect.null
        for coord in valid {
            let point = MKMapPoint(coord)
            let r = MKMapRect(x: point.x, y: point.y, width: 1, height: 1)
            rect = rect.isNull ? r : rect.union(r)
        }
        guard !rect.isNull else { return }

        let minSpan: Double = 1_500
        if rect.size.width < minSpan {
            let extra = (minSpan - rect.size.width) / 2
            rect.origin.x -= extra
            rect.size.width = minSpan
        }
        if rect.size.height < minSpan {
            let extra = (minSpan - rect.size.height) / 2
            rect.origin.y -= extra
            rect.size.height = minSpan
        }

        map.setVisibleMapRect(rect, edgePadding: padding, animated: animated)
    }
}

// MARK: - Colored route polyline

private final class ColoredRoutePolyline: MKPolyline {
    var routeId: String = ""
    var isBorder = false
    var strokeColor: UIColor = .systemBlue

    convenience init(routeId: String, isBorder: Bool, coordinates: [CLLocationCoordinate2D], count: Int) {
        self.init(coordinates: coordinates, count: count)
        self.routeId = routeId
        self.isBorder = isBorder
    }
}

private extension NetworkMapStop {
    func asBusStop(networkId: String) -> BusStop {
        BusStop(
            stopId: stopId,
            networkId: networkId,
            stopName: stopName,
            stopLat: stopLat,
            stopLon: stopLon,
            stopCode: nil,
            locationType: nil,
            parentStation: nil,
            city: city
        )
    }
}
