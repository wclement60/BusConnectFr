import SwiftUI
import MapKit
import CoreLocation


// MARK: - Main view

struct InteractivePlanView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var vm = InteractivePlanViewModel()
    @StateObject private var locationService = UserLocationService()

    @State private var selectedStop: BusStop?
    @State private var selectedNetwork: BusNetwork?
    @State private var centerOnCoordinate: CLLocationCoordinate2D?
    @State private var centerOnToken = 0
    @State private var centerRegionMeters: CLLocationDistance = 1200
    @State private var hasInitializedFromLocation = false
    @State private var pendingUserLocationCenter = false
    @State private var showStopSchedule = false
    @State private var showNetworkLines = false
    @State private var routeFitToken = 0
    @State private var zoomToken = 0
    @State private var zoomIn = true
    @State private var routeDirectionIndices: [String: Int] = [:]
    @State private var selectedRouteGroupId: String?
    @State private var selectedVehicle: SelectedInteractiveVehicle?
    @State private var vehicleStopsSheet: SelectedInteractiveVehicle?
    @State private var selectedVehicleTripStops: [MapStopItem] = []
    @State private var selectedVehicleTripShapes: [[CLLocationCoordinate2D]] = []
    @State private var safeAreaTop: CGFloat = 54
    @State private var safeAreaBottom: CGFloat = 34
    @State private var selectedVehicleStops: [VehicleStopRow] = []
    @State private var selectedVehicleDetails: VehicleDetails?
    @State private var selectedVehicleLoadGeneration = 0
    @State private var selectedVehicleRealtime: TripRealtimeSnapshot?
    @State private var vehiclePanelLoading = false
    @State private var stopSearchQuery = ""
    @State private var selectedStopCity: String?
    @State private var addressPinsFitToken = 0
    @State private var nearbyLinesSheetPresented = false
    /// Réaffiche le sheet « lignes à proximité » après fermeture du panneau « Vers … ».
    @State private var restoreNearbyLinesSheetOnVehicleDismiss = false
    /// Repli ~moitié du .medium système (aperçu 3 lignes + en-tête).
    @State private var nearbySheetDetent: PresentationDetent = .height(Self.nearbySheetPeekDetentHeight)
    @FocusState private var isStopSearchFocused: Bool

    private var isStopSearchActive: Bool {
        !stopSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Panneau suggestions uniquement après saisie (pas au simple focus du champ).
    private var isStopSearchPanelVisible: Bool {
        isStopSearchActive
    }

    /// Pins maison : masqués quand la recherche privilégie un arrêt (nom d’arrêt reconnu).
    private var planAddressPinsOnMap: [InteractivePlanAddressSuggestion] {
        if isStopSearchActive, !vm.searchPrioritizesStops, !vm.searchAddressResults.isEmpty {
            return vm.searchAddressResults
        }
        if let pin = vm.retainedAddressPin {
            return [pin]
        }
        return []
    }

    private var planHighlightedAddressPinId: String? {
        vm.highlightedAddressPinId ?? vm.retainedAddressPin?.id
    }

    private var mapStops: [BusStop] {
        if isRouteLineSelected || selectedNetwork != nil { return [] }
        if isStopSearchPanelVisible, !vm.searchStopResults.isEmpty {
            return vm.searchStopResults.map(\.stop)
        }
        return vm.visibleMapStops
    }

    private var mapIsSearchActive: Bool {
        isStopSearchPanelVisible && !vm.searchStopResults.isEmpty
    }

    private var showTransitPanel: Bool {
        selectedStop == nil && selectedNetwork == nil && selectedVehicle == nil && !isStopSearchPanelVisible
    }

    private var mapRoutePolylines: [[CLLocationCoordinate2D]] {
        selectedVehicle != nil ? selectedVehicleTripShapes : vm.highlightedPolylines
    }

    private var mapRouteStops: [MapStopItem] {
        selectedVehicle != nil ? selectedVehicleTripStops : vm.highlightedRouteStops
    }

    private var mapRouteLineColor: Color {
        if let selection = selectedVehicle {
            return vm.routeColor(for: vm.liveVehicle(matching: selection.vehicle))
        }
        return vm.highlightedRouteColor
    }

    /// Points arrêts sur la carte (petits cercles) — actif tant qu’aucun réseau / ligne n’est sélectionné.
    private var showsStopDotsOnMap: Bool {
        selectedNetwork == nil && !isRouteLineSelected
    }

    private var isRouteLineSelected: Bool {
        selectedRouteGroupId != nil
    }

    private func clearRouteSelection() {
        selectedRouteGroupId = nil
        vm.clearRouteHighlight()
        if selectedVehicle != nil {
            dismissVehicleSelection()
        }
    }

    private var mapNearbyHighlightedStopId: String? {
        guard !isRouteLineSelected else { return nil }
        if isStopSearchPanelVisible {
            return vm.focusNearestStop?.stopId
        }
        guard vm.isFollowingUserLocation, showTransitPanel else { return nil }
        return vm.focusNearestStop?.stopId
    }

    // MARK: - Sheet geometry

    private static let sheetCornerRadius: CGFloat = 12
    private static let stopFooterCornerRadius: CGFloat = 20
    private static let nearbyTableRowHeight: CGFloat = 44
    private static let nearbyTableHeaderHeight: CGFloat = 30
    private static let nearbyTablePeekRowCount = 3
    private static let nearbySheetHandleHeight: CGFloat = 22
    /// Hauteur du repli minimal (poignée + 3 lignes) — ~la moitié d’un .medium.
    private static let nearbySheetPeekDetentHeight: CGFloat = 228
    private static let nearbySheetMidFraction: CGFloat = 0.45
    private static let vehicleFocusSpanMeters: CLLocationDistance = 420

    /// Position repliée du bottom sheet (aperçu du tableau).
    private static func stableTransitCollapsedHeight(safeBottom: CGFloat) -> CGFloat {
        let tableBlock = nearbySheetHandleHeight + 10 + nearbyTableHeaderHeight
            + CGFloat(nearbyTablePeekRowCount) * nearbyTableRowHeight
        return tableBlock + safeBottom
    }

    private func panelHeight(safeBottom: CGFloat) -> CGFloat {
        if selectedStop != nil { return 210 + safeBottom }
        if selectedVehicle != nil { return 210 + safeBottom }
        if selectedNetwork != nil { return 200 + safeBottom }
        return Self.stableTransitCollapsedHeight(safeBottom: safeBottom)
    }

    // MARK: - Body

    var body: some View {
        attachPlanLifecycle(
            attachPlanOverlays(planMapChrome)
        )
    }

    private var planMapChrome: some View {
        planMapGeometry
            .safeAreaInset(edge: .top, spacing: 0) { topSearchBar }
            .background { planSafeAreaInsetsReader }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
    }

    private var planMapGeometry: some View {
        GeometryReader { proxy in
            planMapZStack(in: proxy)
        }
    }

    private var planSafeAreaInsetsReader: some View {
        GeometryReader { geo in
            Color.clear
                .onAppear {
                    if geo.safeAreaInsets.top > 0 { safeAreaTop = geo.safeAreaInsets.top }
                    if geo.safeAreaInsets.bottom > 0 { safeAreaBottom = geo.safeAreaInsets.bottom }
                }
        }
    }

    @ViewBuilder
    private func planMapZStack(in proxy: GeometryProxy) -> some View {
        let screenH = proxy.size.height
        let safeB = max(proxy.safeAreaInsets.bottom, safeAreaBottom)
        let panelH = panelHeight(safeBottom: safeB)
        let stableColH = Self.stableTransitCollapsedHeight(safeBottom: safeB)
        let mapCenterInset = showTransitPanel ? stableColH : panelH
        let fixedMapCenterY = (screenH - stableColH) / 2

        ZStack {
            planInteractiveStopsMap(mapCenterBottomInset: mapCenterInset)
            planMapSearchAndZoomOverlay(bottomInset: panelH)
            planMapStatusOverlay(
                proxyWidth: proxy.size.width,
                fixedMapCenterY: fixedMapCenterY,
                panelH: panelH
            )
            planMapBottomFooters(safeBottom: safeB)
        }
    }

    private func planInteractiveStopsMap(mapCenterBottomInset: CGFloat) -> some View {
        InteractiveStopsMapView(
            stops: mapStops,
            networkSummaries: vm.networkSummaries,
            networksById: vm.networksById,
            isSearchActive: mapIsSearchActive,
            radiusOnlyMode: showsStopDotsOnMap,
            selectedStopId: selectedStop?.id,
            centerOnCoordinate: centerOnCoordinate,
            centerOnToken: centerOnToken,
            centerRegionMeters: centerRegionMeters,
            routePolylines: mapRoutePolylines,
            routeLineColor: mapRouteLineColor,
            routeStops: mapRouteStops,
            routeFitToken: routeFitToken,
            selectedVehicleId: selectedVehicle?.id,
            showLiveVehicles: !vm.selectedRouteVehicles.isEmpty,
            vehicles: vm.selectedRouteVehicles,
            vehicleRouteColors: vm.vehicleRouteColors,
            vehicleTypesMap: vm.vehicleTypesMap,
            vehicleRouteTypes: vm.vehicleRouteTypes,
            vehicleRouteMetadataRevision: vm.vehicleRouteMetadataRevision,
            collocatedStops: vm.collocatedStops(for:),
            zoomToken: zoomToken,
            zoomIn: zoomIn,
            mapBottomInset: 0,
            mapCenterBottomInset: mapCenterBottomInset,
            mapFocusPointY: nil,
            focusedRouteStop: vm.focusNearestRouteStop,
            nearbyHighlightedStopId: mapNearbyHighlightedStopId,
            searchRadiusCenter: nil,
            searchRadiusMeters: nil,
            addressPins: planAddressPinsOnMap,
            highlightedAddressPinId: planHighlightedAddressPinId,
            addressPinsFitToken: addressPinsFitToken,
            onSelectStop: handleMapStopSelected,
            onSelectNetwork: handleMapNetworkSelected,
            onSelectVehicle: handleMapVehicleSelected,
            onRegionChange: handleMapRegionChanged,
            onUserMapInteraction: handleMapUserInteraction
        )
        .ignoresSafeArea()
    }

    private func planMapSearchAndZoomOverlay(bottomInset: CGFloat) -> some View {
        ZStack {
            VStack(spacing: 0) {
                if isStopSearchPanelVisible {
                    stopSearchResultsPanel
                        .padding(.horizontal, 14)
                }
                Spacer(minLength: 0)
            }

            HStack {
                Spacer(minLength: 0)
                mapZoomControlsCompact
                    .padding(.trailing, 14)
            }
            .frame(maxHeight: .infinity, alignment: .center)
            .padding(.bottom, bottomInset + 12)
        }
    }

    @ViewBuilder
    private func planMapStatusOverlay(proxyWidth: CGFloat, fixedMapCenterY: CGFloat, panelH: CGFloat) -> some View {
        if vm.isLoading {
            ProgressView("Chargement des réseaux…")
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .position(x: proxyWidth / 2, y: fixedMapCenterY)
                .allowsHitTesting(false)
        } else if let error = vm.error {
            VStack {
                Spacer()
                errorBanner(error)
            }
            .padding(.bottom, panelH + 12)
        }
    }

    @ViewBuilder
    private func planMapBottomFooters(safeBottom: CGFloat) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            if let stop = selectedStop {
                stopFooter(stop, safeBottom: safeBottom)
            } else if let selection = selectedVehicle {
                vehicleSelectionFooter(vm.liveVehicle(matching: selection.vehicle))
            } else if let network = selectedNetwork {
                networkFooter(network, safeBottom: safeBottom)
            }
        }
        .ignoresSafeArea(edges: .bottom)
    }

    @ViewBuilder
    private func attachPlanOverlays<Content: View>(_ content: Content) -> some View {
        content
            .sheet(isPresented: $nearbyLinesSheetPresented) { nearbyLinesSheetPresentation }
            .navigationDestination(isPresented: $showStopSchedule) { stopScheduleDestination }
            .navigationDestination(isPresented: $showNetworkLines) { networkLinesDestination }
            .sheet(item: $vehicleStopsSheet) { selection in vehicleInfoSheet(selection) }
            .task { await performPlanInitialLoad() }
            .onReceive(NotificationCenter.default.publisher(for: .gtfsPublishedDataDidChange)) { _ in
                refreshPublishedVehiclePanel()
            }
            .onChange(of: vm.searchAddressResults.count) { _ in handleSearchAddressResultsCountChange() }
            .onChange(of: vm.retainedAddressPin?.id) { _ in handleRetainedAddressPinChange() }
            .onChange(of: locationService.location) { location in handleLocationServiceUpdate(location) }
            .onChange(of: locationService.authorizationStatus) { status in
                handleLocationAuthorizationChange(status)
            }
            .onChange(of: centerOnToken) { _ in handleCenterOnTokenChange() }
    }

    @ViewBuilder
    private func attachPlanLifecycle<Content: View>(_ content: Content) -> some View {
        content.modifier(InteractivePlanLifecycleModifier(
            vm: vm,
            scenePhase: scenePhase,
            showTransitPanel: showTransitPanel,
            selectedRouteGroupId: $selectedRouteGroupId,
            routeDirectionIndices: $routeDirectionIndices,
            selectedStopId: selectedStop?.stopId,
            selectedNetworkId: selectedNetwork?.id,
            isStopSearchPanelVisible: isStopSearchPanelVisible,
            isStopSearchFocused: isStopSearchFocused,
            isStopSearchActive: isStopSearchActive,
            onSyncNearbyLinesSheet: { syncNearbyLinesSheetPresentation() },
            onAutoSelectDirections: { autoSelectDirections() },
            onCycleMultiDirectionGroups: { cycleMultiDirectionRouteGroups() }
        ))
    }

    private var nearbyLinesSheetPresentation: some View {
        nearbyLinesSheetPanel
            .presentationDetents(
                [
                    .height(Self.nearbySheetPeekDetentHeight),
                    .fraction(Self.nearbySheetMidFraction),
                    .large
                ],
                selection: $nearbySheetDetent
            )
            .presentationDragIndicator(.hidden)
            .interactiveDismissDisabled(true)
            .modifier(InteractiveNearbyLinesSheetStyle())
            .applyNearbySheetBackgroundInteraction()
    }

    @ViewBuilder
    private var stopScheduleDestination: some View {
        if let stop = selectedStop {
            StopScheduleView(
                stopId: stop.stopId,
                stopName: stop.stopName,
                city: selectedStopCity,
                networkId: stop.networkId,
                collocatedStops: collocatedStopsForSchedule(stop)
            )
        }
    }

    @ViewBuilder
    private var networkLinesDestination: some View {
        if let network = selectedNetwork {
            LinesView(network: network)
        }
    }

    private func vehicleInfoSheet(_ selection: SelectedInteractiveVehicle) -> some View {
        let liveVehicle = vm.liveVehicle(matching: selection.vehicle)
        return VehicleInfoPanel(
            vehicle: liveVehicle,
            stops: selectedVehicleStops,
            details: selectedVehicleDetails,
            realtime: selectedVehicleRealtime,
            isLoading: vehiclePanelLoading,
            routeColor: vm.routeColor(for: liveVehicle),
            routeShortName: vm.routeShortName(for: liveVehicle),
            routeLongName: vm.routeLongName(for: liveVehicle),
            routeType: vm.routeType(for: liveVehicle),
            vehicleTypesMap: vm.vehicleTypesMapForNetwork(liveVehicle.networkId)
        )
    }

    private func collocatedStopsForSchedule(_ stop: BusStop) -> [BusStop]? {
        let group = vm.collocatedStops(for: stop)
        let uniqueNetworks = Set(group.map(\.networkId)).count
        return group.count > 1 || uniqueNetworks > 1 ? group : nil
    }

    private func performPlanInitialLoad() async {
        await vm.load()
        locationService.requestWhenInUseAuthorizationIfNeeded()
        locationService.startUpdating()
        if let location = locationService.location {
            initializeFromLocation(location)
        }
    }

    private func handleSearchAddressResultsCountChange() {
        if isStopSearchActive, !vm.searchAddressResults.isEmpty {
            addressPinsFitToken += 1
        }
    }

    private func handleRetainedAddressPinChange() {
        if vm.retainedAddressPin != nil {
            addressPinsFitToken += 1
        }
    }

    private func handleLocationServiceUpdate(_ location: CLLocation?) {
        if isStopSearchActive, !vm.searchStopResults.isEmpty {
            vm.resortSearchResults(userLocation: location?.coordinate)
        }
        guard let location else { return }
        if pendingUserLocationCenter {
            pendingUserLocationCenter = false
            centerMapOnUserLocation(location)
            return
        }
        if vm.isFollowingUserLocation {
            _ = vm.updateGPSTracking(from: location)
            return
        }
        if hasInitializedFromLocation {
            vm.refreshNearbyLinesFromGPSMovement(location)
            return
        }
        initializeFromLocation(location)
    }

    private func handleLocationAuthorizationChange(_ status: CLAuthorizationStatus) {
        guard pendingUserLocationCenter else { return }
        if status == .authorizedWhenInUse || status == .authorizedAlways {
            locationService.requestSingleLocation()
        }
    }

    private func handleCenterOnTokenChange() {
        guard centerOnCoordinate != nil else { return }
        DispatchQueue.main.async { centerOnCoordinate = nil }
    }

    private func handleMapStopSelected(_ stop: BusStop) {
        withAnimation(.spring(response: 0.3)) {
            dismissVehicleSelection()
            selectedNetwork = nil
            clearRouteSelection()
            clearStopSearch()
            selectedStop = stop
            selectedStopCity = vm.cityLabel(for: stop)
        }
        Task { await enrichSelectedStopCity(stop) }
    }

    private func handleMapNetworkSelected(_ network: BusNetwork) {
        withAnimation(.spring(response: 0.3)) {
            dismissVehicleSelection()
            selectedStop = nil
            clearRouteSelection()
            selectedNetwork = network
        }
    }

    private func handleMapVehicleSelected(_ vehicle: ActiveVehiclePosition) {
        let selection = SelectedInteractiveVehicle(vehicle)
        let restoreLinesOnDismiss = showTransitPanel
        withAnimation(.spring(response: 0.3)) {
            selectedStop = nil
            selectedNetwork = nil
            selectedVehicle = selection
            vehicleStopsSheet = nil
            restoreNearbyLinesSheetOnVehicleDismiss = restoreLinesOnDismiss
            primeSelectedVehicleTripOverlay(for: vehicle)
            focusMapOnSelectedVehicle(vehicle)
        }
        syncNearbyLinesSheetPresentation()
        Task { await loadSelectedVehicleDetails(vehicle) }
    }

    private func handleMapRegionChanged(_ region: MKCoordinateRegion) {
        vm.updateVisibleRegion(region)
        vm.updateFocusNearestRouteStop(center: region.center)
        guard selectedNetwork == nil else { return }
        vm.refreshVisibleMapStops(for: region)
    }

    private func handleMapUserInteraction() {
        vm.markUserBrowsingMap()
        guard vm.isFollowingUserLocation else { return }
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
            vm.pinnedLinesCoordinate = nil
            vm.clearGPSTrackingAnchor()
        }
    }

    private func cycleMultiDirectionRouteGroups() {
        guard showTransitPanel else { return }
        let groups = vm.displayedNearbyRouteGroups
        for group in groups where group.directions.count > 1 {
            let reloadShape = group.id == selectedRouteGroupId
            cycleRouteDirection(for: group, forward: true, reloadShape: reloadShape)
        }
    }

    private func autoSelectDirections() {
        for group in vm.displayedNearbyRouteGroups {
            guard group.directions.count > 1 else { continue }
            let best = group.directions.enumerated().min { lhs, rhs in
                let keyL = "\(group.id)|\(lhs.element.directionId)"
                let keyR = "\(group.id)|\(rhs.element.directionId)"
                let arrL = vm.directionalArrivals[keyL]
                let arrR = vm.directionalArrivals[keyR]
                if (arrL != nil) != (arrR != nil) { return arrL != nil }
                let minL = arrL?.minutes ?? Int.max
                let minR = arrR?.minutes ?? Int.max
                if minL != minR { return minL < minR }
                return lhs.offset < rhs.offset
            }
            if let idx = best?.offset {
                routeDirectionIndices[group.id] = idx
            }
        }
    }

    // MARK: - Bottom sheet (natif, comme panneau véhicule RouteMapView)

    private var nearbyLinesSheetPanel: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(Color(.tertiaryLabel))
                .frame(width: 36, height: 4)
                .padding(.top, 12)
                .padding(.bottom, 10)

            nearbyLinesSheetContent
        }
    }

    @ViewBuilder
    private var nearbyLinesSheetContent: some View {
        let groups = vm.displayedNearbyRouteGroups
        if !groups.isEmpty {
            nearbyLinesTableView(groups: groups, safeBottom: 0)
        } else if vm.showInitialNearbyLinesLoading {
            HStack(spacing: 10) {
                ProgressView()
                Text("Recherche des lignes…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, 12)
        } else {
            Text("Aucune ligne à proximité")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.top, 12)
        }
    }

    private func syncNearbyLinesSheetPresentation() {
        nearbyLinesSheetPresented = showTransitPanel
    }

    // MARK: - Lignes à proximité (tableau minimal)

    private func nearbyLinesTableView(
        groups: [NearbyMapRouteGroup],
        safeBottom: CGFloat
    ) -> some View {
        VStack(spacing: 0) {
            nearbyLinesTableCaption
            nearbyLinesTableHeaderRow
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(groups) { group in
                        nearbyLinesTableRow(group)
                        if group.id != groups.last?.id {
                            Divider().padding(.leading, 52)
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.bottom, safeBottom)
    }

    @ViewBuilder
    private var nearbyLinesTableCaption: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "location.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.green)
                .padding(.top, 2)
            if let stop = vm.focusNearestStop {
                let display = InteractivePlanSearchResult.parsedDisplay(
                    stopName: stop.stopName,
                    city: vm.focusNearestStopCity,
                    allowNameInference: !GTFSAppSource.isEnabled(networkId: stop.networkId)
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(display.name)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Color(.label))
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                    if let city = display.city, !city.isEmpty, city != display.name {
                        Text(city)
                            .font(.system(size: 10.5).italic())
                            .foregroundStyle(Color(.tertiaryLabel))
                            .lineLimit(1)
                    }
                }
            } else if let street = vm.focusStreetLabel, !street.isEmpty {
                Text(street)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(.label))
                    .lineLimit(2)
            } else {
                Text("Lignes à proximité")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(.secondaryLabel))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private var nearbyLinesTableHeaderRow: some View {
        HStack(spacing: 0) {
            Text("Ligne")
                .frame(width: 48, alignment: .leading)
            Text("Destination")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("Départ")
                .frame(width: 56, alignment: .trailing)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(Color(.tertiaryLabel))
        .textCase(.uppercase)
        .padding(.horizontal, 14)
        .frame(height: Self.nearbyTableHeaderHeight)
    }

    private func nearbyLinesTableRow(_ group: NearbyMapRouteGroup) -> some View {
        let directionIndex = routeDirectionIndices[group.id] ?? 0
        let safeIndex = min(directionIndex, max(group.directions.count - 1, 0))
        let direction = group.directions.isEmpty
            ? RouteDirection(directionId: 0, terminusNames: ["Direction"])
            : group.directions[safeIndex]
        let dirId = group.directions.isEmpty ? 0 : group.directions[safeIndex].directionId
        let arrival = vm.directionalArrivals["\(group.id)|\(dirId)"]
        let destinationLabel = nearbyLinesDestinationLabel(
            group: group,
            direction: direction,
            arrival: arrival
        )
        let operatingDirectionCount = group.directions.filter {
            vm.directionalArrivals["\(group.id)|\($0.directionId)"] != nil
        }.count
        let showDirectionSwitcher = operatingDirectionCount > 1
        let lineName = group.route.routeShortName?.isEmpty == false
            ? group.route.routeShortName!
            : group.route.displayName
        let isSelected = selectedRouteGroupId == group.id

        let lineHasLiveVehicle = selectedRouteGroupId == group.id
            && vm.selectedRouteVehicles.contains {
                SupabaseService.routeIdsMatch($0.routeId, group.routeId) && !$0.isVeryStale
            }

        return HStack(spacing: 8) {
            Text(lineName)
                .font(.caption.weight(.bold))
                .foregroundStyle(group.route.badgeTextColor)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: 40, alignment: .center)
                .padding(.vertical, 5)
                .background(group.route.badgeColor, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
                .onTapGesture { selectNearbyLine(group) }

            HStack(spacing: 4) {
                if showDirectionSwitcher {
                    Button {
                        cycleRouteDirection(for: group, forward: false, reloadShape: isSelected)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Color(.tertiaryLabel))
                            .frame(width: 18, height: 28)
                    }
                    .buttonStyle(.plain)
                }
                if let destinationLabel {
                    Text(destinationLabel)
                        .font(.subheadline)
                        .foregroundStyle(Color(.label))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                } else if arrival == nil, !vm.pendingArrivalGroupIds.contains(group.id) {
                    Text("Aucun passage prévu")
                        .font(.caption)
                        .foregroundStyle(Color(.secondaryLabel))
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                }
                if showDirectionSwitcher {
                    Button {
                        cycleRouteDirection(for: group, forward: true, reloadShape: isSelected)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Color(.tertiaryLabel))
                            .frame(width: 18, height: 28)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { selectNearbyLine(group) }

            Button {
                handleNearbyLineBusTap(group)
            } label: {
                Image(systemName: "bus.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(lineHasLiveVehicle ? Color.green : Color(.tertiaryLabel))
                    .frame(width: 30, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Voir le bus en circulation")

            nearbyLinesArrivalCell(arrival: arrival, groupId: group.id)
                .frame(width: 56, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .frame(height: Self.nearbyTableRowHeight)
        .background(isSelected ? Color.accentColor.opacity(0.1) : Color.clear)
    }

    private func selectNearbyLine(_ group: NearbyMapRouteGroup) {
        if selectedRouteGroupId == group.id {
            withAnimation(.spring(response: 0.3)) {
                clearRouteSelection()
            }
            routeFitToken += 1
            return
        }
        withAnimation(.spring(response: 0.3)) {
            dismissVehicleSelection()
            selectedNetwork = nil
            selectedRouteGroupId = group.id
        }
        let dirIdx = routeDirectionIndices[group.id] ?? 0
        let dir = group.directions.isEmpty
            ? 0
            : group.directions[min(dirIdx, group.directions.count - 1)].directionId
        routeFitToken += 1
        Task {
            await vm.loadRouteShape(for: group, directionId: dir)
            routeFitToken += 1
        }
    }

    private func handleNearbyLineBusTap(_ group: NearbyMapRouteGroup) {
        Task { await openNearbyLineVehiclePanel(group) }
    }

    /// Icône bus : ferme le sheet lignes, panneau « Vers … » (pas la timeline arrêts).
    private func openNearbyLineVehiclePanel(_ group: NearbyMapRouteGroup) async {
        let dirIdx = routeDirectionIndices[group.id] ?? 0
        let safeDirIdx = min(dirIdx, max(group.directions.count - 1, 0))
        let dirId = group.directions.isEmpty ? 0 : group.directions[safeDirIdx].directionId

        if selectedRouteGroupId != group.id || vm.selectedRouteVehicles.isEmpty {
            await vm.loadRouteShape(for: group, directionId: dirId)
        }

        let vehicle = vm.selectedRouteVehicles.first { v in
            SupabaseService.routeIdsMatch(v.routeId, group.routeId) && !v.isVeryStale
        } ?? vm.selectedRouteVehicles.first(where: { !$0.isVeryStale })

        await MainActor.run {
            selectedRouteGroupId = nil
            vm.clearRouteHighlight()
            syncNearbyLinesSheetPresentation()
        }

        if let vehicle {
            let selection = SelectedInteractiveVehicle(vehicle)
            await MainActor.run {
                withAnimation(.spring(response: 0.3)) {
                    selectedStop = nil
                    selectedNetwork = nil
                    selectedVehicle = selection
                    vehicleStopsSheet = nil
                    restoreNearbyLinesSheetOnVehicleDismiss = true
                    primeSelectedVehicleTripOverlay(for: vehicle)
                    focusMapOnSelectedVehicle(vehicle)
                }
            }
            await loadSelectedVehicleDetails(vehicle)
            return
        }

        await openStopScheduleForNearbyLine(group, directionId: dirId)
    }

    private func openStopScheduleForNearbyLine(
        _ group: NearbyMapRouteGroup,
        directionId: Int
    ) async {
        let stop = busStopForNearbyLine(group, directionId: directionId)
        await MainActor.run {
            withAnimation(.spring(response: 0.3)) {
                dismissVehicleSelection()
                selectedRouteGroupId = nil
                vm.clearRouteHighlight()
                syncNearbyLinesSheetPresentation()
                selectedStop = stop
                selectedStopCity = vm.cityLabel(for: stop)
                showStopSchedule = true
            }
        }
        await enrichSelectedStopCity(stop)
    }

    private func busStopForNearbyLine(
        _ group: NearbyMapRouteGroup,
        directionId: Int
    ) -> BusStop {
        let targetId = group.stopId(for: directionId)
        if group.stop.stopId == targetId { return group.stop }
        return vm.collocatedStops(for: group.stop).first { $0.stopId == targetId } ?? group.stop
    }

    @ViewBuilder
    private func nearbyLinesArrivalCell(
        arrival: NearbyRouteArrivalInfo?,
        groupId: String
    ) -> some View {
        if let arrival {
            HStack(spacing: 3) {
                if arrival.hasConnectedVehicle {
                    Circle()
                        .fill(arrival.departureAccentColor)
                        .frame(width: 5, height: 5)
                }
                VStack(alignment: .trailing, spacing: 0) {
                    if arrival.isAtStop || arrival.isApproaching {
                        Text("<1")
                            .font(.subheadline.weight(.bold))
                            .monospacedDigit()
                        Text(arrival.isAtStop ? "Quai" : "Approche")
                            .font(.system(size: 9))
                            .foregroundStyle(Color(.secondaryLabel))
                    } else if arrival.showsClockTime, let clock = arrival.preferredDepartureClock {
                        Text(clock)
                            .font(.subheadline.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(arrival.departureAccentColor)
                    } else {
                        Text(arrival.minutes == 0 ? "<1" : "\(arrival.minutes)")
                            .font(.subheadline.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(arrival.departureAccentColor)
                            .contentTransition(.numericText(countsDown: true))
                        Text("min")
                            .font(.system(size: 9))
                            .foregroundStyle(Color(.secondaryLabel))
                    }
                }
            }
        } else if vm.pendingArrivalGroupIds.contains(groupId) {
            ProgressView()
                .controlSize(.small)
        } else {
            Text("—")
                .font(.caption.weight(.medium))
                .foregroundStyle(Color(.tertiaryLabel))
                .accessibilityLabel("Aucun passage prévu")
        }
    }

    /// Libellé destination : headsign du prochain bus, sauf si redondant avec le nom d'arrêt (ex. Gare).
    private func nearbyLinesDestinationLabel(
        group: NearbyMapRouteGroup,
        direction: RouteDirection,
        arrival: NearbyRouteArrivalInfo?
    ) -> String? {
        guard arrival != nil else { return nil }

        if let raw = arrival?.tripHeadsign?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            let headsign = Self.formatTripHeadsignLabel(raw)
            if !Self.isStopLikeDestination(headsign, stopName: group.stop.stopName) {
                return headsign
            }
        }

        guard Self.isMeaningfulRouteDirectionLabel(direction, stopName: group.stop.stopName) else {
            return nil
        }
        return direction.displayName
    }

    private static func formatTripHeadsignLabel(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("<"), s.hasSuffix(">"), s.count >= 2 {
            s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s
    }

    private static func isStopLikeDestination(_ label: String, stopName: String) -> Bool {
        let a = InteractivePlanViewModel.normalizedHeadsignLabel(label)
        let b = InteractivePlanViewModel.normalizedHeadsignLabel(stopName)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b || a.contains(b) || b.contains(a) { return true }
        if InteractivePlanSearchResult.isLikelyFacilityLabel(label),
           InteractivePlanSearchResult.isLikelyFacilityLabel(stopName) {
            let aWords = Set(a.split(whereSeparator: \.isWhitespace).map(String.init))
            let bWords = Set(b.split(whereSeparator: \.isWhitespace).map(String.init))
            if !aWords.isDisjoint(with: bWords) { return true }
        }
        return false
    }

    private static func isMeaningfulRouteDirectionLabel(
        _ direction: RouteDirection,
        stopName: String
    ) -> Bool {
        let display = direction.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !display.isEmpty else { return false }
        let lower = display.lowercased()
        if lower == "direction" || lower.hasPrefix("direction aller") || lower.hasPrefix("direction retour") {
            return false
        }
        if isStopLikeDestination(display, stopName: stopName) { return false }
        if !direction.terminusNames.isEmpty,
           direction.terminusNames.allSatisfy({ isStopLikeDestination($0, stopName: stopName) }) {
            return false
        }
        return true
    }

    private func cycleRouteDirection(
        for group: NearbyMapRouteGroup,
        forward: Bool,
        reloadShape: Bool = true
    ) {
        guard group.directions.count > 1 else { return }
        let current = routeDirectionIndices[group.id] ?? 0
        let count = group.directions.count
        var next = current
        for step in 1...count {
            let candidate = forward
                ? (current + step) % count
                : (current - step + count) % count
            let dirId = group.directions[candidate].directionId
            if vm.directionalArrivals["\(group.id)|\(dirId)"] != nil {
                next = candidate
                break
            }
        }
        guard next != current || vm.directionalArrivals["\(group.id)|\(group.directions[next].directionId)"] != nil else {
            return
        }
        routeDirectionIndices[group.id] = next
        guard reloadShape else { return }
        selectedRouteGroupId = group.id
        let dir = group.directions[min(next, group.directions.count - 1)].directionId
        routeFitToken += 1
        Task {
            await vm.loadRouteShape(for: group, directionId: dir)
            routeFitToken += 1
        }
    }

    // MARK: - Top bar (recherche, safe area — retour = barre système)

    private var topSearchBar: some View {
        HStack(alignment: .center, spacing: 8) {
            stopSearchField

            Button { focusOnUserLocation() } label: {
                Image(systemName: vm.isFollowingUserLocation ? "location.fill" : "location")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 42, height: 42)
                    .background(
                        vm.isFollowingUserLocation ? Color.green : Color.accentColor,
                        in: Circle()
                    )
                    .shadow(
                        color: (vm.isFollowingUserLocation ? Color.green : Color.accentColor).opacity(0.4),
                        radius: 6,
                        y: 3
                    )
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(vm.isFollowingUserLocation ? "Lignes autour de ma position" : "Me localiser")
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 4)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: vm.focusNearestRouteStop?.stopId)
    }

    private var stopSearchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)

            TextField("Arrêt ou adresse", text: $stopSearchQuery)
                .focused($isStopSearchFocused)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .font(.subheadline)
                .submitLabel(.search)
                .onSubmit { Task { await handleSearchSubmit() } }
                .onChange(of: stopSearchQuery) { newValue in
                    let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        vm.clearSearchResults()
                    } else {
                        vm.scheduleSearch(query: newValue, userLocation: searchUserCoordinate)
                    }
                }

            if vm.isSearchLoading {
                ProgressView()
                    .controlSize(.small)
            } else if !stopSearchQuery.isEmpty {
                Button { clearStopSearch() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Effacer la recherche")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.1), radius: 6, y: 2)
    }

    @ViewBuilder
    private var stopSearchResultsPanel: some View {
        let trimmed = stopSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasAddresses = !vm.searchAddressResults.isEmpty
        let hasStops = !vm.searchStopResults.isEmpty
        let addressesFirst = hasAddresses && hasStops
            && !vm.searchPrioritizesStops
            && (InteractivePlanViewModel.looksLikeAddressQuery(trimmed)
                || InteractivePlanViewModel.looksLikeEstablishmentQuery(trimmed))
        let addressSectionTitle = InteractivePlanViewModel.looksLikeEstablishmentQuery(trimmed)
            ? "Établissements"
            : "Adresses"
        Group {
            if vm.isSearchLoading && !hasAddresses && !hasStops {
                stopSearchHint("Recherche…")
            } else if !hasAddresses && !hasStops {
                stopSearchHint("Aucun résultat pour « \(trimmed) ».")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if addressesFirst {
                            stopSearchAddressesSection
                        }
                        if hasAddresses && !addressesFirst {
                            searchResultsSectionHeader(addressSectionTitle)
                            stopSearchAddressesSection
                        }
                        if hasStops {
                            if hasAddresses {
                                searchResultsSectionHeader("Arrêts")
                            }
                            stopSearchStopsSection
                        }
                    }
                }
                .frame(maxHeight: 360)
            }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
    }

    @ViewBuilder
    private var stopSearchStopsSection: some View {
        ForEach(vm.searchStopResults) { result in
            Button {
                selectSearchStopResult(result)
            } label: {
                stopSearchResultRow(result)
            }
            .buttonStyle(.borderless)
        }
    }

    private func stopSearchResultRow(_ result: InteractivePlanSearchResult) -> some View {
        let group = vm.collocatedStops(for: result.stop)
        let networks = uniqueNetworks(in: group)
        let isMulti = group.count > 1 || networks.count > 1
        let city = vm.displayCity(for: result)

        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: isMulti ? "arrow.triangle.branch" : "mappin.and.ellipse")
                .font(.system(size: 14))
                .foregroundColor(isMulti ? Color(.systemTeal) : Color(.secondaryLabel))
                .frame(width: 22)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(result.displayStopName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Color(.label))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let city, !city.isEmpty, city != result.displayStopName {
                    Text(city)
                        .font(.system(size: 10.5).italic())
                        .foregroundColor(Color(.tertiaryLabel))
                        .lineLimit(1)
                } else if !result.subtitle.isEmpty {
                    Text(result.subtitle)
                        .font(.caption)
                        .foregroundColor(Color(.secondaryLabel))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let meters = result.distanceMeters {
                Text(formatDistance(meters))
                    .font(.caption.weight(.medium))
                    .foregroundColor(Color(.secondaryLabel))
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var stopSearchAddressesSection: some View {
        ForEach(vm.searchAddressResults) { address in
            Button {
                Task { await selectAddressSuggestion(address) }
            } label: {
                addressSearchResultRow(address)
            }
            .buttonStyle(.borderless)
        }
    }

    private func searchResultsSectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundColor(Color(.tertiaryLabel))
            .textCase(.uppercase)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 4)
    }

    private func addressSearchResultRow(_ address: InteractivePlanAddressSuggestion) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: address.isEstablishment ? "building.2.fill" : "house.fill")
                .font(.system(size: 14))
                .foregroundColor(Color(.systemIndigo))
                .frame(width: 22)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(address.title)
                    .font(.callout.weight(.medium))
                    .foregroundColor(Color(.label))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(address.subtitle)
                    .font(.caption)
                    .foregroundColor(Color(.secondaryLabel))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }

    private func stopSearchHint(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundColor(Color(.secondaryLabel))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
    }

    private var mapZoomControlsCompact: some View {
        VStack(spacing: 0) {
            Button {
                zoomIn = true
                zoomToken += 1
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.primary)
                    .frame(width: 42, height: 36)
            }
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
                    .frame(width: 42, height: 36)
            }
            .accessibilityLabel("Zoom arrière")
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
    }

    private func clearStopSearch() {
        stopSearchQuery = ""
        isStopSearchFocused = false
        vm.clearSearchResults(clearAddressPin: true)
    }

    /// Sélection arrêt / adresse → carte centrée, arrêt surligné, sheet « lignes à proximité ».
    private func activateNearbyLinesModal(at result: InteractivePlanSearchResult) {
        withAnimation(.spring(response: 0.3)) {
            dismissVehicleSelection()
            selectedNetwork = nil
            clearRouteSelection()
            selectedStop = nil
            selectedStopCity = nil
        }
        let coord = CLLocationCoordinate2D(latitude: result.stop.stopLat, longitude: result.stop.stopLon)
        vm.resetUserBrowsingMap()
        vm.suppressNextNearbyRefresh(for: coord)
        vm.focusSearchNearbyLines(at: coord, anchorStop: result.stop)
        centerMapOnStop(result.stop)
        nearbySheetDetent = .height(Self.nearbySheetPeekDetentHeight)
        nearbyLinesSheetPresented = true
    }

    private func selectSearchStopResult(_ result: InteractivePlanSearchResult) {
        activateNearbyLinesModal(at: result)
        clearStopSearch()
    }

    private func selectAddressSuggestion(_ address: InteractivePlanAddressSuggestion) async {
        vm.retainedAddressPin = address
        vm.highlightedAddressPinId = address.id
        vm.pinNearbyLinesFocus(to: address.coordinate, anchorStopId: nil)
        centerRegionMeters = 900
        centerOnCoordinate = address.coordinate
        centerOnToken += 1
        stopSearchQuery = ""
        isStopSearchFocused = false
        vm.clearSearchResults(clearAddressPin: false)
        if address.isEstablishment,
           let hub = await vm.nearestEstablishmentStop(to: address, userLocation: searchUserCoordinate) {
            activateNearbyLinesModal(at: hub)
            return
        }
        if let nearest = await vm.nearestStop(to: address, userLocation: searchUserCoordinate) {
            activateNearbyLinesModal(at: nearest)
            return
        }
        PlanSearchLog.info("adresse sans arrêt proche — pin adresse conservé")
    }

    /// Touche « Chercher » : adresse → arrêt le plus proche, sinon premier arrêt trouvé.
    private func handleSearchSubmit() async {
        let trimmed = stopSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if vm.isSearchLoading {
            try? await Task.sleep(nanoseconds: 400_000_000)
        }

        if vm.searchPrioritizesStops, let stop = vm.searchStopResults.first {
            selectSearchStopResult(stop)
            return
        }

        if let stop = vm.searchStopResults.first {
            selectSearchStopResult(stop)
            return
        }

        if InteractivePlanViewModel.looksLikeAddressQuery(trimmed),
           let address = vm.searchAddressResults.first {
            await selectAddressSuggestion(address)
            return
        }

        if let address = vm.searchAddressResults.first {
            await selectAddressSuggestion(address)
        }
    }

    /// Position pour trier les résultats : GPS live, puis mode « me localiser », sinon centre carte.
    private var searchUserCoordinate: CLLocationCoordinate2D? {
        if let live = locationService.location?.coordinate { return live }
        if vm.isFollowingUserLocation, let pinned = vm.pinnedLinesCoordinate { return pinned }
        return nil
    }

    private func centerMapOnStop(_ stop: BusStop) {
        centerRegionMeters = 900
        centerOnCoordinate = CLLocationCoordinate2D(latitude: stop.stopLat, longitude: stop.stopLon)
        centerOnToken += 1
    }

    private func enrichSelectedStopCity(_ stop: BusStop) async {
        let current = selectedStopCity?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasTrustedCity = current.map {
            !$0.isEmpty
                && $0 != stop.stopName
                && !InteractivePlanSearchResult.isLikelyFacilityLabel($0)
        } ?? false
        if hasTrustedCity { return }

        let rpcCity: String? = try? await SupabaseService.shared.rpcOne(
            "get_city_at_point",
            params: ["p_lat": stop.stopLat, "p_lon": stop.stopLon]
        )
        if let city = rpcCity?.trimmingCharacters(in: .whitespacesAndNewlines),
           !city.isEmpty,
           city != stop.stopName,
           !InteractivePlanSearchResult.isLikelyFacilityLabel(city) {
            selectedStopCity = city
        }
    }

    // MARK: - Stop & Network footer (plan interactif réseau)

    private func dismissSelectionFooter() {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
            selectedStop = nil
            selectedStopCity = nil
            selectedNetwork = nil
            clearRouteSelection()
        }
    }

    private func selectionFooterCloseButton() -> some View {
        Button(action: dismissSelectionFooter) {
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
                .background(Color(.systemGray5).opacity(0.75), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Fermer")
    }

    private func stopFooter(_ stop: BusStop, safeBottom: CGFloat) -> some View {
        let group = vm.collocatedStops(for: stop)
        let networks = uniqueNetworks(in: group)
        let isMulti = group.count > 1 || networks.count > 1
        let footerDisplay = InteractivePlanSearchResult.parsedDisplay(
            stopName: stop.stopName,
            city: selectedStopCity,
            allowNameInference: !GTFSAppSource.isEnabled(networkId: stop.networkId)
        )

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(footerDisplay.name)
                        .font(.title3.weight(.bold))
                        .lineLimit(2)
                    if let city = footerDisplay.city, !city.isEmpty {
                        Text(city)
                            .font(.system(size: 11).italic())
                            .foregroundStyle(Color(.tertiaryLabel))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                selectionFooterCloseButton()
            }

            if isMulti {
                Text("\(group.count) arrêt\(group.count > 1 ? "s" : "") · \(networks.count) réseau\(networks.count > 1 ? "x" : "")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    Text(vm.networkName(for: stop.networkId))
                        .font(.caption.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.purple.opacity(0.14), in: Capsule())
                    if let code = stop.stopCode, !code.isEmpty {
                        Text("Code \(code)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }

            Button {
                showStopSchedule = true
            } label: {
                Text("Voir les horaires")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)
            .tint(.purple)
            .padding(.top, 2)
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 16 + safeBottom)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            UnevenRoundedRectangle(
                topLeadingRadius: Self.stopFooterCornerRadius,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: Self.stopFooterCornerRadius,
                style: .continuous
            )
            .fill(Color(.systemBackground))
            .ignoresSafeArea(edges: .bottom)
        )
        .shadow(color: .black.opacity(0.14), radius: 16, y: -6)
    }

    private func networkFooter(_ network: BusNetwork, safeBottom: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Text(network.networkName)
                    .font(.title3.weight(.bold))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                selectionFooterCloseButton()
            }

            if !network.agencyName.isEmpty, network.agencyName != "Inconnu" {
                Text(network.agencyName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if let region = network.region, !region.isEmpty {
                Text(region)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Button {
                showNetworkLines = true
            } label: {
                Text("Voir le réseau")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)
            .tint(.purple)
            .padding(.top, 2)
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 16 + safeBottom)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            UnevenRoundedRectangle(
                topLeadingRadius: Self.stopFooterCornerRadius,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: Self.stopFooterCornerRadius,
                style: .continuous
            )
            .fill(Color(.systemBackground))
            .ignoresSafeArea(edges: .bottom)
        )
        .shadow(color: .black.opacity(0.14), radius: 16, y: -6)
    }

    // MARK: - Helpers

    private func errorBanner(_ message: String) -> some View {
        VStack(spacing: 8) {
            Text(message)
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Réessayer") {
                Task { await vm.load(force: true) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 18)
    }

    private func uniqueNetworks(in stops: [BusStop]) -> [BusNetwork] {
        var seen = Set<String>()
        var result: [BusNetwork] = []
        for stop in stops {
            let key = InteractivePlanViewModel.sourceNetworkKey(stop.networkId)
            guard seen.insert(key).inserted else { continue }
            if let network = vm.network(for: stop.networkId) {
                result.append(network)
            }
        }
        return result.sorted {
            $0.networkName.localizedCaseInsensitiveCompare($1.networkName) == .orderedAscending
        }
    }

    private func initializeFromLocation(_ location: CLLocation) {
        guard !hasInitializedFromLocation else { return }
        hasInitializedFromLocation = true
        vm.resetUserBrowsingMap()
        vm.suppressNextNearbyRefresh(for: location.coordinate)
        requestMapCenter(on: location.coordinate)
        vm.refreshNearbyLines(around: location.coordinate, force: true)
    }

    private func centerMapOnUserLocation(_ location: CLLocation) {
        nearbySheetDetent = .height(Self.nearbySheetPeekDetentHeight)
        vm.clearNearbyLinesFocusPin()
        vm.pinnedLinesCoordinate = location.coordinate
        vm.resetUserBrowsingMap()
        vm.suppressNextNearbyRefresh(for: location.coordinate)
        requestMapCenter(on: location.coordinate)
        withAnimation(.easeInOut(duration: 0.2)) {
            selectedStop = nil
            selectedNetwork = nil
        }
        vm.refreshNearbyLines(around: location.coordinate, force: true)
        vm.markGPSTrackingRefreshed(at: location.coordinate)
        syncNearbyLinesSheetPresentation()
    }

    private func requestMapCenter(
        on coordinate: CLLocationCoordinate2D,
        regionMeters: CLLocationDistance = 1200
    ) {
        centerRegionMeters = regionMeters
        centerOnCoordinate = coordinate
        centerOnToken += 1
    }

    private func focusOnUserLocation() {
        locationService.requestWhenInUseAuthorizationIfNeeded()
        locationService.startUpdating()

        if let userLocation = locationService.location {
            centerMapOnUserLocation(userLocation)
        } else {
            pendingUserLocationCenter = true
            locationService.requestSingleLocation()
        }
    }

    private func focusMapOnSelectedVehicle(_ vehicle: ActiveVehiclePosition) {
        guard let coordinate = vehicle.coordinate else { return }
        centerRegionMeters = Self.vehicleFocusSpanMeters
        centerOnCoordinate = coordinate
        centerOnToken += 1
    }

    private func dismissVehicleSelection() {
        let restoreLines = restoreNearbyLinesSheetOnVehicleDismiss
        restoreNearbyLinesSheetOnVehicleDismiss = false
        withAnimation(.spring(response: 0.3)) {
            selectedVehicle = nil
            vehicleStopsSheet = nil
            clearSelectedVehicleTripOverlay()
        }
        if restoreLines {
            nearbyLinesSheetPresented = true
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

    private func vehicleDestinationTitle(for vehicle: ActiveVehiclePosition) -> String {
        if let lastStop = selectedVehicleStops.last?.stopName, !lastStop.isEmpty {
            return "Vers \(lastStop)"
        }
        if let longName = vm.routeLongName(for: vehicle), !longName.isEmpty {
            return "Vers \(longName)"
        }
        if vehiclePanelLoading { return "Vers …" }
        let shortName = vm.routeShortName(for: vehicle)
        if !shortName.isEmpty, shortName != "—" {
            return "Vers \(shortName)"
        }
        return "Vers …"
    }

    private func vehicleTimestampLabel(_ vehicle: ActiveVehiclePosition) -> String {
        if vehicle.isApproximate { return "Position approximative" }
        guard let ts = vehicle.timestamp,
              let secs = Double(ts.trimmingCharacters(in: .whitespaces)) else { return "Temps réel" }
        let elapsed = Int(-Date(timeIntervalSince1970: secs).timeIntervalSinceNow)
        if elapsed < 10 { return "À l'instant" }
        if elapsed < 60 { return "Il y a \(elapsed)s" }
        if elapsed < 3600 { return "Il y a \(elapsed / 60) min" }
        return "Temps réel"
    }

    private func vehicleSelectionFooter(_ vehicle: ActiveVehiclePosition) -> some View {
        let accent = vm.routeColor(for: vehicle).darken(by: 0.12)
        let destinationTitle = vehicleDestinationTitle(for: vehicle)
        let vehicleLabel = vehicle.vehicleLabel ?? vehicle.vehicleId
        let brand = selectedVehicleDetails?.brandModelLabel
        let timestamp = vehicleTimestampLabel(vehicle)

        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 10) {
                Text(destinationTitle)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(accent)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                vehicleSelectionFooterCloseButton()
            }

            HStack(spacing: 4) {
                Circle().fill(vehicle.isApproximate ? Color.orange : .green).frame(width: 5, height: 5)
                Text(timestamp)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(vehicle.isApproximate ? Color.orange : .green)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background((vehicle.isApproximate ? Color.orange : Color.green).opacity(0.1), in: Capsule())
            .padding(.top, 2)

            if vehicleLabel != nil || brand != nil {
                HStack(spacing: 6) {
                    if let vehicleLabel {
                        VehicleNumberBadge(number: vehicleLabel)
                    }
                    if let brand {
                        Text(brand).font(.caption)
                            .foregroundStyle(Color(.secondaryLabel))
                    }
                }
            } else if vehiclePanelLoading {
                Text("Chargement…")
                    .font(.caption)
                    .foregroundStyle(Color(.tertiaryLabel))
            }

            Button {
                guard let selection = selectedVehicle else { return }
                vehicleStopsSheet = selection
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
                .background(accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.top, 12)
            .accessibilityLabel("Voir le trajet")
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            UnevenRoundedRectangle(
                topLeadingRadius: Self.stopFooterCornerRadius,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: Self.stopFooterCornerRadius,
                style: .continuous
            )
            .fill(Color(.systemBackground))
            .ignoresSafeArea(edges: .bottom)
        )
        .shadow(color: .black.opacity(0.14), radius: 16, y: -6)
    }

    private func primeSelectedVehicleTripOverlay(for vehicle: ActiveVehiclePosition) {
        selectedVehicleTripStops = []
        selectedVehicleTripShapes = []
        routeFitToken += 1
    }

    private func applySelectedVehicleTripMapOverlay(
        stops: [VehicleStopRow],
        tripShapes: [[CLLocationCoordinate2D]]
    ) {
        let tripStops = mapStopsFromVehicleRows(stops)
        guard !tripStops.isEmpty else {
            clearSelectedVehicleTripOverlay()
            return
        }
        selectedVehicleTripStops = tripStops
        if !tripShapes.isEmpty {
            selectedVehicleTripShapes = tripShapes
        } else if tripStops.count >= 2 {
            selectedVehicleTripShapes = [tripStops.map(\.coordinate)]
        } else {
            selectedVehicleTripShapes = []
        }
        routeFitToken += 1
    }

    private func clearSelectedVehicleTripOverlay() {
        selectedVehicleTripStops = []
        selectedVehicleTripShapes = []
    }

    private func mapStopsFromVehicleRows(_ rows: [VehicleStopRow]) -> [MapStopItem] {
        rows.compactMap { row in
            guard let lat = row.lat, let lon = row.lon else { return nil }
            return MapStopItem(
                stopId: row.stopId ?? "",
                stopName: row.stopName,
                city: row.city,
                stopLat: lat,
                stopLon: lon,
                stopSequence: row.sequence,
                cityIsExplicit: (selectedVehicle?.vehicle.networkId).map { GTFSAppSource.isEnabled(networkId: $0) }
            )
        }
    }

    private func refreshPublishedVehiclePanel() {
        selectedVehicleLoadGeneration &+= 1
        selectedVehicleStops = []
        selectedVehicleTripStops = []
        selectedVehicleTripShapes = []
        selectedVehicleRealtime = nil
        if let selection = selectedVehicle {
            Task { await loadSelectedVehicleDetails(selection.vehicle) }
        }
    }

    private func loadSelectedVehicleDetails(_ vehicle: ActiveVehiclePosition) async {
        selectedVehicleLoadGeneration &+= 1
        let generation = selectedVehicleLoadGeneration
        let live = vm.liveVehicle(matching: vehicle)
        selectedVehicleStops = []
        selectedVehicleDetails = nil
        selectedVehicleRealtime = nil
        vehiclePanelLoading = true
        defer { if generation == selectedVehicleLoadGeneration { vehiclePanelLoading = false } }

        let tripId = live.tripId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let routeId = live.routeId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? live.routeId!
            : (vm.selectedRouteId ?? "")
        let networkCandidates = vm.networkIdCandidates(for: live)
        async let stopsTask: [VehicleStopRow] = {
            guard !tripId.isEmpty else { return [] }
            for networkId in networkCandidates {
                let rows = await SupabaseService.shared.fetchTripStopTimes(
                    networkId: networkId,
                    tripId: tripId,
                    routeId: routeId.isEmpty ? nil : routeId
                )
                if !rows.isEmpty { return rows }
            }
            return []
        }()
        async let detailsTask: VehicleDetails? = {
            guard let vid = live.vehicleId, !vid.isEmpty else { return nil }
            for networkId in networkCandidates {
                if let details = await SupabaseService.shared.fetchVehicleDetails(
                    networkId: networkId, vehicleId: vid
                ) {
                    return details
                }
            }
            return nil
        }()

        let stops = await stopsTask
        guard !Task.isCancelled, generation == selectedVehicleLoadGeneration else { return }
        let scheduledForRT = stops.map { row -> StopTimeEntry in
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

        async let shapeTask: [[CLLocationCoordinate2D]] = {
            guard !tripId.isEmpty else { return [] }
            for networkId in networkCandidates {
                let shapes = await SupabaseService.shared.fetchTripShape(
                    networkId: networkId,
                    tripId: tripId,
                    routeId: routeId.isEmpty ? nil : routeId,
                    routeShortName: vm.routeShortName(for: live)
                )
                if !shapes.isEmpty { return shapes }
            }
            return []
        }()
        async let realtimeTask: TripRealtimeSnapshot? = {
            guard !routeId.isEmpty else { return nil }
            for networkId in networkCandidates {
                do {
                    if try await GTFSAppSource.resolve(networkId: networkId) {
                        return await PublishedGTFSMapRealtime.snapshot(networkId: networkId, tripId: tripId, stops: scheduledForRT)
                    }
                } catch { return nil }
                if let snapshot = await VehicleRealtimeService.fetchTripRealtime(
                    networkId: networkId,
                    routeId: routeId,
                    tripId: live.tripId,
                    scheduledStopTimes: scheduledForRT
                ) {
                    return snapshot
                }
            }
            return nil
        }()

        let (tripShapes, details, rt) = await (shapeTask, detailsTask, realtimeTask)
        guard !Task.isCancelled, generation == selectedVehicleLoadGeneration else { return }
        selectedVehicleStops = stops
        selectedVehicleDetails = details
        selectedVehicleRealtime = rt
        applySelectedVehicleTripMapOverlay(stops: stops, tripShapes: tripShapes)
    }

    private func formatDistance(_ value: CLLocationDistance) -> String {
        if value > 999 {
            return String(format: "%.1f km", value / 1000)
        }
        return "\(Int(value.rounded())) m"
    }
}

// MARK: - Lifecycle modifiers (réduit la charge du type-checker sur `body`)

private struct InteractivePlanLifecycleModifier: ViewModifier {
    @ObservedObject var vm: InteractivePlanViewModel
    let scenePhase: ScenePhase
    let showTransitPanel: Bool
    @Binding var selectedRouteGroupId: String?
    @Binding var routeDirectionIndices: [String: Int]
    let selectedStopId: String?
    let selectedNetworkId: String?
    let isStopSearchPanelVisible: Bool
    let isStopSearchFocused: Bool
    let isStopSearchActive: Bool
    let onSyncNearbyLinesSheet: () -> Void
    let onAutoSelectDirections: () -> Void
    let onCycleMultiDirectionGroups: () -> Void

    func body(content: Content) -> some View {
        content
            .onDisappear {
                selectedRouteGroupId = nil
                vm.clearRouteHighlight()
                vm.stopAutoRefresh()
            }
            .onReceive(NotificationCenter.default.publisher(for: .gtfsPublishedDataDidChange)) { _ in
                Task { await vm.refreshPublishedData() }
            }
            .onChange(of: scenePhase) { phase in
                switch phase {
                case .active:
                    vm.startAutoRefresh()
                    vm.resumeSelectedRouteVehicleRefreshIfNeeded()
                default:
                    vm.stopAutoRefresh()
                    vm.stopSelectedRouteVehicleRefresh()
                }
            }
            .onChange(of: vm.nearbyRouteGroupIds) { ids in
                let valid = Set(ids)
                routeDirectionIndices = routeDirectionIndices.filter { valid.contains($0.key) }
                onAutoSelectDirections()
            }
            .onChange(of: vm.directionalArrivals.count) { _ in
                onAutoSelectDirections()
            }
            .onChange(of: vm.shouldShowTransitLineCards) { _ in
                onSyncNearbyLinesSheet()
            }
            .onChange(of: selectedStopId) { _ in onSyncNearbyLinesSheet() }
            .onChange(of: selectedNetworkId) { _ in onSyncNearbyLinesSheet() }
            .onChange(of: isStopSearchPanelVisible) { _ in onSyncNearbyLinesSheet() }
            .onChange(of: isStopSearchFocused) { focused in
                if !focused, !isStopSearchActive {
                    vm.clearSearchResults()
                }
            }
            .onAppear {
                vm.startAutoRefresh()
                onSyncNearbyLinesSheet()
            }
            .trackNativeScreen(NativeAppScreen.map.path)
            .onReceive(Timer.publish(every: 6, on: .main, in: .common).autoconnect()) { _ in
                guard showTransitPanel else { return }
                onCycleMultiDirectionGroups()
            }
    }
}

// MARK: - Nearby lines sheet style (aligné RouteMapView / véhicule)

private struct InteractiveNearbyLinesSheetStyle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.4, *) {
            content
                .presentationBackground(Color(.systemBackground))
                .presentationCornerRadius(24)
        } else {
            content
        }
    }
}

private extension View {
    @ViewBuilder
    func applyNearbySheetBackgroundInteraction() -> some View {
        if #available(iOS 16.4, *) {
            self.presentationBackgroundInteraction(.enabled)
        } else {
            self
        }
    }
}

// MARK: - ViewModel

struct NetworkMapSummary: Identifiable {
    var id: String { networkId }
    let networkId: String
    let networkName: String
    let latitude: Double
    let longitude: Double
    let stopCount: Int
    /// Rayon englobant des arrêts (~périmètre bus-connect).
    let coverageRadiusMeters: CLLocationDistance
}

struct NearbyBusStop: Identifiable {
    var id: String { stop.id }
    let stop: BusStop
    let distance: CLLocationDistance
}

struct NearbyBusNetwork: Identifiable {
    var id: String { network.networkId }
    let network: BusNetwork
    let latitude: Double
    let longitude: Double
    let distance: CLLocationDistance
}

/// Ligne à proximité du point central, avec ses directions.
struct NearbyMapRouteGroup: Identifiable {
    var id: String { "\(networkId)|\(routeId)" }
    let networkId: String
    let routeId: String
    let route: BusRoute
    let networkName: String
    let distance: CLLocationDistance
    let stop: BusStop
    let directions: [RouteDirection]
    /// Arrêt à interroger pour les horaires de chaque sens (ex. sens opposé hors cercle).
    let directionStopIds: [Int: String]

    init(
        networkId: String,
        routeId: String,
        route: BusRoute,
        networkName: String,
        distance: CLLocationDistance,
        stop: BusStop,
        directions: [RouteDirection],
        directionStopIds: [Int: String] = [:]
    ) {
        self.networkId = networkId
        self.routeId = routeId
        self.route = route
        self.networkName = networkName
        self.distance = distance
        self.stop = stop
        self.directions = directions
        self.directionStopIds = directionStopIds
    }

    func stopId(for directionId: Int) -> String {
        directionStopIds[directionId] ?? stop.stopId
    }

    func withDirections(_ directions: [RouteDirection]) -> NearbyMapRouteGroup {
        NearbyMapRouteGroup(
            networkId: networkId,
            routeId: routeId,
            route: route,
            networkName: networkName,
            distance: distance,
            stop: stop,
            directions: directions,
            directionStopIds: directionStopIds
        )
    }
}

struct NearbyRouteArrivalInfo: Equatable {
    let minutes: Int
    /// Bus GPS relié au trip_id (pas seulement un retard théorique snapshot).
    var hasConnectedVehicle: Bool = false
    /// Retard GTFS / temps réel en minutes (négatif = avance).
    var delayMinutes: Int = 0
    var isAtStop: Bool = false
    var isApproaching: Bool = false
    /// Destination affichée (trip_headsign), prioritaire sur le terminus GTFS.
    var tripHeadsign: String? = nil
    /// Heure effective « HH:mm » quand le passage est à plus d'une heure.
    var clockTime: String? = nil
    /// Horaire théorique (colonne Départ quand le temps réel diffère).
    var theoreticalClockTime: String? = nil
    /// Horaire estimé temps réel (colonne Départ).
    var effectiveClockTime: String? = nil

    /// Heure à afficher (effective, puis théorique GTFS).
    var preferredDepartureClock: String? {
        effectiveClockTime ?? clockTime ?? theoreticalClockTime
    }

    /// Passage à plus d'une heure → colonne en HH:mm (pas « X min »).
    var showsClockTime: Bool {
        minutes > 60 && preferredDepartureClock != nil
    }

    /// Couleur départ si bus connecté : vert à l'heure, orange avance, rouge retard ; sinon noir.
    var departureAccentColor: Color {
        guard hasConnectedVehicle else { return Color(.label) }
        if delayMinutes > 0 { return .red }
        if delayMinutes < 0 { return .orange }
        return .green
    }
}

private struct SelectedInteractiveVehicle: Identifiable {
    let id: String
    let vehicle: ActiveVehiclePosition

    init(_ vehicle: ActiveVehiclePosition) {
        self.id = vehicle.globalMapKey
        self.vehicle = vehicle
    }
}

/// Logs recherche plan interactif — filtre Xcode : `PlanSearch`
private enum PlanSearchLog {
    static func info(_ message: String) {
        print("[PlanSearch] \(message)")
    }
}

/// Recherche d’adresses limitée à la France (métropole + DOM via code pays FR).
private enum PlanAddressSearchFrance {
    static let searchRegion = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 46.603354, longitude: 2.213749),
        span: MKCoordinateSpan(latitudeDelta: 9.8, longitudeDelta: 10.5)
    )

    static let geocodeRegion: CLCircularRegion = {
        let region = CLCircularRegion(
            center: searchRegion.center,
            radius: 560_000,
            identifier: "plan-address-france"
        )
        region.notifyOnEntry = false
        region.notifyOnExit = false
        return region
    }()

    static func isFrenchPlacemark(_ placemark: CLPlacemark) -> Bool {
        if placemark.isoCountryCode?.uppercased() == "FR" { return true }
        guard let coordinate = placemark.location?.coordinate else { return false }
        return isCoordinateInFrance(coordinate)
    }

    static func isFrenchMapItem(_ item: MKMapItem) -> Bool {
        let placemark = item.placemark
        if placemark.countryCode?.uppercased() == "FR" { return true }
        return isCoordinateInFrance(placemark.coordinate)
    }

    /// Repère grossier France métropolitaine + Corse (le filtre pays FR prime quand disponible).
    static func isCoordinateInFrance(_ coordinate: CLLocationCoordinate2D) -> Bool {
        coordinate.latitude >= 41.0 && coordinate.latitude <= 51.5
            && coordinate.longitude >= -5.5 && coordinate.longitude <= 10.0
    }

    static func biasedSearchRegion(near coordinate: CLLocationCoordinate2D?) -> MKCoordinateRegion {
        guard let coordinate, isCoordinateInFrance(coordinate) else {
            return searchRegion
        }
        return MKCoordinateRegion(
            center: coordinate,
            latitudinalMeters: 120_000,
            longitudinalMeters: 120_000
        )
    }
}

/// Autocomplétion Apple Maps (jusqu’à 5 adresses).
@MainActor
private final class PlanAddressSearchCompleter: NSObject, MKLocalSearchCompleterDelegate {
    private let completer = MKLocalSearchCompleter()
    private var continuation: CheckedContinuation<[MKLocalSearchCompletion], Never>?
    private var debounceTask: Task<Void, Never>?

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest, .query]
        completer.region = PlanAddressSearchFrance.searchRegion
    }

    func updateRegion(_ region: MKCoordinateRegion) {
        completer.region = PlanAddressSearchFrance.isCoordinateInFrance(region.center)
            ? region
            : PlanAddressSearchFrance.searchRegion
    }

    func fetchCompletions(for query: String, limit: Int) async -> [MKLocalSearchCompletion] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else { return [] }
        let results = await withCheckedContinuation { cont in
            debounceTask?.cancel()
            continuation?.resume(returning: [])
            continuation = cont
            completer.queryFragment = trimmed
        }
        return Array(results.prefix(limit))
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        debounceTask?.cancel()
        debounceTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 320_000_000)
            guard !Task.isCancelled, let continuation else { return }
            self.continuation = nil
            continuation.resume(returning: completer.results)
        }
    }

    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        PlanSearchLog.info("MKLocalSearchCompleter ERREUR — \(error.localizedDescription)")
        debounceTask?.cancel()
        continuation?.resume(returning: [])
        continuation = nil
    }
}

/// Suggestion d’adresse ou d’établissement (Apple Maps).
struct InteractivePlanAddressSuggestion: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let coordinate: CLLocationCoordinate2D
    /// Hôpital, gare, collège, commerce… (pas une rue).
    let isEstablishment: Bool

    static func fromMapItem(_ item: MKMapItem) -> InteractivePlanAddressSuggestion? {
        guard PlanAddressSearchFrance.isFrenchMapItem(item) else { return nil }
        guard let coordinate = item.placemark.location?.coordinate else { return nil }
        let placemark = item.placemark
        let street = [placemark.subThoroughfare, placemark.thoroughfare]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let cityLine = [placemark.postalCode, placemark.locality]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let poiName = placemark.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let isEstablishment = item.pointOfInterestCategory != nil
            || (poiName.map { !$0.isEmpty && ($0.lowercased() != street.lowercased() || street.isEmpty) } ?? false)

        let title: String
        let subtitle: String
        if isEstablishment, let poiName, !poiName.isEmpty {
            title = poiName
            let addressLine = [street, cityLine].filter { !$0.isEmpty }.joined(separator: ", ")
            subtitle = placemark.title ?? (addressLine.isEmpty ? cityLine : addressLine)
        } else {
            title = street.isEmpty ? (poiName ?? cityLine) : street
            subtitle = placemark.title
                ?? [street, cityLine].filter { !$0.isEmpty }.joined(separator: ", ")
        }
        guard !title.isEmpty || !subtitle.isEmpty else { return nil }
        return InteractivePlanAddressSuggestion(
            id: suggestionId(coordinate: coordinate, title: title, subtitle: subtitle),
            title: title.isEmpty ? subtitle : title,
            subtitle: subtitle,
            coordinate: coordinate,
            isEstablishment: isEstablishment
        )
    }

    static func fromPlacemark(_ placemark: CLPlacemark) -> InteractivePlanAddressSuggestion? {
        guard PlanAddressSearchFrance.isFrenchPlacemark(placemark) else { return nil }
        guard let coordinate = placemark.location?.coordinate else { return nil }
        let street = [placemark.subThoroughfare, placemark.thoroughfare]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let cityLine = [placemark.postalCode, placemark.locality]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let title = street.isEmpty ? (placemark.name ?? cityLine) : street
        let subtitle = [street, cityLine].filter { !$0.isEmpty }.joined(separator: ", ")
        guard !title.isEmpty || !subtitle.isEmpty else { return nil }
        return InteractivePlanAddressSuggestion(
            id: suggestionId(coordinate: coordinate, title: title, subtitle: subtitle),
            title: title.isEmpty ? subtitle : title,
            subtitle: subtitle,
            coordinate: coordinate,
            isEstablishment: false
        )
    }

    private static func suggestionId(
        coordinate: CLLocationCoordinate2D,
        title: String,
        subtitle: String
    ) -> String {
        String(
            format: "%.4f|%.4f|%@",
            coordinate.latitude,
            coordinate.longitude,
            subtitle.isEmpty ? title : subtitle
        )
    }
}

/// Résultat de recherche arrêt (nom + ville affichée comme dans les horaires).
struct InteractivePlanSearchResult: Identifiable {
    let stop: BusStop
    let city: String?
    let displayStopName: String
    let distanceMeters: CLLocationDistance?
    /// Ligne sous le nom (ville, région ou réseau) — figée à la construction.
    let subtitle: String

    var id: String { stop.id }

    /// Ville seule pour l’affichage (sans région / réseau : « Creil, Oise » → « Creil »).
    static func normalizedCityLabel(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let comma = trimmed.firstIndex(of: ",") {
            trimmed = String(trimmed[..<comma]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let dash = trimmed.range(of: " - ") {
            trimmed = String(trimmed[..<dash.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !trimmed.isEmpty else { return nil }
        if trimmed == trimmed.uppercased(), trimmed.count > 2 {
            return trimmed.localizedCapitalized
        }
        return trimmed
    }

    /// Sépare ville / nom d’arrêt (« Creil » + « Gare Départ », pas « Gare SNCF » + « Départ »).
    static func parsedDisplay(stopName: String, city: String?, allowNameInference: Bool = true) -> (name: String, city: String?) {
        let trimmedStop = stopName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCity: String? = {
            guard let city else { return nil }
            let trimmed = city.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }()

        if !allowNameInference {
            if let trimmedCity, trimmedStop.lowercased().hasPrefix("\(trimmedCity.lowercased()) - ") {
                let rest = String(trimmedStop.dropFirst(trimmedCity.count + 3)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !rest.isEmpty { return (rest, trimmedCity) }
            }
            return (trimmedStop, trimmedCity)
        }

        if let trimmedCity, !isLikelyFacilityLabel(trimmedCity) {
            let prefix = "\(trimmedCity) - "
            if trimmedStop.lowercased().hasPrefix(prefix.lowercased()) {
                let name = String(trimmedStop.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty {
                    return (name, trimmedCity)
                }
            }
            if trimmedCity.lowercased() != trimmedStop.lowercased() {
                let name = displayNameFromFacilityPattern(trimmedStop)?.name ?? trimmedStop
                return (name, trimmedCity)
            }
        }

        if let facility = displayNameFromFacilityPattern(trimmedStop) {
            return (facility.name, trimmedCity ?? facility.inferredCity)
        }

        if trimmedCity == nil {
            let parts = trimmedStop.components(separatedBy: " - ")
            if parts.count >= 2 {
                let leading = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                let trailing = parts.dropFirst().joined(separator: " - ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !leading.isEmpty, !trailing.isEmpty, isLikelyCityLabel(leading) {
                    return (trailing, leading)
                }
            }
        }

        return (trimmedStop, trimmedCity)
    }

    /// « Gare SNCF - Départ » → nom « Gare Départ » (sans ville).
    private static func displayNameFromFacilityPattern(
        _ stopName: String
    ) -> (name: String, inferredCity: String?)? {
        let parts = stopName.components(separatedBy: " - ")
        guard parts.count == 2 else { return nil }
        let leading = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        let trailing = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !leading.isEmpty, !trailing.isEmpty, isLikelyFacilityLabel(leading) else { return nil }
        let facilityWord = leading.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? leading
        return ("\(facilityWord) \(trailing)", nil)
    }

    static func isLikelyFacilityLabel(_ text: String) -> Bool {
        let lower = text.lowercased()
        let prefixes = [
            "gare", "station", "arrêt", "arret", "terminus", "pôle", "pole",
            "échangeur", "echangeur", "halte"
        ]
        return prefixes.contains { lower.hasPrefix($0) }
    }

    private static func isLikelyCityLabel(_ text: String) -> Bool {
        !isLikelyFacilityLabel(text)
    }
}

@MainActor
final class InteractivePlanViewModel: ObservableObject {
    nonisolated static func sourceNetworkKey(_ raw: String) -> String {
        GTFSAppSource.isEnabled(networkId: raw) ? raw : SupabaseService.normalizedNetworkId(raw)
    }

    @Published var stops: [BusStop] = []
    @Published var networks: [BusNetwork] = []
    @Published var networksById: [String: BusNetwork] = [:]
    @Published var networkSummaries: [NetworkMapSummary] = []
    @Published var isLoading = false
    @Published var error: String?
    @Published private(set) var vehicleRouteColors: [String: Color] = [:]
    @Published private(set) var vehicleRouteNames: [String: String] = [:]
    @Published private(set) var vehicleRouteLongNames: [String: String] = [:]
    @Published private(set) var vehicleRouteTypes: [String: Int] = [:]
    @Published private(set) var vehicleTypesMap: [String: String] = [:]
    @Published private(set) var vehicleRouteMetadataRevision = 0
    @Published private(set) var nearbyRouteGroups: [NearbyMapRouteGroup] = []
    @Published private(set) var routeArrivals: [String: NearbyRouteArrivalInfo] = [:]
    /// Arrivals keyed by "\(groupId)|\(directionId)" — one entry per direction per route
    @Published private(set) var directionalArrivals: [String: NearbyRouteArrivalInfo] = [:]
    @Published private(set) var pendingArrivalGroupIds: Set<String> = []
    @Published private(set) var isLoadingNearbyLines = false
    @Published private(set) var isLoadingSearchStops = false
    @Published private(set) var searchStopResults: [InteractivePlanSearchResult] = []
    @Published private(set) var searchAddressResults: [InteractivePlanAddressSuggestion] = []
    /// Vrai quand la requête correspond clairement à un nom d’arrêt (adresses masquées / en second).
    @Published private(set) var searchPrioritizesStops = false
    private var lastSearchQuery = ""
    @Published var highlightedAddressPinId: String?
    /// Pin adresse conservé après sélection (Chercher / tap suggestion).
    @Published var retainedAddressPin: InteractivePlanAddressSuggestion?
    private static let maxAddressSuggestions = 5
    private let planAddressCompleter = PlanAddressSearchCompleter()
    @Published private(set) var isSearchLoading = false
    @Published private(set) var highlightedPolylines: [[CLLocationCoordinate2D]] = []
    @Published private(set) var highlightedRouteColor: Color = .blue
    @Published private(set) var highlightedRouteStops: [MapStopItem] = []
    @Published private(set) var selectedRouteVehicles: [ActiveVehiclePosition] = []
    @Published private(set) var selectedRouteId: String?
    @Published private(set) var selectedRouteNetworkId: String?
    @Published private(set) var selectedRouteDirectionId: Int?
    @Published private(set) var focusStreetLabel: String?
    @Published private(set) var focusStreetCoordinate: CLLocationCoordinate2D?
    @Published private(set) var focusNearestStop: BusStop?
    @Published private(set) var focusNearestStopCity: String?
    @Published private(set) var focusNearestStopDistance: CLLocationDistance?
    /// Nearest highlighted route stop within the focus radius (nil when no route selected)
    @Published private(set) var focusNearestRouteStop: MapStopItem?
    /// Lignes ancrées sur la position GPS (mode « me localiser ») — le réticule est masqué.
    @Published var pinnedLinesCoordinate: CLLocationCoordinate2D?

    var isFollowingUserLocation: Bool { pinnedLinesCoordinate != nil }

    private var lastGPSTrackingRefreshCoordinate: CLLocationCoordinate2D?
    private static let gpsTrackingRefreshMeters: CLLocationDistance = 28

    /// Arrêts chargés pour la zone visible (affichage carte en mode plan interactif).
    @Published private(set) var visibleMapStops: [BusStop] = []

    /// Cercle visuel / réticule (affichage carte).
    static let focusRadiusMeters: CLLocationDistance = 120
    /// Lignes du footer : arrêt dans le cercle ou à proximité (~200 m).
    static let lineCardRadiusMeters: CLLocationDistance = 200
    /// Alias — recherche arrêts + jumelés pour les cards.
    static let pairedStopSearchRadiusMeters: CLLocationDistance = lineCardRadiusMeters

    var nearbyRouteGroupIds: [String] {
        displayedNearbyRouteGroups.map(\.id)
    }

    /// Cards affichées — uniquement liées à la position GPS (pas au centre carte).
    var displayedNearbyRouteGroups: [NearbyMapRouteGroup] {
        guard shouldShowTransitLineCards else { return [] }
        return searchPanelRouteGroups
    }

    /// Lignes pour le panneau recherche (reste visible même si l'utilisateur a déplacé la carte).
    var searchPanelRouteGroups: [NearbyMapRouteGroup] {
        if !nearbyRouteGroups.isEmpty { return nearbyRouteGroups }
        return persistedNearbyRouteGroups
    }

    /// Masquées dès que l'utilisateur navigue sur la carte ; réapparaissent au GPS / déplacement.
    var shouldShowTransitLineCards: Bool {
        isFollowingUserLocation || pinnedNearbyLinesCoordinate != nil || !hasUserPannedMap
    }

    /// Spinner uniquement au tout premier chargement GPS (pas pendant un refresh).
    var showInitialNearbyLinesLoading: Bool {
        shouldShowTransitLineCards
            && isLoadingNearbyLines
            && persistedNearbyRouteGroups.isEmpty
            && nearbyRouteGroups.isEmpty
    }

    static let nearbyStopSnapMaxDistanceMeters: CLLocationDistance = pairedStopSearchRadiusMeters
    private static let nearbyStopsFetchLimit = 120

    private var hasLoaded = false
    private var catalogueLoadGeneration = 0
    private var allStopsLoaded = false
    private var nearbyLinesTask: Task<Void, Never>?
    private var nearbyLinesGeneration = 0
    /// Dernière liste de cards valide — évite le flash vide pendant un refresh.
    private var persistedNearbyRouteGroups: [NearbyMapRouteGroup] = []
    /// L'utilisateur a déplacé la carte manuellement → cards masquées jusqu'au GPS / déplacement.
    private(set) var hasUserPannedMap = false
    /// Arrêt / adresse choisi en recherche — bloque le retour automatique au GPS proche.
    private var pinnedNearbyLinesCoordinate: CLLocationCoordinate2D?
    private var pinnedNearbyLinesAnchorStopId: String?
    private static let nearbyLinesPinRefreshSlackMeters: CLLocationDistance = 80
    private var visibleMapStopsTask: Task<Void, Never>?
    private var visibleMapStopsGeneration = 0
    private var lastPublishedVisibleMapStopsSignature = ""
    private static let focusNearestSwitchHysteresisMeters: CLLocationDistance = 22
    /// Cache arrêts par réseau (RPC `stopmap_get_stops`) — filtrage client sur la zone visible.
    private var networkStopsCache: [String: [BusStop]] = [:]
    /// Centroïde par réseau normalisé pour cibler les RPC à la zone affichée.
    private var networkCentroids: [String: CLLocationCoordinate2D] = [:]
    private var searchTask: Task<Void, Never>?
    /// Rayon max adresse → arrêt à pied (m).
    private static let addressToStopMaxMeters: CLLocationDistance = 1_500
    private var routeShapeLoadGeneration = 0
    private let streetGeocoder = CLGeocoder()
    /// Dernière coordonnée géocodée avec succès (évite de re-géocoder si on n'a pas bougé de plus de geocodeMinDistanceMeters)
    private var lastGeocodedCoordinate: CLLocationCoordinate2D?
    private var lastGeocodedLabel: String?
    private static let geocodeMinDistanceMeters: CLLocationDistance = 80
    /// Dernière coordonnée pour laquelle on a lancé un refresh lignes
    private var lastRefreshedCoordinate: CLLocationCoordinate2D?
    /// Dernier centre où les cards ont été chargées avec succès.
    private var lastSuccessfulLinesCoordinate: CLLocationCoordinate2D?
    /// Dernière région vue — pour ignorer les refresh « zoom seul ».
    private var lastRegionForLinesDecision: MKCoordinateRegion?
    private static let refreshMinDistanceMeters: CLLocationDistance = 22
    /// Si le centre n'a pas bougé loin, on garde les cards même si un refresh échoue.
    private static let linesAnchorPreserveRadiusMeters: CLLocationDistance = 600
    /// Déplacement minimum pour relancer une recherche de lignes quand des cards sont déjà affichées.
    private static let linesRefreshWhenCardsVisibleMeters: CLLocationDistance = 90
    private var vehicleEnabledNetworkIds: Set<String> = []
    private var vehicleNetworkIdByNormalized: [String: String] = [:]
    private var lastVisibleRegion: MKCoordinateRegion?
    private var geocodedCityCache: [String: String] = [:]
    private var autoRefreshTask: Task<Void, Never>?
    private static let arrivalAutoRefreshIntervalNs: UInt64 = 10_000_000_000
    private static let linesAutoRefreshEveryNTicks = 3

    private struct RouteCandidate {
        let networkId: String
        let routeId: String
        let distance: CLLocationDistance
        let stop: BusStop
    }

    func collocatedStops(for stop: BusStop) -> [BusStop] {
        CollocatedStopsIndex.shared.collocatedStops(for: stop)
    }

    func refreshPublishedData() async {
        nearbyLinesGeneration &+= 1
        routeShapeLoadGeneration &+= 1
        nearbyLinesTask?.cancel()
        visibleMapStopsTask?.cancel()
        visibleMapStopsGeneration &+= 1
        visibleMapStops = []
        lastPublishedVisibleMapStopsSignature = ""
        nearbyRouteGroups = []
        persistedNearbyRouteGroups = []
        allStopsLoaded = false
        stops = []
        networkStopsCache = [:]
        directionalArrivals = [:]
        routeArrivals = [:]
        highlightedPolylines = []
        highlightedRouteStops = []
        networkSummariesPrefetchTask?.cancel()
        networkSummariesPrefetchTask = nil
        await load(force: true)
        if let region = lastVisibleRegion {
            refreshVisibleMapStops(for: region)
            refreshNearbyLines(around: region.center, force: true, region: region)
        }
    }

    func load(force: Bool = false) async {
        if hasLoaded && !force { return }
        catalogueLoadGeneration &+= 1
        let generation = catalogueLoadGeneration
        isLoading = true
        error = nil
        defer { if generation == catalogueLoadGeneration { isLoading = false } }

        do {
            let metadata = (try? await fetchNetworks()) ?? []
            let fetchedNetworks = try await GTFSAppSource.includingNetworks(in: metadata)
            guard !Task.isCancelled, generation == catalogueLoadGeneration else { return }
            networks = fetchedNetworks
            networksById = Dictionary(
                fetchedNetworks.map { (InteractivePlanViewModel.sourceNetworkKey($0.networkId), $0) },
                uniquingKeysWith: { first, _ in first }
            )
            networkSummaries = []
            hasLoaded = true
            prefetchAllNetworkSummaries()
        } catch {
            guard generation == catalogueLoadGeneration else { return }
            self.error = "Impossible de charger les réseaux. Vérifiez votre connexion."
        }
    }

    /// Précharge les centroïdes de tous les réseaux pour afficher leurs logos au dézoom.
    func prefetchAllNetworkSummaries() {
        guard networkSummariesPrefetchTask == nil else { return }

        networkSummariesPrefetchTask = Task { [weak self] in
            guard let self else { return }
            defer { self.networkSummariesPrefetchTask = nil }
            do {
                let rows = try await SupabaseService.shared.fetchNetworkMapSummaries()
                guard !Task.isCancelled, !rows.isEmpty else { return }
                self.applyNetworkSummaries(rows)
            } catch {
                // RPC pas encore déployée : pas de logos au dézoom, la carte reste fluide.
            }
        }
    }

    private func applyNetworkSummaries(_ rows: [NetworkMapSummaryDTO]) {
        for row in rows {
            let normId = InteractivePlanViewModel.sourceNetworkKey(row.networkId)
            networkCentroids[normId] = CLLocationCoordinate2D(
                latitude: row.centroidLat,
                longitude: row.centroidLon
            )
        }
        networkSummaries = rows.map { row in
            let normId = InteractivePlanViewModel.sourceNetworkKey(row.networkId)
            return NetworkMapSummary(
                networkId: normId,
                networkName: networkName(for: normId),
                latitude: row.centroidLat,
                longitude: row.centroidLon,
                stopCount: row.stopCount,
                coverageRadiusMeters: Self.approximateCoverageRadius(stopCount: row.stopCount)
            )
        }
        .sorted { $0.networkName.localizedCaseInsensitiveCompare($1.networkName) == .orderedAscending }
    }

    private static func approximateCoverageRadius(stopCount: Int) -> CLLocationDistance {
        min(max(sqrt(Double(max(stopCount, 1))) * 80, 500), 50_000)
    }

    private var networkSummariesPrefetchTask: Task<Void, Never>?

    func ensureAllStopsLoaded() async {
        guard !allStopsLoaded else { return }
        isLoadingSearchStops = true
        defer { isLoadingSearchStops = false }
        do {
            let fetchedStops = try await SupabaseService.shared.fetchAllBusStops()
            stops = fetchedStops
            rebuildIndexes()
            CollocatedStopsIndex.shared.rebuild(with: fetchedStops)
            allStopsLoaded = true
        } catch {
            self.error = "Impossible de charger les arrêts."
        }
    }

    func ensureAllStopsLoadedForSearch() async {
        await ensureAllStopsLoaded()
    }

    func scheduleSearch(query raw: String, userLocation: CLLocationCoordinate2D?) {
        searchTask?.cancel()
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearSearchResults()
            return
        }
        guard trimmed.count >= 1 else {
            clearSearchResults()
            return
        }
        isSearchLoading = true
        searchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 280_000_000)
            guard let self, !Task.isCancelled else { return }
            await self.performSearch(trimmed: trimmed, userLocation: userLocation)
        }
    }

    func clearSearchResults(clearAddressPin: Bool = false) {
        searchTask?.cancel()
        searchStopResults = []
        searchAddressResults = []
        searchPrioritizesStops = false
        lastSearchQuery = ""
        highlightedAddressPinId = nil
        isSearchLoading = false
        if clearAddressPin {
            retainedAddressPin = nil
        }
    }

    /// Charge les lignes autour d'un point et fixe l'arrêt le plus proche pour la surbrillance carte.
    func focusSearchNearbyLines(at coordinate: CLLocationCoordinate2D, anchorStop: BusStop?) {
        pinNearbyLinesFocus(to: coordinate, anchorStopId: anchorStop?.stopId)
        if let anchorStop {
            let anchorLoc = CLLocation(latitude: anchorStop.stopLat, longitude: anchorStop.stopLon)
            let originLoc = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            applyFocusNearestStop(anchorStop, distance: anchorLoc.distance(from: originLoc), force: true)
        }
        focusStreetCoordinate = coordinate
        clearNearbyRouteGroupsIfMovedFar(from: coordinate)
        refreshNearbyLines(around: coordinate, force: true)
    }

    /// Établissement (école, hôpital…) → hub 200 m, tous les arrêts au même nom / lieu.
    func nearestEstablishmentStop(
        to address: InteractivePlanAddressSuggestion,
        userLocation: CLLocationCoordinate2D?
    ) async -> InteractivePlanSearchResult? {
        let origin = searchOrigin(userLocation: userLocation)
        let hubRadius = Self.lineCardRadiusMeters
        let coordinate = address.coordinate
        let center = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)

        var nearby: [BusStop] = []
        do {
            nearby = try await SupabaseService.shared.fetchBusStopsInHubRadius(
                coordinate: coordinate,
                radiusMeters: hubRadius
            )
        } catch {
            await ensureAllStopsLoaded()
            nearby = nearestStops(to: center, limit: 120, maxDistance: hubRadius).map(\.stop)
        }
        guard !nearby.isEmpty else { return nil }

        CollocatedStopsIndex.shared.mergeStops(nearby)

        let matching = nearby.filter {
            CollocatedStopsIndex.establishmentNameMatches(address.title, stopName: $0.stopName)
        }
        let hubPool = matching.isEmpty ? nearby : matching
        CollocatedStopsIndex.shared.pinHubGroup(hubPool)

        guard let nearest = hubPool.min(by: {
            CLLocation(latitude: $0.stopLat, longitude: $0.stopLon).distance(from: center)
                < CLLocation(latitude: $1.stopLat, longitude: $1.stopLon).distance(from: center)
        }) else { return nil }

        let dist = CLLocation(latitude: nearest.stopLat, longitude: nearest.stopLon).distance(from: center)
        let networks = Set(hubPool.map(\.networkId)).count
        PlanSearchLog.info(
            "établissement « \(address.title) » → \(hubPool.count) arrêt(s), \(networks) réseau(x), principal \(nearest.stopName)"
        )
        return makeSearchResult(
            stop: nearest,
            city: nil,
            origin: origin,
            distanceMeters: dist
        )
    }

    /// Adresse validée (Chercher ou tap) → arrêt le plus proche dans `addressToStopMaxMeters`.
    func nearestStop(
        to address: InteractivePlanAddressSuggestion,
        userLocation: CLLocationCoordinate2D?
    ) async -> InteractivePlanSearchResult? {
        await ensureAllStopsLoaded()
        let origin = searchOrigin(userLocation: userLocation)
        let location = CLLocation(
            latitude: address.coordinate.latitude,
            longitude: address.coordinate.longitude
        )
        guard let hit = nearestStops(
            to: location,
            limit: 1,
            maxDistance: Self.addressToStopMaxMeters
        ).first else {
            PlanSearchLog.info(
                "aucun arrêt < \(Int(Self.addressToStopMaxMeters))m de « \(address.title) »"
            )
            return nil
        }
        PlanSearchLog.info(
            "adresse → arrêt \(hit.stop.stopName) à \(Int(hit.distance))m"
        )
        return makeSearchResult(
            stop: hit.stop,
            city: nil,
            origin: origin,
            distanceMeters: hit.distance
        )
    }

    /// Requête type « CHI Clermont », gare, collège… → priorité établissements Apple Maps.
    static func looksLikeEstablishmentQuery(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else { return false }
        let lower = trimmed.lowercased()
        let keywords = [
            "chi ", " chi", "chu ", " chu", "hopital", "hôpital", "clinique", "polyclinique",
            "gare ", " gare", "sncf", "collège", "college", "lycée", "lycee", "école", "ecole",
            "université", "universite", "mairie", "stade", "centre commercial", "carrefour",
            "leclerc", "intermarché", "intermarche", "mcdo", "mcdonald", "aéroport", "aeroport",
            "terminal", "hôtel", "hotel", "restaurant", "café", "cafe", "pharmacie", "super u"
        ]
        if keywords.contains(where: { lower.contains($0) }) { return true }
        let tokens = searchTokens(from: raw)
        if tokens.count >= 2, tokens.contains(where: { $0.count <= 4 }) {
            return true
        }
        return false
    }

    static func looksLikeAddressQuery(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else { return false }
        let lower = trimmed.lowercased()
        let streetKeywords = [
            "allée", "allee", "avenue", " boulevard", "bd ", "chemin", "route",
            "impasse", "square", "voie ", "cours ", "quai ", "passage "
        ]
        if streetKeywords.contains(where: { lower.contains($0) }) { return true }
        if lower.hasPrefix("rue ") || lower.contains(" rue ") { return true }
        if lower.hasPrefix("place ") || lower.contains(" place ") { return true }
        // Numéro en tête : « 2 allée … », « 12 rue … »
        if trimmed.first?.isNumber == true,
           streetKeywords.contains(where: { lower.contains($0) })
            || lower.contains("rue") || lower.contains("allée") || lower.contains("allee") {
            return true
        }
        return false
    }

    func resortSearchResults(userLocation: CLLocationCoordinate2D?) {
        guard !searchStopResults.isEmpty else { return }
        let origin = searchOrigin(userLocation: userLocation)
        searchStopResults = sortSearchResults(
            searchStopResults,
            origin: origin,
            query: lastSearchQuery
        )
        updateSearchPrioritizesStops(query: lastSearchQuery, ranked: searchStopResults)
    }

    private func performSearch(trimmed: String, userLocation: CLLocationCoordinate2D?) async {
        let gpsLabel = userLocation != nil ? "oui" : (lastVisibleRegion != nil ? "carte" : "non")
        PlanSearchLog.info("performSearch « \(trimmed) » position=\(gpsLabel)")
        defer {
            if !Task.isCancelled {
                isSearchLoading = false
            }
        }
        async let stopHitsTask = searchStopsRemote(query: trimmed)
        async let addressHitsTask = searchAddressesRemote(
            query: trimmed,
            userLocation: userLocation
        )
        let (stopHits, addressHits) = await (stopHitsTask, addressHitsTask)
        guard !Task.isCancelled else {
            PlanSearchLog.info("performSearch annulé (nouvelle frappe)")
            return
        }
        lastSearchQuery = trimmed
        PlanSearchLog.info("adresses: \(addressHits.count) | candidats arrêts: \(stopHits.count)")
        let origin = searchOrigin(userLocation: userLocation)
        var ranked = dedupeSearchResults(stopHits, origin: origin, query: trimmed)
        ranked = Array(ranked.prefix(12))
        PlanSearchLog.info("top 12 avant enrichissement — villes BDD: \(ranked.filter { $0.city != nil }.count)/\(ranked.count)")
        ranked = await enrichSearchResultCities(ranked)
        guard !Task.isCancelled else { return }
        ranked = sortSearchResults(ranked, origin: origin, query: trimmed)
        updateSearchPrioritizesStops(query: trimmed, ranked: ranked)
        if Self.looksLikeEstablishmentQuery(trimmed) {
            searchPrioritizesStops = false
        }
        searchAddressResults = searchPrioritizesStops ? [] : addressHits
        for (i, r) in ranked.prefix(5).enumerated() {
            PlanSearchLog.info(
                "  [\(i)] \(r.displayStopName) | subtitle=\(r.subtitle) | city=\(r.city ?? "nil") | dist=\(r.distanceMeters.map { Int($0) } ?? -1)m"
            )
        }
        searchStopResults = ranked
        PlanSearchLog.info("publié \(ranked.count) arrêt(s), priorités arrêts=\(searchPrioritizesStops)")
    }

    private func searchOrigin(userLocation: CLLocationCoordinate2D?) -> CLLocation? {
        if let userLocation {
            return CLLocation(latitude: userLocation.latitude, longitude: userLocation.longitude)
        }
        if let center = lastVisibleRegion?.center {
            return CLLocation(latitude: center.latitude, longitude: center.longitude)
        }
        return nil
    }

    /// Libellé ville pour l’affichage (résultat recherche ou arrêt carte).
    func displayCity(for result: InteractivePlanSearchResult) -> String? {
        result.city
    }

    private func subtitleForSearchResult(
        city: String?,
        displayName: String,
        networkId: String
    ) -> String {
        if let city = InteractivePlanSearchResult.normalizedCityLabel(city),
           city.lowercased() != displayName.lowercased() {
            return city
        }
        if let network = network(for: networkId) {
            if let region = network.region, !region.isEmpty { return region }
            if !network.networkName.isEmpty { return network.networkName }
        }
        let fallback = networkName(for: networkId)
        return fallback.isEmpty ? networkId : fallback
    }

    private func makeSearchResult(
        stop: BusStop,
        city: String?,
        origin: CLLocation?,
        distanceMeters: CLLocationDistance? = nil
    ) -> InteractivePlanSearchResult {
        let normalizedCity = InteractivePlanSearchResult.normalizedCityLabel(city ?? stop.city)
        let parsed = InteractivePlanSearchResult.parsedDisplay(
            stopName: stop.stopName,
            city: normalizedCity,
            allowNameInference: !GTFSAppSource.isEnabled(networkId: stop.networkId)
        )
        let distance = distanceMeters ?? origin.map {
            CLLocation(latitude: stop.stopLat, longitude: stop.stopLon).distance(from: $0)
        }
        let subtitle = subtitleForSearchResult(
            city: parsed.city,
            displayName: parsed.name,
            networkId: stop.networkId
        )
        return InteractivePlanSearchResult(
            stop: stop,
            city: parsed.city,
            displayStopName: parsed.name,
            distanceMeters: distance,
            subtitle: subtitle
        )
    }

    func cityLabel(for stop: BusStop, resolvedCity: String? = nil) -> String? {
        InteractivePlanSearchResult.parsedDisplay(stopName: stop.stopName, city: resolvedCity ?? stop.city,
            allowNameInference: !GTFSAppSource.isEnabled(networkId: stop.networkId)).city
    }

    private var focusNearestStopCityTask: Task<Void, Never>?

    func applyFocusNearestStop(_ stop: BusStop, distance: CLLocationDistance, force: Bool = false) {
        if !force,
           let current = focusNearestStop,
           current.stopId != stop.stopId,
           let previousDistance = focusNearestStopDistance,
           distance + Self.focusNearestSwitchHysteresisMeters > previousDistance {
            return
        }
        focusNearestStop = stop
        focusNearestStopDistance = distance
        focusNearestStopCity = cityLabel(for: stop)
        focusNearestStopCityTask?.cancel()
        guard !GTFSAppSource.isEnabled(networkId: stop.networkId) else { return }
        focusNearestStopCityTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            await resolveFocusNearestStopCity(for: stop)
        }
    }

    func resolveFocusNearestStopCity(for stop: BusStop) async {
        guard focusNearestStop?.stopId == stop.stopId else { return }
        if GTFSAppSource.isEnabled(networkId: stop.networkId) {
            focusNearestStopCity = cityLabel(for: stop)
            return
        }
        let parsed = InteractivePlanSearchResult.parsedDisplay(stopName: stop.stopName, city: nil)
        if let city = parsed.city,
           city != stop.stopName,
           !InteractivePlanSearchResult.isLikelyFacilityLabel(city) {
            focusNearestStopCity = city
            return
        }
        let rpcCity: String? = try? await SupabaseService.shared.rpcOne(
            "get_city_at_point",
            params: ["p_lat": stop.stopLat, "p_lon": stop.stopLon]
        )
        guard focusNearestStop?.stopId == stop.stopId else { return }
        if let city = rpcCity?.trimmingCharacters(in: .whitespacesAndNewlines),
           !city.isEmpty,
           city != stop.stopName,
           !InteractivePlanSearchResult.isLikelyFacilityLabel(city) {
            focusNearestStopCity = city
        }
    }

    private func clearFocusNearestStopFields() {
        focusNearestStopCityTask?.cancel()
        focusNearestStopCityTask = nil
        focusNearestStop = nil
        focusNearestStopDistance = nil
        focusNearestStopCity = nil
    }

    func stopsInRadius(around anchor: BusStop, radius: CLLocationDistance? = nil) -> [BusStop] {
        let searchRadius = radius ?? Self.lineCardRadiusMeters
        let center = CLLocationCoordinate2D(latitude: anchor.stopLat, longitude: anchor.stopLon)
        return stopsWithinRadius(
            center: center,
            radius: searchRadius,
            fetched: stops,
            limit: 120
        ).map(\.0)
    }

    private func updateSearchPrioritizesStops(
        query: String,
        ranked: [InteractivePlanSearchResult]
    ) {
        guard let top = ranked.first else {
            searchPrioritizesStops = false
            return
        }
        let score = Self.stopMatchScore(top, query: query)
        searchPrioritizesStops = score >= 45
        if searchPrioritizesStops {
            PlanSearchLog.info(
                "priorité arrêts score=\(score) — « \(top.displayStopName) »"
            )
        }
    }

    /// Une ligne par groupe d’arrêts fusionnés (même logique que `dedupeCollocatedStopsForMap` / rayon).
    private func dedupeSearchResults(
        _ rows: [InteractivePlanSearchResult],
        origin: CLLocation?,
        query: String
    ) -> [InteractivePlanSearchResult] {
        guard !rows.isEmpty else { return [] }
        CollocatedStopsIndex.shared.mergeStops(rows.map(\.stop))

        let sorted = sortSearchResults(rows, origin: origin, query: query)
        var seenGroupKeys = Set<String>()
        var results: [InteractivePlanSearchResult] = []
        results.reserveCapacity(sorted.count)

        for row in sorted {
            let group = collocatedStops(for: row.stop)
            let groupKey = group.map(\.id).sorted().joined(separator: "|")
            guard seenGroupKeys.insert(groupKey).inserted else { continue }
            let primary = group[0]
            if primary.id == row.stop.id {
                results.append(makeSearchResult(
                    stop: primary,
                    city: row.city,
                    origin: origin,
                    distanceMeters: row.distanceMeters
                ))
            } else {
                results.append(makeSearchResult(
                    stop: primary,
                    city: row.city,
                    origin: origin
                ))
            }
        }

        if results.count < sorted.count {
            PlanSearchLog.info("fusion arrêts \(sorted.count) → \(results.count) groupe(s)")
        }
        return results
    }

    private func sortSearchResults(
        _ results: [InteractivePlanSearchResult],
        origin: CLLocation?,
        query: String
    ) -> [InteractivePlanSearchResult] {
        results.sorted { a, b in
            let scoreA = Self.stopMatchScore(a, query: query)
            let scoreB = Self.stopMatchScore(b, query: query)
            if scoreA != scoreB { return scoreA > scoreB }
            return (a.distanceMeters ?? .infinity) < (b.distanceMeters ?? .infinity)
        }
    }

    /// Score de pertinence texte (nom d’arrêt / ville vs requête).
    private static func stopMatchScore(
        _ result: InteractivePlanSearchResult,
        query: String
    ) -> Int {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        let tokens = searchTokens(from: query)
        let normalizedQuery = normalizedStopName(trimmed)
        let haystack = searchHaystack(stopName: result.stop.stopName, city: result.city)
        let displayName = normalizedStopName(result.displayStopName)

        var score = 0
        if displayName == normalizedQuery { score = 100 }
        else if displayName.hasPrefix(normalizedQuery) { score = max(score, 85) }
        else if normalizedQuery.hasPrefix(displayName), displayName.count >= 4 { score = max(score, 75) }
        else if haystack.hasPrefix(normalizedQuery) { score = max(score, 70) }
        else if haystack.contains(normalizedQuery) { score = max(score, 55) }

        if !tokens.isEmpty, tokens.allSatisfy({ haystack.contains($0) }) {
            score = max(score, 50)
            if tokens.count > 1, displayName.contains(tokens[0]) { score += 10 }
        }
        for token in tokens where displayName.hasPrefix(token) && token.count >= 3 {
            score = max(score, 48)
        }
        return score
    }

    private struct StopSearchRow: Decodable {
        let stopId: String
        let networkId: String
        let stopName: String
        let stopLat: Double
        let stopLon: Double
        let city: String?
        let stopDesc: String?
        let stopCode: String?
        let locationType: Int?
        let parentStation: String?
    }

    /// Recherche globale : nom, ville (BDD + PostGIS), multi-mots.
    private func searchStopsRemote(query: String) async -> [InteractivePlanSearchResult] {
        let tokens = Self.searchTokens(from: query)
        PlanSearchLog.info("searchStopsRemote tokens=\(tokens)")
        guard !tokens.isEmpty else { return [] }

        var mergedRows: [StopSearchRow] = []
        var seenKeys = Set<String>()

        func merge(_ rows: [StopSearchRow]) {
            for row in rows {
                let key = "\(row.networkId)|\(row.stopId)"
                guard seenKeys.insert(key).inserted else { continue }
                mergedRows.append(row)
            }
        }

        if let publishedNetworks = try? await GTFSAppSource.includingNetworks(in: []) {
            for network in publishedNetworks {
                guard !Task.isCancelled else { return [] }
                guard let rows = try? await GTFSAppDataService.shared.searchStops(networkId: network.networkId, query: query) else { continue }
                merge(rows.compactMap { row -> StopSearchRow? in
                    let haystack = Self.normalizedStopName([row.stopName, row.stopCode, row.stopDesc, row.stopCity].compactMap { $0 }.joined(separator: " "))
                    guard tokens.allSatisfy({ haystack.contains($0) }), let lat = row.stopLat, let lon = row.stopLon else { return nil }
                    return StopSearchRow(stopId: row.stopId, networkId: network.networkId, stopName: row.stopName ?? row.stopId,
                        stopLat: lat, stopLon: lon,
                        city: GTFSAppSource.stopCity(networkId: network.networkId, stopDescription: row.stopDesc, explicitCity: row.stopCity),
                        stopDesc: row.stopDesc, stopCode: row.stopCode,
                        locationType: row.locationType, parentStation: row.parentStation)
                })
            }
        }

        func mergeLegacy(_ rows: [StopSearchRow]) {
            merge(rows.filter { !GTFSAppSource.isEnabled(networkId: $0.networkId) })
        }

        if let fullPattern = Self.makePostgrestIlikePattern(query) {
            mergeLegacy(await fetchStopSearchRows(
                orClause: "(stop_name.ilike.\(fullPattern),city.ilike.\(fullPattern),stop_code.ilike.\(fullPattern))",
                limit: 50
            ))
        }

        for token in tokens.prefix(5) {
            guard let pattern = Self.makePostgrestIlikePattern(token) else { continue }
            mergeLegacy(await fetchStopSearchRows(
                orClause: "(stop_name.ilike.\(pattern),city.ilike.\(pattern),stop_code.ilike.\(pattern))",
                limit: tokens.count > 1 ? 60 : 40
            ))
        }

        PlanSearchLog.info("fetch total rows=\(mergedRows.count)")
        guard !mergedRows.isEmpty else { return [] }

        var candidates: [InteractivePlanSearchResult] = []
        candidates.reserveCapacity(mergedRows.count)
        for row in mergedRows {
            guard (-90.0...90.0).contains(row.stopLat),
                  (-180.0...180.0).contains(row.stopLon) else { continue }
            let stop = BusStop(
                stopId: row.stopId,
                networkId: row.networkId,
                stopName: row.stopName,
                stopLat: row.stopLat,
                stopLon: row.stopLon,
                stopCode: row.stopCode,
                locationType: row.locationType,
                parentStation: row.parentStation,
                city: row.city
            )
            let initialCity = GTFSAppSource.isEnabled(networkId: row.networkId) ? row.city : Self.initialCityLabel(
                stopName: row.stopName,
                dbCity: row.city,
                stopDesc: GTFSAppSource.isEnabled(networkId: row.networkId) ? nil : row.stopDesc
            )
            candidates.append(makeSearchResult(
                stop: stop,
                city: initialCity,
                origin: nil
            ))
        }

        if tokens.count > 1 {
            let before = candidates.count
            candidates = candidates.filter { result in
                let haystack = Self.searchHaystack(
                    stopName: result.stop.stopName,
                    city: result.city
                )
                return tokens.allSatisfy { haystack.contains($0) }
            }
            PlanSearchLog.info("filtre multi-mots \(before) → \(candidates.count)")
        }

        guard !candidates.isEmpty else { return [] }
        CollocatedStopsIndex.shared.mergeStops(candidates.map(\.stop))
        return candidates
    }

    private func searchAddressesRemote(
        query: String,
        userLocation: CLLocationCoordinate2D?
    ) async -> [InteractivePlanAddressSuggestion] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else { return [] }

        let region = searchMapRegion(userLocation: userLocation)
        planAddressCompleter.updateRegion(region)

        var merged: [InteractivePlanAddressSuggestion] = []
        var seen = Set<String>()

        func appendUnique(_ suggestions: [InteractivePlanAddressSuggestion]) {
            for suggestion in suggestions where merged.count < Self.maxAddressSuggestions {
                let key = String(
                    format: "%.3f|%.3f|%@",
                    suggestion.coordinate.latitude,
                    suggestion.coordinate.longitude,
                    suggestion.subtitle.lowercased()
                )
                guard seen.insert(key).inserted else { continue }
                merged.append(suggestion)
            }
        }

        let establishmentBias = Self.looksLikeEstablishmentQuery(trimmed)
        async let completionsTask = planAddressCompleter.fetchCompletions(
            for: trimmed,
            limit: establishmentBias ? 8 : Self.maxAddressSuggestions
        )
        if establishmentBias {
            appendUnique(await localSearchPOICandidates(query: trimmed, region: region))
        } else {
            appendUnique(await localSearchAddressCandidates(query: trimmed, region: region))
        }
        let completions = await completionsTask
        if !completions.isEmpty {
            await withTaskGroup(of: InteractivePlanAddressSuggestion?.self) { group in
                for completion in completions.prefix(Self.maxAddressSuggestions) {
                    group.addTask {
                        await self.resolveAddressCompletion(completion, region: region)
                    }
                }
                for await resolved in group {
                    if let resolved { appendUnique([resolved]) }
                }
            }
        }
        if merged.count < Self.maxAddressSuggestions {
            appendUnique(await geocodeAddressCandidates(query: trimmed))
        }

        PlanSearchLog.info("adresses « \(trimmed) » → \(merged.count) proposition(s)")
        return merged
    }

    private func resolveAddressCompletion(
        _ completion: MKLocalSearchCompletion,
        region: MKCoordinateRegion
    ) async -> InteractivePlanAddressSuggestion? {
        let request = MKLocalSearch.Request(completion: completion)
        request.region = region
        do {
            let response = try await MKLocalSearch(request: request).start()
            guard let item = response.mapItems.first(where: PlanAddressSearchFrance.isFrenchMapItem) else {
                return nil
            }
            return InteractivePlanAddressSuggestion.fromMapItem(item)
        } catch {
            if !Self.isFetchCancelled(error) {
                PlanSearchLog.info("resolve completion ERREUR — \(error.localizedDescription)")
            }
            return nil
        }
    }

    private func geocodeAddressCandidates(query: String) async -> [InteractivePlanAddressSuggestion] {
        let geocoder = CLGeocoder()
        let franceQuery = query.lowercased().contains("france")
            ? query
            : "\(query), France"
        do {
            let placemarks = try await geocoder.geocodeAddressString(
                franceQuery,
                in: PlanAddressSearchFrance.geocodeRegion
            )
            return placemarks
                .compactMap { InteractivePlanAddressSuggestion.fromPlacemark($0) }
                .prefix(Self.maxAddressSuggestions)
                .map { $0 }
        } catch {
            if !Self.isFetchCancelled(error) {
                PlanSearchLog.info("CLGeocoder ERREUR — \(error.localizedDescription)")
            }
            return []
        }
    }

    private func localSearchAddressCandidates(
        query: String,
        region: MKCoordinateRegion
    ) async -> [InteractivePlanAddressSuggestion] {
        await runLocalSearch(query: query, region: region, resultTypes: [.address, .pointOfInterest])
    }

    private func localSearchPOICandidates(
        query: String,
        region: MKCoordinateRegion
    ) async -> [InteractivePlanAddressSuggestion] {
        await runLocalSearch(query: query, region: region, resultTypes: .pointOfInterest)
    }

    private func runLocalSearch(
        query: String,
        region: MKCoordinateRegion,
        resultTypes: MKLocalSearch.ResultType
    ) async -> [InteractivePlanAddressSuggestion] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.resultTypes = resultTypes
        request.region = region
        do {
            let response = try await MKLocalSearch(request: request).start()
            return response.mapItems
                .filter(PlanAddressSearchFrance.isFrenchMapItem)
                .compactMap { InteractivePlanAddressSuggestion.fromMapItem($0) }
                .prefix(Self.maxAddressSuggestions + 3)
                .map { $0 }
        } catch {
            return []
        }
    }

    private func searchMapRegion(userLocation: CLLocationCoordinate2D?) -> MKCoordinateRegion {
        if let userLocation, PlanAddressSearchFrance.isCoordinateInFrance(userLocation) {
            return PlanAddressSearchFrance.biasedSearchRegion(near: userLocation)
        }
        if let center = lastVisibleRegion?.center,
           PlanAddressSearchFrance.isCoordinateInFrance(center) {
            return PlanAddressSearchFrance.biasedSearchRegion(near: center)
        }
        return PlanAddressSearchFrance.searchRegion
    }

    private static func isFetchCancelled(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if Task.isCancelled { return true }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled
    }

    private func fetchStopSearchRows(orClause: String, limit: Int) async -> [StopSearchRow] {
        do {
            let rows: [StopSearchRow] = try await SupabaseService.shared.fetch(
                from: "stops",
                query: ["or": orClause],
                select: "stop_id,network_id,stop_name,stop_lat,stop_lon,city,stop_desc,stop_code,location_type,parent_station",
                order: "stop_name",
                limit: limit
            )
            let withCity = rows.filter { ($0.city ?? "").isEmpty == false }.count
            PlanSearchLog.info("fetch ok limit=\(limit) rows=\(rows.count) avec city=\(withCity)")
            return rows
        } catch {
            if Self.isFetchCancelled(error) {
                PlanSearchLog.info("fetch annulé (requête suivante)")
                return []
            }
            PlanSearchLog.info("fetch ERREUR or=\(orClause.prefix(80)) — \(error.localizedDescription)")
            return await fetchStopSearchRowsWithoutStopDesc(orClause: orClause, limit: limit)
        }
    }

    /// Repli si la colonne `stop_desc` n’existe pas encore côté API.
    private func fetchStopSearchRowsWithoutStopDesc(orClause: String, limit: Int) async -> [StopSearchRow] {
        do {
            struct Row: Decodable {
                let stopId: String
                let networkId: String
                let stopName: String
                let stopLat: Double
                let stopLon: Double
                let city: String?
                let stopCode: String?
                let locationType: Int?
                let parentStation: String?
            }
            let rows: [Row] = try await SupabaseService.shared.fetch(
                from: "stops",
                query: ["or": orClause],
                select: "stop_id,network_id,stop_name,stop_lat,stop_lon,city,stop_code,location_type,parent_station",
                order: "stop_name",
                limit: limit
            )
            PlanSearchLog.info("fetch repli sans stop_desc rows=\(rows.count)")
            return rows.map {
                StopSearchRow(
                    stopId: $0.stopId,
                    networkId: $0.networkId,
                    stopName: $0.stopName,
                    stopLat: $0.stopLat,
                    stopLon: $0.stopLon,
                    city: $0.city,
                    stopDesc: nil,
                    stopCode: $0.stopCode,
                    locationType: $0.locationType,
                    parentStation: $0.parentStation
                )
            }
        } catch {
            if Self.isFetchCancelled(error) {
                PlanSearchLog.info("fetch repli annulé")
                return []
            }
            PlanSearchLog.info("fetch repli ERREUR — \(error.localizedDescription)")
            return []
        }
    }

    private static func initialCityLabel(
        stopName: String,
        dbCity: String?,
        stopDesc: String?
    ) -> String? {
        if let dbCity = InteractivePlanSearchResult.normalizedCityLabel(dbCity),
           dbCity.lowercased() != stopName.lowercased() {
            return dbCity
        }
        if let parsed = InteractivePlanSearchResult.parsedDisplay(stopName: stopName, city: nil).city {
            return InteractivePlanSearchResult.normalizedCityLabel(parsed)
        }
        if let stopDesc = InteractivePlanSearchResult.normalizedCityLabel(stopDesc),
           stopDesc.lowercased() != stopName.lowercased() {
            return stopDesc
        }
        return nil
    }

    /// Complète la ville pour les résultats affichés (BDD → PostGIS → géocodage Apple).
    private func enrichSearchResultCities(
        _ results: [InteractivePlanSearchResult],
        allowGeocode: Bool = true
    ) async -> [InteractivePlanSearchResult] {
        guard !results.isEmpty else { return results }
        PlanSearchLog.info("enrichissement \(results.count) arrêt(s)…")

        return await withTaskGroup(of: (String, InteractivePlanSearchResult).self) { group in
            for result in results {
                group.addTask { @MainActor [weak self] in
                    guard let self else { return (result.id, result) }
                    if let existing = InteractivePlanSearchResult.normalizedCityLabel(result.city),
                       existing.lowercased() != result.stop.stopName.lowercased() {
                        return (result.id, result)
                    }
                    let (resolvedCity, source) = await self.resolveCityForSearch(
                        stop: result.stop,
                        knownCity: result.city,
                        allowGeocode: allowGeocode
                    )
                    PlanSearchLog.info(
                        "  \(result.displayStopName) → city=\(resolvedCity ?? "nil") via \(source)"
                    )
                    let enriched = self.makeSearchResult(
                        stop: result.stop,
                        city: resolvedCity ?? result.city,
                        origin: nil,
                        distanceMeters: result.distanceMeters
                    )
                    if enriched.subtitle == result.subtitle {
                        return (result.id, result)
                    }
                    return (result.id, enriched)
                }
            }

            var byId: [String: InteractivePlanSearchResult] = [:]
            for await (id, enriched) in group {
                byId[id] = enriched
            }
            return results.map { byId[$0.id] ?? $0 }
        }
    }

    private func resolveCityForSearch(
        stop: BusStop,
        knownCity: String?,
        allowGeocode: Bool = true
    ) async -> (city: String?, source: String) {
        if GTFSAppSource.isEnabled(networkId: stop.networkId) {
            return (InteractivePlanSearchResult.normalizedCityLabel(stop.city ?? knownCity), "gtfs")
        }
        if let knownCity = InteractivePlanSearchResult.normalizedCityLabel(knownCity),
           knownCity.lowercased() != stop.stopName.lowercased() {
            return (knownCity, "cache/bdd")
        }

        if let rpcCity = await fetchCityAtPoint(lat: stop.stopLat, lon: stop.stopLon),
           let normalized = InteractivePlanSearchResult.normalizedCityLabel(rpcCity),
           normalized.lowercased() != stop.stopName.lowercased() {
            return (normalized, "rpc")
        }

        if allowGeocode,
           let geocoded = await reverseGeocodeCity(lat: stop.stopLat, lon: stop.stopLon),
           !geocoded.isEmpty {
            return (geocoded, "geocode")
        }

        return (nil, "aucune")
    }

    private func fetchCityAtPoint(lat: Double, lon: Double) async -> String? {
        do {
            let text: String = try await SupabaseService.shared.rpcOne(
                "get_city_at_point",
                params: ["p_lat": lat, "p_lon": lon]
            )
            if !text.isEmpty { return text }
            PlanSearchLog.info("RPC get_city_at_point vide lat=\(lat) lon=\(lon)")
            return nil
        } catch {
            PlanSearchLog.info("RPC get_city_at_point ERREUR lat=\(lat) lon=\(lon) — \(error)")
            return nil
        }
    }

    private static func geocodeCacheKey(lat: Double, lon: Double) -> String {
        String(format: "%.3f|%.3f", lat, lon)
    }

    private func reverseGeocodeCity(lat: Double, lon: Double) async -> String? {
        let key = Self.geocodeCacheKey(lat: lat, lon: lon)
        if let cached = geocodedCityCache[key] { return cached }

        let location = CLLocation(latitude: lat, longitude: lon)
        do {
            let placemarks = try await streetGeocoder.reverseGeocodeLocation(location)
            guard let placemark = placemarks.first else {
                PlanSearchLog.info("geocode 0 placemark lat=\(lat) lon=\(lon)")
                return nil
            }
            let city = placemark.locality
                ?? placemark.subAdministrativeArea
                ?? placemark.administrativeArea
            guard let city, !city.isEmpty else {
                PlanSearchLog.info("geocode sans locality lat=\(lat) lon=\(lon)")
                return nil
            }
            geocodedCityCache[key] = city
            return city
        } catch {
            PlanSearchLog.info("geocode ERREUR lat=\(lat) lon=\(lon) — \(error.localizedDescription)")
            return nil
        }
    }

    private static func searchTokens(from raw: String) -> [String] {
        let folded = raw
            .folding(options: .diacriticInsensitive, locale: .current)
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var tokens = folded
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { $0.count >= 2 }
        // « C », « Coll » : un seul mot court → recherche quand même sur la requête entière
        if tokens.isEmpty, folded.count >= 1 {
            tokens = [folded]
        }
        return tokens
    }

    /// Affichage lisible (ex. CHAMBLY → Chambly).
    private static func formatCityLabel(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return raw }
        if trimmed == trimmed.uppercased(), trimmed.count > 2 {
            return trimmed.localizedCapitalized
        }
        return trimmed
    }

    private static func searchHaystack(stopName: String, city: String?) -> String {
        let name = normalizedStopName(stopName)
        guard let city, !city.isEmpty else { return name }
        return "\(name) \(normalizedStopName(city))"
    }

    /// Motif `*…*` pour filtres PostgREST `ilike`.
    private static func makePostgrestIlikePattern(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let blocked = "*%_\\(),"
        s = String(s.map { blocked.contains($0) ? " " : $0 })
        let collapsed = s.split(whereSeparator: \.isWhitespace).filter { !$0.isEmpty }.joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        return "*\(collapsed)*"
    }

    func network(for rawNetworkId: String) -> BusNetwork? {
        if let exact = networks.first(where: { $0.networkId == rawNetworkId }) { return exact }
        if GTFSAppSource.isEnabled(networkId: rawNetworkId) { return nil }
        let normalized = InteractivePlanViewModel.sourceNetworkKey(rawNetworkId)
        if let match = networksById[normalized] { return match }
        return networks.first { SupabaseService.networkIdsMatch($0.networkId, rawNetworkId) }
    }

    func networkName(for rawNetworkId: String) -> String {
        network(for: rawNetworkId)?.networkName ?? rawNetworkId
    }

    func apiNetworkId(for normalizedNetworkId: String) -> String? {
        vehicleNetworkIdByNormalized[normalizedNetworkId]
    }

    func apiNetworkId(for vehicle: ActiveVehiclePosition) -> String {
        if let raw = vehicle.networkId, !raw.isEmpty {
            let normalized = InteractivePlanViewModel.sourceNetworkKey(raw)
            if let mapped = vehicleNetworkIdByNormalized[normalized] { return mapped }
            if let network = network(for: raw) { return network.networkId }
            return raw
        }
        if let routeKey = vehicle.routeCacheKey {
            let parts = routeKey.split(separator: "|", maxSplits: 1).map(String.init)
            if let normalized = parts.first,
               let mapped = vehicleNetworkIdByNormalized[normalized] {
                return mapped
            }
        }
        return InteractivePlanViewModel.sourceNetworkKey(vehicle.networkId ?? "")
    }

    func liveVehicle(matching vehicle: ActiveVehiclePosition) -> ActiveVehiclePosition {
        selectedRouteVehicles.first { $0.globalMapKey == vehicle.globalMapKey } ?? vehicle
    }

    func networkIdCandidates(for vehicle: ActiveVehiclePosition) -> [String] {
        let exact = apiNetworkId(for: vehicle)
        if GTFSAppSource.isEnabled(networkId: exact) { return [exact] }
        var ids: [String] = []
        func append(_ value: String?) {
            guard let value, !value.isEmpty else { return }
            if !ids.contains(where: { SupabaseService.networkIdsMatch($0, value) }) {
                ids.append(value)
            }
        }
        append(apiNetworkId(for: vehicle))
        append(vehicle.networkId)
        if let normalized = vehicle.networkId.map({ InteractivePlanViewModel.sourceNetworkKey($0) }),
           let mapped = vehicleNetworkIdByNormalized[normalized] {
            append(mapped)
        }
        if let selectedRouteNetworkId,
           let network = network(for: selectedRouteNetworkId) {
            append(network.networkId)
        }
        for group in nearbyRouteGroups where group.routeId == vehicle.routeId {
            append(network(for: group.networkId)?.networkId ?? group.networkId)
        }
        return ids
    }

    func registerRouteMetadata(for group: NearbyMapRouteGroup) {
        let key = "\(InteractivePlanViewModel.sourceNetworkKey(group.networkId))|\(group.routeId)"
        vehicleRouteColors[key] = group.route.badgeColor
        vehicleRouteNames[key] = group.route.routeShortName ?? group.route.displayName
        vehicleRouteLongNames[key] = group.route.routeLongName
        vehicleRouteTypes[key] = group.route.routeType
        vehicleRouteMetadataRevision += 1
    }

    func routeColor(for vehicle: ActiveVehiclePosition) -> Color {
        if let key = vehicle.routeCacheKey, let color = vehicleRouteColors[key] {
            return color
        }
        if let routeId = vehicle.routeId,
           let group = nearbyRouteGroups.first(where: { $0.routeId == routeId }) {
            return group.route.badgeColor
        }
        return highlightedRouteColor
    }

    func routeShortName(for vehicle: ActiveVehiclePosition) -> String {
        if let key = vehicle.routeCacheKey, let name = vehicleRouteNames[key], !name.isEmpty {
            return name
        }
        if let routeId = vehicle.routeId,
           let group = nearbyRouteGroups.first(where: { $0.routeId == routeId }) {
            return group.route.routeShortName ?? group.route.displayName
        }
        return vehicle.routeId ?? "—"
    }

    func routeLongName(for vehicle: ActiveVehiclePosition) -> String? {
        if let key = vehicle.routeCacheKey, let name = vehicleRouteLongNames[key], !name.isEmpty {
            return name
        }
        return nearbyRouteGroups.first(where: { $0.routeId == vehicle.routeId })?.route.routeLongName
    }

    func routeType(for vehicle: ActiveVehiclePosition) -> Int {
        if let key = vehicle.routeCacheKey, let type = vehicleRouteTypes[key] {
            return type
        }
        return nearbyRouteGroups.first(where: { $0.routeId == vehicle.routeId })?.route.routeType ?? 3
    }

    /// Clés véhicule brutes pour VehicleInfoPanel (réseau unique).
    func vehicleTypesMapForNetwork(_ rawNetworkId: String?) -> [String: String] {
        let prefix = InteractivePlanViewModel.sourceNetworkKey(rawNetworkId ?? "") + "|"
        var result: [String: String] = [:]
        for (key, value) in vehicleTypesMap where key.hasPrefix(prefix) {
            result[String(key.dropFirst(prefix.count))] = value
        }
        return result
    }

    func nearestStops(to location: CLLocation, limit: Int, maxDistance: CLLocationDistance) -> [NearbyBusStop] {
        stops
            .map { stop -> NearbyBusStop in
                let stopLoc = CLLocation(latitude: stop.stopLat, longitude: stop.stopLon)
                return NearbyBusStop(stop: stop, distance: stopLoc.distance(from: location))
            }
            .filter { $0.distance <= maxDistance }
            .sorted { $0.distance < $1.distance }
            .prefix(limit)
            .map { $0 }
    }

    /// Returns `true` if the coordinate is far enough from the last refresh to trigger a new one.
    func willRefreshNearbyLines(around coordinate: CLLocationCoordinate2D) -> Bool {
        guard let last = lastRefreshedCoordinate else { return true }
        let d = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            .distance(from: CLLocation(latitude: last.latitude, longitude: last.longitude))
        return d >= Self.refreshMinDistanceMeters
    }

    func markUserBrowsingMap() {
        hasUserPannedMap = true
        clearNearbyLinesFocusPin()
    }

    func resetUserBrowsingMap() {
        hasUserPannedMap = false
    }

    func pinNearbyLinesFocus(to coordinate: CLLocationCoordinate2D, anchorStopId: String?) {
        pinnedNearbyLinesCoordinate = coordinate
        pinnedNearbyLinesAnchorStopId = anchorStopId
    }

    func clearNearbyLinesFocusPin() {
        pinnedNearbyLinesCoordinate = nil
        pinnedNearbyLinesAnchorStopId = nil
    }

    private func isRefreshCoordinateAllowedWhilePinned(_ coordinate: CLLocationCoordinate2D) -> Bool {
        guard let pinned = pinnedNearbyLinesCoordinate else { return true }
        let origin = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let anchor = CLLocation(latitude: pinned.latitude, longitude: pinned.longitude)
        return origin.distance(from: anchor) <= Self.nearbyLinesPinRefreshSlackMeters
    }

    /// Met à jour les cards quand l'utilisateur se déplace physiquement (hors suivi GPS actif).
    func refreshNearbyLinesFromGPSMovement(_ location: CLLocation) {
        guard pinnedNearbyLinesCoordinate == nil else { return }
        if let anchor = lastSuccessfulLinesCoordinate {
            let anchorLoc = CLLocation(latitude: anchor.latitude, longitude: anchor.longitude)
            guard location.distance(from: anchorLoc) >= Self.gpsTrackingRefreshMeters else { return }
        }
        resetUserBrowsingMap()
        suppressNextNearbyRefresh(for: location.coordinate)
        refreshNearbyLines(around: location.coordinate, force: true)
        markGPSTrackingRefreshed(at: location.coordinate)
    }

    func refreshNearbyLines(around coordinate: CLLocationCoordinate2D, force: Bool = false, region: MKCoordinateRegion? = nil) {
        guard isRefreshCoordinateAllowedWhilePinned(coordinate) else { return }

        if !force, let region {
            if let last = lastRegionForLinesDecision {
                let centerMoved = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
                    .distance(from: CLLocation(latitude: last.center.latitude, longitude: last.center.longitude))
                let latSpanDelta = abs(region.span.latitudeDelta - last.span.latitudeDelta)
                let lonSpanDelta = abs(region.span.longitudeDelta - last.span.longitudeDelta)
                let spanChanged = latSpanDelta > last.span.latitudeDelta * 0.025
                    || lonSpanDelta > last.span.longitudeDelta * 0.025

                // Dézoom / zoom : ne jamais relancer la recherche de lignes.
                if spanChanged && centerMoved < 180 {
                    lastRegionForLinesDecision = region
                    return
                }

                // Cards déjà visibles : ignorer les micro-déplacements (compensation carte, inertia).
                if !displayedNearbyRouteGroups.isEmpty,
                   centerMoved < Self.linesRefreshWhenCardsVisibleMeters {
                    lastRegionForLinesDecision = region
                    return
                }
            }
            lastRegionForLinesDecision = region
        }

        if !force, !displayedNearbyRouteGroups.isEmpty, let last = lastRefreshedCoordinate {
            let d = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
                .distance(from: CLLocation(latitude: last.latitude, longitude: last.longitude))
            if d < Self.linesRefreshWhenCardsVisibleMeters { return }
        } else if !force, let last = lastRefreshedCoordinate {
            let d = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
                .distance(from: CLLocation(latitude: last.latitude, longitude: last.longitude))
            if d < Self.refreshMinDistanceMeters { return }
        }
        lastRefreshedCoordinate = coordinate

        nearbyLinesTask?.cancel()
        streetGeocoder.cancelGeocode()
        nearbyLinesGeneration += 1
        let generation = nearbyLinesGeneration
        nearbyLinesTask = Task { [weak self] in
            let debounceNs: UInt64 = force ? 120_000_000 : 320_000_000
            try? await Task.sleep(nanoseconds: debounceNs)
            guard !Task.isCancelled, let self else { return }
            let isInitialSearch = self.displayedNearbyRouteGroups.isEmpty
            await computeNearbyLines(
                around: coordinate,
                generation: generation,
                showArrivalPending: isInitialSearch
            )
        }
    }

    /// Garde les cards affichées si l'utilisateur n'a pas vraiment déplacé la carte.
    private func shouldPreserveNearbyCards(around coordinate: CLLocationCoordinate2D) -> Bool {
        guard !displayedNearbyRouteGroups.isEmpty,
              let anchor = lastSuccessfulLinesCoordinate else { return false }
        let origin = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let anchorLoc = CLLocation(latitude: anchor.latitude, longitude: anchor.longitude)
        return origin.distance(from: anchorLoc) < Self.linesAnchorPreserveRadiusMeters
    }

    private func commitNearbyRouteGroups(
        _ groups: [NearbyMapRouteGroup],
        around coordinate: CLLocationCoordinate2D
    ) {
        guard !groups.isEmpty else { return }
        nearbyRouteGroups = groups
        persistedNearbyRouteGroups = groups
        lastSuccessfulLinesCoordinate = coordinate
    }

    private func clearNearbyRouteGroupsIfMovedFar(from coordinate: CLLocationCoordinate2D) {
        guard shouldPreserveNearbyCards(around: coordinate) else {
            nearbyRouteGroups = []
            persistedNearbyRouteGroups = []
            routeArrivals = [:]
            directionalArrivals = [:]
            pendingArrivalGroupIds = []
            return
        }
    }

    func startAutoRefresh() {
        guard autoRefreshTask == nil else { return }
        autoRefreshTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.arrivalAutoRefreshIntervalNs)
                guard !Task.isCancelled, let self else { break }
                tick += 1
                await self.refreshDisplayedArrivalsSilently()
                if tick.isMultiple(of: Self.linesAutoRefreshEveryNTicks) {
                    await self.autoRefreshNearbyLinesSilently()
                }
            }
        }
    }

    func stopAutoRefresh() {
        autoRefreshTask?.cancel()
        autoRefreshTask = nil
    }

    func refreshDisplayedArrivalsSilently() async {
        let groups = displayedNearbyRouteGroups
        guard !groups.isEmpty else { return }
        await refreshArrivalMinutes(
            for: groups,
            generation: nearbyLinesGeneration,
            showPending: false
        )
    }

    private func autoRefreshNearbyLinesSilently() async {
        await refreshDisplayedArrivalsSilently()
    }

    func resumeSelectedRouteVehicleRefreshIfNeeded() {
        guard let routeId = selectedRouteId,
              let networkId = selectedRouteNetworkId else { return }
        let apiNetwork = network(for: networkId)?.networkId ?? networkId
        startSelectedRouteVehicleRefresh(
            apiNetworkId: apiNetwork,
            routeId: routeId,
            generation: routeShapeLoadGeneration,
            useApproximate: !networkHasVehicleApi(apiNetwork)
        )
    }

    /// Suivi GPS actif : met à jour l'ancre, le nom d'arrêt et les lignes au déplacement.
    @discardableResult
    func updateGPSTracking(from location: CLLocation) -> Bool {
        guard isFollowingUserLocation, pinnedNearbyLinesCoordinate == nil else { return false }
        updateNearestStopForPinnedLocation(location.coordinate)

        let origin = CLLocation(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
        let shouldRefresh: Bool
        if let last = lastGPSTrackingRefreshCoordinate {
            let lastLoc = CLLocation(latitude: last.latitude, longitude: last.longitude)
            shouldRefresh = origin.distance(from: lastLoc) >= Self.gpsTrackingRefreshMeters
        } else {
            shouldRefresh = false
        }
        guard shouldRefresh else { return false }
        pinnedLinesCoordinate = location.coordinate
        lastGPSTrackingRefreshCoordinate = location.coordinate
        resetUserBrowsingMap()
        suppressNextNearbyRefresh(for: location.coordinate)
        refreshNearbyLines(around: location.coordinate, force: true)
        return true
    }

    private func updateNearestStopForPinnedLocation(_ coordinate: CLLocationCoordinate2D) {
        let origin = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let candidates = stopsWithinRadius(
            center: coordinate,
            radius: Self.focusRadiusMeters,
            fetched: visibleMapStops,
            limit: 20
        )
        if let nearest = candidates.min(by: { $0.1 < $1.1 }) {
            applyFocusNearestStop(nearest.0, distance: nearest.1)
        } else if let nearest = visibleMapStops.min(by: {
            CLLocation(latitude: $0.stopLat, longitude: $0.stopLon).distance(from: origin)
                < CLLocation(latitude: $1.stopLat, longitude: $1.stopLon).distance(from: origin)
        }) {
            let dist = CLLocation(latitude: nearest.stopLat, longitude: nearest.stopLon).distance(from: origin)
            if dist <= Self.lineCardRadiusMeters {
                applyFocusNearestStop(nearest, distance: dist)
            }
        }
        focusStreetCoordinate = coordinate
    }

    func markGPSTrackingRefreshed(at coordinate: CLLocationCoordinate2D) {
        lastGPSTrackingRefreshCoordinate = coordinate
    }

    func clearGPSTrackingAnchor() {
        lastGPSTrackingRefreshCoordinate = nil
    }

    private func resolveStreetLocation(
        around coordinate: CLLocationCoordinate2D,
        generation: Int
    ) async -> CLLocationCoordinate2D {
        // Réutilise le label en cache si on n'a pas bougé assez
        let newLocation = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        if let last = lastGeocodedCoordinate {
            let lastLocation = CLLocation(latitude: last.latitude, longitude: last.longitude)
            if newLocation.distance(from: lastLocation) < Self.geocodeMinDistanceMeters {
                if let cached = lastGeocodedLabel {
                    focusStreetLabel = cached
                }
                focusStreetCoordinate = coordinate
                return coordinate
            }
        }

        do {
            let placemarks = try await streetGeocoder.reverseGeocodeLocation(newLocation)
            guard generation == nearbyLinesGeneration else { return coordinate }
            guard let placemark = placemarks.first else {
                focusStreetCoordinate = coordinate
                return coordinate
            }

            let label = Self.streetLabel(from: placemark)
            let resolvedCoordinate = placemark.location?.coordinate ?? coordinate
            focusStreetLabel = label
            focusStreetCoordinate = resolvedCoordinate
            lastGeocodedCoordinate = resolvedCoordinate
            lastGeocodedLabel = label
            return resolvedCoordinate
        } catch {
            guard generation == nearbyLinesGeneration else { return coordinate }
            focusStreetCoordinate = coordinate
            return coordinate
        }
    }

    private static func streetLabel(from placemark: CLPlacemark) -> String? {
        let thoroughfare = placemark.thoroughfare?.trimmingCharacters(in: .whitespacesAndNewlines)
        let subThoroughfare = placemark.subThoroughfare?.trimmingCharacters(in: .whitespacesAndNewlines)
        let locality = placemark.locality?.trimmingCharacters(in: .whitespacesAndNewlines)

        if let thoroughfare, !thoroughfare.isEmpty {
            if let subThoroughfare, !subThoroughfare.isEmpty {
                return "\(subThoroughfare) \(thoroughfare)"
            }
            if let locality, !locality.isEmpty {
                return "\(thoroughfare), \(locality)"
            }
            return thoroughfare
        }

        if let name = placemark.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }

        if let locality, !locality.isEmpty {
            return locality
        }

        return nil
    }

    /// `true` si le réseau expose une API de position véhicule (GPS temps réel).
    /// Sinon → on affichera des positions APPROXIMATIVES (calculées depuis les
    /// horaires temps réel). Si la liste des réseaux n'est pas encore chargée,
    /// on suppose l'API présente pour ne pas afficher d'approximation à tort.
    func networkHasVehicleApi(_ networkId: String) -> Bool {
        guard !vehicleEnabledNetworkIds.isEmpty else { return true }
        return vehicleEnabledNetworkIds.contains(InteractivePlanViewModel.sourceNetworkKey(networkId))
    }

    func loadRouteShape(for group: NearbyMapRouteGroup, directionId: Int) async {
        routeShapeLoadGeneration += 1
        let generation = routeShapeLoadGeneration

        selectedRouteVehicles = []
        stopSelectedRouteVehicleRefresh()

        let apiNetwork = network(for: group.networkId)?.networkId ?? group.networkId
        selectedRouteId = group.routeId
        selectedRouteNetworkId = group.networkId
        selectedRouteDirectionId = directionId
        registerRouteMetadata(for: group)

        async let shapesTask: [[CLLocationCoordinate2D]] = {
            (try? await SupabaseService.shared.fetchRouteShapes(
                networkId: apiNetwork,
                routeId: group.routeId,
                routeShortName: group.route.routeShortName
            )) ?? []
        }()

        async let stopsTask: [MapStopItem] = {
            (try? await SupabaseService.shared.fetchRouteAllStops(
                networkId: apiNetwork, routeId: group.routeId, preferAll: true)) ?? []
        }()

        let useApproximate = !networkHasVehicleApi(apiNetwork)
        async let vehiclesTask: [ActiveVehiclePosition] = {
            if useApproximate {
                // Réseau sans API véhicule → positions approximatives (déjà filtrées sur la ligne).
                return await VehicleRealtimeService.fetchApproximateVehiclePositions(
                    networkId: apiNetwork, routeId: group.routeId)
            }
            let positions = await VehicleRealtimeService.fetchVehiclePositions(networkId: apiNetwork)
            return Self.filterVehiclesForRoute(positions, routeId: group.routeId)
        }()

        let (shapes, stops, vehicles) = await (shapesTask, stopsTask, vehiclesTask)
        guard generation == routeShapeLoadGeneration else { return }

        highlightedPolylines = shapes
        highlightedRouteColor = group.route.badgeColor
        highlightedRouteStops = stops
        selectedRouteVehicles = vehicles

        if let center = lastVisibleRegion?.center {
            updateFocusNearestRouteStop(center: center)
        }

        startSelectedRouteVehicleRefresh(
            apiNetworkId: apiNetwork,
            routeId: group.routeId,
            generation: generation,
            useApproximate: useApproximate
        )
    }

    nonisolated fileprivate static func filterVehiclesForRoute(
        _ positions: [ActiveVehiclePosition],
        routeId: String
    ) -> [ActiveVehiclePosition] {
        let target = routeId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return [] }
        return positions.filter { vehicle in
            // Astrobus : shortId feed ≠ route_id GTFS complet.
            SupabaseService.routeIdsMatch(vehicle.routeId, target)
        }
    }

    nonisolated fileprivate static func isValidVehicleCoordinate(_ coordinate: CLLocationCoordinate2D) -> Bool {
        guard (-90.0...90.0).contains(coordinate.latitude),
              (-180.0...180.0).contains(coordinate.longitude) else { return false }
        return abs(coordinate.latitude) > 0.0001 || abs(coordinate.longitude) > 0.0001
    }

    private var selectedRouteVehicleTask: Task<Void, Never>?

    private func startSelectedRouteVehicleRefresh(
        apiNetworkId: String,
        routeId: String,
        generation: Int,
        useApproximate: Bool
    ) {
        selectedRouteVehicleTask?.cancel()
        selectedRouteVehicleTask = Task(priority: .utility) {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard !Task.isCancelled else { break }
                guard generation == self.routeShapeLoadGeneration else { break }
                let filtered: [ActiveVehiclePosition]
                if useApproximate {
                    filtered = await VehicleRealtimeService.fetchApproximateVehiclePositions(
                        networkId: apiNetworkId, routeId: routeId)
                } else {
                    let positions = await VehicleRealtimeService.fetchVehiclePositions(networkId: apiNetworkId)
                    filtered = Self.filterVehiclesForRoute(positions, routeId: routeId)
                }
                await MainActor.run {
                    guard generation == self.routeShapeLoadGeneration else { return }
                    self.selectedRouteVehicles = filtered
                }
            }
        }
    }

    func stopSelectedRouteVehicleRefresh() {
        selectedRouteVehicleTask?.cancel()
        selectedRouteVehicleTask = nil
    }


    func clearRouteHighlight() {
        routeShapeLoadGeneration += 1
        highlightedPolylines = []
        highlightedRouteStops = []
        selectedRouteVehicles = []
        selectedRouteId = nil
        selectedRouteNetworkId = nil
        selectedRouteDirectionId = nil
        focusNearestRouteStop = nil
        stopSelectedRouteVehicleRefresh()
    }

    func refreshArrival(for group: NearbyMapRouteGroup) async {
        pendingArrivalGroupIds.insert(group.id)
        defer { pendingArrivalGroupIds.remove(group.id) }

        let apiNetwork = network(for: group.networkId)?.networkId ?? group.networkId
        let scheduleRows = await Self.fetchStopScheduleRows(networkId: apiNetwork, stopId: group.stop.stopId)
        let scheduledByTrip = Self.buildScheduledStopTimesByTripId(
            from: scheduleRows,
            defaultStopId: group.stop.stopId
        )
        async let snapshotsTask = VehicleRealtimeService.fetchAllTripSnapshots(
            networkId: apiNetwork,
            scheduledStopTimesByTripId: scheduledByTrip
        )
        async let vehiclesTask = Self.fetchLiveVehicles(networkId: apiNetwork)
        let (snapshots, vehicles) = await (snapshotsTask, vehiclesTask)
        let vehiclesByTripId = Dictionary(
            vehicles.compactMap { v in v.tripId.map { ($0, v) } },
            uniquingKeysWith: { first, _ in first }
        )

        // Refresh per-direction arrivals
        let dirs = group.directions.isEmpty
            ? [RouteDirection(directionId: 0, terminusNames: [])]
            : group.directions
        for dir in dirs {
            let info = await Self.nextDepartureInfo(
                networkId: apiNetwork,
                stop: group.stop,
                scheduleStopId: group.stopId(for: dir.directionId),
                routeId: group.routeId,
                direction: dir,
                snapshots: snapshots,
                vehiclesByTripId: vehiclesByTripId
            )
            directionalArrivals["\(group.id)|\(dir.directionId)"] = info
        }

        // Best across directions for sorting
        let bestInfo = dirs.compactMap { directionalArrivals["\(group.id)|\($0.directionId)"] }
            .min(by: { $0.minutes < $1.minutes })
        if let info = bestInfo {
            routeArrivals[group.id] = info
        } else {
            routeArrivals.removeValue(forKey: group.id)
        }
        sortNearbyRouteGroupsByDeparture(animated: false)
    }

    private func computeNearbyLines(around coordinate: CLLocationCoordinate2D, generation: Int, showArrivalPending: Bool = true) async {
        guard generation == nearbyLinesGeneration else { return }

        let isFirstLoad = displayedNearbyRouteGroups.isEmpty
        if isFirstLoad {
            isLoadingNearbyLines = true
        }
        defer {
            if generation == nearbyLinesGeneration {
                isLoadingNearbyLines = false
            }
        }

        async let streetResolved = resolveStreetLocation(
            around: coordinate,
            generation: generation
        )

        let fetchedStops: [BusStop]
        do {
            fetchedStops = try await SupabaseService.shared.fetchBusStopsNear(
                coordinate: coordinate,
                radiusMeters: Self.nearbyStopSnapMaxDistanceMeters,
                limit: 500
            )
        } catch {
            if isFirstLoad {
                clearFocusAnchor()
            }
            _ = await streetResolved
            return
        }

        guard generation == nearbyLinesGeneration else { return }

        CollocatedStopsIndex.shared.mergeStops(fetchedStops)

        let lineCardStops = stopsWithinRadius(
            center: coordinate,
            radius: Self.lineCardRadiusMeters,
            fetched: fetchedStops,
            limit: 30
        )
        let focusCircleStops = lineCardStops.filter { $0.1 <= Self.focusRadiusMeters }

        guard !lineCardStops.isEmpty else {
            if shouldPreserveNearbyCards(around: coordinate) {
                _ = await streetResolved
                return
            }
            clearFocusNearestStopFields()
            focusStreetCoordinate = coordinate
            clearNearbyRouteGroupsIfMovedFar(from: coordinate)
            _ = await streetResolved
            return
        }

        if let anchorId = pinnedNearbyLinesAnchorStopId,
           let anchored = lineCardStops.first(where: { $0.0.stopId == anchorId }) {
            applyFocusNearestStop(anchored.0, distance: anchored.1, force: true)
        } else if focusNearestStop == nil,
                  let nearest = (focusCircleStops.isEmpty ? lineCardStops : focusCircleStops)
                      .min(by: { $0.1 < $1.1 }) {
            applyFocusNearestStop(nearest.0, distance: nearest.1)
        }
        focusStreetCoordinate = coordinate

        var routeCandidates: [RouteCandidate] = []
        var seenRouteKeys = Set<String>()
        await withTaskGroup(of: [RouteCandidate].self) { group in
            for (stop, dist) in lineCardStops {
                group.addTask {
                    await Self.routesAtStop(stop: stop, distance: dist)
                }
            }
            for await candidates in group {
                guard generation == nearbyLinesGeneration else { return }
                for c in candidates {
                    guard let resolved = resolveRouteCandidateAnchor(c, lineCardStops: lineCardStops) else { continue }
                    let key = "\(resolved.networkId)|\(resolved.routeId)"
                    if let existingIdx = routeCandidates.firstIndex(where: { "\($0.networkId)|\($0.routeId)" == key }) {
                        if resolved.distance < routeCandidates[existingIdx].distance {
                            routeCandidates[existingIdx] = resolved
                        }
                    } else if seenRouteKeys.insert(key).inserted {
                        routeCandidates.append(resolved)
                    }
                }
            }
        }
        guard generation == nearbyLinesGeneration else { return }

        routeCandidates = routeCandidates.filter { $0.distance <= Self.lineCardRadiusMeters }

        guard !routeCandidates.isEmpty else {
            if shouldPreserveNearbyCards(around: coordinate) {
                _ = await streetResolved
                return
            }
            clearNearbyRouteGroupsIfMovedFar(from: coordinate)
            _ = await streetResolved
            return
        }

        var routesByNetwork: [String: Set<String>] = [:]
        for candidate in routeCandidates {
            routesByNetwork[candidate.networkId, default: []].insert(candidate.routeId)
        }

        var routesByKey: [String: BusRoute] = [:]
        for (networkId, routeIds) in routesByNetwork {
            guard generation == nearbyLinesGeneration else { return }
            let apiNetwork = network(for: networkId)?.networkId ?? networkId
            let routes = await SupabaseService.shared.fetchRoutes(
                networkId: apiNetwork,
                routeIds: Array(routeIds)
            )
            for route in routes {
                let key = "\(InteractivePlanViewModel.sourceNetworkKey(route.networkId))|\(route.routeId)"
                routesByKey[key] = route
            }
        }

        guard generation == nearbyLinesGeneration else { return }

        // Sort by distance first so closest-stop routes appear first, then alphabetically
        let sortedCandidates = routeCandidates.sorted {
            if abs($0.distance - $1.distance) > 5 { return $0.distance < $1.distance }
            return $0.routeId.localizedStandardCompare($1.routeId) == .orderedAscending
        }
        var groups: [NearbyMapRouteGroup] = []
        groups.reserveCapacity(min(sortedCandidates.count, 20))

        for candidate in sortedCandidates.prefix(20) {
            let routeKey = "\(InteractivePlanViewModel.sourceNetworkKey(candidate.networkId))|\(candidate.routeId)"
            guard let route = routesByKey[routeKey] else { continue }
            let apiNetwork = network(for: candidate.networkId)?.networkId ?? candidate.networkId
            let directions = (try? await TimetableView.loadRouteDirections(networkId: apiNetwork, routeId: route.routeId)) ?? []
            guard generation == nearbyLinesGeneration else { return }
            let resolvedDirections = directions.isEmpty
                ? [
                    RouteDirection(directionId: 0, terminusNames: ["Direction aller"]),
                    RouteDirection(directionId: 1, terminusNames: ["Direction retour"])
                ]
                : directions
            let relatedStops = relatedStopsForDirections(
                anchor: candidate.stop,
                center: coordinate,
                fetched: fetchedStops
            )
            let merged = await Self.mergeDirectionsForCard(
                networkId: apiNetwork,
                routeId: route.routeId,
                routeDirections: resolvedDirections,
                relatedStops: relatedStops
            )
            groups.append(NearbyMapRouteGroup(
                networkId: candidate.networkId,
                routeId: candidate.routeId,
                route: route,
                networkName: networkName(for: candidate.networkId),
                distance: candidate.distance,
                stop: candidate.stop,
                directions: merged.directions,
                directionStopIds: merged.directionStopIds
            ))
        }

        guard generation == nearbyLinesGeneration else { return }

        _ = await streetResolved

        guard !groups.isEmpty else {
            if shouldPreserveNearbyCards(around: coordinate) { return }
            clearNearbyRouteGroupsIfMovedFar(from: coordinate)
            return
        }

        commitNearbyRouteGroups(groups, around: coordinate)
        if showArrivalPending {
            pendingArrivalGroupIds.formUnion(Set(groups.map(\.id)))
        }
        for group in groups {
            registerRouteMetadata(for: group)
        }
        await refreshArrivalMinutes(
            for: groups,
            generation: generation,
            showPending: showArrivalPending
        )
    }

    private func clearFocusAnchor() {
        clearNearbyLinesFocusPin()
        clearFocusNearestStopFields()
        focusStreetLabel = nil
        focusStreetCoordinate = nil
        nearbyRouteGroups = []
        persistedNearbyRouteGroups = []
        routeArrivals = [:]
    }

    private func dedupeCollocatedStopsForMap(_ stops: [BusStop]) -> [BusStop] {
        var seenGroupKeys = Set<String>()
        var result: [BusStop] = []
        result.reserveCapacity(stops.count)
        for stop in stops {
            let group = collocatedStops(for: stop)
            let groupKey = group.map(\.id).sorted().joined(separator: "|")
            guard seenGroupKeys.insert(groupKey).inserted else { continue }
            result.append(stop)
        }
        return result
    }

    private func refreshArrivalMinutes(
        for groups: [NearbyMapRouteGroup],
        generation: Int,
        showPending: Bool = true
    ) async {
        let capped = Array(groups.prefix(20))
        let cappedIds = Set(capped.map(\.id))
        if showPending {
            pendingArrivalGroupIds.formUnion(cappedIds)
        }

        var snapshotsByNetwork: [String: [String: TripRealtimeSnapshot]] = [:]
        var vehiclesByNetwork: [String: [ActiveVehiclePosition]] = [:]

        let networkIds = Set(capped.map(\.networkId))
        var apiNetworkById: [String: String] = [:]
        for networkId in networkIds {
            apiNetworkById[networkId] = network(for: networkId)?.networkId ?? networkId
        }

        await withTaskGroup(of: (String, [String: TripRealtimeSnapshot], [ActiveVehiclePosition]).self) { taskGroup in
            for networkId in networkIds {
                let apiNetwork = apiNetworkById[networkId] ?? networkId
                let stops = capped.filter { $0.networkId == networkId }.map(\.stop)
                taskGroup.addTask {
                    async let snapshots = Self.fetchTripSnapshotsWithSchedule(
                        networkId: apiNetwork,
                        stops: stops
                    )
                    async let vehicles = Self.fetchLiveVehicles(networkId: apiNetwork)
                    return (networkId, await snapshots, await vehicles)
                }
            }
            for await (networkId, snapshots, vehicles) in taskGroup {
                guard generation == nearbyLinesGeneration else { return }
                snapshotsByNetwork[networkId] = snapshots
                vehiclesByNetwork[networkId] = vehicles
            }
        }

        guard generation == nearbyLinesGeneration else { return }

        var arrivals = routeArrivals.filter { cappedIds.contains($0.key) }
        var dirArrivals = directionalArrivals.filter { key, _ in
            guard let groupId = key.split(separator: "|", maxSplits: 1).first else { return false }
            return cappedIds.contains(String(groupId))
        }

        typealias ArrivalResult = (groupId: String, group: NearbyMapRouteGroup, dirId: Int, info: NearbyRouteArrivalInfo?)

        await withTaskGroup(of: ArrivalResult.self) { taskGroup in
            for group in capped {
                let snapshots = snapshotsByNetwork[group.networkId] ?? [:]
                let apiNetwork = apiNetworkById[group.networkId] ?? group.networkId
                let dirs = group.directions.isEmpty
                    ? [RouteDirection(directionId: 0, terminusNames: [])]
                    : group.directions
                for dir in dirs {
                    taskGroup.addTask {
                        let vehicles = vehiclesByNetwork[group.networkId] ?? []
                        let vehiclesByTripId = Dictionary(
                            vehicles.compactMap { v in v.tripId.map { ($0, v) } },
                            uniquingKeysWith: { first, _ in first }
                        )
                        let info = await Self.nextDepartureInfo(
                            networkId: apiNetwork,
                            stop: group.stop,
                            scheduleStopId: group.stopId(for: dir.directionId),
                            routeId: group.routeId,
                            direction: dir,
                            snapshots: snapshots,
                            vehiclesByTripId: vehiclesByTripId
                        )
                        return (group.id, group, dir.directionId, info)
                    }
                }
            }
            for await result in taskGroup {
                let dirKey = "\(result.groupId)|\(result.dirId)"
                dirArrivals[dirKey] = result.info
            }
        }

        guard generation == nearbyLinesGeneration else { return }

        arrivals = [:]
        for group in capped {
            let dirs = group.directions.isEmpty
                ? [RouteDirection(directionId: 0, terminusNames: [])]
                : group.directions
            if let best = dirs.compactMap({ dir in
                dirArrivals["\(group.id)|\(dir.directionId)"]
            }).min(by: { $0.minutes < $1.minutes }) {
                arrivals[group.id] = best
            }
        }

        if showPending {
            pendingArrivalGroupIds.subtract(cappedIds)
        }
        if showPending {
            routeArrivals = arrivals
            directionalArrivals = dirArrivals
            sortNearbyRouteGroupsByDeparture(animated: false)
        } else {
            withAnimation(.easeInOut(duration: 0.28)) {
                routeArrivals = arrivals
                directionalArrivals = dirArrivals
                sortNearbyRouteGroupsByDeparture(animated: false)
            }
        }
    }

    /// Au moins une direction avec un prochain passage.
    private func groupHasOperatingArrival(_ group: NearbyMapRouteGroup) -> Bool {
        let dirs = group.directions.isEmpty
            ? [RouteDirection(directionId: 0, terminusNames: [])]
            : group.directions
        return dirs.contains { directionalArrivals["\(group.id)|\($0.directionId)"] != nil }
    }

    /// Prochains départs d'abord (minutes), puis distance arrêt, puis nom de ligne.
    private func sortNearbyRouteGroupsByDeparture(animated: Bool = true) {
        let sorted = nearbyRouteGroups.sorted { a, b in
            let hasA = groupHasOperatingArrival(a)
            let hasB = groupHasOperatingArrival(b)
            if hasA != hasB { return hasA }
            let minutesA = routeArrivals[a.id]?.minutes ?? Int.max
            let minutesB = routeArrivals[b.id]?.minutes ?? Int.max
            if minutesA != minutesB { return minutesA < minutesB }
            if abs(a.distance - b.distance) > 5 { return a.distance < b.distance }
            return a.route.displayName.localizedStandardCompare(b.route.displayName) == .orderedAscending
        }
        guard sorted.map(\.id) != nearbyRouteGroups.map(\.id) else { return }
        if animated {
            withAnimation(.easeInOut(duration: 0.28)) {
                nearbyRouteGroups = sorted
            }
        } else {
            nearbyRouteGroups = sorted
        }
    }

    private struct StopScheduleTripRow: Decodable {
        let tripId: String?
        let departureTime: String?
        let routeId: String?
        let routeType: Int?
        let directionId: Int?
        let tripHeadsign: String?
        let stopId: String?
        let stopSequence: Int?
        var gtfsScheduledDate: Date? = nil
        var gtfsServiceDate: String? = nil
        var gtfsTimeZone: String? = nil
        var gtfsManualDelay: Int? = nil
        var gtfsRealtimeDelay: Int? = nil

        init(
            tripId: String?,
            departureTime: String?,
            routeId: String?,
            routeType: Int?,
            directionId: Int?,
            tripHeadsign: String?,
            stopId: String?,
            stopSequence: Int?
        ) {
            self.tripId = tripId
            self.departureTime = departureTime
            self.routeId = routeId
            self.routeType = routeType
            self.directionId = directionId
            self.tripHeadsign = tripHeadsign
            self.stopId = stopId
            self.stopSequence = stopSequence
        }
    }

    nonisolated fileprivate static func fetchLiveVehicles(networkId: String) async -> [ActiveVehiclePosition] {
        var vehicles = await VehicleRealtimeService.fetchVehiclePositions(networkId: networkId)
        if vehicles.isEmpty {
            vehicles = (try? await SupabaseService.shared.fetchActiveVehicles(networkId: networkId, minutesAgo: 5)) ?? []
        }
        return vehicles
    }

    private static func fetchStopScheduleRows(
        networkId: String,
        stopId: String,
        now: Date = Date()
    ) async -> [StopScheduleTripRow] {
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) {
                return try await fetchPublishedStopScheduleRows(networkId: networkId, stopId: stopId, now: now)
            }
        } catch { return [] }
        let startTime = DateFormatter.hhmmss.string(from: now)
        if await BusScheduleService.shared.supportsStorage(networkId: networkId) {
            do {
                let resolved = try await BusScheduleService.shared.fetchResolvedDepartures(
                    networkId: networkId,
                    stopIds: [stopId],
                    primaryStopId: stopId,
                    date: now,
                    startTime: startTime,
                    includeOvernightFromPreviousDay: Calendar.current.isDateInToday(now),
                    screen: "InteractivePlan"
                )
                return resolved.map { row in
                    StopScheduleTripRow(
                        tripId: row.departure.tripId,
                        departureTime: row.departure.departureTime,
                        routeId: row.departure.routeId,
                        routeType: row.departure.routeType,
                        directionId: nil,
                        tripHeadsign: row.departure.tripHeadsign,
                        stopId: row.stopId,
                        stopSequence: row.departure.stopSequence
                    )
                }
            } catch {
                return []
            }
        }

        BusScheduleDiagnostics.record(networkId: networkId, source: .postgres, screen: "InteractivePlan")
        let cal = Calendar.current
        let dayOfWeek = cal.component(.weekday, from: now) - 1
        let dateCompact = DateFormatter.yyyyMMdd.string(from: now)
        let stopIds = [stopId]

        async let todayTask: [StopScheduleTripRow] = (try? await SupabaseService.shared.rpc(
            "stop_schedule_get_trips",
            params: [
                "p_network_id": networkId,
                "p_stop_ids": stopIds,
                "p_current_time": startTime,
                "p_current_date": dateCompact,
                "p_day_of_week": dayOfWeek
            ]
        )) ?? []

        let yesterday = cal.date(byAdding: .day, value: -1, to: now) ?? now
        let yesterdayCompact = DateFormatter.yyyyMMdd.string(from: yesterday)
        let yesterdayDow = cal.component(.weekday, from: yesterday) - 1

        async let overnightTask: [StopScheduleTripRow] = (try? await SupabaseService.shared.rpc(
            "stop_schedule_get_trips",
            params: [
                "p_network_id": networkId,
                "p_stop_ids": stopIds,
                "p_current_time": "00:00:00",
                "p_current_date": yesterdayCompact,
                "p_day_of_week": yesterdayDow
            ]
        )) ?? []

        let (todayRows, overnightRows) = await (todayTask, overnightTask)
        let overnight = overnightRows.filter {
            guard let time = $0.departureTime,
                  let hour = Int(time.split(separator: ":").first ?? "") else { return false }
            return hour >= 24
        }
        return overnight + todayRows
    }

    private static func fetchPublishedStopScheduleRows(networkId: String, stopId: String, now: Date) async throws -> [StopScheduleTripRow] {
        let manifest = try await GTFSAppDataService.shared.manifest(networkId: networkId)
        var feedCalendar = Calendar(identifier: .gregorian)
        feedCalendar.timeZone = TimeZone(identifier: manifest.timezone) ?? TimeZone(secondsFromGMT: 0)!
        var result: [StopScheduleTripRow] = []
        for offset in [-1, 0, 1] {
            guard let instant = feedCalendar.date(byAdding: .day, value: offset, to: now) else { continue }
            let components = feedCalendar.dateComponents([.year, .month, .day], from: instant)
            guard let selected = Calendar.current.date(from: DateComponents(year: components.year, month: components.month, day: components.day, hour: 12)) else { continue }
            let serviceDate = GTFSAppSource.serviceDateString(on: selected)
            let departures = try await GTFSAppDataService.shared.departures(networkId: networkId, stopIds: [stopId],
                serviceDate: serviceDate, from: offset == -1 ? "24:00:00" : "00:00:00")
            guard !departures.isEmpty else { continue }
            async let cancelled: [CancelledTrip] = SupabaseService.shared.fetch(from: "cancelled_trips",
                query: ["network_id": "eq.\(networkId)", "cancellation_date": "eq.\(serviceDate)"], select: "trip_id,reason")
            async let delayed: [DelayedTrip] = SupabaseService.shared.fetch(from: "delayed_trips",
                query: ["network_id": "eq.\(networkId)", "delay_date": "eq.\(serviceDate)"], select: "trip_id,delay_minutes,reason")
            async let suppressed: [ManualStopSuppression] = SupabaseService.shared.fetch(from: "manual_stop_suppressions",
                query: ["network_id": "eq.\(networkId)", "date_from": "lte.\(serviceDate)", "date_to": "gte.\(serviceDate)"],
                select: "id,network_id,trip_id,stop_id,stop_sequence,date_from,date_to,reason,description,affected_stops_names")
            let (cancellations, delays, suppressions) = try await (cancelled, delayed, suppressed)
            for departure in departures where departure.stopId == stopId && departure.routeType != 715 {
                guard !cancellations.contains(where: { $0.tripId == departure.tripId }),
                      !suppressions.contains(where: { $0.tripId == departure.tripId && $0.stopId == departure.stopId
                        && ($0.stopSequence == nil || $0.stopSequence == departure.stopSequence) }),
                      let scheduled = GTFSAppSource.dateFromGTFS(departure.departureTime, on: selected, timeZone: manifest.timezone),
                      scheduled >= now.addingTimeInterval(-900), scheduled <= now.addingTimeInterval(86400) else { continue }
                var row = StopScheduleTripRow(tripId: departure.tripId, departureTime: departure.departureTime,
                    routeId: departure.routeId, routeType: departure.routeType, directionId: departure.directionId,
                    tripHeadsign: departure.displayHeadsign, stopId: departure.stopId, stopSequence: departure.stopSequence)
                row.gtfsScheduledDate = scheduled
                row.gtfsServiceDate = serviceDate
                row.gtfsTimeZone = manifest.timezone
                row.gtfsManualDelay = delays.first { $0.tripId == departure.tripId }?.delayMinutes
                result.append(row)
            }
        }
        return await applyPublishedMapRealtime(result, networkId: networkId, now: now)
            .sorted { $0.gtfsScheduledDate! < $1.gtfsScheduledDate! }
    }

    private static func publishedMapRealtimeDate(_ row: StopScheduleTripRow) -> Date? {
        guard let day = row.gtfsServiceDate, let name = row.gtfsTimeZone, TimeZone(identifier: name) != nil else { return nil }
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }

    private static func applyPublishedMapRealtime(_ input: [StopScheduleTripRow], networkId: String, now: Date) async -> [StopScheduleTripRow] {
        var rows = input
        let days = Dictionary(grouping: rows, by: \.tripId).mapValues { Set($0.compactMap(\.gtfsServiceDate)) }
        let candidates = rows.indices.filter { days[rows[$0].tripId]?.count == 1 && publishedMapRealtimeDate(rows[$0]) != nil }.prefix(60)
        let groups = Dictionary(grouping: candidates) { rows[$0].gtfsServiceDate! }
        var skipped = Set<Int>()
        for indices in groups.values {
            guard let first = indices.first, let date = publishedMapRealtimeDate(rows[first]) else { continue }
            var schedule: [String: [StopTimeEntry]] = [:]
            for index in indices {
                let row = rows[index]
                guard let tripId = row.tripId else { continue }
                schedule[tripId, default: []].append(StopTimeEntry(stopId: row.stopId, arrivalTime: nil,
                    departureTime: row.departureTime, stopSequence: row.stopSequence, stops: nil))
            }
            let snapshots = await VehicleRealtimeService.fetchAllTripSnapshots(networkId: networkId,
                scheduledStopTimesByTripId: schedule, serviceDate: date, strictIdentifiers: true,
                serviceTimeZone: rows[first].gtfsTimeZone)
            for index in indices {
                let row = rows[index]
                guard let tripId = row.tripId, let snapshot = snapshots[tripId], let stamp = snapshot.observedAt,
                      stamp <= now, now.timeIntervalSince(stamp) < 120 else { continue }
                let repeated = Set(rows.filter { $0.gtfsServiceDate == row.gtfsServiceDate && $0.tripId == row.tripId && $0.stopId == row.stopId }.map(\.stopSequence)).count > 1
                let isSkipped = repeated ? row.stopSequence.map { snapshot.skippedByStopSequence[$0] == true } == true
                    : snapshot.isStopSkipped(stopId: row.stopId, stopSequence: row.stopSequence, strictIdentifiers: true)
                if snapshot.tripCanceled || isSkipped { skipped.insert(index); continue }
                rows[index].gtfsRealtimeDelay = row.stopSequence.flatMap { snapshot.delayByStopSequence[$0] }
                    ?? (repeated ? nil : row.stopId.flatMap { snapshot.delayByStopId[$0] } ?? snapshot.tripDelayMinutes)
            }
        }
        return rows.enumerated().filter { !skipped.contains($0.offset) }.map(\.element)
    }

    private static func nextPublishedDepartureInfo(rows: [StopScheduleTripRow], routeId: String, direction: RouteDirection?, now: Date) -> NearbyRouteArrivalInfo? {
        // Date-scoped manual statuses take precedence over a fresh, exact realtime match.
        let candidates = rows.filter { $0.routeId == routeId && (direction == nil || ($0.directionId ?? 0) == direction?.directionId) }
        let upcoming = candidates.compactMap { row -> (StopScheduleTripRow, Date)? in
            guard let scheduled = row.gtfsScheduledDate else { return nil }
            let effective = scheduled.addingTimeInterval(Double((row.gtfsManualDelay ?? row.gtfsRealtimeDelay ?? 0) * 60))
            guard effective >= now.addingTimeInterval(-30) else { return nil }
            return (row, effective)
        }.sorted { $0.1 < $1.1 }
        guard let (row, effective) = upcoming.first, let scheduled = row.gtfsScheduledDate else { return nil }
        let minutes = max(0, Int(ceil(effective.timeIntervalSince(now) / 60)))
        let clock = DateFormatter()
        clock.timeZone = row.gtfsTimeZone.flatMap(TimeZone.init(identifier:))
        clock.dateFormat = "HH:mm"
        return NearbyRouteArrivalInfo(minutes: minutes, delayMinutes: row.gtfsManualDelay ?? row.gtfsRealtimeDelay ?? 0,
            tripHeadsign: row.tripHeadsign, clockTime: minutes > 60 ? clock.string(from: effective) : nil,
            theoreticalClockTime: clock.string(from: scheduled), effectiveClockTime: clock.string(from: effective))
    }

    /// Directions desservies à cet arrêt.
    /// Une seule direction si les horaires n'en ont qu'une ; sinon les 2 sens GTFS (swipe sur la card).
    private static func directionsForStop(
        networkId: String,
        stopId: String,
        routeId: String,
        routeDirections: [RouteDirection]
    ) async -> [RouteDirection] {
        guard !routeDirections.isEmpty else {
            return [RouteDirection(directionId: 0, terminusNames: ["Direction"])]
        }
        if routeDirections.count == 1 {
            return routeDirections
        }

        let rows = await fetchStopScheduleRows(networkId: networkId, stopId: stopId)
        let matching = rows.filter { row in
            row.routeId == routeId && (row.routeType ?? 0) != 715
        }

        let scheduleDirectionIds = Set(matching.compactMap(\.directionId))

        // Cas clair : un seul sens dans les horaires à cet arrêt (ex. Jean de la Fontaine → Collège).
        if scheduleDirectionIds.count == 1,
           let only = scheduleDirectionIds.first,
           let match = routeDirections.first(where: { $0.directionId == only }) {
            return [match]
        }

        // Deux sens (ou plus) présents dans les horaires.
        if scheduleDirectionIds.count >= 2 {
            let filtered = routeDirections.filter { scheduleDirectionIds.contains($0.directionId) }
            if filtered.count >= 2 {
                return filtered.sorted { $0.directionId < $1.directionId }
            }
            if filtered.count == 1 {
                return filtered
            }
        }

        // direction_id absent ou ambigu : proposer les sens GTFS (swipe + horaires par sens).
        return routeDirections.sorted { $0.directionId < $1.directionId }
    }

    fileprivate static func normalizedHeadsignLabel(_ raw: String) -> String {
        var s = raw
            .replacingOccurrences(of: "<", with: " ")
            .replacingOccurrences(of: ">", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while s.contains("  ") {
            s = s.replacingOccurrences(of: "  ", with: " ")
        }
        return s
            .folding(options: .diacriticInsensitive, locale: .current)
            .lowercased()
    }

    private static func headsignMatchesDirection(_ headsign: String?, direction: RouteDirection) -> Bool {
        guard let headsign, !headsign.isEmpty else { return false }
        let normalizedHeadsign = normalizedHeadsignLabel(headsign)
        guard !normalizedHeadsign.isEmpty else { return false }
        for terminus in direction.terminusNames {
            let normalizedTerminus = normalizedHeadsignLabel(terminus)
            guard !normalizedTerminus.isEmpty else { continue }
            if normalizedHeadsign.contains(normalizedTerminus)
                || normalizedTerminus.contains(normalizedHeadsign) {
                return true
            }
        }
        return false
    }

    private static func rowsForDirection(
        _ rows: [StopScheduleTripRow],
        direction: RouteDirection
    ) -> [StopScheduleTripRow] {
        let byId = rows.filter { $0.directionId == direction.directionId }
        if !byId.isEmpty {
            let byIdAndHeadsign = byId.filter {
                headsignMatchesDirection($0.tripHeadsign, direction: direction)
            }
            if !byIdAndHeadsign.isEmpty { return byIdAndHeadsign }
            // direction_id GTFS prioritaire — le headsign peut ne pas reprendre le terminus affiché.
            return byId
        }

        return rows.filter { headsignMatchesDirection($0.tripHeadsign, direction: direction) }
    }

    private static func resolveTripSnapshot(
        tripId: String,
        in snapshots: [String: TripRealtimeSnapshot]
    ) -> TripRealtimeSnapshot? {
        guard !tripId.isEmpty else { return nil }
        if let snap = snapshots[tripId] { return snap }
        return snapshots.first(where: { tripId.hasSuffix($0.key) || $0.key.hasSuffix(tripId) })?.value
    }

    private static func delayMinutes(
        for row: StopScheduleTripRow,
        stop: BusStop,
        snapshot: TripRealtimeSnapshot?
    ) -> Int {
        guard let snapshot else { return 0 }
        let resolvedStopId = row.stopId ?? stop.stopId
        if let seq = row.stopSequence, let d = snapshot.delayByStopSequence[seq] { return d }
        if let d = snapshot.delayByStopId[resolvedStopId] { return d }
        return snapshot.tripDelayMinutes ?? 0
    }

    private static func buildScheduledStopTimesByTripId(
        from rows: [StopScheduleTripRow],
        defaultStopId: String
    ) -> [String: [StopTimeEntry]] {
        var scheduledByTrip: [String: [StopTimeEntry]] = [:]
        scheduledByTrip.reserveCapacity(rows.count)
        for row in rows {
            guard let tripId = row.tripId, !tripId.isEmpty,
                  let time = row.departureTime else { continue }
            scheduledByTrip[tripId] = [StopTimeEntry(
                stopId: row.stopId ?? defaultStopId,
                arrivalTime: nil,
                departureTime: time,
                stopSequence: row.stopSequence,
                stops: nil
            )]
        }
        return scheduledByTrip
    }

    private static func fetchTripSnapshotsWithSchedule(
        networkId: String,
        stops: [BusStop]
    ) async -> [String: TripRealtimeSnapshot] {
        do { if try await GTFSAppSource.resolve(networkId: networkId) { return [:] } }
        catch { return [:] }
        let uniqueStopIds = Array(Set(stops.map(\.stopId)))
        guard !uniqueStopIds.isEmpty else {
            return await VehicleRealtimeService.fetchAllTripSnapshots(networkId: networkId)
        }

        var allRows: [StopScheduleTripRow] = []
        allRows.reserveCapacity(uniqueStopIds.count * 8)
        await withTaskGroup(of: [StopScheduleTripRow].self) { group in
            for stopId in uniqueStopIds {
                group.addTask {
                    await fetchStopScheduleRows(networkId: networkId, stopId: stopId)
                }
            }
            for await rows in group {
                allRows.append(contentsOf: rows)
            }
        }

        let scheduledByTrip = buildScheduledStopTimesByTripId(
            from: allRows,
            defaultStopId: stops.first?.stopId ?? uniqueStopIds[0]
        )
        return await VehicleRealtimeService.fetchAllTripSnapshots(
            networkId: networkId,
            scheduledStopTimesByTripId: scheduledByTrip
        )
    }

    private static func formatTheoreticalClockTime(_ departureTime: String) -> String {
        let parts = departureTime.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return departureTime }
        return String(format: "%02d:%02d", parts[0] % 24, parts[1])
    }

    private static func nextDepartureInfo(
        networkId: String,
        stop: BusStop,
        scheduleStopId: String? = nil,
        routeId: String,
        direction: RouteDirection? = nil,
        snapshots: [String: TripRealtimeSnapshot],
        vehiclesByTripId: [String: ActiveVehiclePosition]
    ) async -> NearbyRouteArrivalInfo? {
        let now = Date()
        let queryStopId = scheduleStopId ?? stop.stopId
        let rows = await fetchStopScheduleRows(networkId: networkId, stopId: queryStopId)
        if GTFSAppSource.isEnabled(networkId: networkId) {
            return nextPublishedDepartureInfo(rows: rows, routeId: routeId, direction: direction, now: now)
        }

        var matching = rows.filter { row in
            row.routeId == routeId && (row.routeType ?? 0) != 715
        }
        guard !matching.isEmpty else { return nil }

        if let direction {
            var forDirection = rowsForDirection(matching, direction: direction)
            if forDirection.isEmpty {
                // Sens inverse : headsign parfois seul indice si direction_id absent à cet arrêt.
                forDirection = matching.filter {
                    headsignMatchesDirection($0.tripHeadsign, direction: direction)
                }
            }
            guard !forDirection.isEmpty else { return nil }
            matching = forDirection
        }

        matching.sort { lhs, rhs in
            let tripL = lhs.tripId ?? ""
            let tripR = rhs.tripId ?? ""
            let delayL = delayMinutes(
                for: lhs,
                stop: stop,
                snapshot: resolveTripSnapshot(tripId: tripL, in: snapshots)
            )
            let delayR = delayMinutes(
                for: rhs,
                stop: stop,
                snapshot: resolveTripSnapshot(tripId: tripR, in: snapshots)
            )
            let keyL = departureSortKey(time: lhs.departureTime, now: now, delayMinutes: delayL) ?? Int.max
            let keyR = departureSortKey(time: rhs.departureTime, now: now, delayMinutes: delayR) ?? Int.max
            return keyL < keyR
        }

        for row in matching {
            guard let time = row.departureTime else { continue }
            let tripId = row.tripId ?? ""
            let snapshot = resolveTripSnapshot(tripId: tripId, in: snapshots)
            let resolvedStopId = row.stopId ?? stop.stopId
            let delay = delayMinutes(for: row, stop: stop, snapshot: snapshot)
            let vehicle = tripId.isEmpty ? nil : vehiclesByTripId[tripId]

            if isStopPassedForTrip(
                vehicle: vehicle,
                stopSequence: row.stopSequence,
                stopId: resolvedStopId,
                departureTime: time,
                now: now,
                delayMinutes: delay
            ) {
                continue
            }

            let isAtStop = isVehicleAtStop(
                vehicle: vehicle,
                stopId: resolvedStopId,
                stopSequence: row.stopSequence,
                stopLat: stop.stopLat,
                stopLon: stop.stopLon
            )

            guard let minutes = minutesUntilArrival(
                departureTime: time,
                now: now,
                delayMinutes: delay,
                vehicle: vehicle,
                stopLat: stop.stopLat,
                stopLon: stop.stopLon,
                isAtStop: isAtStop
            ) else { continue }

            let seconds = secondsUntilDeparture(time: time, now: now, delayMinutes: delay)
            let hasConnectedVehicle = vehicle.map { !$0.isVeryStale } ?? false
            let isApproaching = hasConnectedVehicle && !isAtStop && (seconds ?? 999) >= 0 && (seconds ?? 999) <= 30
            return makeNearbyRouteArrivalInfo(
                departureTime: time,
                now: now,
                delayMinutes: delay,
                minutes: minutes,
                hasConnectedVehicle: hasConnectedVehicle,
                isAtStop: isAtStop,
                isApproaching: isApproaching,
                tripHeadsign: row.tripHeadsign
            )
        }

        // Repli : horaire calendaire encore à venir (évite « — » quand le prochain bus est > 1 h).
        for row in matching {
            guard let time = row.departureTime else { continue }
            let tripId = row.tripId ?? ""
            let snapshot = resolveTripSnapshot(tripId: tripId, in: snapshots)
            let delay = delayMinutes(for: row, stop: stop, snapshot: snapshot)
            guard let seconds = secondsUntilDeparture(time: time, now: now, delayMinutes: delay),
                  seconds > 0 else { continue }
            let minutes = max(0, Int(ceil(seconds / 60)))
            return makeNearbyRouteArrivalInfo(
                departureTime: time,
                now: now,
                delayMinutes: delay,
                minutes: minutes,
                hasConnectedVehicle: false,
                isAtStop: false,
                isApproaching: false,
                tripHeadsign: row.tripHeadsign
            )
        }

        return nil
    }

    private static func makeNearbyRouteArrivalInfo(
        departureTime: String,
        now: Date,
        delayMinutes: Int,
        minutes: Int,
        hasConnectedVehicle: Bool,
        isAtStop: Bool,
        isApproaching: Bool,
        tripHeadsign: String? = nil
    ) -> NearbyRouteArrivalInfo {
        let theoreticalClock = formatTheoreticalClockTime(departureTime)
        let effectiveClock = effectiveDepartureClockTime(
            departureTime: departureTime,
            now: now,
            delayMinutes: delayMinutes
        )
        let displayClock = effectiveClock ?? theoreticalClock
        return NearbyRouteArrivalInfo(
            minutes: minutes,
            hasConnectedVehicle: hasConnectedVehicle,
            delayMinutes: delayMinutes,
            isAtStop: isAtStop,
            isApproaching: isApproaching,
            tripHeadsign: tripHeadsign,
            clockTime: minutes > 60 ? displayClock : nil,
            theoreticalClockTime: theoreticalClock,
            effectiveClockTime: effectiveClock ?? theoreticalClock
        )
    }

    nonisolated fileprivate static func isStopPassedForTrip(
        vehicle: ActiveVehiclePosition?,
        stopSequence: Int?,
        stopId: String,
        departureTime: String,
        now: Date,
        delayMinutes: Int
    ) -> Bool {
        if let vehicle, !vehicle.isVeryStale,
           let vid = vehicle.stopId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !vid.isEmpty,
           vid == stopId {
            let rawStatus = vehicle.currentStatus?.uppercased() ?? ""
            let isMoving = rawStatus.contains("IN_TRANSIT") || rawStatus == "INCOMING_AT" || rawStatus == "2"
            if isMoving { return false }
        }

        guard let seconds = secondsUntilDeparture(time: departureTime, now: now, delayMinutes: delayMinutes) else {
            return true
        }

        // Horaire encore à venir : ne pas marquer passé via stopSequence (évite « Fin de service »
        // ~1 min avant le départ théorique quand le bus est en avance sur l'horaire).
        if seconds > 0 { return false }

        // Après l'heure prévue : séquence véhicule si dispo (bus en retard), sinon seuil horaire.
        if let vehicle, !vehicle.isVeryStale, let vehicleSeq = vehicle.stopSequence, let stopSeq = stopSequence {
            return stopSeq < vehicleSeq
        }
        return seconds < -30
    }

    nonisolated fileprivate static func isVehicleAtStop(
        vehicle: ActiveVehiclePosition?,
        stopId: String,
        stopSequence: Int?,
        stopLat: Double,
        stopLon: Double
    ) -> Bool {
        guard let vehicle, !vehicle.isVeryStale else { return false }

        let stopIdMatches: Bool = {
            guard let vehicleStopId = vehicle.stopId?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !vehicleStopId.isEmpty else { return false }
            return vehicleStopId == stopId
        }()
        let seqMatches: Bool = {
            guard let stopSeq = stopSequence, let vehicleSeq = vehicle.stopSequence else { return false }
            return stopSeq == vehicleSeq
        }()

        if let coord = vehicle.coordinate {
            let dist = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                .distance(from: CLLocation(latitude: stopLat, longitude: stopLon))
            if dist < 30 { return true }
        }

        let rawStatus = vehicle.currentStatus?.uppercased() ?? ""
        let isStoppedStatus = rawStatus.contains("STOPPED_AT") || rawStatus == "STOPPED" || rawStatus == "1"
        return isStoppedStatus && (stopIdMatches || seqMatches)
    }

    nonisolated fileprivate static func minutesUntilArrival(
        departureTime: String,
        now: Date,
        delayMinutes: Int,
        vehicle: ActiveVehiclePosition?,
        stopLat: Double,
        stopLon: Double,
        isAtStop: Bool
    ) -> Int? {
        if isAtStop { return 0 }

        if let vehicle, !vehicle.isVeryStale,
           let gpsMinutes = estimatedMinutesFromGPS(vehicle: vehicle, stopLat: stopLat, stopLon: stopLon) {
            return gpsMinutes
        }

        guard let seconds = secondsUntilDeparture(time: departureTime, now: now, delayMinutes: delayMinutes),
              seconds > -30 else { return nil }
        return max(0, Int(ceil(seconds / 60)))
    }

    nonisolated fileprivate static func estimatedMinutesFromGPS(
        vehicle: ActiveVehiclePosition,
        stopLat: Double,
        stopLon: Double
    ) -> Int? {
        guard let coord = vehicle.coordinate else { return nil }
        let meters = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
            .distance(from: CLLocation(latitude: stopLat, longitude: stopLon))
        if meters < 30 { return 0 }
        if let speed = vehicle.speed, speed > 0.5 {
            return max(0, Int(ceil(meters / speed / 60.0)))
        }
        return nil
    }

    nonisolated fileprivate static func effectiveDepartureClockTime(
        departureTime: String,
        now: Date,
        delayMinutes: Int
    ) -> String? {
        guard let seconds = secondsUntilDeparture(time: departureTime, now: now, delayMinutes: delayMinutes),
              seconds > 0 else { return nil }
        let effective = now.addingTimeInterval(seconds)
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: effective)
    }

    nonisolated fileprivate static func secondsUntilDeparture(
        time: String,
        now: Date,
        delayMinutes: Int
    ) -> Double? {
        let parts = time.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return nil }

        let cal = Calendar.current
        var comps = cal.dateComponents([.year, .month, .day], from: now)
        let rawHour = parts[0]
        if rawHour >= 24, let baseDay = cal.date(from: comps),
           let shiftedDay = cal.date(byAdding: .day, value: rawHour / 24, to: baseDay) {
            comps = cal.dateComponents([.year, .month, .day], from: shiftedDay)
            comps.hour = rawHour % 24
        } else {
            comps.hour = rawHour % 24
        }
        comps.minute = parts[1]
        comps.second = parts.count > 2 ? parts[2] : 0

        guard let sched = cal.date(from: comps) else { return nil }
        return sched.addingTimeInterval(Double(delayMinutes * 60)).timeIntervalSince(now)
    }

    nonisolated fileprivate static func departureSortKey(time: String?, now: Date, delayMinutes: Int) -> Int? {
        guard let time else { return nil }
        guard let seconds = secondsUntilDeparture(time: time, now: now, delayMinutes: delayMinutes) else { return nil }
        return Int(seconds.rounded())
    }

    /// Prochain passage calendaire (GTFS + calendar_dates via RPC), horaires ≥ 24 h inclus.
    private static func minutesUntilDeparture(time: String, now: Date, delayMinutes: Int) -> Int? {
        guard let seconds = secondsUntilDeparture(time: time, now: now, delayMinutes: delayMinutes),
              seconds > -30 else { return nil }
        return max(0, Int(ceil(seconds / 60)))
    }

    private static func routesAtStop(
        stop: BusStop,
        distance: CLLocationDistance
    ) async -> [RouteCandidate] {
        do {
            if try await GTFSAppSource.resolve(networkId: stop.networkId) {
                let routes = try await GTFSAppDataService.shared.stopRoutes(networkId: stop.networkId, stopId: stop.stopId)
                return routes.filter(BusRouteDisplaySort.isRouteVisible).map {
                    RouteCandidate(networkId: stop.networkId, routeId: $0.routeId, distance: distance, stop: stop)
                }
            }
        } catch { return [] }
        struct RouteRow: Decodable {
            let routeId: String?
        }
        guard let rows: [RouteRow] = try? await SupabaseService.shared.rpc(
            "stopmap_get_routes",
            params: ["p_network_id": stop.networkId, "p_stop_id": stop.stopId]
        ) else { return [] }

        var seen = Set<String>()
        return rows.compactMap { row -> RouteCandidate? in
            guard let routeId = row.routeId, !routeId.isEmpty else { return nil }
            guard seen.insert(routeId).inserted else { return nil }
            return RouteCandidate(networkId: stop.networkId, routeId: routeId, distance: distance, stop: stop)
        }
    }

    func nearestNetworks(to location: CLLocation, limit: Int, maxDistance: CLLocationDistance) -> [NearbyBusNetwork] {
        networkSummaries.compactMap { summary -> NearbyBusNetwork? in
            guard let network = network(for: summary.networkId) else { return nil }
            let centroid = CLLocation(latitude: summary.latitude, longitude: summary.longitude)
            let distance = centroid.distance(from: location)
            guard distance <= maxDistance else { return nil }
            return NearbyBusNetwork(
                network: network,
                latitude: summary.latitude,
                longitude: summary.longitude,
                distance: distance
            )
        }
        .sorted { $0.distance < $1.distance }
        .prefix(limit)
        .map { $0 }
    }

    func updateVisibleRegion(_ region: MKCoordinateRegion) {
        lastVisibleRegion = region
    }

    /// Arrêts dont le point est dans le cercle de recherche (centre carte + rayon).
    private func stopsWithinRadius(
        center: CLLocationCoordinate2D,
        radius: CLLocationDistance,
        fetched: [BusStop],
        limit: Int = 20
    ) -> [(BusStop, CLLocationDistance)] {
        let origin = CLLocation(latitude: center.latitude, longitude: center.longitude)
        var seenStopKeys = Set<String>()
        var uniqueStops: [(BusStop, CLLocationDistance)] = []

        func consider(_ stop: BusStop) {
            let key = "\(stop.networkId)|\(stop.stopId)"
            guard seenStopKeys.insert(key).inserted else { return }
            let dist = CLLocation(latitude: stop.stopLat, longitude: stop.stopLon).distance(from: origin)
            guard dist <= radius else { return }
            uniqueStops.append((stop, dist))
        }

        for stop in fetched { consider(stop) }
        for stop in visibleMapStops { consider(stop) }

        uniqueStops.sort { $0.1 < $1.1 }
        if uniqueStops.count > limit {
            uniqueStops = Array(uniqueStops.prefix(limit))
        }
        return uniqueStops
    }

    private func stopsWithinFocusCircle(
        center: CLLocationCoordinate2D,
        fetched: [BusStop]
    ) -> [(BusStop, CLLocationDistance)] {
        stopsWithinRadius(
            center: center,
            radius: Self.focusRadiusMeters,
            fetched: fetched,
            limit: 20
        )
    }

    private static func normalizedStopName(_ raw: String) -> String {
        raw.folding(options: .diacriticInsensitive, locale: .current)
            .lowercased()
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Tous les points « même nom » dans le rayon footer (~200 m) — ex. Mairie sens Gare + Collège.
    private func relatedStopsForDirections(
        anchor: BusStop,
        center: CLLocationCoordinate2D,
        fetched: [BusStop]
    ) -> [BusStop] {
        let origin = CLLocation(latitude: center.latitude, longitude: center.longitude)
        let normalizedName = Self.normalizedStopName(anchor.stopName)

        var seen = Set<String>()
        var stops: [(BusStop, CLLocationDistance)] = []

        func consider(_ stop: BusStop) {
            if !normalizedName.isEmpty,
               Self.normalizedStopName(stop.stopName) != normalizedName {
                return
            }
            let key = "\(stop.networkId)|\(stop.stopId)"
            guard seen.insert(key).inserted else { return }
            let dist = CLLocation(latitude: stop.stopLat, longitude: stop.stopLon).distance(from: origin)
            guard dist <= Self.lineCardRadiusMeters else { return }
            stops.append((stop, dist))
        }

        consider(anchor)
        for stop in collocatedStops(for: anchor) { consider(stop) }
        for stop in fetched { consider(stop) }
        for stop in visibleMapStops { consider(stop) }

        stops.sort { $0.1 < $1.1 }
        return stops.map(\.0)
    }

    private func resolveRouteCandidateAnchor(
        _ candidate: RouteCandidate,
        lineCardStops: [(BusStop, CLLocationDistance)]
    ) -> RouteCandidate? {
        guard candidate.distance <= Self.lineCardRadiusMeters else { return nil }

        if let exact = lineCardStops.first(where: {
            $0.0.stopId == candidate.stop.stopId && $0.0.networkId == candidate.stop.networkId
        }) {
            return RouteCandidate(
                networkId: candidate.networkId,
                routeId: candidate.routeId,
                distance: exact.1,
                stop: exact.0
            )
        }

        let normalizedName = Self.normalizedStopName(candidate.stop.stopName)
        if !normalizedName.isEmpty,
           let nameAnchor = lineCardStops
            .filter({ Self.normalizedStopName($0.0.stopName) == normalizedName })
            .min(by: { $0.1 < $1.1 }) {
            return RouteCandidate(
                networkId: candidate.networkId,
                routeId: candidate.routeId,
                distance: nameAnchor.1,
                stop: nameAnchor.0
            )
        }

        return candidate
    }

    private static func mergeDirectionsForCard(
        networkId: String,
        routeId: String,
        routeDirections: [RouteDirection],
        relatedStops: [BusStop]
    ) async -> (directions: [RouteDirection], directionStopIds: [Int: String]) {
        var perStopDirections: [(stop: BusStop, dirs: [RouteDirection])] = []
        perStopDirections.reserveCapacity(relatedStops.count)
        for stop in relatedStops {
            let dirs = await directionsForStop(
                networkId: networkId,
                stopId: stop.stopId,
                routeId: routeId,
                routeDirections: routeDirections
            )
            guard !dirs.isEmpty else { continue }
            perStopDirections.append((stop, dirs))
        }

        var directionStopIds: [Int: String] = [:]
        var merged: [RouteDirection] = []
        var seen = Set<Int>()

        for (stop, dirs) in perStopDirections where dirs.count == 1 {
            let dir = dirs[0]
            guard seen.insert(dir.directionId).inserted else { continue }
            merged.append(dir)
            directionStopIds[dir.directionId] = stop.stopId
        }

        for (stop, dirs) in perStopDirections where dirs.count > 1 {
            for dir in dirs {
                guard seen.insert(dir.directionId).inserted else { continue }
                merged.append(dir)
                directionStopIds[dir.directionId] = stop.stopId
            }
        }

        merged.sort { $0.directionId < $1.directionId }
        return (merged, directionStopIds)
    }

    func refreshVisibleMapStops(for region: MKCoordinateRegion) {
        visibleMapStopsTask?.cancel()
        visibleMapStopsGeneration += 1
        let generation = visibleMapStopsGeneration
        let radius = Self.fetchRadiusMeters(for: region)
        visibleMapStopsTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 280_000_000)
            guard !Task.isCancelled, let self else { return }

            let keepRadius = radius * 1.65
            let latPad = region.span.latitudeDelta / 2 * 1.35
            let lonPad = region.span.longitudeDelta / 2 * 1.35
            let minLat = region.center.latitude - latPad
            let maxLat = region.center.latitude + latPad
            let minLon = region.center.longitude - lonPad
            let maxLon = region.center.longitude + lonPad
            let limit = Self.visibleStopsFetchLimit(for: region)

            var stops: [BusStop] = []
            do {
                stops = try await SupabaseService.shared.fetchStopsInBBox(
                    minLat: minLat,
                    maxLat: maxLat,
                    minLon: minLon,
                    maxLon: maxLon,
                    limit: limit
                )
            } catch {
                stops = (try? await SupabaseService.shared.fetchBusStopsNear(
                    coordinate: region.center,
                    radiusMeters: radius,
                    limit: limit
                )) ?? []
            }

            guard generation == self.visibleMapStopsGeneration else { return }
            if !stops.isEmpty {
                CollocatedStopsIndex.shared.mergeStops(stops)
            }
            let merged = self.mergedVisibleMapStops(
                incoming: stops,
                center: region.center,
                keepRadiusMeters: keepRadius
            )
            let signature = Self.visibleMapStopsSignature(merged)
            guard signature != self.lastPublishedVisibleMapStopsSignature else { return }
            self.lastPublishedVisibleMapStopsSignature = signature
            self.visibleMapStops = merged
        }
    }

    private static func visibleMapStopsSignature(_ stops: [BusStop]) -> String {
        var hasher = Hasher()
        hasher.combine(stops.count)
        for id in stops.map(\.id).sorted().prefix(512) {
            hasher.combine(id)
        }
        return String(hasher.finalize())
    }

    private static func visibleStopsFetchLimit(for region: MKCoordinateRegion) -> Int {
        if region.span.latitudeDelta > 0.014 { return 400 }
        if region.span.latitudeDelta > 0.008 { return 800 }
        return 1200
    }

    /// Fusionne les chargements successifs pour ne pas perdre les arrêts en bord de carte.
    private func mergedVisibleMapStops(
        incoming: [BusStop],
        center: CLLocationCoordinate2D,
        keepRadiusMeters: CLLocationDistance
    ) -> [BusStop] {
        var byId: [String: BusStop] = Dictionary(uniqueKeysWithValues: visibleMapStops.map { ($0.id, $0) })
        for stop in incoming {
            byId[stop.id] = stop
        }
        let origin = CLLocation(latitude: center.latitude, longitude: center.longitude)
        let kept = byId.values.filter { stop in
            CLLocation(latitude: stop.stopLat, longitude: stop.stopLon).distance(from: origin) <= keepRadiusMeters
        }
        if kept.count <= 1200 { return Array(kept) }
        return kept
            .sorted {
                let d0 = CLLocation(latitude: $0.stopLat, longitude: $0.stopLon).distance(from: origin)
                let d1 = CLLocation(latitude: $1.stopLat, longitude: $1.stopLon).distance(from: origin)
                return d0 < d1
            }
            .prefix(1200)
            .map { $0 }
    }

    static func fetchRadiusMeters(for region: MKCoordinateRegion) -> CLLocationDistance {
        let latHalf = region.span.latitudeDelta / 2 * 111_320
        let lonHalf = region.span.longitudeDelta / 2 * 111_320
            * abs(cos(region.center.latitude * .pi / 180))
        let diagonal = sqrt(latHalf * latHalf + lonHalf * lonHalf)
        return min(max(diagonal * 1.45, 450), 12_000)
    }

    /// Update the highlighted route stop nearest the given map center, within `focusRadiusMeters`.
    func updateFocusNearestRouteStop(center: CLLocationCoordinate2D) {
        guard !highlightedRouteStops.isEmpty else {
            focusNearestRouteStop = nil
            return
        }
        let origin = CLLocation(latitude: center.latitude, longitude: center.longitude)
        let nearest = highlightedRouteStops.min {
            let a = CLLocation(latitude: $0.stopLat, longitude: $0.stopLon).distance(from: origin)
            let b = CLLocation(latitude: $1.stopLat, longitude: $1.stopLon).distance(from: origin)
            return a < b
        }
        if let nearest {
            let dist = CLLocation(latitude: nearest.stopLat, longitude: nearest.stopLon).distance(from: origin)
            focusNearestRouteStop = dist <= Self.focusRadiusMeters ? nearest : nil
        } else {
            focusNearestRouteStop = nil
        }
    }

    /// Call this before a programmatic compensating pan so the next region-change
    /// callback doesn't trigger a redundant nearby-lines refresh.
    func suppressNextNearbyRefresh(for coordinate: CLLocationCoordinate2D) {
        lastRefreshedCoordinate = coordinate
    }

    var currentVisibleRegion: MKCoordinateRegion? { lastVisibleRegion }

    private static func fallbackRouteColor(_ routeId: String) -> Color {
        var hash = 0
        for scalar in routeId.unicodeScalars {
            hash = Int(scalar.value) &+ ((hash << 5) &- hash)
        }
        let hue = Double(abs(hash) % 360) / 360.0
        return Color(hue: hue, saturation: 0.72, brightness: 0.82).darken(by: 0.16)
    }

    private func fetchNetworks() async throws -> [BusNetwork] {
        let rows: [NetworkRow]
        do {
            rows = try await SupabaseService.shared.fetch(
                from: "networks",
                select: "network_id,network_name,network_description,region,logo_url,has_gtfs_rt_vp_api,has_siri_vm_api",
                order: "network_name"
            )
        } catch {
            rows = try await SupabaseService.shared.fetch(
                from: "networks",
                select: "network_id,network_name,network_description,region,has_gtfs_rt_vp_api,has_siri_vm_api",
                order: "network_name"
            )
        }
        vehicleEnabledNetworkIds = Set(
            rows.filter { $0.hasVehicleApi }.map { InteractivePlanViewModel.sourceNetworkKey($0.networkId) }
        )
        vehicleNetworkIdByNormalized = Dictionary(
            rows.filter { $0.hasVehicleApi }.map {
                (InteractivePlanViewModel.sourceNetworkKey($0.networkId), $0.networkId)
            },
            uniquingKeysWith: { first, _ in first }
        )

        let agencies: [AgencyRow] = try await SupabaseService.shared.fetch(
            from: "agency",
            select: "agency_id,network_id,agency_name,network_type"
        )
        let agencyByNetwork = Dictionary(
            agencies.map { (InteractivePlanViewModel.sourceNetworkKey($0.networkId), $0) },
            uniquingKeysWith: { first, _ in first }
        )

        let networks = rows.map { row -> BusNetwork in
            var network = BusNetwork(
                networkId: row.networkId,
                networkName: row.networkName,
                networkDescription: row.networkDescription,
                region: row.region,
                logoUrl: row.logoUrl
            )
            if let agency = agencyByNetwork[InteractivePlanViewModel.sourceNetworkKey(row.networkId)] {
                network.agencyName = agency.agencyName
                network.networkType = agency.networkType
            }
            return network
        }
        RemoteLogoRegistry.register(networks: networks)
        let logoURLs = networks.compactMap(\.logoURL)
        Task.detached(priority: .utility) {
            await LogoFileLoader.prefetchRemoteLogos(logoURLs)
        }
        return networks
    }

    private struct NetworkRow: Decodable {
        let networkId: String
        let networkName: String
        let networkDescription: String?
        let region: String?
        let logoUrl: String?
        let hasGtfsRtVpApi: Bool?
        let hasSiriVmApi: Bool?

        var hasVehicleApi: Bool { hasGtfsRtVpApi == true || hasSiriVmApi == true }
    }

    private struct AgencyRow: Decodable {
        let agencyId: String
        let networkId: String
        let agencyName: String
        let networkType: String?
    }

    private func rebuildIndexes() {
        networkStopsCache.removeAll(keepingCapacity: true)
        networkCentroids.removeAll(keepingCapacity: true)

        var grouped: [String: [BusStop]] = [:]
        grouped.reserveCapacity(networks.count)
        for stop in stops {
            let key = InteractivePlanViewModel.sourceNetworkKey(stop.networkId)
            grouped[key, default: []].append(stop)
        }
        for (normId, networkStops) in grouped {
            networkStopsCache[networkStops[0].networkId] = networkStops
            let count = Double(networkStops.count)
            networkCentroids[normId] = CLLocationCoordinate2D(
                latitude: networkStops.reduce(0.0) { $0 + $1.stopLat } / count,
                longitude: networkStops.reduce(0.0) { $0 + $1.stopLon } / count
            )
        }
        rebuildNetworkSummaries(from: stops)
    }

    private func rebuildNetworkSummaries(from source: [BusStop]) {
        var grouped: [String: [BusStop]] = [:]
        grouped.reserveCapacity(networks.count)

        for stop in source {
            let key = InteractivePlanViewModel.sourceNetworkKey(stop.networkId)
            grouped[key, default: []].append(stop)
        }

        networkSummaries = grouped.map { networkId, networkStops in
            let latSum = networkStops.reduce(0.0) { $0 + $1.stopLat }
            let lonSum = networkStops.reduce(0.0) { $0 + $1.stopLon }
            let count = Double(networkStops.count)
            return NetworkMapSummary(
                networkId: networkId,
                networkName: networkName(for: networkId),
                latitude: latSum / count,
                longitude: lonSum / count,
                stopCount: networkStops.count,
                coverageRadiusMeters: Self.coverageRadiusMeters(for: networkStops)
            )
        }
        .sorted { $0.networkName.localizedCaseInsensitiveCompare($1.networkName) == .orderedAscending }
    }

    private static func coverageRadiusMeters(for networkStops: [BusStop]) -> CLLocationDistance {
        guard !networkStops.isEmpty else { return 1200 }
        let latSum = networkStops.reduce(0.0) { $0 + $1.stopLat }
        let lonSum = networkStops.reduce(0.0) { $0 + $1.stopLon }
        let count = Double(networkStops.count)
        let center = CLLocation(latitude: latSum / count, longitude: lonSum / count)
        var maxDist: CLLocationDistance = 0
        for stop in networkStops {
            let loc = CLLocation(latitude: stop.stopLat, longitude: stop.stopLon)
            maxDist = max(maxDist, center.distance(from: loc))
        }
        return min(max(maxDist * 1.25, 500), 50_000)
    }
}

// MARK: - Map

private struct InteractiveStopsMapView: UIViewRepresentable {
    let stops: [BusStop]
    let networkSummaries: [NetworkMapSummary]
    let networksById: [String: BusNetwork]
    let isSearchActive: Bool
    let radiusOnlyMode: Bool
    let selectedStopId: String?
    let centerOnCoordinate: CLLocationCoordinate2D?
    let centerOnToken: Int
    let centerRegionMeters: CLLocationDistance
    let routePolylines: [[CLLocationCoordinate2D]]
    let routeLineColor: Color
    let routeStops: [MapStopItem]
    let routeFitToken: Int
    let selectedVehicleId: String?
    let showLiveVehicles: Bool
    let vehicles: [ActiveVehiclePosition]
    let vehicleRouteColors: [String: Color]
    let vehicleTypesMap: [String: String]
    let vehicleRouteTypes: [String: Int]
    let vehicleRouteMetadataRevision: Int
    let collocatedStops: (BusStop) -> [BusStop]
    let zoomToken: Int
    let zoomIn: Bool
    var mapBottomInset: CGFloat = 0
    var mapCenterBottomInset: CGFloat = 0
    var mapFocusPointY: CGFloat? = nil
    var focusedRouteStop: MapStopItem? = nil
    var nearbyHighlightedStopId: String? = nil
    var searchRadiusCenter: CLLocationCoordinate2D? = nil
    var searchRadiusMeters: CLLocationDistance? = nil
    let addressPins: [InteractivePlanAddressSuggestion]
    let highlightedAddressPinId: String?
    let addressPinsFitToken: Int
    let onSelectStop: (BusStop) -> Void
    let onSelectNetwork: (BusNetwork) -> Void
    let onSelectVehicle: (ActiveVehiclePosition) -> Void
    let onRegionChange: (MKCoordinateRegion) -> Void
    let onUserMapInteraction: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onSelectStop: onSelectStop,
            onSelectNetwork: onSelectNetwork,
            onSelectVehicle: onSelectVehicle,
            onRegionChange: onRegionChange,
            onUserMapInteraction: onUserMapInteraction,
            collocatedStops: collocatedStops,
            networksById: networksById
        )
    }

    func makeUIView(context: Context) -> MKMapView {
        let mapView = MKMapView()
        mapView.delegate = context.coordinator
        mapView.mapType = .mutedStandard
        mapView.pointOfInterestFilter = .excludingAll
        mapView.showsCompass = true
        mapView.showsUserLocation = true
        mapView.register(MKMarkerAnnotationView.self, forAnnotationViewWithReuseIdentifier: Coordinator.stopReuseID)
        mapView.register(MKMarkerAnnotationView.self, forAnnotationViewWithReuseIdentifier: Coordinator.networkReuseID)
        mapView.register(InteractiveNetworkLogoAnnotationView.self, forAnnotationViewWithReuseIdentifier: Coordinator.networkLogoReuseID)
        mapView.register(MKMarkerAnnotationView.self, forAnnotationViewWithReuseIdentifier: Coordinator.scatterReuseID)
        mapView.register(MKMarkerAnnotationView.self, forAnnotationViewWithReuseIdentifier: Coordinator.busClusterReuseID)
        mapView.register(MKMarkerAnnotationView.self, forAnnotationViewWithReuseIdentifier: Coordinator.clusterReuseID)
        mapView.register(RouteStopAnnotationView.self, forAnnotationViewWithReuseIdentifier: RouteStopAnnotationView.reuseID)
        mapView.register(RouteStopAnnotationView.self, forAnnotationViewWithReuseIdentifier: RouteStopAnnotationView.transitDotReuseID)
        mapView.register(MKMarkerAnnotationView.self, forAnnotationViewWithReuseIdentifier: Coordinator.addressPinReuseID)
        context.coordinator.attach(mapView)
        context.coordinator.scheduleRegionReport(for: mapView)
        context.coordinator.startHeadingUpdates()
        return mapView
    }

    func updateUIView(_ mapView: MKMapView, context: Context) {
        let newInsets = UIEdgeInsets(top: 0, left: 0, bottom: mapBottomInset, right: 0)
        if mapView.layoutMargins != newInsets {
            mapView.layoutMargins = newInsets
        }
        context.coordinator.collocatedStops = collocatedStops
        context.coordinator.updateData(
            stops: stops,
            networkSummaries: networkSummaries,
            networksById: networksById,
            isSearchActive: isSearchActive,
            radiusOnlyMode: radiusOnlyMode
        )
        context.coordinator.updateSelection(selectedStopId: selectedStopId, in: mapView)
        context.coordinator.liveRouteLineColor = routeLineColor
        context.coordinator.syncLiveVehicles(
            on: mapView,
            vehicles: vehicles,
            showLiveVehicles: showLiveVehicles,
            selectedVehicleId: selectedVehicleId,
            vehicleRouteColors: vehicleRouteColors,
            vehicleTypesMap: vehicleTypesMap,
            vehicleRouteTypes: vehicleRouteTypes,
            vehicleRouteMetadataRevision: vehicleRouteMetadataRevision,
            routeLineColor: routeLineColor,
            routeFitToken: routeFitToken
        )

        context.coordinator.mapFocusPointY = mapFocusPointY
        _ = centerOnToken
        context.coordinator.noteCenterRequest(token: centerOnToken)
        if let centerOnCoordinate {
            context.coordinator.center(
                on: centerOnCoordinate,
                mapView: mapView,
                bottomInset: mapCenterBottomInset,
                focusPointY: mapFocusPointY,
                zoomMeters: centerRegionMeters
            )
        }

        if zoomToken != context.coordinator.lastZoomToken {
            context.coordinator.lastZoomToken = zoomToken
            context.coordinator.zoom(mapView, zoomIn: zoomIn)
        }

        context.coordinator.routeFitBottomInset = mapCenterBottomInset

        context.coordinator.syncRouteOverlays(
            on: mapView,
            polylines: routePolylines,
            color: routeLineColor,
            fitToken: routeFitToken
        )
        context.coordinator.syncRouteStopAnnotations(
            on: mapView,
            stops: routeStops,
            color: routeLineColor,
            focusedStopId: focusedRouteStop?.stopId
        )
        context.coordinator.syncNearbyStopHighlight(
            on: mapView,
            stopId: nearbyHighlightedStopId
        )
        context.coordinator.syncSearchRadiusOverlay(
            on: mapView,
            center: searchRadiusCenter,
            radius: searchRadiusMeters
        )
        context.coordinator.syncAddressPins(
            on: mapView,
            pins: addressPins,
            highlightedId: highlightedAddressPinId,
            fitToken: addressPinsFitToken
        )
    }

    static func dismantleUIView(_ uiView: MKMapView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate, CLLocationManagerDelegate {
        static let stopReuseID = "InteractiveStop"
        static let networkReuseID = "InteractiveNetwork"
        static let clusterReuseID = "InteractiveCluster"
        static let scatterReuseID = "InteractiveScatter"
        static let busClusterReuseID = "InteractiveBusCluster"
        static let networkLogoReuseID = "InteractiveNetworkLogo"
        static let addressPinReuseID = "InteractiveAddressPin"

        private static let networkModeSpanThreshold = 0.14
        /// Au-delà de ce span (~zoom 14), les arrêts passent en clusters MapKit (comme bus-connect).
        private static let stopClusteringSpanThreshold = 0.014
        private static let stopClusteringEnterSpanMultiplier = 1.04
        private static let stopClusteringExitSpanMultiplier = 0.96
        /// Début / pleine visibilité des logos réseau au dézoom.
        private static let networkOverlayFadeStartSpan = 0.016
        private static let networkOverlayFadeFullSpan = 0.048
        private static let stopsOverlayFadeStartSpan = 0.034
        private static let stopsOverlayFadeEndSpan = 0.072
        private static let overlayOpacityAnimationDuration: TimeInterval = 0.2
        private static let maxVisibleStops = 1200
        private static let maxScatterCount = 12
        private static let batchSize = 80
        private static let vehicleBatchSize = 80
        /// Durée d'interpolation linéaire entre deux positions GPS d'un véhicule (~2 s).
        private static let vehiclePositionAnimationDuration: TimeInterval = 2.0
        private static let regionDebounce: TimeInterval = 0.32
        private static let regionIdleDelay: TimeInterval = 0.14
        private static let tileScale = 80.0

        private let onSelectStop: (BusStop) -> Void
        private let onSelectNetwork: (BusNetwork) -> Void
        private let onSelectVehicle: (ActiveVehiclePosition) -> Void
        private let onRegionChange: (MKCoordinateRegion) -> Void
        private let onUserMapInteraction: () -> Void
        fileprivate var collocatedStops: (BusStop) -> [BusStop]
        private var networksById: [String: BusNetwork]

        private weak var mapView: MKMapView?
        private var mapTapRecognizer: UITapGestureRecognizer?
        private var allStops: [BusStop] = []
        private var spatialIndex: [Int: [BusStop]] = [:]
        private var networkSummaries: [NetworkMapSummary] = []
        private var isSearchActive = false
        private var radiusOnlyMode = false
        private var clusterStops = false
        private var lastClusterStops = false
        private var networkLogoAnnotationRefs: [InteractiveNetworkAnnotation] = []
        private var lastNetworkSummariesKey = ""
        private var didFitInitialRegion = false
        private var lastDataKey = ""
        private var lastIsSearchActive = false
        private var lastRadiusOnlyMode = false
        private var userHasInteractedWithMap = false
        private var isApplyingProgrammaticRegion = false
        private var displayedStopAnnotations: [String: InteractiveStopAnnotation] = [:]
        private var lastSyncedStopAnnotationKeys: Set<String> = []
        private var lastSyncedStopsOpacity: CGFloat = -1
        private var lastMarkerNearbyHighlightId: String?
        private var lastMarkerSelectionId: String?
        private var lastStructuralKey = ""
        private var regionIdleWorkItem: DispatchWorkItem?
        private var regionReportWorkItem: DispatchWorkItem?
        private var isMapLive = false
        private var scatterAnnotations: [InteractiveScatterStopAnnotation] = []
        private var scatterCircle: MKCircle?
        private var searchRadiusCircle: MKCircle?
        private var addressPinAnnotations: [InteractiveAddressPinAnnotation] = []
        private var lastAddressPinsKey = ""
        private var lastAddressPinsFitToken = -1
        private var routeOverlays: [InteractiveRoutePolyline] = []
        private var routeStopAnnotations: [RouteStopAnnotation] = []
        private var lastRouteStopsKey = ""
        private var routeStopColor: UIColor = .systemBlue
        var focusedRouteStopId: String?
        private var nearbyHighlightedStopId: String?
        private var selectedStopId: String?
        private var lastRouteOverlayKey = ""
        private var lastRouteFitToken = 0
        var routeFitBottomInset: CGFloat = 220
        var mapFocusPointY: CGFloat?
        var liveRouteLineColor: Color = .blue
        private var cachedVehicleRouteColors: [String: Color] = [:]
        private var previousVehiclePositions: [String: CLLocationCoordinate2D] = [:]
        private var lastVehicleUpdateKey = ""
        private var lastVehicleStructuralKey = ""
        private var lastVehicleRouteFitToken = -1
        private var lastSelectedVehicleId: String?
        private var currentMapHeading: CLLocationDirection = 0
        private let headingManager = CLLocationManager()
        private var deviceHeading: CLLocationDirection?
        private var headingRefreshWorkItem: DispatchWorkItem?

        init(
            onSelectStop: @escaping (BusStop) -> Void,
            onSelectNetwork: @escaping (BusNetwork) -> Void,
            onSelectVehicle: @escaping (ActiveVehiclePosition) -> Void,
            onRegionChange: @escaping (MKCoordinateRegion) -> Void,
            onUserMapInteraction: @escaping () -> Void,
            collocatedStops: @escaping (BusStop) -> [BusStop],
            networksById: [String: BusNetwork]
        ) {
            self.onSelectStop = onSelectStop
            self.onSelectNetwork = onSelectNetwork
            self.onSelectVehicle = onSelectVehicle
            self.onRegionChange = onRegionChange
            self.onUserMapInteraction = onUserMapInteraction
            self.collocatedStops = collocatedStops
            self.networksById = networksById
            super.init()
            headingManager.delegate = self
        }

        func startHeadingUpdates() {
            guard CLLocationManager.headingAvailable() else { return }
            headingManager.startUpdatingHeading()
        }

        func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
            guard newHeading.headingAccuracy >= 0 else { return }
            deviceHeading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
            scheduleDeferredHeadingRefresh()
        }

        func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
            // Requis iOS 18 — heading / location failures.
        }

        private func refreshUserLocationView() {
            guard let mapView else { return }
            for ann in mapView.annotations where ann is MKUserLocation {
                if let view = mapView.view(for: ann) as? InteractivePlanUserLocationAnnotationView {
                    view.update(deviceHeading: deviceHeading, mapHeading: currentMapHeading)
                }
            }
        }

        /// MapKit iOS 18 : ne jamais appeler `view(for:)` depuis `regionDidChange` (re-entrée → freeze UI).
        private func scheduleDeferredHeadingRefresh() {
            guard isMapLive, mapView != nil else { return }
            headingRefreshWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, let mapView = self.mapView, self.isMapLive else { return }
                self.applyDeferredHeadingUpdates(on: mapView)
            }
            headingRefreshWorkItem = work
            DispatchQueue.main.async(execute: work)
        }

        private func applyDeferredHeadingUpdates(on mapView: MKMapView) {
            let heading = currentMapHeading
            for annotation in mapView.annotations {
                guard let vehicleAnn = annotation as? ActiveVehicleAnnotation,
                      let view = mapView.view(for: vehicleAnn) as? VehicleAnnotationView else { continue }
                view.updateBearing(vehicleAnn.resolvedBearing, mapHeading: heading)
                view.displayPriority = .required
                view.zPriority = .max
            }
            raiseVehicleAnnotations(on: mapView)
            refreshUserLocationView()
        }

        func attach(_ mapView: MKMapView) {
            self.mapView = mapView
            isMapLive = true
            if mapTapRecognizer == nil {
                let tap = UITapGestureRecognizer(target: self, action: #selector(handleMapBackgroundTap(_:)))
                tap.delegate = self
                mapView.addGestureRecognizer(tap)
                mapTapRecognizer = tap
            }
        }

        func detach() {
            isMapLive = false
            headingManager.stopUpdatingHeading()
            headingRefreshWorkItem?.cancel()
            regionReportWorkItem?.cancel()
            regionIdleWorkItem?.cancel()
            displayedStopAnnotations.removeAll()
            if let mapView {
                collapseScatter(on: mapView)
                removeAllVehicleAnnotations(from: mapView)
                removeRouteStopAnnotations(from: mapView)
                if !routeOverlays.isEmpty {
                    mapView.removeOverlays(routeOverlays)
                    routeOverlays = []
                }
            }
            mapView = nil
        }

        @objc private func handleMapBackgroundTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended, let mapView, !scatterAnnotations.isEmpty else { return }
            collapseScatter(on: mapView)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let current = view {
                if current is MKAnnotationView { return false }
                view = current.superview
            }
            return true
        }

        func updateData(
            stops: [BusStop],
            networkSummaries: [NetworkMapSummary],
            networksById: [String: BusNetwork],
            isSearchActive: Bool,
            radiusOnlyMode: Bool
        ) {
            self.networksById = networksById
            let stopSignature = Self.stopsSignature(stops)
            let key = "\(stopSignature)-\(networkSummaries.count)-\(isSearchActive)-\(radiusOnlyMode)"
            let dataChanged = key != lastDataKey
            lastDataKey = key
            allStops = stops
            self.networkSummaries = networkSummaries
            self.isSearchActive = isSearchActive
            self.radiusOnlyMode = radiusOnlyMode
            rebuildSpatialIndex()

            let modeChanged = isSearchActive != lastIsSearchActive || radiusOnlyMode != lastRadiusOnlyMode
            if isSearchActive != lastIsSearchActive {
                if isSearchActive { didFitInitialRegion = false }
                lastIsSearchActive = isSearchActive
            }
            lastRadiusOnlyMode = radiusOnlyMode
            if radiusOnlyMode {
                didFitInitialRegion = true
            }

            if dataChanged, let mapView {
                collapseScatter(on: mapView)
            }
            if dataChanged || modeChanged {
                scheduleRefreshWhenIdle(force: dataChanged || modeChanged)
            }
        }

        private static func stopsSignature(_ stops: [BusStop]) -> String {
            var hasher = Hasher()
            hasher.combine(stops.count)
            for stop in stops.prefix(256) {
                hasher.combine(stop.id)
            }
            return String(hasher.finalize())
        }

        private func performProgrammaticRegionChange(_ block: () -> Void) {
            isApplyingProgrammaticRegion = true
            block()
            DispatchQueue.main.async { [weak self] in
                self?.isApplyingProgrammaticRegion = false
            }
        }

        private var isMapRegionChanging = false

        func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
            isMapRegionChanging = true
            if !isApplyingProgrammaticRegion {
                userHasInteractedWithMap = true
            }
            let isUserGesture = mapView.gestureRecognizers?.contains {
                $0.state == .began || $0.state == .changed
            } ?? false
            if isUserGesture {
                onUserMapInteraction()
            }
            guard !scatterAnnotations.isEmpty else { return }
            collapseScatter(on: mapView)
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            let heading = mapView.camera.heading
            if abs(heading - currentMapHeading) > 0.5 {
                currentMapHeading = heading
                scheduleDeferredHeadingRefresh()
            }
            scheduleRegionReport(for: mapView)
            guard scatterAnnotations.isEmpty, !isApplyingProgrammaticRegion else { return }
            scheduleRefreshWhenIdle(force: false)
        }

        func scheduleRegionReport(for mapView: MKMapView) {
            regionReportWorkItem?.cancel()
            let region = mapView.region
            let work = DispatchWorkItem { [weak self] in
                self?.onRegionChange(region)
            }
            regionReportWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
        }

        func syncLiveVehicles(
            on mapView: MKMapView,
            vehicles: [ActiveVehiclePosition],
            showLiveVehicles: Bool,
            selectedVehicleId: String?,
            vehicleRouteColors: [String: Color],
            vehicleTypesMap: [String: String],
            vehicleRouteTypes: [String: Int],
            vehicleRouteMetadataRevision: Int,
            routeLineColor: Color,
            routeFitToken: Int
        ) {
            cachedVehicleRouteColors = vehicleRouteColors
            liveRouteLineColor = routeLineColor
            lastSelectedVehicleId = selectedVehicleId
            guard isMapLive else { return }

            if routeFitToken != lastVehicleRouteFitToken {
                lastVehicleRouteFitToken = routeFitToken
                lastVehicleUpdateKey = ""
                lastVehicleStructuralKey = ""
            }

            guard showLiveVehicles else {
                if !lastVehicleUpdateKey.isEmpty {
                    removeAllVehicleAnnotations(from: mapView)
                    lastVehicleUpdateKey = ""
                    lastVehicleStructuralKey = ""
                }
                return
            }

            var seenKeys = Set<String>()
            let fresh = vehicles.filter { vehicle in
                guard !vehicle.isVeryStale else { return false }
                return seenKeys.insert(vehicle.globalMapKey).inserted
            }

            let updateKey = Self.vehicleUpdateKey(
                for: fresh,
                metadataRevision: vehicleRouteMetadataRevision,
                selectedVehicleId: selectedVehicleId,
                colors: vehicleRouteColors,
                typesMap: vehicleTypesMap,
                routeLineColor: routeLineColor
            )
            guard updateKey != lastVehicleUpdateKey else { return }
            lastVehicleUpdateKey = updateKey

            let targetKeys = Set(fresh.map(\.globalMapKey))
            let structuralKey = targetKeys.sorted().joined(separator: "|")
            let existing = mapView.annotations.compactMap { $0 as? ActiveVehicleAnnotation }

            if structuralKey != lastVehicleStructuralKey {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                for ann in existing where !targetKeys.contains(ann.vehicle.globalMapKey) {
                    mapView.removeAnnotation(ann)
                }
                CATransaction.commit()
                lastVehicleStructuralKey = structuralKey
            }

            var existingByKey: [String: ActiveVehicleAnnotation] = [:]
            for ann in mapView.annotations.compactMap({ $0 as? ActiveVehicleAnnotation }) {
                existingByKey[ann.vehicle.globalMapKey] = ann
            }
            var toAdd: [ActiveVehicleAnnotation] = []
            toAdd.reserveCapacity(max(0, fresh.count - existingByKey.count))

            for vehicle in fresh {
                guard let coordinate = vehicle.coordinate,
                      InteractivePlanViewModel.isValidVehicleCoordinate(coordinate) else { continue }
                let mapKey = vehicle.globalMapKey
                let routeKey = vehicle.routeCacheKey ?? ""
                let color = resolveLiveVehicleColor(routeKey: routeKey, routeId: vehicle.routeId)

                var bearing = vehicle.bearing
                if bearing == nil, let prev = previousVehiclePositions[mapKey] {
                    bearing = BearingUtils.calculateBearing(
                        fromLat: prev.latitude, fromLon: prev.longitude,
                        toLat: coordinate.latitude, toLon: coordinate.longitude
                    )
                }
                previousVehiclePositions[mapKey] = coordinate

                let vType: String
                if let typeKey = vehicle.vehicleTypeCacheKey,
                   let t = vehicleTypesMap[typeKey], !t.isEmpty {
                    vType = t
                } else if vehicle.routeId != nil {
                    vType = VehicleIconType(routeType: vehicleRouteTypes[routeKey] ?? 3).rawValue
                } else {
                    vType = VehicleIconType(routeType: 3).rawValue
                }

                let uiColor = UIColor(color)
                let textColor = UIColor(color.readableTextColor)
                let isProminent = mapKey == lastSelectedVehicleId

                if let ann = existingByKey[mapKey] {
                    ann.vehicle = vehicle
                    ann.resolvedBearing = bearing
                    ann.resolvedVehicleType = vType
                    ann.routeColor = color
                    let coordChanged = ann.coordinate.latitude != coordinate.latitude
                        || ann.coordinate.longitude != coordinate.longitude
                    if let view = mapView.view(for: ann) as? VehicleAnnotationView {
                        // Couleur/type/taille seulement si nécessaire (no-op si identique)
                        view.configure(
                            color: uiColor,
                            textColor: textColor,
                            vehicleType: vType,
                            bearing: bearing,
                            mapHeading: currentMapHeading,
                            prominent: isProminent
                        )
                        view.alpha = 1
                        view.displayPriority = .required
                        view.zPriority = .max
                        mapView.bringSubviewToFront(view)
                    }
                    // Interpolation linéaire de la position : le bus poursuit son trajet
                    // au lieu de "sauter" à chaque refresh.
                    if coordChanged {
                        UIView.animate(
                            withDuration: Self.vehiclePositionAnimationDuration,
                            delay: 0,
                            options: [.curveLinear, .beginFromCurrentState, .allowUserInteraction],
                            animations: { ann.coordinate = coordinate },
                            completion: nil
                        )
                    }
                } else {
                    let ann = ActiveVehicleAnnotation(vehicle: vehicle, coordinate: coordinate)
                    ann.resolvedBearing = bearing
                    ann.resolvedVehicleType = vType
                    ann.routeColor = color
                    toAdd.append(ann)
                }
            }

            if !toAdd.isEmpty {
                addVehicleAnnotations(on: mapView, annotations: toAdd)
            }
            raiseVehicleAnnotations(on: mapView)
        }

        func resolveLiveVehicleColor(routeKey: String, routeId: String?) -> Color {
            if let color = cachedVehicleRouteColors[routeKey] {
                return color
            }
            if let routeId,
               let match = cachedVehicleRouteColors.first(where: { $0.key.hasSuffix("|\(routeId)") }) {
                return match.value
            }
            return liveRouteLineColor
        }

        private static func vehicleUpdateKey(
            for vehicles: [ActiveVehiclePosition],
            metadataRevision: Int,
            selectedVehicleId: String?,
            colors: [String: Color],
            typesMap: [String: String],
            routeLineColor: Color
        ) -> String {
            var parts: [String] = [
                "m\(metadataRevision)",
                "s\(selectedVehicleId ?? "")",
                "c\(colors.count)",
                "t\(typesMap.count)",
                "l\(routeLineColor.description)"
            ]
            parts.reserveCapacity(vehicles.count + 3)
            for vehicle in vehicles {
                let lat = vehicle.coordinate?.latitude ?? 0
                let lon = vehicle.coordinate?.longitude ?? 0
                let routeKey = vehicle.routeCacheKey ?? ""
                let colorKnown = colors[routeKey] != nil ? "1" : "0"
                let typeKnown = vehicle.vehicleTypeCacheKey.flatMap { typesMap[$0] != nil ? "1" : "0" } ?? "0"
                parts.append("\(vehicle.globalMapKey)|\(lat)|\(lon)|\(vehicle.bearing ?? -1)|\(colorKnown)|\(typeKnown)")
            }
            return parts.joined(separator: ";")
        }

        private func raiseVehicleAnnotations(on mapView: MKMapView) {
            let raise = { [weak mapView] in
                guard let mapView else { return }
                for annotation in mapView.annotations {
                    guard annotation is ActiveVehicleAnnotation,
                          let view = mapView.view(for: annotation) else { continue }
                    view.displayPriority = .required
                    view.zPriority = .max
                    mapView.bringSubviewToFront(view)
                }
            }
            if isMapRegionChanging {
                DispatchQueue.main.async(execute: raise)
            } else {
                raise()
            }
        }

        private func vehicleSyncKey(for vehicles: [ActiveVehiclePosition]) -> String {
            Self.vehicleUpdateKey(
                for: vehicles,
                metadataRevision: 0,
                selectedVehicleId: lastSelectedVehicleId,
                colors: [:],
                typesMap: [:],
                routeLineColor: liveRouteLineColor
            )
        }

        private func addVehicleAnnotations(on mapView: MKMapView, annotations: [ActiveVehicleAnnotation]) {
            func addBatch(from index: Int) {
                guard isMapLive else { return }
                let end = min(index + Self.vehicleBatchSize, annotations.count)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                mapView.addAnnotations(Array(annotations[index..<end]))
                CATransaction.commit()
                if end < annotations.count {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) {
                        addBatch(from: end)
                    }
                }
            }
            addBatch(from: 0)
        }

        private static func fallbackRouteColor(_ routeId: String) -> Color {
            var hash = 0
            for scalar in routeId.unicodeScalars {
                hash = Int(scalar.value) &+ ((hash << 5) &- hash)
            }
            let hue = Double(abs(hash) % 360) / 360.0
            return Color(hue: hue, saturation: 0.72, brightness: 0.82).darken(by: 0.16)
        }

        private func removeAllVehicleAnnotations(from mapView: MKMapView) {
            let vehicleAnnotations = mapView.annotations.compactMap { $0 as? ActiveVehicleAnnotation }
            guard !vehicleAnnotations.isEmpty else { return }
            mapView.removeAnnotations(vehicleAnnotations)
            previousVehiclePositions = [:]
        }

        private func scheduleRefreshWhenIdle(force: Bool) {
            regionIdleWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                if self.isApplyingProgrammaticRegion {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        self.scheduleRefreshWhenIdle(force: force)
                    }
                    return
                }
                self.isMapRegionChanging = false
                self.refreshAnnotations(force: force)
            }
            regionIdleWorkItem = work
            let delay = force ? 0.02 : Self.regionDebounce + Self.regionIdleDelay
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }

        private func scheduleRefresh(force: Bool) {
            scheduleRefreshWhenIdle(force: force)
        }

        private func refreshAnnotations(force: Bool) {
            guard isMapLive, let mapView, scatterAnnotations.isEmpty else { return }

            let span = mapView.region.span.latitudeDelta
            let clusterMode = shouldClusterStops(in: mapView)
            /// Clusters MapKit : toujours visibles au dézoom (pas de fondu sur les épingles par défaut).
            let stopsOpacity: CGFloat = clusterMode
                ? 1
                : Self.stopsOverlayOpacity(latitudeDelta: span)

            let clusterModeChanged = clusterMode != lastClusterStops
            clusterStops = clusterMode
            lastClusterStops = clusterMode

            let useNetworkMode = !radiusOnlyMode && !isSearchActive
                && span > Self.networkModeSpanThreshold
            let structuralKey = "\(useNetworkMode)-\(radiusOnlyMode)-\(clusterStops)-\(isSearchActive)"
            let structuralChanged = force || clusterModeChanged || structuralKey != lastStructuralKey
            if structuralChanged {
                lastStructuralKey = structuralKey
            }

            if useNetworkMode {
                if structuralChanged {
                    clearStopAnnotations(from: mapView)
                    clearNetworkLogos(from: mapView)
                    addNetworkAnnotations(on: mapView)
                }
            } else {
                syncNetworkLogos(on: mapView, animated: false)

                if !radiusOnlyMode || stopsOpacity > 0.04 {
                    let visible = visibleStops(for: mapView)
                    let visibleKeys = stopAnnotationKeys(for: visible)
                    let opacityStable = abs(stopsOpacity - lastSyncedStopsOpacity) < 0.03
                    let keysUnchanged = visibleKeys == lastSyncedStopAnnotationKeys

                    if structuralChanged {
                        lastSyncedStopAnnotationKeys = []
                        clearStopAnnotations(from: mapView)
                        syncStopAnnotations(on: mapView, stops: visible, opacity: stopsOpacity)
                        lastSyncedStopAnnotationKeys = visibleKeys
                        lastSyncedStopsOpacity = stopsOpacity
                        handleInitialSearchFit(visible: visible, in: mapView)
                    } else if keysUnchanged && opacityStable {
                        reconfigureStopMarkerViewsIfNeeded(on: mapView)
                    } else {
                        syncStopAnnotations(on: mapView, stops: visible, opacity: stopsOpacity)
                        lastSyncedStopAnnotationKeys = visibleKeys
                        lastSyncedStopsOpacity = stopsOpacity
                    }
                } else if structuralChanged {
                    lastSyncedStopAnnotationKeys = []
                    clearStopAnnotations(from: mapView)
                }
            }

            syncOverlayVisuals(on: mapView, animated: false)
            isMapRegionChanging = false

            if !didFitInitialRegion,
               useNetworkMode,
               !networkSummaries.isEmpty,
               !userHasInteractedWithMap,
               !radiusOnlyMode,
               structuralChanged {
                performProgrammaticRegionChange {
                    fitNetworkRegion(in: mapView)
                }
                didFitInitialRegion = true
            }
        }

        private func handleInitialSearchFit(visible: [BusStop], in mapView: MKMapView) {
            guard isSearchActive, !userHasInteractedWithMap, !didFitInitialRegion else { return }
            if !visible.isEmpty {
                performProgrammaticRegionChange {
                    fitRegion(for: visible, in: mapView)
                }
                didFitInitialRegion = true
            } else if !allStops.isEmpty {
                performProgrammaticRegionChange {
                    fitRegion(for: allStops, in: mapView)
                }
                didFitInitialRegion = true
            }
        }
        private var lastCenteredCoordinate: CLLocationCoordinate2D?
        private var lastCenterToken = 0
        var lastZoomToken: Int = 0

        func syncRouteOverlays(
            on mapView: MKMapView,
            polylines: [[CLLocationCoordinate2D]],
            color: Color,
            fitToken: Int
        ) {
            guard isMapLive else { return }

            let overlayKey = polylines.map { "\($0.count)-\($0.first?.latitude ?? 0)-\($0.last?.longitude ?? 0)" }.joined(separator: "|")
            let structuralChanged = overlayKey != lastRouteOverlayKey
            if structuralChanged {
                lastRouteOverlayKey = overlayKey

                let oldOverlays = routeOverlays
                routeOverlays = []

                guard !polylines.isEmpty else {
                    if !oldOverlays.isEmpty { mapView.removeOverlays(oldOverlays) }
                    return
                }

                var overlays: [InteractiveRoutePolyline] = []
                overlays.reserveCapacity(polylines.count * 2)
                let uiColor = UIColor(color)
                for coords in polylines where coords.count > 1 {
                    // Filtre les points consécutifs identiques (évite les erreurs de triangulation)
                    let deduped = coords.reduce(into: [CLLocationCoordinate2D]()) { result, coord in
                        if let last = result.last,
                           abs(last.latitude - coord.latitude) < 0.000001,
                           abs(last.longitude - coord.longitude) < 0.000001 { return }
                        result.append(coord)
                    }
                    guard deduped.count > 1 else { continue }
                    let outline = InteractiveRoutePolyline(coordinates: deduped, count: deduped.count)
                    outline.isBorder = true
                    outline.strokeUIColor = .white
                    outline.lineWidth = 10
                    let fill = InteractiveRoutePolyline(coordinates: deduped, count: deduped.count)
                    fill.isBorder = false
                    fill.strokeUIColor = uiColor
                    fill.lineWidth = 6
                    overlays.append(outline)
                    overlays.append(fill)
                }
                routeOverlays = overlays
                // Ajoute les nouveaux AVANT de retirer les anciens → pas de flash blanc
                if !overlays.isEmpty { mapView.addOverlays(overlays, level: .aboveLabels) }
                if !oldOverlays.isEmpty { mapView.removeOverlays(oldOverlays) }
            }

            if fitToken != lastRouteFitToken, !polylines.isEmpty {
                lastRouteFitToken = fitToken
                performProgrammaticRegionChange {
                    fitRouteRegion(polylines: polylines, on: mapView)
                }
            }
        }

        private func fitRouteRegion(polylines: [[CLLocationCoordinate2D]], on mapView: MKMapView) {
            let coords = polylines.flatMap { $0 }
            guard !coords.isEmpty else { return }
            let bottomPad = max(120, routeFitBottomInset + 28)
            MapCameraFit.apply(
                to: mapView,
                coordinates: coords,
                padding: UIEdgeInsets(top: 100, left: 44, bottom: bottomPad, right: 44),
                animated: true
            )
        }

        func syncRouteStopAnnotations(
            on mapView: MKMapView,
            stops: [MapStopItem],
            color: Color,
            focusedStopId: String? = nil
        ) {
            guard isMapLive else { return }

            // Always sync the focused-stop highlight even if the stop set hasn't changed
            let key = stops.map(\.stopId).joined(separator: "|")
            if key != lastRouteStopsKey {
                lastRouteStopsKey = key
                if !routeStopAnnotations.isEmpty {
                    mapView.removeAnnotations(routeStopAnnotations)
                    routeStopAnnotations = []
                }
                guard !stops.isEmpty else { return }
                routeStopColor = UIColor(color)
                let annotations = stops.map { RouteStopAnnotation(stopItem: $0) }
                routeStopAnnotations = annotations
                mapView.addAnnotations(annotations)
            }

            // Pas de libellé arrêt sur la carte
            focusedRouteStopId = focusedStopId
            for ann in routeStopAnnotations {
                if let view = mapView.view(for: ann) as? RouteStopAnnotationView {
                    view.setLabelVisible(false)
                }
            }
        }

        func syncNearbyStopHighlight(on mapView: MKMapView, stopId: String?) {
            guard stopId != nearbyHighlightedStopId else { return }
            nearbyHighlightedStopId = stopId
            refreshTransitStopAnnotationViews(on: mapView)
        }

        func syncSearchRadiusOverlay(
            on mapView: MKMapView,
            center: CLLocationCoordinate2D?,
            radius: CLLocationDistance?
        ) {
            if let existing = searchRadiusCircle {
                mapView.removeOverlay(existing)
                searchRadiusCircle = nil
            }
            guard let center, let radius, radius > 0 else { return }
            let circle = MKCircle(center: center, radius: radius)
            searchRadiusCircle = circle
            mapView.addOverlay(circle, level: .aboveLabels)
        }

        func syncAddressPins(
            on mapView: MKMapView,
            pins: [InteractivePlanAddressSuggestion],
            highlightedId: String?,
            fitToken: Int
        ) {
            let key = pins.map(\.id).sorted().joined(separator: "|")
                + "|\(highlightedId ?? "")"
            let structuralChanged = key != lastAddressPinsKey
            if structuralChanged {
                lastAddressPinsKey = key
                if !addressPinAnnotations.isEmpty {
                    mapView.removeAnnotations(addressPinAnnotations)
                    addressPinAnnotations = []
                }
                guard !pins.isEmpty else { return }
                addressPinAnnotations = pins.map {
                    InteractiveAddressPinAnnotation(
                        suggestion: $0,
                        isHighlighted: $0.id == highlightedId
                    )
                }
                mapView.addAnnotations(addressPinAnnotations)
            } else {
                for ann in addressPinAnnotations {
                    let highlighted = ann.suggestion.id == highlightedId
                    if ann.isHighlighted != highlighted {
                        ann.isHighlighted = highlighted
                        if let view = mapView.view(for: ann) as? MKMarkerAnnotationView {
                            configureAddressPinView(view, annotation: ann)
                        }
                    }
                }
            }

            if fitToken != lastAddressPinsFitToken, pins.count > 0 {
                lastAddressPinsFitToken = fitToken
                let coords = pins.map(\.coordinate)
                performProgrammaticRegionChange {
                    MapCameraFit.apply(
                        to: mapView,
                        coordinates: coords,
                        padding: UIEdgeInsets(top: 120, left: 44, bottom: 200, right: 44),
                        animated: true
                    )
                }
            }
        }

        private func configureAddressPinView(
            _ view: MKMarkerAnnotationView,
            annotation: InteractiveAddressPinAnnotation
        ) {
            view.markerTintColor = annotation.isHighlighted ? .systemOrange : .systemIndigo
            view.glyphImage = UIImage(systemName: "house.fill")
            view.glyphTintColor = .white
            view.displayPriority = .required
            view.zPriority = .max
        }

        private func refreshTransitStopAnnotationViews(on mapView: MKMapView) {
            guard radiusOnlyMode else { return }
            reconfigureStopMarkerViewsIfNeeded(on: mapView)
        }

        private func removeRouteStopAnnotations(from mapView: MKMapView) {
            guard !routeStopAnnotations.isEmpty else { return }
            mapView.removeAnnotations(routeStopAnnotations)
            routeStopAnnotations = []
            lastRouteStopsKey = ""
        }

        func noteCenterRequest(token: Int) {
            if token != lastCenterToken {
                lastCenterToken = token
                lastCenteredCoordinate = nil
                userHasInteractedWithMap = false
            }
        }

        func center(
            on coordinate: CLLocationCoordinate2D,
            mapView: MKMapView,
            bottomInset: CGFloat,
            focusPointY: CGFloat? = nil,
            zoomMeters: CLLocationDistance
        ) {
            if let last = lastCenteredCoordinate,
               abs(last.latitude - coordinate.latitude) < 0.00001,
               abs(last.longitude - coordinate.longitude) < 0.00001 {
                return
            }
            lastCenteredCoordinate = coordinate

            let zoom = max(350, zoomMeters)
            let region = MKCoordinateRegion(
                center: coordinate,
                latitudinalMeters: zoom,
                longitudinalMeters: zoom
            )
            performProgrammaticRegionChange {
                mapView.setRegion(region, animated: false)

                let targetY = focusPointY ?? max(mapView.bounds.midY, (mapView.bounds.height - bottomInset) / 2)
                let targetPoint = CGPoint(
                    x: mapView.bounds.midX,
                    y: targetY
                )
                let coordinatePoint = mapView.convert(coordinate, toPointTo: mapView)
                let deltaX = coordinatePoint.x - targetPoint.x
                let deltaY = coordinatePoint.y - targetPoint.y
                let currentCenterPoint = mapView.convert(mapView.centerCoordinate, toPointTo: mapView)
                let adjustedCenterPoint = CGPoint(
                    x: currentCenterPoint.x + deltaX,
                    y: currentCenterPoint.y + deltaY
                )
                let adjustedCenter = mapView.convert(adjustedCenterPoint, toCoordinateFrom: mapView)
                mapView.setCenter(adjustedCenter, animated: true)
            }
        }

        func zoom(_ mapView: MKMapView, zoomIn: Bool) {
            let factor = zoomIn ? 0.5 : 2.0
            var region = mapView.region
            region.span.latitudeDelta  = min(max(region.span.latitudeDelta  * factor, 0.0005), 120)
            region.span.longitudeDelta = min(max(region.span.longitudeDelta * factor, 0.0005), 120)
            performProgrammaticRegionChange {
                mapView.setRegion(region, animated: true)
            }
        }

        private func syncOverlayVisuals(on mapView: MKMapView, animated: Bool = false) {
            let span = mapView.region.span.latitudeDelta
            let logoOpacity = Self.networkOverlayOpacity(latitudeDelta: span)
            let stopsOpacity: CGFloat = clusterStops
                ? 1
                : Self.stopsOverlayOpacity(latitudeDelta: span)
            syncNetworkLogos(on: mapView, opacity: logoOpacity, animated: animated)
            if radiusOnlyMode {
                applyStopsAnnotationOpacity(on: mapView, opacity: stopsOpacity, animated: animated)
            }
        }

        private func syncNetworkLogos(on mapView: MKMapView, opacity: CGFloat? = nil, animated: Bool = false) {
            guard radiusOnlyMode, !isSearchActive else {
                clearNetworkLogos(from: mapView)
                return
            }

            let span = mapView.region.span.latitudeDelta
            let targetOpacity = opacity ?? Self.networkOverlayOpacity(latitudeDelta: span)
            let summariesKey = networkSummaries.map(\.networkId).sorted().joined(separator: "|")

            if summariesKey != lastNetworkSummariesKey {
                clearNetworkLogos(from: mapView)
                lastNetworkSummariesKey = summariesKey
                guard !networkSummaries.isEmpty else { return }
                networkLogoAnnotationRefs = networkSummaries.map {
                    InteractiveNetworkAnnotation(summary: $0, displayOpacity: targetOpacity)
                }
                mapView.addAnnotations(networkLogoAnnotationRefs)
            }

            applyNetworkLogoOpacity(on: mapView, opacity: targetOpacity, animated: animated)
        }

        private func applyNetworkLogoOpacity(on mapView: MKMapView, opacity: CGFloat, animated: Bool) {
            let alpha = max(0, min(opacity, 1))
            let isVisible = alpha > 0.01
            let updates = {
                for ann in self.networkLogoAnnotationRefs {
                    ann.displayOpacity = alpha
                    guard let view = mapView.view(for: ann) as? InteractiveNetworkLogoAnnotationView else {
                        mapView.view(for: ann)?.alpha = alpha
                        continue
                    }
                    view.setOpacity(alpha)
                }
            }
            if animated {
                UIView.animate(
                    withDuration: Self.overlayOpacityAnimationDuration,
                    delay: 0,
                    options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseInOut],
                    animations: updates
                )
            } else {
                updates()
            }
            for ann in networkLogoAnnotationRefs {
                mapView.view(for: ann)?.isHidden = !isVisible
            }
        }

        private func clearNetworkLogos(from mapView: MKMapView) {
            guard !networkLogoAnnotationRefs.isEmpty else { return }
            mapView.removeAnnotations(networkLogoAnnotationRefs)
            networkLogoAnnotationRefs = []
            lastNetworkSummariesKey = ""
        }

        private static func networkOverlayOpacity(latitudeDelta: Double) -> CGFloat {
            guard latitudeDelta > networkOverlayFadeStartSpan else { return 0 }
            let t = (latitudeDelta - networkOverlayFadeStartSpan)
                / (networkOverlayFadeFullSpan - networkOverlayFadeStartSpan)
            return CGFloat(min(max(t, 0), 1))
        }

        private static func stopsOverlayOpacity(latitudeDelta: Double) -> CGFloat {
            guard latitudeDelta > stopClusteringSpanThreshold else { return 1 }
            if latitudeDelta <= stopsOverlayFadeStartSpan { return 1 }
            if latitudeDelta >= stopsOverlayFadeEndSpan { return 0 }
            let t = (latitudeDelta - stopsOverlayFadeStartSpan)
                / (stopsOverlayFadeEndSpan - stopsOverlayFadeStartSpan)
            return CGFloat(1 - t)
        }

        private func shouldClusterStops(in mapView: MKMapView) -> Bool {
            guard radiusOnlyMode, !isSearchActive else { return false }
            let span = mapView.region.span.latitudeDelta
            if lastClusterStops {
                return span > Self.stopClusteringSpanThreshold * Self.stopClusteringExitSpanMultiplier
            }
            return span > Self.stopClusteringSpanThreshold * Self.stopClusteringEnterSpanMultiplier
        }

        private func stopAnnotationKeys(for stops: [BusStop]) -> Set<String> {
            Set(stopGroups(for: stops).map { stopAnnotationKey(for: $0) })
        }

        private func applyStopsAnnotationOpacity(on mapView: MKMapView, opacity: CGFloat, animated: Bool) {
            let alpha = max(0, min(opacity, 1))
            let apply = { [weak mapView] in
                guard let mapView else { return }
                for annotation in mapView.annotations {
                    if annotation is InteractiveStopAnnotation || annotation is MKClusterAnnotation {
                        guard let view = mapView.view(for: annotation) else { continue }
                        if let cluster = annotation as? MKClusterAnnotation,
                           cluster.memberAnnotations.contains(where: { $0 is ActiveVehicleAnnotation }) {
                            continue
                        }
                        view.alpha = alpha
                    }
                }
            }
            let runApply = {
                if animated {
                    UIView.animate(
                        withDuration: Self.overlayOpacityAnimationDuration,
                        delay: 0,
                        options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseInOut],
                        animations: apply
                    )
                } else {
                    apply()
                }
            }
            if isMapRegionChanging {
                DispatchQueue.main.async(execute: runApply)
            } else {
                runApply()
            }
        }

        private func rebuildSpatialIndex() {
            guard !isSearchActive, allStops.count > 150 else {
                spatialIndex = [:]
                return
            }
            var index: [Int: [BusStop]] = [:]
            index.reserveCapacity(allStops.count / 4)
            for stop in allStops {
                let key = Self.tileKey(lat: stop.stopLat, lon: stop.stopLon)
                index[key, default: []].append(stop)
            }
            spatialIndex = index
        }

        private static func tileKey(lat: Double, lon: Double) -> Int {
            let latBucket = Int(floor(lat * tileScale))
            let lonBucket = Int(floor(lon * tileScale))
            return latBucket * 10_000 + lonBucket
        }

        private func visibleStops(for mapView: MKMapView) -> [BusStop] {
            if isSearchActive { return allStops }
            return stopsInVisibleMapRect(mapView)
        }

        private func stopsInVisibleMapRect(_ mapView: MKMapView) -> [BusStop] {
            var rect = mapView.visibleMapRect
            let padFactor: Double = radiusOnlyMode ? 0.28 : 0.12
            let padX = rect.size.width * padFactor
            let padY = rect.size.height * padFactor
            rect = rect.insetBy(dx: -padX, dy: -padY)

            if !spatialIndex.isEmpty {
                return visibleStopsIndexed(in: rect)
            }

            var result: [BusStop] = []
            result.reserveCapacity(min(allStops.count, Self.maxVisibleStops))
            for stop in allStops {
                let point = MKMapPoint(CLLocationCoordinate2D(latitude: stop.stopLat, longitude: stop.stopLon))
                guard rect.contains(point) else { continue }
                result.append(stop)
                if result.count >= Self.maxVisibleStops { break }
            }
            return result
        }

        private func visibleStopsIndexed(in rect: MKMapRect) -> [BusStop] {
            let topLeft = rect.origin.coordinate
            let bottomRight = MKMapPoint(x: rect.maxX, y: rect.maxY).coordinate
            let minLat = min(topLeft.latitude, bottomRight.latitude)
            let maxLat = max(topLeft.latitude, bottomRight.latitude)
            let minLon = min(topLeft.longitude, bottomRight.longitude)
            let maxLon = max(topLeft.longitude, bottomRight.longitude)

            let minLatB = Int(floor(minLat * Self.tileScale))
            let maxLatB = Int(floor(maxLat * Self.tileScale))
            let minLonB = Int(floor(minLon * Self.tileScale))
            let maxLonB = Int(floor(maxLon * Self.tileScale))

            var result: [BusStop] = []
            result.reserveCapacity(Self.maxVisibleStops)

            for latB in minLatB...maxLatB {
                for lonB in minLonB...maxLonB {
                    let key = latB * 10_000 + lonB
                    guard let bucket = spatialIndex[key] else { continue }
                    for stop in bucket {
                        let point = MKMapPoint(CLLocationCoordinate2D(latitude: stop.stopLat, longitude: stop.stopLon))
                        guard rect.contains(point) else { continue }
                        result.append(stop)
                        if result.count >= Self.maxVisibleStops { return result }
                    }
                }
            }
            return result
        }

        private func stopGroups(for stops: [BusStop]) -> [[BusStop]] {
            uniqueCollocatedGroups(in: stops)
        }

        private func stopAnnotationKey(for group: [BusStop]) -> String {
            group.map(\.id).sorted().joined(separator: "|")
        }

        private func syncStopAnnotations(on mapView: MKMapView, stops: [BusStop], opacity: CGFloat) {
            let groups = stopGroups(for: stops)
            var desired: [String: InteractiveStopAnnotation] = [:]
            desired.reserveCapacity(groups.count)
            for group in groups {
                let key = stopAnnotationKey(for: group)
                let groupIds = Set(group.map(\.id))
                if let existing = displayedStopAnnotations[key],
                   Set(existing.stops.map(\.id)) == groupIds {
                    desired[key] = existing
                } else {
                    desired[key] = InteractiveStopAnnotation(stops: group)
                }
            }

            let removeKeys = Set(displayedStopAnnotations.keys).subtracting(desired.keys)
            let addKeys = Set(desired.keys).subtracting(displayedStopAnnotations.keys)
            let regroupKeys = Set(desired.keys).intersection(displayedStopAnnotations.keys)
                .filter { desired[$0] !== displayedStopAnnotations[$0] }

            guard !removeKeys.isEmpty || !addKeys.isEmpty || !regroupKeys.isEmpty else {
                if abs(opacity - lastSyncedStopsOpacity) >= 0.03 {
                    applyStopsAnnotationOpacity(on: mapView, opacity: opacity, animated: false)
                    lastSyncedStopsOpacity = opacity
                }
                reconfigureStopMarkerViewsIfNeeded(on: mapView)
                return
            }

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for key in removeKeys.union(regroupKeys) {
                if let ann = displayedStopAnnotations[key] {
                    mapView.removeAnnotation(ann)
                }
            }
            for key in addKeys.union(regroupKeys) {
                if let ann = desired[key] {
                    mapView.addAnnotation(ann)
                }
            }
            CATransaction.commit()

            displayedStopAnnotations = desired
            applyStopsAnnotationOpacity(on: mapView, opacity: opacity, animated: false)
        }

        private func clearStopAnnotations(from mapView: MKMapView) {
            guard !displayedStopAnnotations.isEmpty else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            mapView.removeAnnotations(Array(displayedStopAnnotations.values))
            CATransaction.commit()
            displayedStopAnnotations.removeAll()
            lastSyncedStopAnnotationKeys = []
        }

        private func collapseScatter(on mapView: MKMapView) {
            guard !scatterAnnotations.isEmpty || scatterCircle != nil else { return }
            if !scatterAnnotations.isEmpty {
                mapView.removeAnnotations(scatterAnnotations)
                scatterAnnotations = []
            }
            if let circle = scatterCircle {
                mapView.removeOverlay(circle)
                scatterCircle = nil
            }
        }

        private func zoomToCluster(_ cluster: MKClusterAnnotation, on mapView: MKMapView) {
            var rect = MKMapRect.null
            for member in cluster.memberAnnotations {
                let point = MKMapPoint(member.coordinate)
                let r = MKMapRect(x: point.x, y: point.y, width: 0, height: 0)
                rect = rect.isNull ? r : rect.union(r)
            }
            guard !rect.isNull else { return }
            mapView.setVisibleMapRect(
                rect,
                edgePadding: UIEdgeInsets(top: 80, left: 44, bottom: 120, right: 44),
                animated: true
            )
        }

        private func expandCluster(_ cluster: MKClusterAnnotation, on mapView: MKMapView) {
            collapseScatter(on: mapView)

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
            let radius = scatterRadiusMeters(count: capped.count, span: mapView.region.span)
            let coords = scatterCoordinates(around: cluster.coordinate, count: capped.count, radiusMeters: radius)

            scatterAnnotations = zip(capped, coords).map { group, coord in
                InteractiveScatterStopAnnotation(stops: group, displayCoordinate: coord)
            }
            mapView.addAnnotations(scatterAnnotations)

            let circle = MKCircle(center: cluster.coordinate, radius: radius * 1.15)
            scatterCircle = circle
            mapView.addOverlay(circle)
        }

        private func uniqueCollocatedGroups(in memberStops: [BusStop]) -> [[BusStop]] {
            var result: [[BusStop]] = []
            var seenGroupKeys = Set<String>()
            for stop in memberStops {
                let group = collocatedStops(stop)
                let gkey = group.map(\.id).sorted().joined(separator: "|")
                guard seenGroupKeys.insert(gkey).inserted else { continue }
                result.append(group)
            }
            return result
        }

        private func stops(in cluster: MKClusterAnnotation) -> [BusStop] {
            cluster.memberAnnotations.flatMap { annotation -> [BusStop] in
                if let stopAnn = annotation as? InteractiveStopAnnotation { return stopAnn.stops }
                if let scatter = annotation as? InteractiveScatterStopAnnotation { return scatter.stops }
                if let nested = annotation as? MKClusterAnnotation { return stops(in: nested) }
                return []
            }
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

        private func addNetworkAnnotations(on mapView: MKMapView) {
            let annotations = networkSummaries.map { InteractiveNetworkAnnotation(summary: $0) }
            mapView.addAnnotations(annotations)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if annotation is MKUserLocation {
                let view = (mapView.dequeueReusableAnnotationView(
                    withIdentifier: InteractivePlanUserLocationAnnotationView.reuseID
                ) as? InteractivePlanUserLocationAnnotationView)
                    ?? InteractivePlanUserLocationAnnotationView(
                        annotation: annotation,
                        reuseIdentifier: InteractivePlanUserLocationAnnotationView.reuseID
                    )
                view.annotation = annotation
                view.update(deviceHeading: deviceHeading, mapHeading: currentMapHeading)
                return view
            }

            if let addressAnn = annotation as? InteractiveAddressPinAnnotation {
                let view = mapView.dequeueReusableAnnotationView(
                    withIdentifier: Self.addressPinReuseID,
                    for: addressAnn
                ) as! MKMarkerAnnotationView
                view.clusteringIdentifier = nil
                configureAddressPinView(view, annotation: addressAnn)
                view.titleVisibility = .adaptive
                view.subtitleVisibility = .adaptive
                view.canShowCallout = true
                return view
            }

            if let cluster = annotation as? MKClusterAnnotation {
                let isBusCluster = cluster.memberAnnotations.contains { $0 is ActiveVehicleAnnotation }
                let reuseID = isBusCluster ? Self.busClusterReuseID : Self.clusterReuseID
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: reuseID, for: cluster) as! MKMarkerAnnotationView
                if isBusCluster {
                    view.markerTintColor = .systemGreen
                    view.glyphImage = UIImage(systemName: "bus.fill")
                    view.glyphTintColor = .white
                } else {
                    view.markerTintColor = .systemBlue
                    view.glyphTintColor = .white
                    view.glyphText = "\(cluster.memberAnnotations.count)"
                }
                view.displayPriority = .required
                return view
            }

            if let scatterAnn = annotation as? InteractiveScatterStopAnnotation {
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: Self.scatterReuseID, for: scatterAnn) as! MKMarkerAnnotationView
                view.clusteringIdentifier = nil
                let networkCount = Set(scatterAnn.stops.map(\.networkId)).count
                let isMulti = scatterAnn.stops.count > 1 || networkCount > 1
                if isMulti {
                    view.markerTintColor = .systemOrange
                    view.glyphImage = UIImage(systemName: "arrow.triangle.branch")
                } else {
                    view.markerTintColor = .systemBlue
                    view.glyphImage = UIImage(systemName: "mappin")
                }
                view.glyphTintColor = .white
                view.displayPriority = .required
                view.titleVisibility = .hidden
                view.subtitleVisibility = .hidden
                view.canShowCallout = false
                return view
            }

            if let networkAnn = annotation as? InteractiveNetworkAnnotation {
                if radiusOnlyMode, networkAnn.displayOpacity > 0.02 {
                    let view = mapView.dequeueReusableAnnotationView(
                        withIdentifier: Self.networkLogoReuseID,
                        for: networkAnn
                    ) as! InteractiveNetworkLogoAnnotationView
                    let apiNetworkId = networksById[networkAnn.summary.networkId]?.networkId
                        ?? networksById[InteractivePlanViewModel.sourceNetworkKey(networkAnn.summary.networkId)]?.networkId
                        ?? networkAnn.summary.networkId
                    view.configure(
                        networkId: apiNetworkId,
                        networkName: networkAnn.summary.networkName,
                        opacity: networkAnn.displayOpacity
                    )
                    view.canShowCallout = false
                    return view
                }
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: Self.networkReuseID, for: networkAnn) as! MKMarkerAnnotationView
                view.markerTintColor = .systemPurple
                view.glyphImage = UIImage(systemName: "bus.fill")
                view.glyphTintColor = .white
                view.displayPriority = .defaultHigh
                view.canShowCallout = false
                view.titleVisibility = .hidden
                view.subtitleVisibility = .hidden
                return view
            }

            if let stopAnn = annotation as? RouteStopAnnotation {
                let view = mapView.dequeueReusableAnnotationView(
                    withIdentifier: RouteStopAnnotationView.reuseID, for: annotation
                ) as! RouteStopAnnotationView
                view.configure(fillColor: routeStopColor)
                view.clusteringIdentifier = nil
                view.displayPriority = .defaultHigh
                view.canShowCallout = false
                view.setLabelVisible(false)
                return view
            }

            if let vehicleAnn = annotation as? ActiveVehicleAnnotation {
                let id = "InteractiveLiveVehicleCompact"
                let dequeued = mapView.dequeueReusableAnnotationView(withIdentifier: id) as? VehicleAnnotationView
                let view = dequeued ?? VehicleAnnotationView(annotation: vehicleAnn, reuseIdentifier: id)
                let isFreshlyCreated = dequeued == nil
                view.annotation = vehicleAnn
                let routeKey = vehicleAnn.vehicle.routeCacheKey ?? ""
                let color = resolveLiveVehicleColor(routeKey: routeKey, routeId: vehicleAnn.vehicle.routeId)
                vehicleAnn.routeColor = color
                let uiColor = UIColor(color)
                let textColor = UIColor(color.readableTextColor)
                // Cacher uniquement à la création : un dequeue d'une vue déjà visible
                // ne doit pas re-fader (sinon clignotement à chaque refresh).
                if isFreshlyCreated { view.alpha = 0 }
                view.configure(
                    color: uiColor,
                    textColor: textColor,
                    vehicleType: vehicleAnn.resolvedVehicleType,
                    bearing: vehicleAnn.resolvedBearing,
                    mapHeading: currentMapHeading,
                    prominent: vehicleAnn.vehicle.globalMapKey == lastSelectedVehicleId
                )
                if !isFreshlyCreated { view.alpha = 1 }
                view.clusteringIdentifier = "global-live-bus-cluster"
                view.displayPriority = .required
                view.zPriority = .max
                return view
            }

            guard let stopAnn = annotation as? InteractiveStopAnnotation else { return nil }
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: Self.stopReuseID, for: stopAnn) as! MKMarkerAnnotationView
            if radiusOnlyMode && clusterStops {
                view.clusteringIdentifier = "interactive-stop-cluster"
            } else {
                view.clusteringIdentifier = radiusOnlyMode ? nil : "interactive-stop-cluster"
            }
            let isSelected = selectedStopId != nil && stopAnn.stops.contains { $0.id == selectedStopId }
            let isNearby = stopAnn.primaryStop.stopId == nearbyHighlightedStopId
            configureStopMarkerView(
                view,
                for: stopAnn,
                isSelected: isSelected,
                isNearby: isNearby
            )
            view.canShowCallout = false
            return view
        }

        func mapView(_ mapView: MKMapView, didAdd views: [MKAnnotationView]) {
            for view in views {
                if let stopAnn = view.annotation as? InteractiveStopAnnotation,
                   stopAnn.primaryStop.stopId == nearbyHighlightedStopId {
                    mapView.bringSubviewToFront(view)
                }
                if view.annotation is ActiveVehicleAnnotation {
                    view.displayPriority = .required
                    view.zPriority = .max
                    mapView.bringSubviewToFront(view)
                    UIView.performWithoutAnimation {
                        view.alpha = 1
                    }
                    continue
                }
            }
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            mapView.deselectAnnotation(view.annotation, animated: false)

            if let cluster = view.annotation as? MKClusterAnnotation {
                if cluster.memberAnnotations.contains(where: { $0 is ActiveVehicleAnnotation }) {
                    zoomToCluster(cluster, on: mapView)
                } else if mapView.region.span.latitudeDelta > Self.stopClusteringSpanThreshold {
                    zoomToCluster(cluster, on: mapView)
                } else {
                    expandCluster(cluster, on: mapView)
                }
                return
            }

            if let scatterAnn = view.annotation as? InteractiveScatterStopAnnotation {
                collapseScatter(on: mapView)
                onSelectStop(scatterAnn.primaryStop)
                return
            }

            if let vehicleAnn = view.annotation as? ActiveVehicleAnnotation {
                onSelectVehicle(vehicleAnn.vehicle)
                return
            }

            if let networkAnn = view.annotation as? InteractiveNetworkAnnotation,
               let network = networksById[networkAnn.summary.networkId]
                ?? networksById[InteractivePlanViewModel.sourceNetworkKey(networkAnn.summary.networkId)] {
                onSelectNetwork(network)
                return
            }

            if let stopAnn = view.annotation as? InteractiveStopAnnotation {
                onSelectStop(stopAnn.primaryStop)
            }
        }

        private func configureStopMarkerView(
            _ view: MKMarkerAnnotationView,
            for stopAnn: InteractiveStopAnnotation,
            isSelected: Bool,
            isNearby: Bool = false
        ) {
            let highlighted = isSelected || isNearby
            let networkCount = Set(stopAnn.stops.map(\.networkId)).count
            let isMulti = stopAnn.stops.count > 1 || networkCount > 1
            if isMulti {
                view.markerTintColor = .systemOrange
                view.glyphImage = UIImage(systemName: "arrow.triangle.branch")
            } else {
                view.markerTintColor = highlighted ? .systemOrange : .systemBlue
                view.glyphImage = UIImage(systemName: "mappin")
            }
            view.glyphTintColor = .white
            view.displayPriority = highlighted ? .required : .defaultLow
            view.titleVisibility = .hidden
            view.subtitleVisibility = .hidden
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if overlay === scatterCircle, let circle = overlay as? MKCircle {
                let renderer = MKCircleRenderer(circle: circle)
                renderer.fillColor = UIColor.systemBlue.withAlphaComponent(0.07)
                renderer.strokeColor = UIColor.systemBlue.withAlphaComponent(0.32)
                renderer.lineWidth = 1.5
                return renderer
            }
            if overlay === searchRadiusCircle, let circle = overlay as? MKCircle {
                let renderer = MKCircleRenderer(circle: circle)
                renderer.fillColor = UIColor.systemBlue.withAlphaComponent(0.10)
                renderer.strokeColor = UIColor.systemBlue.withAlphaComponent(0.28)
                renderer.lineWidth = 1.5
                return renderer
            }
            if let polyline = overlay as? InteractiveRoutePolyline {
                let renderer = MKPolylineRenderer(polyline: polyline)
                renderer.strokeColor = polyline.strokeUIColor
                renderer.lineWidth = polyline.lineWidth
                renderer.lineCap = .round
                renderer.lineJoin = .round
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        private func reconfigureStopMarkerViewsIfNeeded(on mapView: MKMapView) {
            guard nearbyHighlightedStopId != lastMarkerNearbyHighlightId
                || selectedStopId != lastMarkerSelectionId else { return }
            lastMarkerNearbyHighlightId = nearbyHighlightedStopId
            lastMarkerSelectionId = selectedStopId
            reconfigureStopMarkerViews(on: mapView)
        }

        private func reconfigureStopMarkerViews(on mapView: MKMapView) {
            for annotation in mapView.annotations {
                guard
                    let stopAnn = annotation as? InteractiveStopAnnotation,
                    let view = mapView.view(for: stopAnn) as? MKMarkerAnnotationView
                else { continue }
                let isSelected = selectedStopId != nil && stopAnn.stops.contains { $0.id == selectedStopId }
                let isNearby = stopAnn.primaryStop.stopId == nearbyHighlightedStopId
                configureStopMarkerView(
                    view,
                    for: stopAnn,
                    isSelected: isSelected,
                    isNearby: isNearby
                )
            }
        }

        func updateSelection(selectedStopId: String?, in mapView: MKMapView) {
            let selectionChanged = selectedStopId != self.selectedStopId
            self.selectedStopId = selectedStopId
            if selectionChanged, radiusOnlyMode, scatterAnnotations.isEmpty {
                let visible = visibleStops(for: mapView)
                let span = mapView.region.span.latitudeDelta
                let opacity = clusterStops
                    ? 1
                    : Self.stopsOverlayOpacity(latitudeDelta: span)
                clearStopAnnotations(from: mapView)
                syncStopAnnotations(on: mapView, stops: visible, opacity: opacity)
                lastSyncedStopAnnotationKeys = stopAnnotationKeys(for: visible)
                lastSyncedStopsOpacity = opacity
            }
            reconfigureStopMarkerViewsIfNeeded(on: mapView)
        }

        private func fitRegion(for stops: [BusStop], in mapView: MKMapView) {
            let coords = stops.map { CLLocationCoordinate2D(latitude: $0.stopLat, longitude: $0.stopLon) }
            guard !coords.isEmpty else { return }
            MapCameraFit.apply(to: mapView, coordinates: coords)
        }

        private func fitNetworkRegion(in mapView: MKMapView) {
            let coords = networkSummaries.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
            guard !coords.isEmpty else { return }
            MapCameraFit.apply(to: mapView, coordinates: coords)
        }
    }
}

private final class InteractiveAddressPinAnnotation: NSObject, MKAnnotation {
    let suggestion: InteractivePlanAddressSuggestion
    var isHighlighted: Bool
    var coordinate: CLLocationCoordinate2D { suggestion.coordinate }
    var title: String? { suggestion.title }
    var subtitle: String? { suggestion.subtitle }

    init(suggestion: InteractivePlanAddressSuggestion, isHighlighted: Bool) {
        self.suggestion = suggestion
        self.isHighlighted = isHighlighted
    }
}

private final class InteractiveScatterStopAnnotation: NSObject, MKAnnotation {
    let stops: [BusStop]
    let displayCoordinate: CLLocationCoordinate2D
    var primaryStop: BusStop { stops[0] }
    var coordinate: CLLocationCoordinate2D { displayCoordinate }
    var title: String? { nil }
    var subtitle: String? { nil }

    init(stops: [BusStop], displayCoordinate: CLLocationCoordinate2D) {
        self.stops = stops
        self.displayCoordinate = displayCoordinate
    }
}

private final class InteractiveStopAnnotation: NSObject, MKAnnotation {
    let stops: [BusStop]
    var primaryStop: BusStop { stops[0] }

    var coordinate: CLLocationCoordinate2D {
        guard stops.count > 1 else {
            return CLLocationCoordinate2D(latitude: stops[0].stopLat, longitude: stops[0].stopLon)
        }
        let lat = stops.reduce(0.0) { $0 + $1.stopLat } / Double(stops.count)
        let lon = stops.reduce(0.0) { $0 + $1.stopLon } / Double(stops.count)
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    var title: String? { nil }
    var subtitle: String? { nil }

    init(stops: [BusStop]) {
        self.stops = stops
    }
}

private final class InteractiveNetworkAnnotation: NSObject, MKAnnotation {
    let summary: NetworkMapSummary
    var displayOpacity: CGFloat
    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: summary.latitude, longitude: summary.longitude)
    }
    var title: String? { nil }
    var subtitle: String? { nil }

    init(summary: NetworkMapSummary, displayOpacity: CGFloat = 0) {
        self.summary = summary
        self.displayOpacity = displayOpacity
    }
}

private final class InteractiveNetworkLogoAnnotationView: MKAnnotationView {
    private let pill = UIView()
    private let logoView = UIImageView()
    private var configuredNetworkId: String?

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 54, height: 54)
        centerOffset = CGPoint(x: 0, y: -4)
        canShowCallout = false
        displayPriority = .defaultHigh

        pill.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.9)
        pill.layer.cornerRadius = 11
        pill.layer.shadowColor = UIColor.black.cgColor
        pill.layer.shadowOffset = CGSize(width: 0, height: 2)
        pill.layer.shadowRadius = 5
        pill.layer.shadowOpacity = 0.16
        pill.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pill)

        logoView.contentMode = .scaleAspectFit
        logoView.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(logoView)

        NSLayoutConstraint.activate([
            pill.centerXAnchor.constraint(equalTo: centerXAnchor),
            pill.centerYAnchor.constraint(equalTo: centerYAnchor),
            pill.widthAnchor.constraint(equalToConstant: 48),
            pill.heightAnchor.constraint(equalToConstant: 48),
            logoView.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 6),
            logoView.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -6),
            logoView.topAnchor.constraint(equalTo: pill.topAnchor, constant: 6),
            logoView.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -6)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(networkId: String, networkName: String, opacity: CGFloat) {
        setOpacity(opacity, animated: false)
        accessibilityLabel = networkName

        guard configuredNetworkId != networkId else { return }
        configuredNetworkId = networkId
        logoView.image = nil

        let url = BusNetwork.logoURL(for: networkId)
        let scale = traitCollection.displayScale
        Task.detached(priority: .utility) {
            let image = LogoFileLoader.displayReadyImage(
                from: url,
                maxPointSize: 26,
                displayScale: scale,
                darkMode: false
            ) ?? LogoFileLoader.displayReadyImage(
                from: url,
                maxPointSize: 26,
                displayScale: scale,
                darkMode: true
            )
            await MainActor.run { [weak self] in
                guard self?.configuredNetworkId == networkId else { return }
                self?.logoView.image = image ?? UIImage(systemName: "bus.fill")
            }
        }
    }

    func setOpacity(_ opacity: CGFloat, animated: Bool = true) {
        let alpha = max(0, min(opacity, 1))
        let apply = {
            self.alpha = alpha
            self.pill.alpha = min(1, alpha * 1.05)
        }
        if animated {
            UIView.animate(
                withDuration: 0.2,
                delay: 0,
                options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseInOut],
                animations: apply
            )
        } else {
            apply()
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        configuredNetworkId = nil
        logoView.image = nil
        alpha = 1
        pill.alpha = 1
    }
}

private final class RouteStopAnnotation: NSObject, MKAnnotation {
    let stopItem: MapStopItem
    dynamic var coordinate: CLLocationCoordinate2D
    var title: String? { nil }

    init(stopItem: MapStopItem) {
        self.stopItem = stopItem
        self.coordinate = CLLocationCoordinate2D(latitude: stopItem.stopLat, longitude: stopItem.stopLon)
    }
}

private final class RouteStopAnnotationView: MKAnnotationView {
    static let reuseID = "RouteStopPin"
    static let transitDotReuseID = "TransitStopDot"

    private let dotSize: CGFloat = 10
    private let highlightedDotSize: CGFloat = 16
    private let proximityDotSize: CGFloat = 14
    private let proximityRadius: CGFloat = 80
    private let circle = CAShapeLayer()
    private let radiusRingFill = CAShapeLayer()
    private let radiusRingStroke = CAShapeLayer()
    private let nameLabel = UILabel()
    private let namePill = UIView()
    private var usesHighlight = false
    private var usesProximityHighlight = false

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        centerOffset = .zero
        radiusRingFill.fillColor = UIColor.systemBlue.withAlphaComponent(0.12).cgColor
        radiusRingFill.isHidden = true
        layer.addSublayer(radiusRingFill)
        radiusRingStroke.fillColor = UIColor.clear.cgColor
        radiusRingStroke.strokeColor = UIColor.systemBlue.withAlphaComponent(0.25).cgColor
        radiusRingStroke.lineWidth = 1.5
        radiusRingStroke.isHidden = true
        layer.addSublayer(radiusRingStroke)
        circle.shadowColor = UIColor.black.cgColor
        circle.shadowOffset = CGSize(width: 0, height: 1)
        circle.shadowOpacity = 0.25
        layer.addSublayer(circle)
        applyDotLayout(diameter: dotSize, stroke: UIColor.white, lineWidth: 2)

        nameLabel.font = UIFont.systemFont(ofSize: 12, weight: .bold)
        nameLabel.textColor = .label
        nameLabel.numberOfLines = 2
        nameLabel.textAlignment = .center

        namePill.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.92)
        namePill.layer.cornerRadius = 8
        namePill.layer.shadowColor = UIColor.black.cgColor
        namePill.layer.shadowOffset = CGSize(width: 0, height: 2)
        namePill.layer.shadowRadius = 4
        namePill.layer.shadowOpacity = 0.18
        namePill.isHidden = true
        namePill.addSubview(nameLabel)
        addSubview(namePill)
    }

    required init?(coder aDecoder: NSCoder) { fatalError() }

    private func applyDotLayout(diameter: CGFloat, stroke: UIColor, lineWidth: CGFloat) {
        let total: CGFloat
        if usesProximityHighlight {
            total = proximityRadius
            let dotRect = CGRect(
                x: (proximityRadius - diameter) / 2,
                y: (proximityRadius - diameter) / 2,
                width: diameter,
                height: diameter
            )
            circle.path = UIBezierPath(ovalIn: dotRect).cgPath
            radiusRingFill.path = UIBezierPath(
                ovalIn: CGRect(origin: .zero, size: CGSize(width: proximityRadius, height: proximityRadius))
            ).cgPath
            radiusRingStroke.path = radiusRingFill.path
            radiusRingFill.isHidden = false
            radiusRingStroke.isHidden = false
        } else {
            radiusRingFill.isHidden = true
            radiusRingStroke.isHidden = true
            let padding: CGFloat = usesHighlight ? 4 : 2
            total = diameter + padding * 2
            circle.path = UIBezierPath(ovalIn: CGRect(
                x: padding, y: padding, width: diameter, height: diameter
            )).cgPath
        }
        frame = CGRect(x: 0, y: 0, width: total, height: total)
        circle.fillColor = UIColor.white.cgColor
        circle.strokeColor = stroke.cgColor
        circle.lineWidth = lineWidth
        circle.shadowColor = UIColor.black.cgColor
        circle.shadowOffset = CGSize(width: 0, height: 1)
        circle.shadowRadius = usesProximityHighlight || usesHighlight ? 3 : 2
        circle.shadowOpacity = 0.25
    }

    func configure(fillColor: UIColor) {
        if reuseIdentifier == Self.transitDotReuseID {
            configureTransit(highlighted: false)
            return
        }
        usesHighlight = false
        usesProximityHighlight = false
        applyDotLayout(diameter: dotSize, stroke: UIColor.white, lineWidth: 2)
        circle.fillColor = fillColor.cgColor
    }

    func configureTransit(highlighted: Bool) {
        usesHighlight = highlighted
        usesProximityHighlight = false
        if highlighted {
            applyDotLayout(diameter: highlightedDotSize, stroke: UIColor.systemBlue, lineWidth: 3)
        } else {
            applyDotLayout(diameter: dotSize, stroke: UIColor.white, lineWidth: 2)
        }
        circle.fillColor = UIColor.white.cgColor
        namePill.isHidden = true
    }

    func configureTransitProximity() {
        usesHighlight = false
        usesProximityHighlight = true
        applyDotLayout(diameter: proximityDotSize, stroke: UIColor.systemBlue, lineWidth: 2.5)
        circle.fillColor = UIColor.white.cgColor
        namePill.isHidden = true
        accessibilityLabel = (annotation as? InteractiveStopAnnotation)?.primaryStop.stopName
    }

    private func markerTotalSize() -> CGFloat {
        if usesProximityHighlight { return proximityRadius }
        let diameter = usesHighlight ? highlightedDotSize : dotSize
        let padding: CGFloat = usesHighlight ? 4 : 2
        return diameter + padding * 2
    }

    func setLabelVisible(_ visible: Bool) {
        guard let ann = annotation as? RouteStopAnnotation else { return }
        let total = markerTotalSize()
        if visible {
            nameLabel.text = ann.stopItem.stopName
            nameLabel.sizeToFit()
            let padding: CGFloat = 8
            let labelSize = nameLabel.sizeThatFits(CGSize(width: 140, height: 60))
            let clampedW = min(labelSize.width, 140)
            let pillW = clampedW + padding * 2
            let pillH = labelSize.height + padding
            namePill.frame = CGRect(
                x: -(pillW / 2) + total / 2,
                y: -(pillH + 6),
                width: pillW,
                height: pillH
            )
            nameLabel.frame = CGRect(x: padding, y: padding / 2, width: clampedW, height: labelSize.height)
            namePill.isHidden = false
        } else {
            namePill.isHidden = true
        }
    }
}

// MARK: - User location puck (point bleu + cône de cap)

final class InteractivePlanUserLocationAnnotationView: MKAnnotationView {
    static let reuseID = "InteractivePlanUserLocation"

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

        let conePath = UIBezierPath()
        conePath.move(to: CGPoint(x: cx, y: cy))
        conePath.addLine(to: CGPoint(
            x: cx - coneLength * sin(halfAngle),
            y: cy - coneLength * cos(halfAngle)
        ))
        conePath.addLine(to: CGPoint(
            x: cx + coneLength * sin(halfAngle),
            y: cy - coneLength * cos(halfAngle)
        ))
        conePath.close()

        coneGradientLayer.type = .axial
        coneGradientLayer.colors = [
            UIColor.systemBlue.withAlphaComponent(0).cgColor,
            UIColor.systemBlue.withAlphaComponent(0.32).cgColor
        ]
        coneGradientLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        coneGradientLayer.endPoint = CGPoint(x: 0.5, y: 0)
        coneGradientLayer.frame = CGRect(x: 0, y: 0, width: s, height: s)
        coneGradientLayer.isHidden = true

        coneMaskLayer.path = conePath.cgPath
        coneMaskLayer.fillColor = UIColor.black.cgColor
        coneMaskLayer.frame = CGRect(x: 0, y: 0, width: s, height: s)
        coneGradientLayer.mask = coneMaskLayer
        layer.addSublayer(coneGradientLayer)

        let borderR = dotDiameter / 2 + 2.5
        let borderPath = UIBezierPath(ovalIn: CGRect(
            x: cx - borderR, y: cy - borderR,
            width: borderR * 2, height: borderR * 2
        ))
        dotBorderLayer.path = borderPath.cgPath
        dotBorderLayer.fillColor = UIColor.white.cgColor
        dotBorderLayer.shadowColor = UIColor.black.cgColor
        dotBorderLayer.shadowOpacity = 0.22
        dotBorderLayer.shadowRadius = 4
        dotBorderLayer.shadowOffset = CGSize(width: 0, height: 1)
        layer.addSublayer(dotBorderLayer)

        let dotR = dotDiameter / 2
        let dotPath = UIBezierPath(ovalIn: CGRect(
            x: cx - dotR, y: cy - dotR,
            width: dotR * 2, height: dotR * 2
        ))
        dotFillLayer.path = dotPath.cgPath
        dotFillLayer.fillColor = UIColor.systemBlue.cgColor
        layer.addSublayer(dotFillLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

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

private final class InteractiveRoutePolyline: MKPolyline {
    var strokeUIColor: UIColor = .systemBlue
    var lineWidth: CGFloat = 5
    var isBorder = false
}

/// Maps keep the operator's trip ID and a unique active GTFS service day before
/// applying realtime or manual changes. No suffix matching or SQL GTFS lookup.
enum PublishedGTFSMapRealtime {
    static func serviceDate(networkId: String, tripId: String, stops: [StopTimeEntry], now: Date = Date()) async throws -> Date? {
        guard !tripId.isEmpty, !stops.isEmpty else { return nil }
        let manifest = try await GTFSAppDataService.shared.manifest(networkId: networkId)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: manifest.timezone) ?? TimeZone(secondsFromGMT: 0)!
        var serviceDays: [Date] = []
        for offset in [-1, 0] {
            guard let instant = calendar.date(byAdding: .day, value: offset, to: now) else { continue }
            let parts = calendar.dateComponents([.year, .month, .day], from: instant)
            guard let selected = Calendar.current.date(from: DateComponents(year: parts.year, month: parts.month, day: parts.day, hour: 12)),
                  try await GTFSAppDataService.shared.tripRunsOnDate(networkId: networkId, tripId: tripId, date: selected) else { continue }
            let dates = stops.compactMap { entry in
                (entry.departureTime ?? entry.arrivalTime).flatMap { GTFSAppSource.dateFromGTFS($0, on: selected, timeZone: manifest.timezone) }
            }
            guard let first = dates.min(), let last = dates.max(),
                  now >= first.addingTimeInterval(-1800), now <= last.addingTimeInterval(3600) else { continue }
            serviceDays.append(selected)
        }
        return serviceDays.count == 1 ? serviceDays.first : nil
    }

    static func snapshot(networkId: String, tripId: String, stops: [StopTimeEntry], expectedServiceDate: Date? = nil, now: Date = Date(), routeId: String? = nil) async -> TripRealtimeSnapshot? {
        do {
            guard let date = try await serviceDate(networkId: networkId, tripId: tripId, stops: stops, now: now) else {
                return nil
            }
            if let expectedServiceDate,
               GTFSAppSource.serviceDateString(on: expectedServiceDate) != GTFSAppSource.serviceDateString(on: date) { return nil }
            let manifest = try await GTFSAppDataService.shared.manifest(networkId: networkId)
            let day = GTFSAppSource.serviceDateString(on: date)
            // Start independent transports together; all manual corrections must
            // succeed before any realtime result can leave this request.
            async let snapshots = VehicleRealtimeService.fetchAllTripSnapshots(networkId: networkId,
                scheduledStopTimesByTripId: [tripId: stops], serviceDate: date,
                strictIdentifiers: true, serviceTimeZone: manifest.timezone, routeId: routeId)
            async let cancelled: [CancelledTrip] = SupabaseService.shared.fetchPublicTransitDisruptions(from: "cancelled_trips",
                query: ["network_id": "eq.\(networkId)", "cancellation_date": "eq.\(day)", "trip_id": "eq.\(tripId)"], select: "trip_id,reason")
            async let delayed: [DelayedTrip] = SupabaseService.shared.fetchPublicTransitDisruptions(from: "delayed_trips",
                query: ["network_id": "eq.\(networkId)", "delay_date": "eq.\(day)", "trip_id": "eq.\(tripId)"], select: "trip_id,delay_minutes,reason")
            async let suppressed: [ManualStopSuppression] = SupabaseService.shared.fetchPublicTransitDisruptions(from: "manual_stop_suppressions",
                query: ["network_id": "eq.\(networkId)", "trip_id": "eq.\(tripId)", "date_from": "lte.\(day)", "date_to": "gte.\(day)"],
                select: "id,network_id,trip_id,stop_id,stop_sequence,date_from,date_to,reason,description,affected_stops_names")
            let (cancellations, delays, suppressions, liveSnapshots) = try await (cancelled, delayed, suppressed, snapshots)
            try Task.checkCancellation()
            var realtime: TripRealtimeSnapshot?
            if let snapshot = liveSnapshots[tripId], snapshot.isFresh(at: now), let stamp = snapshot.observedAt,
               stamp <= now, now.timeIntervalSince(stamp) < 120 { realtime = snapshot }
            let manualDelay = delays.first { $0.tripId == tripId }?.delayMinutes
            var skipBySequence: [Int: Bool] = [:]
            var delayBySequence: [Int: Int] = [:]
            var arrivalDelayBySequence: [Int: Int] = [:]
            for stop in stops {
                guard let sequence = stop.stopSequence, let stopId = stop.stopId else { continue }
                let repeated = stops.filter { $0.stopId == stopId }.count > 1
                let suppressed = suppressions.contains { $0.tripId == tripId && $0.stopId == stopId
                    && ($0.stopSequence == nil || $0.stopSequence == sequence) }
                if suppressed || realtime?.skippedByStopSequence[sequence] == true
                    || (!repeated && realtime?.skippedByStopId[stopId] == true) { skipBySequence[sequence] = true }
                if let delay = manualDelay ?? realtime?.delayByStopSequence[sequence]
                    ?? (repeated ? nil : realtime?.delayByStopId[stopId]) { delayBySequence[sequence] = delay }
                if let delay = manualDelay ?? realtime?.arrivalDelayByStopSequence[sequence]
                    ?? (repeated ? nil : realtime?.arrivalDelayByStopId[stopId]) { arrivalDelayBySequence[sequence] = delay }
            }
            return TripRealtimeSnapshot(tripDelayMinutes: manualDelay ?? realtime?.tripDelayMinutes,
                delayByStopId: [:], delayByStopSequence: delayBySequence,
                skippedByStopId: [:], skippedByStopSequence: skipBySequence,
                tripCanceled: cancellations.contains { $0.tripId == tripId } || realtime?.tripCanceled == true,
                observedAt: realtime?.observedAt, sourceName: realtime?.sourceName, expiresAt: realtime?.expiresAt,
                arrivalDelayByStopId: [:], arrivalDelayByStopSequence: arrivalDelayBySequence)
        } catch {
            return nil
        }
    }
}
