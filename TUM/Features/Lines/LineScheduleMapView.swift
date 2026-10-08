import SwiftUI
import Combine
import MapKit
import CoreLocation
import UIKit

/// Source selection is independent of IDFM's badges and transport categories.
/// Once published, every static/timeline path uses the VPS's exact identities.
enum LineScheduleSourcePolicy {
    static func usesLegacyIDFM(networkId: String) -> Bool {
        IDFMTransportSource.matches(networkId) && !GTFSAppSource.isEnabled(networkId: networkId)
    }

    static func isPublishedIDFM(networkId: String) -> Bool {
        IDFMTransportSource.matches(networkId) && GTFSAppSource.isEnabled(networkId: networkId)
    }
}

enum LineSchedulePublishedForecast {
    static func isFresh(_ snapshot: TripRealtimeSnapshot?, at now: Date = Date()) -> Bool {
        guard let snapshot, snapshot.sourceName == IDFMPublishedGTFSRealtime.sourceName,
              let expiry = snapshot.expiresAt, let observed = snapshot.observedAt,
              observed <= now, expiry > now, snapshot.isFresh(at: now) else { return false }
        return !snapshot.delayByStopId.isEmpty || !snapshot.delayByStopSequence.isEmpty
            || snapshot.tripCanceled || snapshot.skippedByStopId.values.contains(true)
            || snapshot.skippedByStopSequence.values.contains(true)
    }

    /// Only explicit feed evidence cancels a call. Sequence zero is valid and an
    /// occurrence-specific answer takes precedence over the stop-wide fallback.
    static func isStopSkipped(in snapshot: TripRealtimeSnapshot?, stopId: String?, stopSequence: Int?) -> Bool {
        guard let snapshot else { return false }
        if snapshot.tripCanceled { return true }
        if let stopSequence, let skipped = snapshot.skippedByStopSequence[stopSequence] { return skipped }
        guard let stopId else { return false }
        return snapshot.skippedByStopId[stopId] == true
    }
}

/// A generated marker is never a fleet number, even if its prefix survived decoding.
enum TimelineFleetIdentifier {
    static func usable(_ raw: String?) -> String? {
        let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !value.isEmpty,
              !["approx_", "trip-", "coord-", AdminTripLiveGpsStore.vehicleIdPrefix]
                .contains(where: value.hasPrefix) else { return nil }
        return value
    }
}

/// Carte plein écran + panneau draggable. Timeline course par course (comme
/// TimetableView). `TimetableView` n’est pas modifié.
struct LineScheduleMapView: View {
    let route: BusRoute
    let initialDirectionId: Int
    let initialDirectionName: String
    let preloadedDirections: [RouteDirection]
    var networkType: String? = nil
    let initialFavoriteTrip: FavoriteTrip?
    let initialDate: Date?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var vm: LineScheduleMapViewModel
    @StateObject private var sheet = LineScheduleSheetController()
    @StateObject private var locationService = UserLocationService()
    @State private var depotRouteResult: (request: LineScheduleDepotRouteRequest, coordinates: [CLLocationCoordinate2D])?
    @State private var didSeedPanelHeight = false
    @State private var showDatePicker = false
    @State private var showLegacyTimetable = false
    @State private var showLineDisruptions = false
    @State private var stopScheduleLaunch: LineScheduleStopLaunch?
    @State private var showStopDoubleTapHint = false
    @State private var stopDoubleTapHintMounted = false
    @State private var showAuthForFavorite = false
    @State private var favoriteAuthIsTrip = false
    @State private var showAuth = false
    @State private var showAdminSheet = false
    @State private var didFocusInitialFavorite = false
    @State private var didApplyInitialDate = false
    @State private var isFocusingInitialFavorite = false
    @State private var showMissingFavorite = false
    @State private var showFavoriteTripModal = false
    @State private var favoriteTripSaveError: String?
    @State private var showDeleteFavoriteTripConfirm = false
    @State private var pendingFavoriteRemoval: FavoriteTrip?
    @State private var favoriteToast: LineScheduleFavoriteToast?
    @State private var isLineFavorite = false
    @State private var isLineFavoriteToggling = false
    @State private var adminGtfsTripId: String?
    @State private var adminTripError: String?
    @State private var adminTripGeneration = 0
    @State private var adminTripNotification: AdminTripNotificationRecord?
    @State private var adminDelayInfo: DelayedTrip?
    @State private var adminIsCancelled = false
    @State private var adminCancelReason = ""
    @State private var pendingUserLocationCenter = false
    @State private var locationHelpAlert: LineScheduleLocationHelpAlert?
    @StateObject private var liveReports = MapLiveReportStore()
    @StateObject private var liveReportBans = MapLiveReportBanStore()
    @State private var showLiveReportSheet = false
    @State private var showLiveReportAuth = false
    @State private var selectedLiveReport: MapLiveReport?
    @State private var reportCoordinate: CLLocationCoordinate2D?
    @State private var pendingOpenReportAfterAuth = false
    @State private var pendingOpenReportAfterLocation = false
    @State private var authOpensRegister = false
    @State private var showLiveReportBanAlert = false
    @Environment(\.openURL) private var openURL
    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var admin = AdminPermissionsStore.shared
    @ObservedObject private var liveGps = AdminTripLiveGpsStore.shared

    init(
        route: BusRoute,
        directionId: Int,
        directionName: String,
        preloadedDirections: [RouteDirection] = [],
        networkType: String? = nil,
        initialFavoriteTrip: FavoriteTrip? = nil,
        initialDate: Date? = nil
    ) {
        self.initialFavoriteTrip = initialFavoriteTrip
        self.initialDate = initialDate
        self.route = route
        self.initialDirectionId = directionId
        self.initialDirectionName = directionName
        self.preloadedDirections = preloadedDirections
        self.networkType = networkType
        _vm = StateObject(wrappedValue: LineScheduleMapViewModel(
            route: route,
            gtfsDirectionId: directionId,
            gtfsDirectionName: directionName,
            preloadedDirections: preloadedDirections,
            networkType: networkType
        ))
    }

    @MainActor
    private func focusInitialFavoriteIfNeeded() async {
        guard !didFocusInitialFavorite, !isFocusingInitialFavorite,
              !Task.isCancelled, let initialFavoriteTrip else { return }
        isFocusingInitialFavorite = true
        defer { isFocusingInitialFavorite = false }
        let result = await vm.focusFavoriteTrip(initialFavoriteTrip)
        guard !Task.isCancelled else { return }
        switch result {
        case .focused:
            didFocusInitialFavorite = true
            showMissingFavorite = false
        case .notFound:
            didFocusInitialFavorite = true
            showMissingFavorite = true
        case .interrupted:
            // Une annulation ou un changement de jour n'est pas une absence
            // de service. Une prochaine apparition pourra reprendre l'ouverture.
            break
        }
    }

    private var headerColor: Color { route.badgeColor }

    private var scheduleMapCanvas: some View {
        GeometryReader { geo in
            let screenH = geo.size.height
            let minH: CGFloat = 196
            let maxH = screenH * 0.94
            let height = min(max(sheet.settledHeight, minH), maxH)
            let halfH = LineSchedulePanelDetent.half.height(in: screenH)
            let fullH = LineSchedulePanelDetent.full.height(in: screenH)
            let cameraInset: CGFloat = {
                if height <= halfH {
                    return height
                }
                let t = min(1, (height - halfH) / max(1, fullH - halfH))
                return halfH + t * (screenH * 0.52 - halfH)
            }()

            ZStack(alignment: .bottom) {
                mapLayer(bottomInset: cameraInset, panelHeight: height)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea()

                LineScheduleSheetHost(
                    sheet: sheet,
                    minHeight: minH,
                    maxHeight: maxH,
                    screenHeight: screenH,
                    chromeKey: (height >= fullH - 14 ? 1 : 0) * 10_000
                        + Int((geo.safeAreaInsets.bottom * 10).rounded())
                        + (vm.existingFavoriteTrip == nil ? 0 : 200)
                        + (auth.isAuthenticated ? 400 : 0),
                    isReportEnabled: canPublishLiveReport,
                    reportUnavailableHint: liveReportButtonHint,
                    onLocate: { locateUserOnMap() },
                    onReport: { handleLiveReportTap() },
                ) {
                    LineSchedulePanel(
                        route: route,
                        vm: vm,
                        isExpanded: height >= fullH - 14,
                        safeBottom: geo.safeAreaInsets.bottom,
                        showDatePicker: $showDatePicker,
                        showLegacyTimetable: $showLegacyTimetable,
                        onOpenStopSchedule: openStopSchedule,
                        onOpenLineDisruptions: { showLineDisruptions = true },
                        onFavoriteTrip: handleFavoriteTripButtonTap,
                        onRemoveFavoriteTrip: requestFavoriteTripRemoval
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
            }
            .onAppear {
                if locationService.authorizationStatus == .authorizedWhenInUse
                    || locationService.authorizationStatus == .authorizedAlways {
                    locationService.startUpdating()
                }
                sheet.configure(minHeight: minH, maxHeight: maxH, screenHeight: screenH)
                guard !didSeedPanelHeight else { return }
                didSeedPanelHeight = true
                sheet.settle(
                    to: LineSchedulePanelDetent.half.height(in: screenH),
                    animated: false
                )
            }
            .onChange(of: locationService.authorizationStatus) { status in
                handleLocationAuthorization(status)
            }
            .onChange(of: locationService.location) { location in
                guard let location else { return }
                if pendingUserLocationCenter {
                    pendingUserLocationCenter = false
                    sheet.centerOnUserLocation(location.coordinate)
                }
                tryFinishPendingLiveReport()
            }
            .onChange(of: liveReportProximityState) { _ in
                tryFinishPendingLiveReport()
            }
            .onChange(of: liveReportBans.isRestricted) { restricted in
                if restricted {
                    showLiveReportSheet = false
                }
            }
            .onChange(of: liveReportBans.restrictionAppliedToken) { token in
                guard token > 0, liveReportBans.isRestricted else { return }
                showLiveReportSheet = false
                showLiveReportBanAlert = true
            }
        }
    }

    var body: some View {
        scheduleScreen
            .task {
                if !didApplyInitialDate {
                    didApplyInitialDate = true
                    if let initialDate { vm.selectedDate = initialDate }
                }
                vm.startVehicleTracking()
                if !LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) {
                    liveReports.start(networkId: route.networkId, routeId: route.routeId)
                    liveGps.startWatching(networkId: route.networkId, routeId: route.routeId)
                }
                syncLiveReportBanStore()
                if locationService.authorizationStatus == .authorizedWhenInUse
                    || locationService.authorizationStatus == .authorizedAlways {
                    locationService.startUpdating()
                }
                if vm.bundle == nil {
                    await vm.load()
                } else {
                    vm.startLineDisruptionUpdates()
                    await vm.resumeTripScheduleIfNeeded()
                }
                await focusInitialFavoriteIfNeeded()
                await syncLineFavoriteFromAccount()
                await syncFavoriteTripFromAccount()
                await refreshAdminTripContext()
                pushAdminGpsFixToViewModel()
                presentStopDoubleTapHintIfNeeded()
            }
            .alert("Trajet non retrouvé", isPresented: $showMissingFavorite) {
                Button("Réessayer") {
                    Task {
                        didFocusInitialFavorite = false
                        await vm.load(force: true)
                        await focusInitialFavoriteIfNeeded()
                    }
                }
                Button("Fermer", role: .cancel) { dismiss() }
                Button("Voir la ligne") { }
            } message: {
                Text("Les horaires chargés ne permettent pas encore d'identifier votre course à cette date. Réessayez ou consultez les autres courses de la ligne.")
            }
            .task(id: depotRouteRequest) {
                depotRouteResult = nil
                guard let request = depotRouteRequest else { return }
                let coordinates = await RouteShapeGenerator.generateDepotLeg(
                    from: request.origin, to: request.destination.coordinate
                )
                guard !Task.isCancelled, request == depotRouteRequest else { return }
                depotRouteResult = (request, coordinates)
            }
            .task(id: adminTripKey) {
                await refreshAdminTripContext()
            }
            .task(id: auth.currentUser?.id) {
                // Account permissions are independent of GTFS, favorites and
                // realtime loading, including the first visit to IDFM.
                await loadAdminPermissionsIfNeeded()
                await refreshAdminTripContext()
            }
            .task(id: favoriteTripKey) {
                await syncFavoriteTripFromAccount()
            }
            .onChange(of: auth.currentUser?.id) { _ in
                syncLiveReportBanStore()
                Task {
                    await syncLineFavoriteFromAccount()
                    await syncFavoriteTripFromAccount()
                    await refreshAdminTripContext()
                }
                if auth.isAuthenticated, pendingOpenReportAfterAuth {
                    pendingOpenReportAfterAuth = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        handleLiveReportTap()
                    }
                }
            }
            .onChange(of: admin.hasPermission("admin.trips.manage")) { allowed in
                if !allowed { showAdminSheet = false }
                Task { await refreshAdminTripContext() }
            }
            .onChange(of: adminGpsWatchKey) { _ in
                pushAdminGpsFixToViewModel()
            }
            .onReceive(NotificationCenter.default.publisher(for: .favoriteNetworksDidChange)) { _ in
                Task {
                    await syncLineFavoriteFromAccount()
                    await syncFavoriteTripFromAccount()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .gtfsPublishedDataDidChange)) { event in
                guard (event.object as? String) == nil || event.object as? String == route.networkId else { return }
                Task { await vm.load(force: true) }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                Task { await vm.refreshDepotCatalog() }
            }
            .onChange(of: scenePhase) { phase in
                vm.setIDFMRealtimeActive(phase == .active)
            }
            .onAppear { vm.startVehicleTracking() }
            .onDisappear {
                vm.stopVehicleTracking()
                liveReports.stop()
                liveReportBans.stop()
                liveGps.stopWatching()
            }
            .trackNativeScreen(NativeAppScreen.timetable(networkId: route.networkId, lineId: route.routeId))
    }

    private var scheduleScreen: some View {
        scheduleMapCanvas
            .background(Color(.secondarySystemBackground).ignoresSafeArea())
            .background(LineScheduleDisablePopSwipe())
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId), admin.hasPermission("admin.trips.manage"), vm.currentTrip != nil {
                    TimetableAdminToolbarButton(
                        hasActiveStatus: adminHasActiveStatus,
                        foregroundColor: Color.accentColor,
                        action: {
                            showAdminSheet = true
                            Task { await refreshAdminTripContext() }
                        }
                    )
                }
                Menu {
                    Section("Favori de ligne") {
                        Button {
                            Task { await toggleLineFavorite() }
                        } label: {
                            Label(
                                isLineFavorite ? "Retirer la ligne des favoris" : "Ajouter la ligne aux favoris",
                                systemImage: isLineFavorite ? "star.slash" : "star"
                            )
                        }
                    }
                } label: {
                    Label("Ligne", systemImage: isLineFavorite ? "star.fill" : "star")
                        .labelStyle(.titleAndIcon)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.primary)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .disabled(isLineFavoriteToggling)
                .accessibilityLabel("Options de la ligne \(route.routeShortName ?? route.displayName)")
                .accessibilityValue(isLineFavorite ? "Ligne en favori" : "Ligne non enregistrée")
                .help("Gérer le favori de ligne")
            }
        }
        .tint(.accentColor)
        .background(TransparentMapNavigationBar())
        .navigationDestination(isPresented: $showLegacyTimetable) {
            TimetableView(
                route: route,
                directionId: vm.gtfsDirectionId,
                directionName: vm.activeDirectionName,
                preloadedDirections: preloadedDirections.isEmpty ? nil : preloadedDirections,
                hasDirectionPickerInStack: !preloadedDirections.isEmpty
            )
        }
        .navigationDestination(isPresented: $showLineDisruptions) {
            TimetableLineDisruptionsView(
                lineName: route.displayName,
                disruptions: vm.lineDisruptions,
                route: route,
                citywayNetworkId: vm.lineDisruptionNetworkId
            )
        }
        .navigationDestination(item: $stopScheduleLaunch) { launch in
            StopScheduleView(
                stopId: launch.stopId,
                stopName: launch.stopName,
                city: launch.city,
                networkId: route.networkId,
                stopLat: launch.stopLat,
                stopLon: launch.stopLon,
                timetableContext: StopScheduleTimetableContext(
                    route: route,
                    directionId: vm.gtfsDirectionId,
                    directionName: vm.activeDirectionName,
                    preloadedDirections: preloadedDirections.isEmpty ? nil : preloadedDirections
                )
            )
        }
        .sheet(isPresented: $showDatePicker) {
            DatePickerSheet(
                selectedDate: $vm.selectedDate,
                route: route,
                dismissOnSelect: true,
                showsTime: true,
                explicitTime: $vm.hasExplicitTime,
                onApply: {
                    Task { await vm.applyCalendarSelection() }
                },
                onClose: { showDatePicker = false }
            )
        }
        .sheet(isPresented: $showAdminSheet) {
            adminSheetContent
        }
        .sheet(isPresented: $showFavoriteTripModal) {
            FavoriteTripModal(
                route: route,
                stopTimes: vm.favoriteStopTimes,
                existingFavorite: vm.existingFavoriteTrip,
                isTripCancelled: vm.currentTripCancelled,
                isLoading: vm.isFavoriteTripLoading,
                errorMessage: favoriteTripSaveError,
                onConfirm: { departure, arrival, preferences in
                    Task { await confirmFavoriteTrip(departure: departure, arrival: arrival, preferences: preferences) }
                },
                onClose: { showFavoriteTripModal = false }
            )
            .id("\(vm.selectedTripId ?? 0)-\(vm.existingFavoriteTrip?.id ?? "new")")
        }
        .confirmAlert(
            isPresented: $showDeleteFavoriteTripConfirm,
            title: "Retirer de Mes trajets ?",
            message: deleteFavoriteTripConfirmMessage,
            icon: "star.slash.fill",
            iconColor: .red,
            confirmLabel: "Retirer",
            confirmIsDestructive: true,
            onConfirm: { Task { await deleteFavoriteTrip() } }
        )
        .authRequiredAlert(
            isPresented: $showAuthForFavorite,
            message: favoriteAuthIsTrip
                ? "Connectez-vous pour enregistrer ce trajet et choisir vos alertes."
                : "Connectez-vous pour ajouter cette ligne à vos favoris.",
            onSignIn: { authOpensRegister = false; showAuth = true },
            onRegister: { authOpensRegister = true; showAuth = true }
        )
        .authRequiredAlert(
            isPresented: $showLiveReportAuth,
            title: "Compte requis",
            message: "Inscrivez-vous ou connectez-vous pour publier un signalement. Votre avatar apparaîtra sur la carte à votre position.",
            icon: "megaphone.fill",
            accentColor: .orange,
            onSignIn: {
                authOpensRegister = false
                pendingOpenReportAfterAuth = true
                showAuth = true
            },
            onRegister: {
                authOpensRegister = true
                pendingOpenReportAfterAuth = true
                showAuth = true
            }
        )
        .sheet(isPresented: $showLiveReportSheet) {
            MapLiveReportComposerView(
                route: route,
                tripId: vm.resolvedGtfsTripId ?? vm.currentTrip.map { String($0.id) },
                citywayTripId: vm.selectedTripId ?? vm.currentTrip?.id,
                directionId: vm.gtfsDirectionId,
                tripHeadsign: vm.currentTrip?.destination,
                tripSnapshot: liveReportTripSnapshot,
                coordinate: reportCoordinate ?? locationService.location?.coordinate ?? kCLLocationCoordinate2DInvalid,
                resolveCoordinate: { locationService.location?.coordinate },
                onSubmitted: {
                    Task { await liveReports.reload() }
                    showFavoriteToast("Signalement publié sur la carte", success: true)
                },
                banStore: liveReportBans
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $selectedLiveReport) { report in
            MapLiveReportDetailView(
                report: report,
                onDeleted: {
                    liveReports.removeLocally(id: report.id)
                    Task { await liveReports.reload() }
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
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
        .alert(
            "Signalement restreint",
            isPresented: $showLiveReportBanAlert
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(liveReportBans.ban?.blockedMessage ?? "Votre accès aux signalements a été restreint.")
        }
        .overlay(alignment: .top) {
            if let favoriteToast {
                favoriteToastView(favoriteToast)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .navigationDestination(isPresented: $showAuth) {
            AuthView(opensRegister: authOpensRegister)
        }
        .overlay {
            if showStopDoubleTapHint {
                LineScheduleStopHintOverlay(
                    accent: route.badgeColor,
                    accentLabel: route.badgeTextColor,
                    isMounted: stopDoubleTapHintMounted,
                    onDismiss: dismissStopDoubleTapHint
                )
            }
        }
    }

    private var adminTripKey: String {
        "\(vm.selectedTripId ?? 0)-\(DateFormatter.shortDate.string(from: vm.currentServiceDate))-\(vm.gtfsDirectionId)"
    }

    private var favoriteTripKey: String {
        "\(auth.currentUser?.id ?? "anon")-\(vm.selectedTripId ?? 0)-\(DateFormatter.shortDate.string(from: vm.selectedDate))"
    }

    private var adminGpsWatchKey: String {
        "\(liveGps.revision)-\(vm.selectedTripId ?? 0)-\(vm.resolvedGtfsTripId ?? "")-\(adminGtfsTripId ?? "")"
    }

    private var adminHasActiveStatus: Bool {
        adminIsCancelled || adminDelayInfo != nil || adminTripNotification != nil || isAdminLiveGpsConnected
    }

    private var isAdminLiveGpsConnected: Bool {
        liveGps.isBroadcasting(
            networkId: route.networkId,
            tripId: adminGtfsTripId ?? vm.resolvedGtfsTripId,
            citywayTripId: vm.selectedTripId ?? vm.currentTrip?.id
        ) || vm.isCurrentTripLiveGpsOverride
    }

    @ViewBuilder
    private var adminSheetContent: some View {
        if let tripId = adminGtfsTripId {
            TimetableAdminSheet(
                networkId: route.networkId,
                tripId: tripId,
                selectedDate: vm.currentServiceDate,
                isCancelled: adminIsCancelled,
                cancellationReason: adminCancelReason,
                delayInfo: adminDelayInfo,
                firstStopName: vm.timelineStops.first?.stop.name,
                departureTime: vm.timelineStops.first?.cell.displayTime,
                directionName: vm.activeDirectionName,
                routeId: route.routeId,
                routeShortName: route.routeShortName ?? route.routeId,
                routeColorHex: route.routeColor ?? "",
                routeTextColorHex: route.routeTextColor ?? "",
                directionId: vm.gtfsDirectionId,
                citywayTripId: vm.selectedTripId ?? vm.currentTrip?.id,
                lastStopName: vm.timelineStops.last?.stop.name,
                onStatusChanged: {
                    await vm.refreshManualTripStatus()
                    await vm.refreshResolvedGtfsTripId()
                    await refreshAdminTripContext()
                }
            )
            .presentationDetents([.medium, .large])
        } else {
            NavigationStack {
                VStack(spacing: 16) {
                    if let adminTripError {
                        Text(adminTripError)
                            .multilineTextAlignment(.center)
                        Button("Réessayer") {
                            Task { await refreshAdminTripContext() }
                        }
                        Button("Actualiser les horaires") {
                            showAdminSheet = false
                            Task {
                                await vm.load(force: true)
                                await refreshAdminTripContext()
                            }
                        }
                    } else {
                        ProgressView("Vérification de la course…")
                    }
                }
                .padding()
                .navigationTitle("Gestion de la course")
                .navigationBarTitleDisplayMode(.inline)
            }
            .presentationDetents([.medium])
        }
    }

    @MainActor
    private func loadAdminPermissionsIfNeeded() async {
        guard let userId = auth.currentUser?.id else { return }
        if admin.permissions.isEmpty && !admin.isLoading {
            await admin.load(userId: userId, modtools: auth.profile?.modtools)
        }
    }

    @MainActor
    private func syncLineFavoriteFromAccount() async {
        guard let userId = auth.currentUser?.id else {
            isLineFavorite = false
            return
        }
        do {
            let ids = try await SupabaseService.shared.fetchFavoriteLineIds(userId: userId, networkId: route.networkId)
            isLineFavorite = ids.contains(route.routeId)
        } catch {
            // Garde l’UI utilisable si le fetch échoue.
        }
    }

    @MainActor
    private func toggleLineFavorite() async {
        guard auth.currentUser?.id != nil else {
            favoriteAuthIsTrip = false
            showAuthForFavorite = true
            return
        }
        guard let userId = auth.currentUser?.id else { return }
        guard !isLineFavoriteToggling else { return }
        isLineFavoriteToggling = true
        defer { isLineFavoriteToggling = false }

        let routeId = route.routeId
        let wasFavorite = isLineFavorite
        isLineFavorite.toggle()

        do {
            if wasFavorite {
                try await SupabaseService.shared.removeFavoriteLine(
                    userId: userId,
                    networkId: route.networkId,
                    lineId: routeId
                )
            } else {
                try await SupabaseService.shared.addFavoriteNetworkIfNeeded(userId: userId, networkId: route.networkId)
                try await SupabaseService.shared.addFavoriteLine(
                    userId: userId,
                    networkId: route.networkId,
                    lineId: routeId,
                    lineName: route.routeShortName ?? route.displayName,
                    lineColor: route.routeColor
                )
            }
            NotificationCenter.default.post(name: .favoriteNetworksDidChange, object: nil)
            showFavoriteToast(wasFavorite ? "Ligne retirée des favoris" : "Ligne ajoutée aux favoris", success: true)
        } catch {
            isLineFavorite = wasFavorite
            showFavoriteToast("Impossible de modifier le favori de ligne. Réessayez.", success: false)
        }
    }

    @MainActor
    @discardableResult
    private func syncFavoriteTripFromAccount() async -> Bool {
        guard let userId = auth.currentUser?.id,
              let tripId = await vm.resolvedFavoriteTripId() else {
            vm.existingFavoriteTrip = nil
            return false
        }
        let selectedCourse = vm.currentTrip?.id
        do {
            let favorite = try await SupabaseService.shared.fetchFavoriteTripForTrip(
                userId: userId, networkId: route.networkId, tripId: tripId
            )
            guard auth.currentUser?.id == userId, vm.currentTrip?.id == selectedCourse else { return false }
            vm.existingFavoriteTrip = favorite
            return true
        } catch {
            if vm.existingFavoriteTrip?.tripId != tripId { vm.existingFavoriteTrip = nil }
            return false
        }
    }

    private func handleFavoriteTripButtonTap() {
        guard auth.isAuthenticated else {
            favoriteAuthIsTrip = true
            showAuthForFavorite = true
            return
        }
        guard vm.currentTrip != nil, !vm.favoriteStopTimes.isEmpty else {
            showFavoriteToast("Impossible d'ajouter ce trajet aux favoris", success: false)
            return
        }
        Task {
            await vm.prepareFavoriteIdentifiers()
            guard await syncFavoriteTripFromAccount() else {
                showFavoriteToast("Impossible de vérifier vos favoris. Réessayez.", success: false)
                return
            }
            favoriteTripSaveError = nil
            showFavoriteTripModal = true
        }
    }

    @MainActor
    private func confirmFavoriteTrip(departure: StopTimeEntry, arrival: StopTimeEntry, preferences: FavoriteTripAlertPreferences) async {
        guard !vm.isFavoriteTripLoading else { return }
        vm.isFavoriteTripLoading = true
        defer { vm.isFavoriteTripLoading = false }
        await vm.prepareFavoriteIdentifiers()
        let selectedCourseID = vm.currentTrip?.id
        let selectedServiceDate = vm.currentServiceDate
        guard let userId = auth.currentUser?.id,
              let tripId = await vm.resolvedFavoriteTripId(),
              let departureStopId = vm.resolvedFavoriteStopId(matching: departure),
              let arrivalStopId = vm.resolvedFavoriteStopId(matching: arrival) else {
            showFavoriteToast("Impossible d'ajouter ce trajet aux favoris", success: false)
            return
        }

        let citywayJourneyId = await vm.resolvedFavoriteCitywayJourneyId(tripId: tripId)
        guard auth.currentUser?.id == userId, vm.currentTrip?.id == selectedCourseID,
              vm.currentServiceDate == selectedServiceDate, !Task.isCancelled else {
            favoriteTripSaveError = "La course ou votre connexion a changé. Sélectionnez à nouveau votre trajet."
            return
        }

        let wasEditing = vm.existingFavoriteTrip != nil

        favoriteTripSaveError = nil
        do {
            try await SupabaseService.shared.addFavoriteTrip(
                userId: userId,
                networkId: route.networkId,
                tripId: tripId,
                routeId: route.routeId,
                routeShortName: route.routeShortName,
                routeColor: route.routeColor,
                routeTextColor: route.routeTextColor,
                tripHeadsign: vm.currentTrip?.destination,
                departureStopId: departureStopId,
                departureStopName: departure.displayName,
                arrivalStopId: arrivalStopId,
                arrivalStopName: arrival.displayName,
                directionId: vm.gtfsDirectionId,
                citywayVjourneyId: citywayJourneyId,
                scheduledDepartureTime: vm.favoritePublishedTime(departure, arrival: false),
                scheduledArrivalTime: vm.favoritePublishedTime(arrival, arrival: true),
                alertPreferences: preferences,
                replacing: vm.existingFavoriteTrip
            )

            guard auth.currentUser?.id == userId else { return }
            vm.existingFavoriteTrip = FavoriteTrip(
                networkId: route.networkId, tripId: tripId, routeId: route.routeId,
                routeShortName: route.routeShortName, routeColor: route.routeColor,
                routeTextColor: route.routeTextColor, tripHeadsign: vm.currentTrip?.destination,
                departureStopId: departureStopId, departureStopName: departure.displayName,
                arrivalStopId: arrivalStopId, arrivalStopName: arrival.displayName,
                directionId: vm.gtfsDirectionId, citywayVjourneyId: citywayJourneyId,
                scheduledDepartureTime: vm.favoritePublishedTime(departure, arrival: false),
                scheduledArrivalTime: vm.favoritePublishedTime(arrival, arrival: true),
                createdAt: vm.existingFavoriteTrip?.createdAt ?? Date(), alertPreferences: preferences
            )
            NotificationCenter.default.post(name: .favoriteNetworksDidChange, object: nil)
            showFavoriteTripModal = false
            showFavoriteToast(
                wasEditing ? "Favori mis à jour dans Mes trajets" : "Ajouté à Mes trajets",
                success: true
            )
            NotificationCenter.default.post(name: .favoriteTripDidSave, object: nil)
        } catch {
            favoriteTripSaveError = error.localizedDescription
            showFavoriteToast("Impossible de mettre à jour les favoris", success: false)
        }
    }

    private func requestFavoriteTripRemoval() {
        guard let favorite = vm.existingFavoriteTrip, !vm.isFavoriteTripLoading else { return }
        pendingFavoriteRemoval = favorite
        showDeleteFavoriteTripConfirm = true
    }

    private var deleteFavoriteTripConfirmMessage: String {
        guard let favorite = pendingFavoriteRemoval else { return "Ce favori et ses alertes seront retirés." }
        return "Départ : \(favorite.departureStopName)\nArrivée : \(favorite.arrivalStopName)\n\nCe favori et ses alertes seront retirés de Mes trajets."
    }

    @MainActor
    private func deleteFavoriteTrip() async {
        guard let userId = auth.currentUser?.id, let favorite = pendingFavoriteRemoval else { return }
        vm.isFavoriteTripLoading = true
        defer { vm.isFavoriteTripLoading = false }
        do {
            try await SupabaseService.shared.removeFavoriteTrip(
                userId: userId,
                networkId: favorite.networkId,
                tripId: favorite.tripId,
                departureStopId: favorite.departureStopId,
                arrivalStopId: favorite.arrivalStopId
            )
            if vm.existingFavoriteTrip?.id == favorite.id { vm.existingFavoriteTrip = nil }
            pendingFavoriteRemoval = nil
            NotificationCenter.default.post(name: .favoriteNetworksDidChange, object: nil)
            showFavoriteToast("Retiré de Mes trajets", success: true)
        } catch {
            showFavoriteToast("Impossible de supprimer le favori", success: false)
        }
    }

    private func showFavoriteToast(_ message: String, success: Bool) {
        let newToast = LineScheduleFavoriteToast(message: message, isSuccess: success)
        UIAccessibility.post(notification: .announcement, argument: message)
        withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
            favoriteToast = newToast
        }
        Task {
            try? await Task.sleep(nanoseconds: success ? 3_000_000_000 : 4_000_000_000)
            if favoriteToast?.id == newToast.id {
                withAnimation(.easeOut(duration: 0.22)) {
                    favoriteToast = nil
                }
            }
        }
    }

    private func favoriteToastView(_ toast: LineScheduleFavoriteToast) -> some View {
        HStack(spacing: 8) {
            Image(systemName: toast.isSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(toast.isSuccess ? .green : .orange)
            Text(toast.message)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
        .padding(.horizontal, 16)
    }

    private func locateUserOnMap() {
        if !CLLocationManager.locationServicesEnabled() {
            locationHelpAlert = .servicesDisabled
            return
        }
        switch locationService.authorizationStatus {
        case .denied, .restricted:
            locationHelpAlert = .denied
            return
        case .notDetermined:
            pendingUserLocationCenter = true
            locationService.requestWhenInUseAuthorizationIfNeeded()
            return
        case .authorizedWhenInUse, .authorizedAlways:
            break
        @unknown default:
            break
        }
        locationService.startUpdating()
        sheet.mapView?.showsUserLocation = true
        if let location = locationService.location {
            pendingUserLocationCenter = false
            sheet.centerOnUserLocation(location.coordinate)
        } else {
            pendingUserLocationCenter = true
            locationService.requestSingleLocation()
        }
    }

    private var liveReportProximityState: MapLiveReportProximity.Status {
        MapLiveReportProximity.status(
            coordinate: locationService.location?.coordinate,
            horizontalAccuracy: locationService.location?.horizontalAccuracy,
            stopCoordinates: liveReportProximityStopCoordinates,
            polylines: liveReportProximityPolylines,
            polylineIsApproximate: liveReportPolylineIsApproximate
        )
    }

    private var isNearLiveReportNetwork: Bool {
        liveReportProximityState == .near
    }

    private var canPublishLiveReport: Bool {
        !LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId)
            && liveReportBans.isLoaded && !liveReportBans.isRestricted && isNearLiveReportNetwork
    }

    private var liveReportButtonHint: String {
        if liveReportBans.isRestricted { return "Fonctionnalité restreinte" }
        if !liveReportBans.isLoaded { return "Vérification en cours" }
        if liveReportProximityState != .near { return "Trop loin du trajet" }
        return ""
    }

    private func syncLiveReportBanStore() {
        guard !LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) else { return }
        if let userId = auth.currentUser?.id {
            liveReportBans.start(userId: userId)
        } else {
            liveReportBans.markLoggedOut()
        }
    }

    private var liveReportProximityStopCoordinates: [CLLocationCoordinate2D] {
        if let schedules = vm.bundle?.schedules {
            var coords: [CLLocationCoordinate2D] = []
            coords.reserveCapacity(64)
            for schedule in schedules.values {
                for stop in schedule.stops where CLLocationCoordinate2DIsValid(stop.coordinate) {
                    coords.append(stop.coordinate)
                }
            }
            if coords.count >= 2 { return coords }
        }
        let scheduleStops = vm.activeSchedule?.stops ?? []
        if scheduleStops.count >= 2 {
            return scheduleStops.map(\.coordinate)
        }
        let mapStops = vm.directionMapStops
        if !mapStops.isEmpty {
            return mapStops.map(\.coordinate)
        }
        return liveReportTripSnapshot.stops.map {
            CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
        }
    }

    private var liveReportProximityPolylines: [[CLLocationCoordinate2D]] {
        var lines = vm.activePolylines
        if let geos = vm.bundle?.geometries {
            for shape in geos.values {
                lines.append(contentsOf: shape.polylines.filter { $0.count >= 2 })
            }
        }
        return lines
    }

    private var liveReportPolylineIsApproximate: Bool {
        if let geos = vm.bundle?.geometries,
           geos.values.contains(where: { $0.polylines.contains { $0.count >= 2 } }) {
            return false
        }
        if !vm.activePolylinesAreApproximate, !vm.activePolylines.isEmpty {
            return false
        }
        return true
    }

    private func handleLiveReportTap() {
        guard auth.isAuthenticated else {
            showLiveReportAuth = true
            return
        }
        if !liveReportBans.isLoaded {
            Task {
                await liveReportBans.reload()
                handleLiveReportTap()
            }
            return
        }
        if liveReportBans.isRestricted {
            showLiveReportBanAlert = true
            return
        }
        switch liveReportProximityState {
        case .far:
            showTooFarFromNetworkToast()
            return
        case .near:
            if let coordinate = locationService.location?.coordinate {
                openLiveReportComposer(at: coordinate)
            }
            return
        case .unknown:
            break
        }
        if !CLLocationManager.locationServicesEnabled() {
            locationHelpAlert = .servicesDisabled
            return
        }
        switch locationService.authorizationStatus {
        case .denied, .restricted:
            locationHelpAlert = .denied
            return
        case .notDetermined:
            pendingOpenReportAfterLocation = true
            locationService.requestWhenInUseAuthorizationIfNeeded()
            return
        case .authorizedWhenInUse, .authorizedAlways:
            break
        @unknown default:
            break
        }
        pendingOpenReportAfterLocation = true
        locationService.startUpdating()
        if locationService.location == nil {
            locationService.requestSingleLocation()
        }
        tryFinishPendingLiveReport()
    }

    private func tryFinishPendingLiveReport() {
        guard pendingOpenReportAfterLocation else { return }
        switch liveReportProximityState {
        case .unknown:
            return
        case .far:
            pendingOpenReportAfterLocation = false
            showTooFarFromNetworkToast()
        case .near:
            pendingOpenReportAfterLocation = false
            if liveReportBans.isRestricted {
                showLiveReportBanAlert = true
                return
            }
            if let coordinate = locationService.location?.coordinate {
                openLiveReportComposer(at: coordinate)
            }
        }
    }

    private func openLiveReportComposer(at coordinate: CLLocationCoordinate2D) {
        guard CLLocationCoordinate2DIsValid(coordinate) else {
            locationHelpAlert = .denied
            return
        }
        guard !liveReportBans.isRestricted else {
            showLiveReportBanAlert = true
            return
        }
        guard liveReportProximityState == .near else {
            if liveReportProximityState == .far {
                showTooFarFromNetworkToast()
            }
            return
        }
        reportCoordinate = coordinate
        showLiveReportSheet = true
    }

    private func showTooFarFromNetworkToast() {
        showFavoriteToast("Rapprochez-vous d'un arrêt ou du trajet de la ligne", success: false)
    }

    private var liveReportTripSnapshot: MapLiveReportTripSnapshot {
        let rows = vm.timelineStops
        let nearbyStops: [MapLiveReportNearbyStop]
        if !rows.isEmpty {
            nearbyStops = rows.map {
                MapLiveReportNearbyStop(name: $0.stop.name, latitude: $0.stop.latitude, longitude: $0.stop.longitude)
            }
        } else {
            nearbyStops = vm.directionMapStops.map {
                MapLiveReportNearbyStop(name: $0.name, latitude: $0.latitude, longitude: $0.longitude)
            }
        }
        return MapLiveReportTripSnapshot(
            departureName: rows.first?.stop.name ?? vm.directionOriginStop?.name,
            departureTime: rows.first?.cell.displayTime,
            arrivalName: rows.last?.stop.name ?? vm.directionDestinationStop?.name,
            arrivalTime: rows.last?.cell.displayTime,
            stops: nearbyStops
        )
    }

    private func handleLocationAuthorization(_ status: CLAuthorizationStatus) {
        switch status {
        case .authorizedWhenInUse, .authorizedAlways:
            locationService.startUpdating()
            sheet.mapView?.showsUserLocation = true
            if pendingUserLocationCenter {
                if let location = locationService.location {
                    pendingUserLocationCenter = false
                    sheet.centerOnUserLocation(location.coordinate)
                } else {
                    locationService.requestSingleLocation()
                }
            }
            if pendingOpenReportAfterLocation {
                if locationService.location == nil {
                    locationService.requestSingleLocation()
                }
                tryFinishPendingLiveReport()
            }
        case .denied, .restricted:
            if pendingUserLocationCenter {
                pendingUserLocationCenter = false
                locationHelpAlert = .denied
            }
            if pendingOpenReportAfterLocation {
                pendingOpenReportAfterLocation = false
                locationHelpAlert = .denied
            }
        default:
            break
        }
    }

    @MainActor
    private func pushAdminGpsFixToViewModel() {
        if let routeFix = liveGps.fixOnRoute(networkId: route.networkId, routeId: route.routeId) {
            vm.applyAdminGpsFix(routeFix)
            return
        }
        if liveGps.isBroadcasting(networkId: route.networkId, routeId: route.routeId) {
            return
        }
        let fix = liveGps.fix(
            networkId: route.networkId,
            tripId: adminGtfsTripId ?? vm.resolvedGtfsTripId ?? vm.currentTrip.map { String($0.id) },
            citywayTripId: vm.selectedTripId ?? vm.currentTrip?.id,
            gtfsTripId: vm.resolvedGtfsTripId ?? adminGtfsTripId
        )
        vm.applyAdminGpsFix(fix)
    }

    @MainActor
    private func refreshAdminTripContext() async {
        guard !LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) else { return }
        adminTripGeneration &+= 1
        let generation = adminTripGeneration
        // Ne jamais laisser les actions pointer vers la course précédente
        // pendant la résolution, ou après un échec de lecture.
        adminGtfsTripId = nil
        adminTripError = nil
        adminTripNotification = nil
        adminDelayInfo = nil
        adminIsCancelled = false
        adminCancelReason = ""
        guard let vj = vm.currentTrip?.id else {
            adminTripError = "Sélectionnez une course dans les horaires."
            return
        }
        let requestedTripKey = adminTripKey
        let isoDate = DateFormatter.shortDate.string(from: vm.currentServiceDate)
        let resolvedTripId: String?
        do {
            resolvedTripId = admin.hasPermission("admin.trips.manage")
                ? try await vm.resolvedAdminTripId()
                : await vm.resolvedFavoriteTripId()
        } catch {
            guard !Task.isCancelled, generation == adminTripGeneration, adminTripKey == requestedTripKey,
                  vm.currentTrip?.id == vj else { return }
            adminTripError = error.localizedDescription
            return
        }
        guard !Task.isCancelled, generation == adminTripGeneration, adminTripKey == requestedTripKey,
              vm.currentTrip?.id == vj else { return }
        guard let tripId = resolvedTripId else {
            adminTripError = "Impossible de retrouver la correspondance de cette course pour la gestion manuelle. Actualisez les horaires et sélectionnez à nouveau le départ."
            return
        }
        guard admin.hasPermission("admin.trips.manage") else {
            adminGtfsTripId = tripId
            pushAdminGpsFixToViewModel()
            return
        }
        do {
            async let notification = TripAdminAPI.fetchNotification(
                networkId: route.networkId,
                tripId: tripId,
                date: isoDate
            )
            async let cancelledRows: [CancelledTrip] = SupabaseService.shared.fetch(
                from: "cancelled_trips",
                query: [
                    "network_id": "eq.\(route.networkId)",
                    "trip_id": "eq.\(tripId)",
                    "cancellation_date": "eq.\(isoDate)",
                ],
                select: "trip_id,reason",
                limit: 1
            )
            async let delayedRows: [DelayedTrip] = SupabaseService.shared.fetch(
                from: "delayed_trips",
                query: [
                    "network_id": "eq.\(route.networkId)",
                    "trip_id": "eq.\(tripId)",
                    "delay_date": "eq.\(isoDate)",
                ],
                select: "trip_id,delay_minutes,reason",
                limit: 1
            )
            let (notif, cancelled, delayed) = try await (notification, cancelledRows, delayedRows)
            guard !Task.isCancelled, generation == adminTripGeneration, adminTripKey == requestedTripKey,
                  vm.currentTrip?.id == vj else { return }
            adminTripNotification = notif
            adminDelayInfo = delayed.first
            if let row = cancelled.first {
                adminIsCancelled = true
                adminCancelReason = row.reason ?? ""
            } else {
                adminIsCancelled = vm.currentTripCancelled
                adminCancelReason = vm.cancellationReason
            }
            adminGtfsTripId = tripId
            pushAdminGpsFixToViewModel()
        } catch {
            guard !Task.isCancelled, generation == adminTripGeneration, adminTripKey == requestedTripKey,
                  vm.currentTrip?.id == vj else { return }
            adminTripError = error.localizedDescription
        }
    }

    private var depotMapEndpoint: LineScheduleDepotMapEndpoint? {
        guard let name = vm.selectedDepotDestination, let location = vm.selectedDepotLocation else { return nil }
        return LineScheduleDepotMapEndpoint(name: name, city: location.city,
            latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
    }

    private var depotRouteRequest: LineScheduleDepotRouteRequest? {
        guard let destination = depotMapEndpoint, let last = vm.timelineStops.last else { return nil }
        return LineScheduleDepotRouteRequest(networkId: route.networkId, routeId: route.routeId,
            originLatitude: last.stop.latitude, originLongitude: last.stop.longitude, destination: destination)
    }

    private var depotRouteCoordinates: [CLLocationCoordinate2D] {
        guard let result = depotRouteResult, result.request == depotRouteRequest else { return [] }
        return result.coordinates
    }

    @ViewBuilder
    private func mapLayer(bottomInset: CGFloat, panelHeight: CGFloat) -> some View {
        let depotCoordinates = depotRouteCoordinates
        let polylines = vm.activePolylines + (depotCoordinates.count >= 2 ? [depotCoordinates] : [])
        let mapStops = vm.directionMapStops
        ZStack {
            Color(.secondarySystemBackground)
            if polylines.contains(where: { $0.count >= 2 }) || mapStops.count >= 2 || depotMapEndpoint != nil {
                LineScheduleMKMap(
                    polylines: polylines,
                    depot: depotMapEndpoint,
                    stops: mapStops,
                    terminusStopIds: vm.directionEndpointStopIds,
                    endpointTitles: vm.endpointBadgeTitles,
                    endpointCities: vm.endpointBadgeCities,
                    connectionsByStopId: vm.endpointConnections,
                    passedStopIds: vm.mapPassedStopIds,
                    disruptedStopIds: vm.mapDisruptedStopIds,
                    vehicles: vm.mapVehicles,
                    idfmEstimatedJourney: vm.idfmEstimatedJourney,
                    vehicleTypesMap: vm.vehicleTypesMap,
                    routeType: route.iconRouteType,
                    selectedStopId: vm.mapSelectedStopId,
                    selectedVehicleId: vm.selectedVehicleId,
                    routeColor: route.lineMapUIColor,
                    bottomInset: bottomInset,
                    panelHeight: panelHeight,
                    fitToken: vm.mapFitToken,
                    stopFocusToken: vm.mapStopFocusToken,
                    onSelectStop: { stop in
                        vm.selectMapStop(stop)
                    },
                    onSelectVehicle: { vehicle in
                        vm.selectVehicle(vehicle)
                    },
                    // Un signalement concerne la ligne entière : ne pas le
                    // masquer lorsque l’usager consulte une autre course ou
                    // l’autre direction.
                    liveReports: liveReports.visibleReports(),
                    arrivalEffectIds: liveReports.arrivalEffectIds,
                    defersArrivalEffect: showLiveReportSheet || selectedLiveReport != nil,
                    onSelectReport: { selectedLiveReport = $0 },
                    onConsumeArrival: { liveReports.consumeArrivalEffect(id: $0) },
                    mapOwner: sheet,
                    bindVehicleApplier: { vm.vehicleMapApplier = $0 }
                )
            }
        }
    }

    private func presentStopDoubleTapHintIfNeeded() {
        guard LineScheduleStopHintStore.shouldShow else { return }
        guard !showStopDoubleTapHint else { return }
        Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard LineScheduleStopHintStore.shouldShow else { return }
            showStopDoubleTapHint = true
            stopDoubleTapHintMounted = false
            try? await Task.sleep(nanoseconds: 50_000_000)
            withAnimation(.easeOut(duration: 0.28)) {
                stopDoubleTapHintMounted = true
            }
        }
    }

    private func dismissStopDoubleTapHint() {
        LineScheduleStopHintStore.markSeen()
        withAnimation(.easeOut(duration: 0.22)) {
            stopDoubleTapHintMounted = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) {
            showStopDoubleTapHint = false
        }
    }

    private func openStopSchedule(_ stop: CitywayScheduleStop) {
        let code = stop.code?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // IDFM stop boards query Cityway by its physical numeric Id, not its
        // public Code (e.g. Bérault: 32121, not "IDFM:22105") or logical station.
        let stopId = LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId)
            ? String(stop.id)
            : (code.isEmpty ? String(stop.id) : code)
        stopScheduleLaunch = LineScheduleStopLaunch(
            stopId: stopId,
            stopName: stop.name,
            city: stop.locality,
            stopLat: stop.latitude,
            stopLon: stop.longitude
        )
    }
}

private struct LineScheduleStopLaunch: Identifiable, Hashable {
    var id: String { stopId }
    let stopId: String
    let stopName: String
    let city: String?
    let stopLat: Double
    let stopLon: Double
}

private struct LineScheduleDisablePopSwipe: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController {
        Controller()
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}

    private final class Controller: UIViewController {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            navigationController?.interactivePopGestureRecognizer?.isEnabled = false
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            navigationController?.interactivePopGestureRecognizer?.isEnabled = true
        }
    }
}

private enum LineScheduleStopHintStore {
    private static let key = "hasSeenLineScheduleStopDoubleTapHint.v2"

    static var shouldShow: Bool {
        !UserDefaults.standard.bool(forKey: key)
    }

    static func markSeen() {
        UserDefaults.standard.set(true, forKey: key)
    }
}

/// Astuce iOS : double toucher un arrêt pour les prochains départs.
private struct LineScheduleStopHintOverlay: View {
    let accent: Color
    let accentLabel: Color
    let isMounted: Bool
    let onDismiss: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(isMounted ? 0.4 : 0)
                .ignoresSafeArea()
                .onTapGesture(perform: onDismiss)

            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(accent)
                            .frame(width: 44, height: 44)
                        Image(systemName: "hand.tap.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(accentLabel)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Astuce")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text("Prochains départs")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(8)
                            .background(Color(.tertiarySystemFill), in: Circle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 16)

                Text("Touchez deux fois un arrêt de la liste pour consulter tous les prochains départs.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)

                Button(action: onDismiss) {
                    Text("Compris !")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color(.systemBackground))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.primary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
            .frame(maxWidth: 360)
            .background(Color(.systemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color(.separator).opacity(0.45), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.18), radius: 24, y: 10)
            .padding(24)
            .scaleEffect(isMounted ? 1 : 0.96)
            .opacity(isMounted ? 1 : 0)
        }
        .animation(.easeOut(duration: 0.22), value: isMounted)
    }
}

// MARK: - View model

/// Progression de l’icône bus sur le rail — hors du `ObservableObject` parent
/// pour ne pas reconstruire la carte / le header à chaque tick GPS.
@MainActor
final class LineScheduleBusRail: ObservableObject {
    @Published var progress: Double?
    @Published var idfmSample: IDFMTimelineVehicleProgress.Sample?
}

/// Line predictions may exist without identifying the selected scheduled course.
private enum IDFMLineRealtimeStatus: Equatable {
    case theoretical, loading, unavailable, unmatched, live, finished

    static func resolve(
        isToday: Bool, hasFreshCalls: Bool, isInitialLoading: Bool,
        isFinished: Bool = false, hasUnmatchedForecasts: Bool = false
    ) -> Self {
        guard isToday else { return .theoretical }
        if isFinished { return .finished }
        if hasFreshCalls { return .live }
        if hasUnmatchedForecasts { return .unmatched }
        return isInitialLoading ? .loading : .unavailable
    }
}

/// Une prévision garde son identité PRIM et sa durée de validité. Aucun délai
/// n'est recopié dans le bundle théorique partagé avec le cache Cityway.
private enum IDFMLineRealtimeOverlay {
    /// Availability at an official stop is not evidence of course identity.
    /// Use it only to explain the fallback, never to populate timetable rows.
    static func hasUnmatchedForecasts(
        snapshot: IDFMPrimSnapshot?, routeId: String, stops: [CitywayScheduleStop], at now: Date
    ) -> Bool {
        guard let snapshot, let lineRef = IDFMPrimIdentity.lineRef(routeId: routeId) else { return false }
        let stopRefs = Set(stops.compactMap { IDFMPrimIdentity.stopRef(citywayStopCode: $0.code) })
        return snapshot.freshCalls(at: now).contains { call in
            call.lineRef == lineRef && call.isCancelled != true
                && !call.matchingStopRefs.isDisjoint(with: stopRefs)
                && expectedDate(call).map { $0 >= now } == true
        }
    }

    static func retainedAfterFailure(_ snapshot: IDFMPrimSnapshot?, at now: Date) -> IDFMPrimSnapshot? {
        guard let snapshot, snapshot.isFresh(at: now) else { return nil }
        return snapshot
    }

    static func calls(
        snapshot: IDFMPrimSnapshot?, matches: [IDFMPrimMatchedJourney],
        tripId: Int?, direction: Int, at now: Date
    ) -> [Int: IDFMPrimCall] {
        guard let snapshot, let tripId else { return [:] }
        let candidates = matches.filter { $0.tripId == tripId && $0.direction == direction }
        guard candidates.count == 1, let match = candidates.first else { return [:] }
        let freshCalls = Set(snapshot.freshCalls(at: now))
        return match.callsByStopOrder.filter { freshCalls.contains($0.value) }
    }

    static func expectedDate(_ call: IDFMPrimCall) -> Date? {
        call.expectedDeparture ?? call.expectedArrival
    }

    static func delay(_ call: IDFMPrimCall) -> Int? {
        let pair: (Date, Date)?
        if let expected = call.expectedDeparture, let aimed = call.aimedDeparture {
            pair = (expected, aimed)
        } else if let expected = call.expectedArrival, let aimed = call.aimedArrival {
            pair = (expected, aimed)
        } else {
            pair = nil
        }
        return pair.map { Int(($0.0.timeIntervalSince($0.1) / 60).rounded()) }
    }

    static func displayedDelay(
        raw: Int?, connected: Bool, primCall: IDFMPrimCall?, scheduledDate: Date? = nil
    ) -> Int? {
        if let primCall {
            // The badge describes the two displayed timetable minutes, not
            // a separately rounded PRIM aimed/expected interval. The course
            // and stop have already been identified before reaching this row.
            guard let scheduledDate, let expected = expectedDate(primCall) else { return nil }
            return IDFMPrimDisplay.delayMinutes(scheduled: scheduledDate, expected: expected)
        }
        if connected { return raw }
        return raw.flatMap { $0 == 0 ? nil : $0 }
    }
}

enum LineScheduleTripHydrationState: Equatable {
    case idle
    case loading
    case unavailable(String)

    static let unavailableMessage = "Les horaires de cette course sont momentanément indisponibles."

    var isLoading: Bool { self == .loading }
    var message: String? {
        if case let .unavailable(message) = self { return message }
        return nil
    }
}

@MainActor
final class LineScheduleMapViewModel: ObservableObject {
    let route: BusRoute
    let preloadedDirections: [RouteDirection]
    let networkType: String?

    @Published var gtfsDirectionId: Int
    @Published var selectedDate = Date() {
        didSet {
            guard CitywayLineScheduleService.dayKey(oldValue) != CitywayLineScheduleService.dayKey(selectedDate) else { return }
            manualStatusGeneration &+= 1
            cancelledTrips = [:]
            delayedTrips = [:]
            manualStopSuppressionLookup = [:]
            manualSuppressionTripIds = []
            resetResolvedGtfsTripId(for: nil)
            if LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) {
                idfmNativeCourses = [:]
                clearIDFMRealtime()
                if isToday { startIDFMRealtime() }
            }
        }
    }
    @Published var hasExplicitTime = false
    @Published var citywayDirection = 1
    @Published var bundle: CitywayLineScheduleBundle? {
        didSet {
            scheduleVersion &+= 1
            if LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) { updateIDFMRealtimeMatches() }
        }
    }
    @Published var isLoading = false
    @Published private(set) var tripHydrationState: LineScheduleTripHydrationState = .idle
    @Published var isFindingNextDay = false
    @Published var error: String?
    @Published var selectedStopId: Int?
    @Published var selectedTripId: Int? {
        didSet {
            guard oldValue != selectedTripId else { return }
            let oldDay = oldValue.flatMap { gtfsServiceDateByInt[$0] } ?? selectedDate
            let newDay = selectedTripId.flatMap { gtfsServiceDateByInt[$0] } ?? selectedDate
            if GTFSAppSource.serviceDateString(on: oldDay) != GTFSAppSource.serviceDateString(on: newDay) {
                manualStatusGeneration &+= 1
                cancelledTrips = [:]
                delayedTrips = [:]
                manualStopSuppressionLookup = [:]
                manualSuppressionTripIds = []
            }
            publishedIDFMForecast = nil
            publishedIDFMForecastContext = nil
        }
    }
    @Published var selectedVehicleId: String?
    @Published var existingFavoriteTrip: FavoriteTrip?
    @Published var isFavoriteTripLoading = false
    @Published var mapFitToken = 0
    @Published var mapStopFocusToken = 0
    @Published var useLegacyFallback = false
    /// Positions live : pas `@Published` — les GPS des autres bus ne doivent
    /// pas invalider la timeline pendant le scroll.
    private(set) var vehicles: [ActiveVehiclePosition] = [] {
        didSet { vehiclesVersion &+= 1 }
    }
    @Published private(set) var vehicleTypesMap: [String: String] = [:]
    @Published var currentTripVehicleDetails: VehicleDetails?
    @Published var endpointConnections: [Int: [StopConnectionLine]] = [:]
    @Published private var loadedLineDisruptions: [OiseMobDisruption] = []
    var lineDisruptions: [OiseMobDisruption] {
        loadedLineDisruptions.filter { OiseMobDisruptionFormatting.isRelevant($0) }
    }
    @Published private(set) var lineDisruptionNetworkId: Int?
    @Published private(set) var disruptionSkippedStops: OiseMobDisruptionSkippedStops = .empty
    private var lineDisruptionsForStopMatching: [OiseMobDisruption] = []
    @Published private(set) var realtimeStopDelaysByStopId: [String: Int] = [:]
    @Published private(set) var realtimeStopDelaysBySequence: [Int: Int] = [:]
    @Published private(set) var realtimeTripDelay: Int?
    /// GTFS-RT / SIRI : arrêts SKIPPED ou CANCELED de la course affichée.
    @Published private(set) var realtimeSkippedStopIds: Set<String> = []
    @Published private(set) var realtimeSkippedStopSequences: Set<Int> = []
    @Published private(set) var realtimeTripCanceled = false
    @Published private var publishedIDFMForecast: TripRealtimeSnapshot?
    private var publishedForecastExpiryTask: Task<Void, Never>?
    private var publishedIDFMForecastContext: (tripId: String, day: String)?
    @Published private(set) var cancelledTrips: [String: String] = [:] {
        didSet { invalidateManualStatus() }
    }
    @Published private(set) var delayedTrips: [String: DelayedTrip] = [:] {
        didSet { invalidateManualStatus() }
    }
    @Published private(set) var manualStopSuppressionLookup: [String: ManualStopSuppressionInfo] = [:] {
        didSet { invalidateManualStatus() }
    }
    private var manualStatusVersion = 0
    private var manualStatusGeneration = 0
    private var tripIdentityGeneration = 0
    private var adminTripResolutionGeneration = 0
    private var adminTripResolution: (sourceId: Int, tripId: String, date: Date, direction: Int, gtfsSource: Bool)?
    /// `trip_id` bruts de `manual_stop_suppressions` (pour `tripIdsMatch` Cityway ↔ GTFS).
    private var manualSuppressionTripIds: [String] = []
    @Published private(set) var resolvedGtfsTripId: String?
    /// Course Cityway à laquelle appartient `resolvedGtfsTripId`. Une fiche
    /// reste montée quand on change de sens : sans cette identité, la
    /// résolution asynchrone de l'ancienne course pouvait marquer la nouvelle
    /// comme supprimée.
    private var resolvedGtfsTripSourceId: Int?

    private struct GtfsTripLookupRequest {
        let serviceDate: Date
        let stopId: String
        let clock: String
        let directionId: Int
        let headsign: String?
    }

    private var vehicleDetailsCache: [String: VehicleDetails] = [:]
    private var vehicleDetailsMisses: Set<String> = []
    private var depotCatalogTask: Task<Void, Never>?
    private var depotCatalogSubscription: AnyCancellable?
    private var vehicleTask: Task<Void, Never>?
    private var idfmPrimTask: Task<Void, Never>?
    private var idfmPrimGeneration = 0
    private var idfmPrimSnapshot: IDFMPrimSnapshot?
    private var idfmPrimMatches: [IDFMPrimMatchedJourney] = []
    private var idfmNativeCourses: [Int: IDFMGTFSNativeSchedule.NativeCourse] = [:]
    private var idfmNativeVersion = 0
    private var cachedIDFMTripLists: [Int: (version: Int, trips: [CitywayScheduleTrip])] = [:]
    private var cachedIDFMEstimatedJourney: IDFMEstimatedVehicleJourney?
    private var cachedIDFMEstimatedJourneyKey: Int?
    @Published private(set) var isIDFMRealtimeInitialLoading = false
    @Published private var idfmPrimVersion = 0
    private var timelinePublishTask: Task<Void, Never>?
    private var persistVehiclesTask: Task<Void, Never>?
    private var disruptionRefreshTask: Task<Void, Never>?
    private var manualStatusTask: Task<Void, Never>?
    private var citywayDelayRefreshTask: Task<Void, Never>?
    private var citywayDelayGeneration = 0
    private var publishedVehicleIds: Set<String> = []
    private var lastTimelineVehicleKey: String?
    private var lastVehicleTypeRequestIds: Set<String> = []
    private var lastDetailsVehicleId: String?
    private var pendingDroppedVehicleKeys: [String] = []
    private var cachedTimelineRowModels: [LineScheduleTimelineRowModel] = []
    /// Remise à zéro = « les données ont bougé » : on purge aussi les mémos
    /// d'ancrage, qui dépendent des mêmes entrées.
    private var cachedTimelineRowSignature: Int? {
        didSet {
            if cachedTimelineRowSignature == nil { invalidateDerivedCaches() }
        }
    }
    weak var vehicleMapApplier: LineScheduleVehicleMapApplying?
    private var realtimeGeneration = 0
    private var liveVehicles: [String: ActiveVehiclePosition] = [:]
    private var adminGpsFix: AdminTripLiveGpsFix?
    private var hijackedFeedVehicleId: String?
    private var destinationByVehicleId: [String: String] = [:]
    private var journeyByVehicleId: [String: Int] = [:]
    private var directionByVehicleId: [String: Int] = [:]
    private var stopTimesByVehicleId: [String: [CitywaySDHStopTime]] = [:] {
        didSet { stopTimesVersion &+= 1 }
    }
    /// StopTimeList indexée par `VJourneyId` (course Oise Mob), pas le `VehicleRef`.
    private var stopTimesByJourneyId: [Int: [CitywaySDHStopTime]] = [:] {
        didSet { stopTimesVersion &+= 1 }
    }
    private var stopTimesVersion = 0
    private var smoothedDistanceByStopId: [Int: CLLocationDistance] = [:]
    private var smoothedDistanceTripId: Int?
    private var smoothedDistanceVehicleId: String?
    private var lastDistanceCoordinate: CLLocationCoordinate2D?
    private var timelineBusFloor: Double?
    private var timelineBusFloorTripId: Int?
    private var depotLegFloor: (key: String, progress: Double)?
    private var cachedTimelineAnchor: CitywaySDHTimelineAnchor.Resolved?
    private var cachedTimelineAnchorKey: Int?
    private var cachedGtfsVehicleStopIndex: Int?
    private var cachedGtfsVehicleStopKey: Int?
    private var loadedDayKey: String?
    @Published var timelineFocusToken = 0
    @Published var timelineScrollStopId: Int? {
        didSet { timelineScrollStopOrder = nil }
    }
    @Published var timelineScrollStopOrder: Int?
    @Published var preferTimelineStart = false
    let busRail = LineScheduleBusRail()
    var busRailProgress: Double? {
        get { busRail.progress }
        set { busRail.progress = newValue }
    }
    private var preserveTimelineScroll = false
    private var publishVehiclesTask: Task<Void, Never>?
    private var pendingPublishForce = false
    private var nextDayPrefetch: Task<Date?, Never>?
    private var usesGtfsSource = false {
        didSet {
            guard oldValue != usesGtfsSource else { return }
            sourceVersion &+= 1
            invalidateTripHydration()
        }
    }
    /// Véhicules live Cityway SDH — indépendant des horaires GTFS.
    private var usesCitywayVehicles = false {
        didSet {
            guard oldValue != usesCitywayVehicles else { return }
            sourceVersion &+= 1
            invalidateTripHydration()
        }
    }
    /// Bascule GTFS ↔ Cityway : invalide les mémos qui en dépendent.
    private var sourceVersion = 0
    /// GeoJSON / shape GTFS de la course (Amétis : `keol-shapes.json`).
    @Published private(set) var tripShapeMatcher: TripShapeMatcher? {
        didSet { tripShapeVersion &+= 1 }
    }
    private var tripShapeVersion = 0
    private var idfmShapeIsApproximate = false
    private var idfmRailLayoutKey: String?
    private var idfmRailUpdatedAt: Date?
    private var tripShapeMatcherKey: String?
    private var tripShapeTask: Task<Void, Never>?
    private var tripShapePointsCache: [String: [[CLLocationCoordinate2D]]] = [:]
    private var cachedShapeFix: TripShapeFix?
    private var cachedShapeFixKey: Int?

    /// Retard / avance timeline : StopTimeList Cityway (Expected − Aimed).
    /// Uniquement tant que l’écran est vraiment sur le hub Server R.
    /// STAR / Amétis / Ilévia (et tout repli GTFS) : GTFS-RT / SIRI.
    private var prefersCitywayDelays: Bool {
        usesCitywayVehicles && !usesGtfsSource
    }
    private var hashedTripIdByJourneyId: [Int: Int] = [:]
    private var gtfsTripIdByInt: [Int: String] = [:]
    private var intByGtfsTripId: [String: Int] = [:]
    private var gtfsServiceDateByInt: [Int: Date] = [:]
    private var intByGtfsServiceIdentity: [String: Int] = [:]
    private var gtfsTripTimesCache: [String: CitywayLineSchedule] = [:]
    private var scheduleLoadGeneration = 0
    private var gtfsHydrationGeneration = 0
    private var cachedHasVehicleApi: Bool?
    private var cityByStopId: [Int: String] = [:]
    private var gtfsConnectionsByCode: [String: [StopConnectionLine]] = [:]
    /// Cityway StopPointId → `stop_id` GTFS, pour enregistrer un favori lisible par Mes trajets.
    private var gtfsStopIdByCitywayId: [Int: String] = [:]

    var shouldPreserveTimelineScroll: Bool { preserveTimelineScroll }
    private var ignoreLiveScrollUntil = Date.distantPast
    private var allowAutoLiveTrip = true
    private var pendingVehicleSelection: ActiveVehiclePosition?

    init(
        route: BusRoute,
        gtfsDirectionId: Int,
        gtfsDirectionName: String,
        preloadedDirections: [RouteDirection],
        networkType: String? = nil
    ) {
        self.route = route
        self.gtfsDirectionId = gtfsDirectionId
        self.preloadedDirections = preloadedDirections
        self.networkType = networkType
        self.citywayDirection = gtfsDirectionId == 0 ? 1 : 2
        _ = gtfsDirectionName
        depotCatalogSubscription = CitywayDepotCatalog.shared.$revision.dropFirst().sink { [weak self] _ in
            guard let self else { return }
            self.cachedTimelineRowSignature = nil
            self.updateDepotLegProgress()
            self.objectWillChange.send()
        }
    }

    deinit {
        publishedForecastExpiryTask?.cancel()
        idfmPrimTask?.cancel()
        depotCatalogTask?.cancel()
        vehicleTask?.cancel()
        timelinePublishTask?.cancel()
        persistVehiclesTask?.cancel()
        publishVehiclesTask?.cancel()
        disruptionRefreshTask?.cancel()
        manualStatusTask?.cancel()
        citywayDelayRefreshTask?.cancel()
        nextDayPrefetch?.cancel()
        tripShapeTask?.cancel()
    }

    var calendar: Calendar {
        IDFMTransportSource.matches(route.networkId) ? CitywayLineScheduleService.serviceCalendar : Calendar.current
    }

    var isToday: Bool { calendar.isDateInToday(selectedDate) }

    // MARK: Mémo horaires
    //
    // `timelineStops` & dérivés étaient recalculés des dizaines de fois par
    // passe SwiftUI (carte + panneau + timeline lisent les mêmes propriétés),
    // avec des boucles imbriquées sur les arrêts. Tout ce qui ne dépend que de
    // (bundle, direction, course sélectionnée) est mémoïsé sous une même clé.

    /// Incrémenté par le `didSet` de `bundle` : identité du jeu d’horaires.
    private var scheduleVersion = 0
    /// Incrémenté par le `didSet` de `vehicles`.
    private var vehiclesVersion = 0

    private var scheduleKey: Int {
        var hasher = Hasher()
        hasher.combine(scheduleVersion)
        hasher.combine(citywayDirection)
        hasher.combine(idfmNativeVersion)
        if LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) { hasher.combine(selectedTripId) }
        return hasher.finalize()
    }

    /// Clé numérique : la version texte allouait une chaîne à chaque lecture,
    /// et presque tous les mémos la relisent (parfois par ligne de timeline).
    private var tripKey: Int {
        var hasher = Hasher()
        hasher.combine(scheduleKey)
        hasher.combine(selectedTripId ?? -1)
        hasher.combine(sourceVersion)
        return hasher.finalize()
    }

    /// Bucket seconde : les résultats qui dépendent de `Date()` restent
    /// cohérents dans une même passe de rendu sans jamais dater de plus d’1 s.
    private var nowBucket: Int { Int(Date().timeIntervalSinceReferenceDate) }

    private var cachedActiveSchedule: CitywayLineSchedule?
    private var cachedActiveScheduleKey: Int?
    private var cachedCurrentTripIndex = 0
    private var cachedCurrentTripKey: Int?
    private var cachedTimelineStops: [LineScheduleTimelineStop] = []
    private var cachedTimelineStopsKey: Int?
    private var cachedDirectionMapStops: [CitywayScheduleStop] = []
    private var cachedDirectionMapStopsKey: Int?
    private var cachedRealtimeStopTimes: [StopTimeEntry] = []
    private var cachedRealtimeStopTimesKey: Int?
    private var cachedActivePolylines: [[CLLocationCoordinate2D]] = []
    private var cachedActivePolylinesKey: Int?
    private var cachedActivePolylinesAreApproximate = true
    private var cachedMapVehicles: [ActiveVehiclePosition] = []
    private var cachedMapVehiclesKey: Int?
    private var cachedCurrentTripVehicle: ActiveVehiclePosition?
    private var cachedCurrentTripVehicleKey: Int?
    private var cachedAnchorIndex = 0
    private var cachedAnchorIndexKey: Int?
    private var cachedAtStopIndex: Int?
    private var cachedAtStopIndexKey: Int?
    private var cachedCitywayAnnouncedLimit: Int?
    private var cachedCitywayAnnouncedLimitKey: Int?
    private var cachedConnectionLines: [Int: [StopConnectionLine]] = [:]
    private var cachedConnectionLinesKey: Int?
    private var cachedTripWideDelay: Int?
    private var cachedTripWideDelayKey: Int?
    private var cachedCancellation: String?
    private var cachedCancellationKey: Int?
    private var cachedManualDelay: DelayedTrip?
    private var cachedManualDelayKey: Int?
    private var cachedSuppressionTripIds: [String] = []
    private var cachedSuppressionTripIdsKey: Int?
    private var cachedTripIdAliases: [String] = []
    private var cachedTripIdAliasesKey: Int?
    private var cachedHomonymCounts: [Int: Int] = [:]
    private var cachedHomonymCountsKey: Int?
    /// Course → arrêt carte regroupé. Le lien ne dépend que de la géométrie de
    /// la course : sans ce mémo, chaque lecture de la carte refaisait
    /// `timelineStops × directionMapStops` appels à `isSamePhysicalStop`.
    private var cachedMapStopIndexByRow: [Int] = []
    private var cachedMapStopIndexByRowKey: Int?
    private var cachedIsLoopTrip = false
    private var cachedIsLoopTripKey: Int?
    private var cachedEndpointStopIds: Set<Int> = []
    private var cachedEndpointStopIdsKey: Int?
    private var cachedEndpointBadgeTitles: [Int: String] = [:]
    private var cachedEndpointBadgeTitlesKey: Int?
    private var cachedEndpointBadgeCities: [Int: String] = [:]
    private var cachedEndpointBadgeCitiesKey: Int?
    private var cachedMapPassedStopIds: Set<Int> = []
    private var cachedMapPassedStopIdsKey: Int?
    private var cachedMapDisruptedStopIds: Set<Int> = []
    private var cachedMapDisruptedStopIdsKey: Int?
    private var cachedMapSelectedStopId: Int?
    private var cachedMapSelectedStopIdKey: Int?

    /// Invalide les mémos qui dépendent d’un état non versionné (retards,
    /// suppressions, plancher timeline…). Appelé aux mêmes endroits que la
    /// remise à zéro de `cachedTimelineRowSignature`.
    private func invalidateDerivedCaches() {
        cachedAnchorIndexKey = nil
        cachedAtStopIndexKey = nil
        cachedCitywayAnnouncedLimitKey = nil
        cachedTripWideDelayKey = nil
        cachedCurrentTripVehicleKey = nil
        cachedMapVehiclesKey = nil
        cachedMapPassedStopIdsKey = nil
        cachedMapDisruptedStopIdsKey = nil
    }

    private func invalidateManualStatus() {
        manualStatusVersion &+= 1
        cachedCancellationKey = nil
        cachedManualDelayKey = nil
        cachedSuppressionTripIdsKey = nil
        cachedTimelineRowSignature = nil
    }

    var activeSchedule: CitywayLineSchedule? {
        let key = scheduleKey
        if cachedActiveScheduleKey == key { return cachedActiveSchedule }
        let native = LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId)
            ? selectedTripId.flatMap { idfmNativeCourses[$0] } : nil
        let resolved = (native?.schedule.direction == citywayDirection ? native?.schedule : nil)
            ?? bundle?.schedules[citywayDirection]
            ?? bundle?.schedules.values.sorted(by: { $0.direction < $1.direction }).first
        cachedActiveScheduleKey = key
        cachedActiveSchedule = resolved
        return resolved
    }

    private func availableTrips(in direction: Int) -> [CitywayScheduleTrip] {
        let scheduled = bundle?.schedules[direction]?.trips ?? []
        guard LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId), isToday else { return scheduled }
        let version = scheduleVersion &* 1_000_003 &+ idfmNativeVersion
        if let cached = cachedIDFMTripLists[direction], cached.version == version { return cached.trips }
        let native = idfmNativeCourses.values.filter { $0.schedule.direction == direction }
            .compactMap { $0.schedule.trips.first }
        let combined = (scheduled + native).sorted {
            $0.firstDate == $1.firstDate ? $0.id < $1.id : $0.firstDate < $1.firstDate
        }
        cachedIDFMTripLists[direction] = (version, combined)
        return combined
    }

    var trips: [CitywayScheduleTrip] { availableTrips(in: citywayDirection) }

    var currentTripIndex: Int {
        let key = tripKey
        if cachedCurrentTripKey == key { return cachedCurrentTripIndex }
        let index: Int = {
            guard let selectedTripId else { return 0 }
            return trips.firstIndex(where: { $0.id == selectedTripId }) ?? 0
        }()
        cachedCurrentTripKey = key
        cachedCurrentTripIndex = index
        return index
    }

    var currentTrip: CitywayScheduleTrip? {
        trips[safe: currentTripIndex] ?? trips.first
    }

    /// The selected calendar day is a civil day; a 25:37 trip belongs to the previous service day.
    var currentServiceDate: Date {
        currentTrip.flatMap { gtfsServiceDateByInt[$0.id] } ?? selectedDate
    }

    private func gtfsHydrationCacheKey(tripId: Int, rawTripId: String, direction: Int) -> String {
        let serviceDate = gtfsServiceDateByInt[tripId] ?? selectedDate
        return "\(GTFSAppSource.serviceDateString(on: serviceDate))|\(direction)|\(rawTripId)"
    }

    /// Les statuts manuels sont relus pour chaque ligne de la timeline et
    /// `lookupManualValue` fait du matching d'`trip_id` (coûteux) : un mémo par
    /// (course, jeu d'annulations / retards) suffit.
    private var manualStatusKey: Int {
        var hasher = Hasher()
        hasher.combine(tripKey)
        hasher.combine(resolvedGtfsTripId ?? "")
        hasher.combine(manualStatusVersion)
        return hasher.finalize()
    }

    var currentTripCancelled: Bool {
        cancellationReasonIfCancelled != nil
    }

    var cancellationReason: String {
        cancellationReasonIfCancelled ?? ""
    }

    private var cancellationReasonIfCancelled: String? {
        let key = manualStatusKey
        if cachedCancellationKey != key {
            cachedCancellationKey = key
            cachedCancellation = cancelledTrips.isEmpty ? nil : lookupManualValue(cancelledTrips)
        }
        if let cachedCancellation { return cachedCancellation }
        if hasFreshPublishedIDFMForecast, publishedIDFMForecast?.tripCanceled == true {
            return "Suppression signalée par le réseau"
        }
        return nil
    }

    var isCurrentTripManuallyDelayed: Bool {
        guard !currentTripCancelled else { return false }
        return currentTripManualDelayInfo != nil
    }

    var currentTripManualDelayInfo: DelayedTrip? {
        let key = manualStatusKey
        if cachedManualDelayKey != key {
            cachedManualDelayKey = key
            cachedManualDelay = delayedTrips.isEmpty ? nil : lookupManualValue(delayedTrips)
        }
        return cachedManualDelay
    }

    var currentTripManualDelayMinutes: Int {
        currentTripManualDelayInfo?.delayMinutes ?? 0
    }

    /// Même condition que `!favoriteStopTimes.isEmpty`, sans construire la liste
    /// (le panneau le lit à chaque rendu).
    var canBuildFavoriteStopTimes: Bool { !timelineStops.isEmpty }

    var favoriteStopTimes: [StopTimeEntry] {
        timelineStops.enumerated().map { index, row in
            let stopId = favoriteStopId(for: row.stop)
            let time = Self.favoriteScheduleTime(
                for: row.cell.date,
                selectedDate: currentServiceDate,
                tripFirstDate: currentTrip?.firstDate
            )
            let arrivalTime = Self.favoriteScheduleTime(
                for: row.cell.arrivalDate ?? row.cell.date,
                selectedDate: currentServiceDate,
                tripFirstDate: currentTrip?.firstDate
            )
            return StopTimeEntry(
                stopId: stopId,
                arrivalTime: arrivalTime,
                departureTime: time,
                stopSequence: row.stop.gtfsSequence ?? (row.stop.order > 0 ? row.stop.order : index + 1),
                stops: StopInfo(
                    stopId: stopId,
                    stopName: row.stop.name,
                    city: row.stop.locality,
                    stopDesc: nil,
                    stopLat: row.stop.latitude,
                    stopLon: row.stop.longitude
                )
            )
        }
    }

    /// Enregistre l'heure de service (25:15), et non l'heure d'affichage (01:15).
    /// Le calcul par jours civils reste exact lors des journées de 23 ou 25 heures.
    /// Une course de la veille fusionnée dans le calendrier conserve sa veille
    /// comme référence ; une course du lendemain conserve le jour sélectionné.
    static func favoriteScheduleTime(for date: Date, selectedDate: Date, tripFirstDate: Date?) -> String {
        var serviceCalendar = Calendar(identifier: .gregorian)
        serviceCalendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        let serviceDay = serviceCalendar.startOfDay(for: min(selectedDate, tripFirstDate ?? selectedDate))
        let stopDay = serviceCalendar.startOfDay(for: date)
        let days = serviceCalendar.dateComponents([.day], from: serviceDay, to: stopDay).day ?? 0
        let clock = serviceCalendar.dateComponents([.hour, .minute, .second], from: date)
        return String(format: "%02d:%02d:%02d", max(0, days) * 24 + (clock.hour ?? 0),
                      clock.minute ?? 0, clock.second ?? 0)
    }

    enum FavoriteFocusResult: Equatable {
        case focused
        case notFound
        case interrupted
    }

    /// Une identité GTFS et un VJourney Cityway ne sont pas interchangeables.
    /// La grille datée, jamais le bus le plus proche ou son retard, fait foi.
    func focusFavoriteTrip(_ favorite: FavoriteTrip) async -> FavoriteFocusResult {
        guard !Task.isCancelled else { return .interrupted }
        guard favorite.networkId == route.networkId,
              favorite.routeId == nil || favorite.routeId == route.routeId else { return .notFound }
        guard !isLoading else { return .interrupted }
        let date = selectedDate
        let dayKey = CitywayLineScheduleService.dayKey(date)
        // Une grille déjà visible reste en place pendant le chargement d'un
        // autre jour, même lorsque isLoading est faux. Elle ne prouve rien
        // sur le favori tant que applyLoadedBundle n'a pas validé ce jour.
        guard loadedDayKey == dayKey else { return .interrupted }
        guard bundle != nil, error == nil else { return .notFound }
        let gtfsSource = usesGtfsSource
        let source = sourceVersion
        func isCurrent() -> Bool {
            !Task.isCancelled && selectedDate == date && loadedDayKey == dayKey
                && usesGtfsSource == gtfsSource && sourceVersion == source && !isLoading
        }
        let stored = favorite.tripId.trimmingCharacters(in: .whitespacesAndNewlines)
        if LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId),
           let identity = IDFMGTFSNativeSchedule.parseFavoriteID(stored) {
            guard identity.serviceDay == IDFMPrimSnapshot.OfficialJourneyIdentity.serviceDay(for: date),
                  let boarding = IDFMGTFSNativeSchedule.parseFavoriteStopID(favorite.departureStopId),
                  let arrival = IDFMGTFSNativeSchedule.parseFavoriteStopID(favorite.arrivalStopId),
                  boarding.order < arrival.order,
                  bundle != nil else { return .notFound }
            if !idfmNativeCourses.values.contains(where: { $0.journeyRef == identity.journeyRef && $0.serviceDay == identity.serviceDay }),
               let snapshot = try? await IDFMGTFSService.shared.lineSnapshot(routeId: route.routeId) {
                guard isCurrent() else { return .interrupted }
                acceptIDFMRealtimeSnapshot(snapshot)
            }
            guard isCurrent() else { return .interrupted }
            guard let native = idfmNativeCourses.values.first(where: {
                $0.journeyRef == identity.journeyRef && $0.serviceDay == identity.serviceDay
            }) else { return .notFound }
            func savedStopID(_ stop: CitywayScheduleStop) -> String? {
                guard let ref = IDFMPrimIdentity.stopRef(citywayStopCode: stop.code),
                      let order = native.layoutCallsByStopOrder[stop.order]?.order else { return nil }
                return IDFMGTFSNativeSchedule.favoriteStopID(stopRef: ref, order: order)
            }
            let hasBoarding = native.schedule.stops.contains { savedStopID($0) == favorite.departureStopId }
            let firstPublishedOrder = native.layoutCallsByStopOrder.values.compactMap(\.order).min()
            guard hasBoarding || firstPublishedOrder.map({ $0 > boarding.order }) == true,
                  native.schedule.stops.contains(where: { savedStopID($0) == favorite.arrivalStopId }) else { return .notFound }
            allowAutoLiveTrip = false
            applyDirection(native.schedule.direction, tripId: native.tripID, clearStop: true)
            guard let index = trips.firstIndex(where: { $0.id == native.tripID }) else { return .notFound }
            selectTrip(at: index, lockLiveTrip: true, preserveScroll: false)
            if let stop = native.schedule.stops.first(where: {
                favoriteStopId(for: $0) == favorite.departureStopId
            }) ?? native.schedule.stops.first {
                timelineScrollStopId = stop.id
                timelineScrollStopOrder = stop.order
                timelineFocusToken += 1
            }
            return .focused
        }
        var identifier: Int?
        if gtfsSource {
            // Un trip_id GTFS numérique exact est prioritaire sur un VJourney
            // homonyme. Les anciens favoris Cityway sont résolus pour ce jour.
            identifier = intByGtfsTripId[stored]
            if identifier == nil, GTFSAppSource.isEnabled(networkId: route.networkId) {
                let occurrences = bundle?.schedules.values.flatMap(\.trips)
                    .filter { gtfsTripIdByInt[$0.id] == stored } ?? []
                let running = occurrences.filter { trip in
                    guard let schedule = bundle?.schedules.values.first(where: { $0.trips.contains(where: { $0.id == trip.id }) }) else { return false }
                    let last = schedule.stops.compactMap { schedule.cell(stop: $0, tripId: trip.id)?.date }.max()
                    return trip.firstDate <= date && last.map { $0 >= date } == true
                }
                if running.count == 1 { identifier = running[0].id }
                else if running.isEmpty {
                    identifier = occurrences.filter { $0.firstDate >= date }.min { $0.firstDate < $1.firstDate }?.id
                }
            }
            if identifier == nil, let rawJourney = Int(stored),
               let mapped = await CitywayScheduleMapStore.tripId(
                    networkId: route.networkId, vJourneyId: rawJourney, date: date
               ) {
                guard isCurrent() else { return .interrupted }
                identifier = intByGtfsTripId[mapped]
            }
        } else {
            identifier = await CitywayScheduleMapStore.vJourneyId(
                networkId: route.networkId, tripId: stored, date: date
            )
            guard isCurrent() else { return .interrupted }
            let mappedIsPresent = identifier.map { id in
                bundle?.schedules.values.contains { schedule in
                    schedule.trips.contains { trip in
                        guard trip.id == id else { return false }
                        // IDFM stocke un VJourney brut, susceptible d'être réutilisé.
                        // Sa présence seule ne valide pas le segment enregistré.
                        return !LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId)
                            || favoriteMatchesCitywayTrip(favorite, trip: trip, schedule: schedule, date: date)
                    }
                } == true
            } ?? false
            if !mappedIsPresent {
                await prepareFavoriteIdentifiers()
                guard isCurrent(), let currentBundle = bundle else { return .interrupted }
                // Un ancien champ cityway_vjourney_id pouvait contenir un hash
                // GTFS. Sans mapping, seuls deux passages théoriques exacts et
                // uniques prouvent le trajet enregistré, quel que soit ce champ.
                let matches = currentBundle.schedules.values.flatMap { schedule in
                    schedule.trips.filter {
                        favoriteMatchesCitywayTrip(favorite, trip: $0, schedule: schedule, date: date)
                    }.map { (schedule.direction, $0.id) }
                }
                guard matches.count == 1 else { return .notFound }
                identifier = matches[0].1
            }
        }
        guard isCurrent() else { return .interrupted }
        guard let identifier, let currentBundle = bundle else { return .notFound }
        let schedules = currentBundle.schedules.values.filter { schedule in
            schedule.trips.contains { $0.id == identifier }
        }
        guard schedules.count == 1, let schedule = schedules.first else { return .notFound }
        allowAutoLiveTrip = false
        applyDirection(schedule.direction, tripId: identifier, clearStop: true)
        guard let index = trips.firstIndex(where: { $0.id == identifier }) else { return .notFound }
        selectTrip(at: index, lockLiveTrip: true, preserveScroll: false)
        if gtfsSource { await hydrateCurrentTripStopTimes() }
        guard isCurrent(), currentTrip?.id == identifier else { return .interrupted }
        await prepareFavoriteIdentifiers()
        guard isCurrent(), currentTrip?.id == identifier else { return .interrupted }
        if let stop = timelineStops.first(where: { favoriteStopId(for: $0.stop) == favorite.departureStopId }) {
            timelineScrollStopId = stop.stop.id
            timelineFocusToken += 1
        }
        return .focused
    }

    private func favoriteMatchesCitywayTrip(
        _ favorite: FavoriteTrip,
        trip: CitywayScheduleTrip,
        schedule: CitywayLineSchedule,
        date: Date
    ) -> Bool {
        // Les anciens favoris sans heures nécessitent un mapping d'identité :
        // le nom des arrêts seul n'identifie pas une course parmi toute la ligne.
        guard let departureTime = favorite.scheduledDepartureTime,
              let arrivalTime = favorite.scheduledArrivalTime,
              let departureClock = Self.favoriteClockSeconds(departureTime),
              let arrivalClock = Self.favoriteClockSeconds(arrivalTime) else { return false }
        if let direction = favorite.directionId,
           schedule.direction != (direction == 0 ? 1 : 2) { return false }
        func matches(_ stop: CitywayScheduleStop, id: String, name: String, clock: Int, boarding: Bool) -> Bool {
            guard let cell = schedule.cell(stop: stop, tripId: trip.id) else { return false }
            let passageDate = boarding ? cell.date : (cell.arrivalDate ?? cell.date)
            guard Self.favoriteClockSeconds(Self.favoriteScheduleTime(
                for: passageDate, selectedDate: date, tripFirstDate: trip.firstDate
            )) == clock else { return false }
            if LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) {
                // Les StopPointId IDFM sont natifs, sans collision avec un alias GTFS.
                // Un changement de libellé ne change pas l'identité de la station.
                return Int(id) == stop.id
            }
            if favoriteStopId(for: stop) == id, Int(id) != stop.id { return true }
            // Des favoris historiques stockaient le StopPoint brut. Pour ne
            // pas confondre un stop_id GTFS numérique homonyme, le nom doit
            // aussi correspondre quand aucun mapping n'identifie l'arrêt.
            let normalize: (String) -> String = {
                $0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR"))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return Int(id) == stop.id && !normalize(name).isEmpty && normalize(name) == normalize(stop.name)
        }
        let departures = schedule.stops.filter {
            matches($0, id: favorite.departureStopId, name: favorite.departureStopName, clock: departureClock, boarding: true)
        }
        let arrivals = schedule.stops.filter {
            matches($0, id: favorite.arrivalStopId, name: favorite.arrivalStopName, clock: arrivalClock, boarding: false)
        }
        guard departures.count == 1, arrivals.count == 1,
              let departure = departures.first, let arrival = arrivals.first else { return false }
        return departure.order < arrival.order
    }

    private static func favoriteClockSeconds(_ raw: String) -> Int? {
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count), let hour = Int(parts[0]), hour >= 0,
              let minute = Int(parts[1]), (0...59).contains(minute),
              let second = parts.count == 3 ? Int(parts[2]) : 0,
              (0...59).contains(second) else { return nil }
        return hour * 3600 + minute * 60 + second
    }

    func resolvedFavoriteTripId() async -> String? {
        guard let vj = currentTrip?.id else { return nil }
        return await resolvedFavoriteTripId(for: vj)
    }

    /// L'identifiant entier d'une course GTFS est un hash local pour la carte,
    /// pas un VJourney Cityway. Seul le mapping du jour peut fournir ce dernier.
    func resolvedFavoriteCitywayJourneyId(tripId: String) async -> Int? {
        guard let trip = currentTrip else { return nil }
        guard trip.idfmGTFSJourneyRef == nil else { return nil }
        guard usesGtfsSource else { return trip.id }
        return await CitywayScheduleMapStore.vJourneyId(
            networkId: route.networkId, tripId: tripId, date: currentServiceDate
        )
    }

    /// Une action admin doit référencer une course de la source d'horaires active.
    /// Le service GTFS conserve son identifiant brut et sa version pendant la session.
    func resolvedAdminTripId() async throws -> String? {
        adminTripResolutionGeneration &+= 1
        let generation = adminTripResolutionGeneration
        guard let vj = currentTrip?.id else { return nil }
        let date = currentServiceDate
        let direction = gtfsDirectionId
        let gtfsSource = usesGtfsSource
        if try await GTFSAppSource.resolve(networkId: route.networkId) {
            // Ne pas substituer un ancien trip_id SQL à celui du flux affiché.
            // L'existence est vérifiée pour cette ligne, direction et journée.
            guard gtfsSource, let tripId = gtfsTripIdByInt[vj], !tripId.isEmpty else { return nil }
            let candidates = try await GTFSAppDataService.shared.trips(
                networkId: route.networkId, routeId: route.routeId,
                directionId: direction, date: date
            )
            guard !Task.isCancelled, generation == adminTripResolutionGeneration,
                  currentServiceDate == date, gtfsDirectionId == direction,
                  usesGtfsSource == gtfsSource, currentTrip?.id == vj,
                  gtfsTripIdByInt[vj] == tripId else { return nil }
            return candidates.contains(where: { $0.tripId == tripId }) ? tripId : nil
        }
        let fallbackRequest = gtfsTripLookupRequest(for: vj)
        guard let suggested = await resolvedFavoriteTripId(for: vj) else { return nil }
        if try await adminTripExists(suggested) { return suggested }

        // La recherche datée exige une correspondance unique sur la ligne,
        // la direction, l'arrêt et l'heure. Aucun ID Cityway brut en secours.
        guard let fallbackRequest,
              let matched = await matchGtfsTripIdFromSchedule(fallbackRequest),
              matched != suggested,
              try await adminTripExists(matched) else { return nil }
        guard !Task.isCancelled, generation == adminTripResolutionGeneration,
              currentServiceDate == date, gtfsDirectionId == direction,
              usesGtfsSource == gtfsSource, currentTrip?.id == vj else { return nil }
        adminTripResolution = (vj, matched, date, direction, gtfsSource)
        if gtfsSource { gtfsTripIdByInt[vj] = matched }
        tripIdentityGeneration &+= 1
        setResolvedGtfsTripId(matched, for: vj)
        return matched
    }

    private func adminTripExists(_ tripId: String) async throws -> Bool {
        struct TripIdentity: Decodable { let tripId: String }
        let rows: [TripIdentity] = try await SupabaseService.shared.fetch(
            from: "trips",
            query: [
                "network_id": "eq.\(route.networkId)",
                "route_id": "eq.\(route.routeId)",
                "trip_id": "eq.\(tripId)",
            ],
            select: "trip_id",
            limit: 1
        )
        return rows.first?.tripId == tripId
    }

    private func resolvedFavoriteTripId(for vj: Int) async -> String? {
        if GTFSAppSource.isEnabled(networkId: route.networkId) {
            return gtfsTripIdByInt[vj].flatMap { $0.isEmpty ? nil : $0 }
        }
        if let native = idfmNativeCourses[vj] {
            return IDFMGTFSNativeSchedule.favoriteID(journeyRef: native.journeyRef, day: native.serviceDay)
        }
        if LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) { return String(vj) }
        if let resolved = adminTripResolution,
           resolved.sourceId == vj, resolved.date == selectedDate,
           resolved.direction == gtfsDirectionId, resolved.gtfsSource == usesGtfsSource {
            return resolved.tripId
        }
        if let gtfs = gtfsTripIdByInt[vj], !gtfs.isEmpty { return gtfs }
        // La requête de secours doit être entièrement liée à la course
        // actuelle avant tout `await`.
        let fallbackRequest = usesGtfsSource ? nil : gtfsTripLookupRequest(for: vj)
        let serviceDate = selectedDate
        if let mapped = await CitywayScheduleMapStore.tripId(
            networkId: route.networkId,
            vJourneyId: vj,
            date: serviceDate
        ), !mapped.isEmpty {
            return mapped
        }
        if let fallbackRequest,
           let matched = await matchGtfsTripIdFromSchedule(fallbackRequest) {
            return matched
        }
        return String(vj)
    }

    func prepareFavoriteIdentifiers() async {
        guard !LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) else { return }
        await CitywayScheduleMapStore.preloadStopMap(networkId: route.networkId)
        guard !usesGtfsSource else { return }
        if gtfsStopIdByCitywayId.isEmpty {
            let layout = await fetchGtfsLayoutStops()
            bindFavoriteGtfsStopIds(from: layout)
        }
    }

    func resolvedFavoriteStopId(matching entry: StopTimeEntry) -> String? {
        if let row = timelineStop(matching: entry) {
            return favoriteStopId(for: row.stop)
        }
        return entry.stopId
    }

    func favoritePublishedTime(_ entry: StopTimeEntry, arrival: Bool) -> String? {
        if currentTrip?.idfmGTFSJourneyRef != nil {
            guard let row = timelineStop(matching: entry), row.cell.hasScheduledTime else { return nil }
        }
        return arrival ? entry.arrivalTime ?? entry.departureTime : entry.departureTime ?? entry.arrivalTime
    }

    func favoriteStopId(for stop: CitywayScheduleStop) -> String {
        if GTFSAppSource.isEnabled(networkId: route.networkId) {
            let code = stop.code?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return code.isEmpty ? String(stop.id) : code
        }
        if let trip = currentTrip, let native = idfmNativeCourses[trip.id],
           let ref = IDFMPrimIdentity.stopRef(citywayStopCode: stop.code),
           let order = native.layoutCallsByStopOrder[stop.order]?.order,
           let saved = IDFMGTFSNativeSchedule.favoriteStopID(stopRef: ref, order: order) { return saved }
        if LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) { return String(stop.id) }
        if let mapped = gtfsStopIdByCitywayId[stop.id], !mapped.isEmpty { return mapped }
        if let logical = stop.logicalId, let mapped = gtfsStopIdByCitywayId[logical], !mapped.isEmpty {
            return mapped
        }
        if let mapped = CitywayScheduleMapStore.cachedStopId(
            networkId: route.networkId,
            citywayStopId: stop.id
        ), !mapped.isEmpty {
            return mapped
        }
        if let logical = stop.logicalId,
           let mapped = CitywayScheduleMapStore.cachedStopId(
            networkId: route.networkId,
            citywayStopId: logical
           ), !mapped.isEmpty {
            return mapped
        }
        let rawCode = stop.code?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !rawCode.isEmpty { return rawCode }
        return String(stop.id)
    }

    private func gtfsTripLookupRequest(for tripId: Int) -> GtfsTripLookupRequest? {
        guard let schedule = activeSchedule,
              let trip = schedule.trips.first(where: { $0.id == tripId }),
              let stop = schedule.stops.first(where: {
                  schedule.cell(stop: $0, tripId: trip.id) != nil
              }),
              let cell = schedule.cell(stop: stop, tripId: trip.id) else { return nil }
        return GtfsTripLookupRequest(
            serviceDate: selectedDate,
            stopId: favoriteStopId(for: stop),
            clock: cell.displayTime,
            directionId: gtfsDirectionId,
            headsign: trip.destination
        )
    }

    private func matchGtfsTripIdFromSchedule(_ request: GtfsTripLookupRequest) async -> String? {
        return await SupabaseService.shared.lookupTripId(
            networkId: route.networkId,
            routeId: route.routeId,
            stopId: request.stopId,
            clock: request.clock,
            directionId: request.directionId,
            headsign: request.headsign,
            serviceDate: request.serviceDate
        )
    }

    private func timelineStop(matching entry: StopTimeEntry) -> LineScheduleTimelineStop? {
        if let stopId = entry.stopId {
            if let byId = timelineStops.first(where: {
                favoriteStopId(for: $0.stop) == stopId
                    || String($0.stop.id) == stopId
                    || $0.stop.code == stopId
            }) {
                return byId
            }
        }
        let needle = CitywaySDHTimelineAnchor.normalizeStopName(entry.displayName)
        guard !needle.isEmpty else { return nil }
        return timelineStops.first {
            CitywaySDHTimelineAnchor.normalizeStopName($0.stop.name) == needle
        }
    }

    private func bindFavoriteGtfsStopIds(from gtfsStops: [CitywayScheduleStop]) {
        var map: [Int: String] = [:]
        let citywayStops = bundle?.schedules.values.flatMap(\.stops) ?? []
        for stop in citywayStops {
            if let id = resolvedGtfsStopId(for: stop, gtfsStops: gtfsStops) {
                map[stop.id] = id
                if let logical = stop.logicalId {
                    map[logical] = id
                }
            }
        }
        gtfsStopIdByCitywayId = map
    }

    private func resolvedGtfsStopId(
        for stop: CitywayScheduleStop,
        gtfsStops: [CitywayScheduleStop]
    ) -> String? {
        if let mapped = CitywayScheduleMapStore.cachedStopId(
            networkId: route.networkId,
            citywayStopId: stop.id
        ), !mapped.isEmpty {
            return mapped
        }
        if let logical = stop.logicalId,
           let mapped = CitywayScheduleMapStore.cachedStopId(
            networkId: route.networkId,
            citywayStopId: logical
           ), !mapped.isEmpty {
            return mapped
        }
        if let match = gtfsStops.first(where: { Self.isSamePhysicalStop($0, stop) }) {
            let code = match.code?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !code.isEmpty { return code }
        }
        return nil
    }

    func refreshResolvedGtfsTripId() async {
        tripIdentityGeneration &+= 1
        let generation = tripIdentityGeneration
        let dayKey = CitywayLineScheduleService.dayKey(selectedDate)
        let direction = citywayDirection
        guard let expectedTripId = currentTrip?.id else {
            resetResolvedGtfsTripId(for: nil)
            return
        }
        let id = await resolvedFavoriteTripId()
        // La recherche peut finir après que l'utilisateur ait changé de sens
        // ou de course. Dans ce cas, ne jamais réutiliser son résultat.
        guard !Task.isCancelled,
              generation == tripIdentityGeneration,
              CitywayLineScheduleService.dayKey(selectedDate) == dayKey,
              citywayDirection == direction,
              currentTrip?.id == expectedTripId else { return }
        setResolvedGtfsTripId(id, for: expectedTripId)
    }

    /// Oublie immédiatement toute identité de la course précédente, en
    /// conservant seulement le mapping déjà connu pour la course courante.
    private func resetResolvedGtfsTripId(for tripId: Int?) {
        tripIdentityGeneration &+= 1
        cachedTimelineRowSignature = nil
        guard let tripId,
              let mapped = gtfsTripIdByInt[tripId],
              !mapped.isEmpty else {
            resolvedGtfsTripId = nil
            resolvedGtfsTripSourceId = nil
            return
        }
        resolvedGtfsTripId = mapped
        resolvedGtfsTripSourceId = tripId
    }

    private func setResolvedGtfsTripId(_ tripId: String?, for sourceTripId: Int) {
        guard currentTrip?.id == sourceTripId else { return }
        let normalized = tripId?.trimmingCharacters(in: .whitespacesAndNewlines)
        resolvedGtfsTripId = normalized?.isEmpty == false ? normalized : nil
        resolvedGtfsTripSourceId = resolvedGtfsTripId == nil ? nil : sourceTripId
        cachedTimelineRowSignature = nil
    }

    /// Annulations, retards et suppressions manuels — même source que TimetableView.
    func refreshManualTripStatus() async {
        guard !LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) else { return }
        manualStatusGeneration &+= 1
        let generation = manualStatusGeneration
        let requestDate = currentServiceDate
        let requestedTrip = currentTrip?.id
        let isoDate = DateFormatter.shortDate.string(from: requestDate)
        if manualStopSuppressionLookup.isEmpty,
           let cached = SharedSuppressionCache.load(networkId: route.networkId, date: requestDate) {
            manualStopSuppressionLookup = cached
        }
        async let cancelledTask: [CancelledTrip]? = try? await SupabaseService.shared.fetchPublicTransitDisruptions(
            from: "cancelled_trips",
            query: [
                "network_id": "eq.\(route.networkId)",
                "cancellation_date": "eq.\(isoDate)",
            ],
            select: "trip_id,reason"
        )
        async let delayedTask: [DelayedTrip]? = try? await SupabaseService.shared.fetchPublicTransitDisruptions(
            from: "delayed_trips",
            query: [
                "network_id": "eq.\(route.networkId)",
                "delay_date": "eq.\(isoDate)",
            ],
            select: "trip_id,delay_minutes,reason"
        )
        async let suppressionsTask = ManualStopSuppressionLookup.load(
            networkId: route.networkId,
            date: requestDate
        )
        let (cancelled, delayed, suppressions) = await (cancelledTask, delayedTask, suppressionsTask)
        guard !Task.isCancelled,
              generation == manualStatusGeneration, currentTrip?.id == requestedTrip,
              DateFormatter.shortDate.string(from: currentServiceDate) == isoDate else { return }
        // Une panne de lecture ne rétablit pas les courses précédemment supprimées.
        if let cancelled { cancelledTrips = cancelled.dictionaryByTripId() }
        if let delayed { delayedTrips = delayed.dictionaryByTripId() }
        manualStopSuppressionLookup = suppressions.lookup
        manualSuppressionTripIds = Array(suppressions.messagesByTrip.keys)
        if !suppressions.lookup.isEmpty {
            SharedSuppressionCache.save(
                networkId: route.networkId,
                date: requestDate,
                lookup: suppressions.lookup
            )
        }
        cachedTimelineRowSignature = nil
    }

    var timelineStops: [LineScheduleTimelineStop] {
        let key = tripKey
        if cachedTimelineStopsKey == key { return cachedTimelineStops }
        let rows: [LineScheduleTimelineStop] = {
            guard let schedule = activeSchedule, let trip = currentTrip else { return [] }
            return schedule.stops.compactMap { stop in
                guard let cell = schedule.cell(stop: stop, tripId: trip.id) else { return nil }
                return LineScheduleTimelineStop(stop: stop, cell: cell)
            }
        }()
        cachedTimelineStopsKey = key
        cachedTimelineStops = rows
        return rows
    }

    /// Arrêts de la **course affichée** (trip de la timeline), quais doublons regroupés.
    var directionMapStops: [CitywayScheduleStop] {
        let key = tripKey
        if cachedDirectionMapStopsKey == key { return cachedDirectionMapStops }
        let tripStops = timelineStops.map(\.stop)
        let grouped = tripStops.isEmpty
            ? Self.groupedPhysicalStops(activeSchedule?.stops ?? [])
            : Self.groupedPhysicalStops(tripStops)
        cachedDirectionMapStopsKey = key
        cachedDirectionMapStops = grouped
        return grouped
    }

    var directionEndpointStopIds: Set<Int> {
        let key = tripKey
        if cachedEndpointStopIdsKey == key { return cachedEndpointStopIds }
        let ids: Set<Int>
        if isLoopTrip, let origin = directionOriginStop {
            ids = [origin.id]
        } else {
            ids = Self.endpointStopIds(from: directionMapStops)
        }
        cachedEndpointStopIdsKey = key
        cachedEndpointStopIds = ids
        return ids
    }

    var directionOriginStop: CitywayScheduleStop? { directionMapStops.first }

    /// 1er et dernier arrêt de la **course** (pas la carte regroupée) = même poteau.
    var isLoopTrip: Bool {
        let key = tripKey
        if cachedIsLoopTripKey == key { return cachedIsLoopTrip }
        // Seuls les extrémités comptent : inutile de recopier toute la course.
        let rows = timelineStops
        let first: CitywayScheduleStop?
        let last: CitywayScheduleStop?
        if rows.count > 1 {
            first = rows.first?.stop
            last = rows.last?.stop
        } else {
            let fallback = activeSchedule?.stops ?? []
            first = fallback.count > 1 ? fallback.first : nil
            last = fallback.count > 1 ? fallback.last : nil
        }
        let loop: Bool
        if let first, let last {
            loop = Self.isSamePhysicalStop(first, last)
        } else {
            loop = false
        }
        cachedIsLoopTripKey = key
        cachedIsLoopTrip = loop
        return loop
    }

    var directionDestinationStop: CitywayScheduleStop? {
        if isLoopTrip { return directionOriginStop }
        let stops = directionMapStops
        let ids = Self.endpointStopIds(from: stops)
        guard let origin = stops.first else { return stops.last }
        return stops.last(where: { ids.contains($0.id) && $0.id != origin.id }) ?? stops.last
    }

    /// Pour chaque arrêt de la course, l'index de l'arrêt carte regroupé qui lui
    /// correspond (-1 si aucun). Ne dépend que de la géométrie de la course.
    private var mapStopIndexByRow: [Int] {
        let key = tripKey
        if cachedMapStopIndexByRowKey == key { return cachedMapStopIndexByRow }
        let rows = timelineStops
        let mapStops = directionMapStops
        var indexById: [Int: Int] = [:]
        indexById.reserveCapacity(mapStops.count)
        for (index, stop) in mapStops.enumerated() { indexById[stop.id] = index }
        var mapping = [Int](repeating: -1, count: rows.count)
        for (rowIndex, row) in rows.enumerated() {
            if let direct = indexById[row.stop.id] {
                mapping[rowIndex] = direct
                continue
            }
            if let fuzzy = mapStops.firstIndex(where: { Self.isSamePhysicalStop(row.stop, $0) }) {
                mapping[rowIndex] = fuzzy
            }
        }
        cachedMapStopIndexByRowKey = key
        cachedMapStopIndexByRow = mapping
        return mapping
    }

    var mapDisruptedStopIds: Set<Int> {
        var hasher = Hasher()
        hasher.combine(tripKey)
        hasher.combine(manualStatusKey)
        hasher.combine(cachedTimelineRowSignature ?? 0)
        hasher.combine(disruptionSkippedStops.skippedStopIds.count)
        hasher.combine(disruptionSkippedStops.skippedNames.count)
        hasher.combine(anchorCacheKey)
        let key = hasher.finalize()
        if cachedMapDisruptedStopIdsKey == key { return cachedMapDisruptedStopIds }

        // `isTimelineStopCanceled` est cher : on l'évalue une fois par arrêt de
        // la course, pas une fois par couple (arrêt carte × arrêt course).
        let mapStops = directionMapStops
        let mapping = mapStopIndexByRow
        var canceledMapIndexes = Set<Int>()
        for (rowIndex, row) in timelineStops.enumerated() {
            let mapIndex = mapping[safe: rowIndex] ?? -1
            guard mapIndex >= 0, !canceledMapIndexes.contains(mapIndex) else { continue }
            if isTimelineStopCanceled(row) { canceledMapIndexes.insert(mapIndex) }
        }
        var ids = Set<Int>()
        for (index, stop) in mapStops.enumerated() {
            if canceledMapIndexes.contains(index) || isStopDisrupted(stop) {
                ids.insert(stop.id)
            }
        }
        cachedMapDisruptedStopIdsKey = key
        cachedMapDisruptedStopIds = ids
        return ids
    }

    func isStopDisrupted(_ stop: CitywayScheduleStop) -> Bool {
        if disruptionSkippedStops.matches(stopId: stop.code, stopName: stop.name) {
            return true
        }
        if disruptionSkippedStops.matches(stopId: String(stop.id), stopName: stop.name) {
            return true
        }
        if let logicalId = stop.logicalId,
           disruptionSkippedStops.matches(stopId: String(logicalId), stopName: stop.name) {
            return true
        }
        return false
    }

    func isTimelineStopCanceled(_ row: LineScheduleTimelineStop) -> Bool {
        if LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) {
            return idfmPrimCall(for: row)?.isCancelled == true || row.cell.isCanceled
        }
        if currentTripCancelled { return true }
        if isStopManuallySkipped(row) { return true }
        if LineScheduleSourcePolicy.isPublishedIDFM(networkId: route.networkId) {
            return isGtfsStopSkipped(row)
        }
        if row.cell.isCanceled { return true }
        if citywayStopTime(for: row)?.isCancelled == true { return true }
        return isGtfsStopSkipped(row)
    }

    func isStopManuallySkipped(_ row: LineScheduleTimelineStop) -> Bool {
        guard !manualStopSuppressionLookup.isEmpty else { return false }
        guard !currentTripCancelled else { return false }
        let sequence = row.stop.gtfsSequence ?? (row.stop.order > 0 ? row.stop.order : nil)
        let candidates = stopIdCandidates(for: row.stop)
        for tripId in suppressionTripIdsToMatch {
            if ManualStopSuppressionLookup.info(
                in: manualStopSuppressionLookup,
                tripId: tripId,
                candidateStopIds: candidates,
                stopSequence: sequence
            ) != nil {
                return true
            }
        }
        return false
    }

    /// Aliases de la course + `trip_id` admin qui matchent (préfixe GTFS, Cityway, etc.).
    private var suppressionTripIdsToMatch: [String] {
        var hasher = Hasher()
        hasher.combine(manualStatusKey)
        hasher.combine(manualSuppressionTripIds.count)
        let key = hasher.finalize()
        if cachedSuppressionTripIdsKey == key { return cachedSuppressionTripIds }
        let aliases = currentTripIdAliases
        var ids = aliases
        for stored in manualSuppressionTripIds {
            if aliases.contains(where: { SupabaseService.tripIdsMatch($0, stored) }) {
                ids.append(stored)
            }
        }
        var seen = Set<String>()
        let deduped = ids.filter { seen.insert($0).inserted }
        cachedSuppressionTripIdsKey = key
        cachedSuppressionTripIds = deduped
        return deduped
    }

    private func stopIdCandidates(for stop: CitywayScheduleStop) -> [String] {
        var ids: [String] = []
        if let code = stop.code?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty {
            ids.append(code)
        }
        ids.append(String(stop.id))
        if let logicalId = stop.logicalId {
            ids.append(String(logicalId))
        }
        if let mapped = CitywayScheduleMapStore.cachedStopId(
            networkId: route.networkId,
            citywayStopId: stop.id
        ) {
            ids.append(mapped)
        }
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }

    private var currentTripIdAliases: [String] {
        var hasher = Hasher()
        hasher.combine(tripKey)
        hasher.combine(resolvedGtfsTripId ?? "")
        let key = hasher.finalize()
        if cachedTripIdAliasesKey == key { return cachedTripIdAliases }
        var ids: [String] = []
        if resolvedGtfsTripSourceId == currentTrip?.id,
           let resolved = resolvedGtfsTripId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !resolved.isEmpty {
            ids.append(resolved)
        }
        if let vj = currentTrip?.id {
            ids.append(String(vj))
            if let gtfs = gtfsTripIdByInt[vj], !gtfs.isEmpty {
                ids.append(gtfs)
            }
        }
        var seen = Set<String>()
        let deduped = ids.filter { seen.insert($0).inserted }
        cachedTripIdAliasesKey = key
        cachedTripIdAliases = deduped
        return deduped
    }

    var liveReportTripAliases: [String] { currentTripIdAliases }

    private func lookupManualValue<T>(_ map: [String: T]) -> T? {
        for id in currentTripIdAliases {
            if let hit = map[id] { return hit }
            if let hit = map.first(where: { SupabaseService.tripIdsMatch($0.key, id) })?.value {
                return hit
            }
        }
        return nil
    }

    private func isGtfsStopSkipped(_ row: LineScheduleTimelineStop) -> Bool {
        if LineScheduleSourcePolicy.isPublishedIDFM(networkId: route.networkId) {
            guard hasFreshPublishedIDFMForecast else { return false }
            return LineSchedulePublishedForecast.isStopSkipped(
                in: publishedIDFMForecast,
                stopId: row.stop.code,
                stopSequence: row.stop.gtfsSequence ?? row.stop.order
            )
        }
        if realtimeTripCanceled { return true }
        if realtimeSkippedStopSequences.contains(row.stop.gtfsSequence ?? row.stop.order) { return true }
        let code = row.stop.code?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !code.isEmpty {
            if realtimeSkippedStopIds.contains(code) { return true }
            for skippedId in realtimeSkippedStopIds
                where code.hasSuffix(skippedId) || skippedId.hasSuffix(code)
            {
                return true
            }
        }
        if realtimeSkippedStopIds.contains(String(row.stop.id)) { return true }
        return false
    }

    /// Arrêts déjà dépassés sur la course affichée (bus live ou horaire, comme la timeline).
    var mapPassedStopIds: Set<Int> {
        guard isToday else { return [] }
        let rows = timelineStops
        guard !rows.isEmpty else { return [] }
        var hasher = Hasher()
        hasher.combine(anchorCacheKey)
        hasher.combine(cachedTimelineRowSignature ?? 0)
        let key = hasher.finalize()
        if cachedMapPassedStopIdsKey == key { return cachedMapPassedStopIds }

        let mapStops = directionMapStops
        // Le lien course → arrêt carte est mémoïsé : il ne reste qu'un
        // `isStopPassed` par arrêt carte au lieu d'un produit croisé.
        let mapping = mapStopIndexByRow
        var lastRowByMapStop = [Int](repeating: -1, count: mapStops.count)
        for rowIndex in rows.indices {
            let mapIndex = mapping[safe: rowIndex] ?? -1
            guard mapIndex >= 0 else { continue }
            lastRowByMapStop[mapIndex] = rowIndex
        }
        var ids = Set<Int>()
        for (mapIndex, mapStop) in mapStops.enumerated() {
            let rowIndex = lastRowByMapStop[mapIndex]
            guard rowIndex >= 0, isStopPassed(rows[rowIndex], at: rowIndex) else { continue }
            ids.insert(mapStop.id)
        }
        cachedMapPassedStopIdsKey = key
        cachedMapPassedStopIds = ids
        return ids
    }

    var endpointBadgeTitles: [Int: String] {
        let key = tripKey
        if cachedEndpointBadgeTitlesKey == key { return cachedEndpointBadgeTitles }
        let loc = Locale(identifier: "fr_FR")
        let loop = isLoopTrip
        let origin = directionOriginStop
        var titles: [Int: String] = [:]
        if let origin {
            let name = origin.name.uppercased(with: loc)
            titles[origin.id] = loop ? name : "De : \(name)"
        }
        if !loop, let dest = directionDestinationStop, dest.id != origin?.id {
            titles[dest.id] = "Vers : \(dest.name.uppercased(with: loc))"
        }
        cachedEndpointBadgeTitlesKey = key
        cachedEndpointBadgeTitles = titles
        return titles
    }

    var endpointBadgeCities: [Int: String] {
        var hasher = Hasher()
        hasher.combine(tripKey)
        hasher.combine(cityByStopId.count)
        let key = hasher.finalize()
        if cachedEndpointBadgeCitiesKey == key { return cachedEndpointBadgeCities }
        let loop = isLoopTrip
        let origin = directionOriginStop
        var cities: [Int: String] = [:]
        if let origin, let city = endpointCity(for: origin) {
            cities[origin.id] = city
        }
        if !loop,
           let dest = directionDestinationStop,
           dest.id != origin?.id,
           let city = endpointCity(for: dest) {
            cities[dest.id] = city
        }
        cachedEndpointBadgeCitiesKey = key
        cachedEndpointBadgeCities = cities
        return cities
    }

    private func endpointCity(for stop: CitywayScheduleStop) -> String? {
        if let city = stop.displaySubtitle { return city }
        let cached = cityByStopId[stop.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return cached.isEmpty ? nil : cached
    }

    var activePolylines: [[CLLocationCoordinate2D]] {
        var hasher = Hasher()
        hasher.combine(tripKey)
        hasher.combine(tripShapeVersion)
        let key = hasher.finalize()
        if cachedActivePolylinesKey == key { return cachedActivePolylines }
        let resolved: ([[CLLocationCoordinate2D]], Bool) = {
            // Amétis / KEOL : le GTFS n’a pas de shapes — on dessine le GeoJSON
            // de la course (même matching que RouteMapView), pas un aller/retour
            // assigné au hasard ni les droites entre arrêts.
            if usesGtfsSource || LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId),
               let path = tripShapeMatcher?.pathBetweenStops, path.count >= 2 {
                return ([path], LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) && idfmShapeIsApproximate)
            }
            if let shape = bundle?.geometries[citywayDirection], !shape.polylines.isEmpty {
                return (shape.polylines, false)
            }
            if let shape = bundle?.geometries[0], !shape.polylines.isEmpty {
                return (shape.polylines, false)
            }
            let coords = directionMapStops.map(\.coordinate)
            return (coords.count >= 2 ? [coords] : [], true)
        }()
        cachedActivePolylinesKey = key
        cachedActivePolylines = resolved.0
        cachedActivePolylinesAreApproximate = resolved.1
        return resolved.0
    }

    /// `true` si le tracé n’est que des droites entre arrêts (pas de shape / GeoJSON).
    var activePolylinesAreApproximate: Bool {
        _ = activePolylines
        return cachedActivePolylinesAreApproximate
    }


    var availableDirections: [(id: Int, name: String)] {
        guard let bundle else { return [] }
        let keys = bundle.schedules.isEmpty
            ? bundle.directionNames.keys.sorted()
            : bundle.schedules.keys.sorted()
        return keys.map { dir in
            let name = bundle.directionNames[dir]
                ?? bundle.schedules[dir]?.directionName
                ?? "Direction \(dir)"
            if IDFMTransportSource.matches(route.networkId),
               name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || Int(name.trimmingCharacters(in: .whitespacesAndNewlines)) != nil
                || name == "Direction \(dir)" {
                return (dir, dir == 1 ? "Aller" : "Retour")
            }
            return (dir, name)
        }
    }

    var activeDirectionName: String {
        availableDirections.first(where: { $0.id == citywayDirection })?.name
            ?? preloadedDirections.first(where: { $0.directionId == gtfsDirectionId })?.displayName
            ?? "Direction"
    }

    var mapVehicles: [ActiveVehiclePosition] {
        // `shouldDropFromMap` prend un lock global : à éviter en boucle.
        let key = vehiclesVersion &* 1_000_003 &+ nowBucket
        if cachedMapVehiclesKey == key { return cachedMapVehicles }
        let filtered = vehicles.filter { vehicle in
            if shouldSuppressFeedVehicle(vehicle) { return false }
            if isAdminGpsOverrideVehicle(vehicle) { return true }
            return !VehicleLastMovedStore.shouldDropFromMap(vehicle)
        }
        cachedMapVehiclesKey = key
        cachedMapVehicles = filtered
        return filtered
    }

    var currentTripVehicle: ActiveVehiclePosition? {
        var hasher = Hasher()
        hasher.combine(vehiclesVersion)
        hasher.combine(nowBucket)
        hasher.combine(tripKey)
        hasher.combine(selectedVehicleId ?? "")
        hasher.combine(adminGpsFix?.updatedAt.timeIntervalSince1970 ?? 0)
        hasher.combine(isCurrentTripLiveGpsOverride)
        let key = hasher.finalize()
        if cachedCurrentTripVehicleKey == key { return cachedCurrentTripVehicle }
        let resolved: ActiveVehiclePosition? = {
            guard let tripId = currentTrip?.id else { return nil }
            if isCurrentTripLiveGpsOverride,
               let override = mapVehicles.first(where: { isAdminGpsOverrideVehicle($0) }) {
                return override
            }
            let matches = mapVehicles.filter { vehicleMatchesTrip($0, tripId: tripId) }
            if let selected = selectedVehicleId,
               let hit = matches.first(where: { $0.id == selected }) {
                return hit
            }
            if let exact = matches.first(where: { vehicleJourneyId(for: $0) == tripId }) {
                return exact
            }
            return matches.first
        }()
        cachedCurrentTripVehicleKey = key
        cachedCurrentTripVehicle = resolved
        return resolved
    }

    /// La destination live du bus sélectionné reste exploitable sans course GTFS.
    var selectedDepotDestination: String? {
        guard isToday, let id = selectedVehicleId,
              let vehicle = mapVehicles.first(where: { $0.id == id }),
              !isAdminGpsOverrideVehicle(vehicle) else { return nil }
        return depotDestination(for: vehicle)
    }

    private func depotDestination(for vehicle: ActiveVehiclePosition) -> String? {
        CitywayDepotDestination.name(from: destinationByVehicleId[vehicle.id]
            ?? stopTimesByVehicleId[vehicle.id]?.last?.stopPointName)
    }

    var selectedDepotVehicle: ActiveVehiclePosition? {
        guard selectedDepotDestination != nil else { return nil }
        return mapVehicles.first(where: { $0.id == selectedVehicleId })
    }

    var selectedDepotLocation: CitywayDepotDestination.Location? {
        CitywayDepotCatalog.shared.location(for: selectedDepotDestination, networkId: route.networkId)
    }

    private var depotLegContext: (key: String, progress: Double)? {
        guard let vehicle = selectedDepotVehicle, let coordinate = vehicle.coordinate,
              let destination = selectedDepotDestination, let depot = selectedDepotLocation,
              let last = timelineStops.last else { return nil }
        // Destination peut annoncer le dépôt pendant toute la course. Attendre
        // le passage au terminus avant de placer le bus sur ce dernier segment.
        let delay = stopTimeDelay(for: last) ?? last.cell.delayMinutes ?? 0
        guard last.cell.date.addingTimeInterval(Double(delay * 60)) <= Date() else { return nil }
        let origin = CLLocationCoordinate2D(latitude: last.stop.latitude, longitude: last.stop.longitude)
        guard let progress = CitywayDepotLegProgress.fraction(
            from: origin, to: depot.coordinate, vehicle: coordinate
        ) else { return nil }
        let journey = journeyByVehicleId[vehicle.id].map(String.init) ?? vehicle.tripId ?? ""
        let key = "\(vehicle.id)|\(journey)|\(destination)|\(currentTrip?.id ?? -1)|\(last.id)|\(last.cell.date.timeIntervalSince1970)"
            + "|\(depot.coordinate.latitude),\(depot.coordinate.longitude)"
        let distanceFromTerminus = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            .distance(from: CLLocation(latitude: origin.latitude, longitude: origin.longitude))
        guard progress > 0 || distanceFromTerminus <= 80
                || (depotLegFloor?.key == key && (depotLegFloor?.progress ?? 0) > 0) else { return nil }
        return (key, progress)
    }

    /// Fraction du segment ajouté après le dernier arrêt, indépendante du
    /// rattachement GTFS du bus et du plancher de progression des arrêts.
    var selectedDepotLegProgress: Double? {
        guard let context = depotLegContext else { return nil }
        guard depotLegFloor?.key == context.key else { return context.progress }
        return max(context.progress, depotLegFloor?.progress ?? 0)
    }

    private func updateDepotLegProgress() {
        guard let context = depotLegContext else {
            depotLegFloor = nil
            return
        }
        let floor = depotLegFloor?.key == context.key ? depotLegFloor?.progress ?? 0 : 0
        depotLegFloor = (context.key, max(floor, context.progress))
    }

    var isCurrentTripVehicleConnected: Bool {
        currentTripVehicle != nil
    }

    /// A forecast proves a timetable update, never a GPS connection or position.
    var hasFreshPublishedIDFMForecast: Bool {
        guard isToday, LineScheduleSourcePolicy.isPublishedIDFM(networkId: route.networkId),
              let trip = currentTrip, let context = publishedIDFMForecastContext,
              context.tripId == gtfsTripIdByInt[trip.id],
              context.day == GTFSAppSource.serviceDateString(on: currentServiceDate) else { return false }
        return LineSchedulePublishedForecast.isFresh(publishedIDFMForecast)
    }

    var isCurrentTripLiveGpsOverride: Bool {
        guard let fix = adminGpsFix, let trip = currentTrip else { return false }
        return AdminTripLiveGpsFix.sameTrip(
            citywayTripId: trip.id,
            gtfsTripId: resolvedGtfsTripId,
            sessionCitywayTripId: fix.citywayTripId,
            sessionTripId: fix.tripId
        )
    }

    func applyAdminGpsFix(_ fix: AdminTripLiveGpsFix?) {
        let next = (fix?.isActive == true) ? fix : nil
        let wasOn = adminGpsFix != nil
        let turningOn = !wasOn && next != nil
        let turningOff = wasOn && next == nil
        let sameCoord = adminGpsFix?.latitude == next?.latitude
            && adminGpsFix?.longitude == next?.longitude
            && adminGpsFix?.bearing == next?.bearing
            && adminGpsFix?.updatedAt == next?.updatedAt
        if turningOn {
            captureHijackedFeedVehicleIfNeeded()
        }
        adminGpsFix = next
        if turningOff {
            hijackedFeedVehicleId = nil
        }
        let viewingHijack = isCurrentTripLiveGpsOverride
        if turningOn || turningOff {
            // Carte ET timeline : on reprend la vraie position tout de suite
            // (sinon le plancher monotone garde le GPS admin quelques secondes).
            resetTimelineBusFloor()
            cachedTimelineRowSignature = nil
            lastTimelineVehicleKey = nil
            timelinePublishTask?.cancel()
            timelinePublishTask = nil
            publishVehiclesTask?.cancel()
            publishVehiclesTask = nil
            pendingPublishForce = false
            publishVehicles(forceSwiftUI: true)
            adoptCurrentTripVehicleDetails()
            if turningOff {
                Task { await refreshFeedAfterGpsHijackEnded() }
            }
            return
        }
        if !sameCoord {
            if viewingHijack {
                cachedTimelineRowSignature = nil
                requestPublishVehicles(forceSwiftUI: true)
            } else {
                requestPublishVehicles()
            }
        }
    }

    /// Icône carte / timeline : `vehicle_details` puis `route_type` (715 → navette, 0 → tram).
    func resolvedVehicleIconType(for vehicle: ActiveVehiclePosition) -> String {
        VehicleIconType.mapMarkerTypeString(
            vehicle: vehicle,
            vehicleTypesMap: vehicleTypesMap,
            routeType: route.iconRouteType
        )
    }

    var currentTripVehicleIconType: VehicleIconType {
        if let vehicle = currentTripVehicle {
            return VehicleIconType(typeString: resolvedVehicleIconType(for: vehicle))
        }
        return VehicleIconType(routeType: route.iconRouteType)
    }

    /// Course pas encore partie : on reste en haut de la timeline (départ).
    var isCurrentTripStarted: Bool {
        if isCurrentTripLiveGpsOverride { return true }
        if isCurrentTripVehicleConnected, !isCurrentTripManuallyDelayed { return true }
        guard let first = timelineStops.first else { return false }
        let delay = isCurrentTripManuallyDelayed ? currentTripManualDelayMinutes : 0
        return first.cell.date.addingTimeInterval(Double(delay * 60)).timeIntervalSinceNow < 45
    }

    var shouldPinTimelineToStart: Bool {
        !isCurrentTripStarted
    }

    /// Identifiant flotte réel (pas `trip-…` / `coord-…` / `admin-gps-…`).
    var currentTripFleetVehicleId: String? {
        fleetVehicleIdForDetails()
    }

    /// ID véhicule SAE / GTFS à garder pendant un hijack GPS (`admin-gps-…`).
    private func fleetVehicleIdForDetails() -> String? {
        func usable(_ raw: String?) -> String? { TimelineFleetIdentifier.usable(raw) }
        // Timetable/forecast interpolation does not identify a physical vehicle.
        guard currentTripVehicle?.isApproximatePosition != true else { return nil }
        if let id = usable(hijackedFeedVehicleId) { return id }
        if let id = usable(currentTripVehicleDetails?.vehicleId) { return id }
        guard let vehicle = currentTripVehicle else { return nil }
        if let id = usable(vehicle.vehicleId) { return id }
        if let id = usable(vehicle.vehicleLabel) { return id }
        return usable(vehicle.id)
    }

    var isCurrentTripFinished: Bool {
        guard isToday, let last = timelineStops.last else { return false }
        if LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) {
            let expected = idfmPrimCall(for: last).flatMap(IDFMLineRealtimeOverlay.expectedDate)
            return (expected ?? last.cell.date).timeIntervalSinceNow < -90
        }
        if isCurrentTripVehicleConnected, !isCurrentTripManuallyDelayed {
            return vehicleAnchorIndex >= timelineStops.count
        }
        let delay = isCurrentTripManuallyDelayed ? currentTripManualDelayMinutes : 0
        return last.cell.date.addingTimeInterval(Double(delay * 60)).timeIntervalSinceNow < -90
    }

    /// Retard / avance de la course (arrêt encore devant le bus).
    var currentTripDelayMinutes: Int? {
        if currentTripCancelled { return nil }
        if isCurrentTripLiveGpsOverride { return gpsOverrideDelayMinutes() }
        if isCurrentTripManuallyDelayed { return currentTripManualDelayMinutes }
        guard isToday else { return nil }
        let rows = timelineStops
        guard !rows.isEmpty else {
            return prefersCitywayDelays ? nil : (usesGtfsSource ? realtimeTripDelay : nil)
        }
        let start = min(max(vehicleAnchorIndex, 0), rows.count - 1)
        for idx in start..<rows.count {
            if let delay = realtimeDelay(for: rows[idx]) { return delay }
        }
        return prefersCitywayDelays ? nil : (usesGtfsSource ? realtimeTripDelay : nil)
    }

    /// Clé des résolveurs d'ancre : tout ce dont dépend la position du bus sur
    /// la timeline. Recalculer une fois par tick suffit — c'était une fois par
    /// ligne affichée, avec de la trigonométrie CoreLocation à chaque appel.
    private var anchorCacheKey: Int {
        let vehicle = currentTripVehicle
        var hasher = Hasher()
        hasher.combine(tripKey)
        hasher.combine(nowBucket)
        hasher.combine(vehicle?.id ?? "")
        hasher.combine(vehicle?.coordinate.map { Int(($0.latitude * 100_000).rounded()) } ?? 0)
        hasher.combine(vehicle?.coordinate.map { Int(($0.longitude * 100_000).rounded()) } ?? 0)
        hasher.combine(vehicle?.currentStatus ?? "")
        hasher.combine(vehicle?.stopSequence ?? -1)
        hasher.combine(vehicle?.stopId ?? "")
        hasher.combine(timelineBusFloor ?? -1)
        hasher.combine(stopTimesVersion)
        hasher.combine(realtimeStopDelaysBySequence.count)
        hasher.combine(realtimeStopDelaysByStopId.count)
        hasher.combine(realtimeTripDelay ?? 0)
        return hasher.finalize()
    }

    var vehicleAnchorIndex: Int {
        let key = anchorCacheKey
        if cachedAnchorIndexKey == key { return cachedAnchorIndex }
        let index = resolveVehicleAnchorIndex()
        cachedAnchorIndexKey = key
        cachedAnchorIndex = index
        return index
    }

    private func resolveVehicleAnchorIndex() -> Int {
        let rows = timelineStops
        guard !rows.isEmpty else { return 0 }
        // Hors Cityway : même résolution que `TimetableView.timelineVehicleStopIndex`.
        if usesGtfsTimelinePlacement {
            if let idx = gtfsTimelineVehicleStopIndex() {
                return min(max(0, idx), rows.count - 1)
            }
            // Projection indisponible ce tick : rester où le bus en est, sinon
            // l'icône saute au 1er arrêt et tout se « dé-grise ».
            return acquiredStopProgressIndex
        }
        let seqIdx = sequenceAnchorIndex().map { min(max(0, $0), rows.count - 1) }
        // Pause au départ : StopPointOrder / stop_sequence encore au 1er arrêt.
        // Une fois la course entamée, un feed qui repart à 0 (reset au terminus
        // d'une boucle) est du bruit : on ne redescend pas.
        if seqIdx == 0, acquiredStopProgressIndex == 0 { return 0 }
        if usesGpsTimelinePlacement, let idx = gpsTimelineStopIndex() {
            return min(max(0, idx), rows.count - 1)
        }
        if let seqIdx {
            return monotoneAnchorIndex(seqIdx)
        }
        if let gpsIdx = gpsTimelineStopIndex() {
            return min(max(0, gpsIdx), rows.count - 1)
        }
        return rows.firstIndex { $0.cell.date.timeIntervalSinceNow >= -30 } ?? rows.count
    }

    /// Horaires GTFS / positions `approx_` — pas le hub Cityway SDH.
    private var usesGtfsTimelinePlacement: Bool {
        usesGtfsSource && !usesCitywayVehicles && !isCurrentTripLiveGpsOverride
    }

    /// Position interpolée (réseau sans VehiclePosition GTFS-RT).
    private var isCurrentTripApproximate: Bool {
        currentTripVehicle?.isApproximatePosition == true
    }

    /// Cityway : l’icône suit le GPS, pas l’Order / Expected (retard API).
    /// Override admin : le GPS du téléphone, quel que soit le réseau.
    /// Hors Cityway : `TimetableView` (tracé + arrêt annoncé), pas un GPS libre.
    private var usesGpsTimelinePlacement: Bool {
        if isCurrentTripLiveGpsOverride { return true }
        if isCurrentTripApproximate { return false }
        return prefersCitywayDelays || usesCitywayVehicles
    }

    /// Version « index » de `advancedBusFloor` : un cran en arrière
    /// (Hôpital après Seuris, `STOPPED_AT` périmé) est du bruit. On ne suit
    /// un recul que s'il saute au moins 2 arrêts et n'est pas un homonyme.
    private func monotoneAnchorIndex(_ resolved: Int) -> Int {
        let last = max(0, timelineStops.count - 1)
        let clamped = min(max(0, resolved), last)
        let acquired = acquiredStopProgressIndex
        guard clamped < acquired else { return clamped }
        guard acquired - clamped >= 2 else { return acquired }
        if isEarlierLoopPassage(clamped, ahead: acquired) { return acquired }
        return clamped
    }

    /// Le GPS a recollé un arrêt qui est **redesservi** à hauteur de l'icône ou
    /// plus loin (Gambetta ×2, Juillet ×2) : c'est le tour précédent, pas un
    /// recul réel. Comparer les seuls index `recollé` / `icône` ne suffisait pas :
    /// la projection tombe souvent sur le segment voisin du 1er tour (Juillet₁
    /// alors que l'icône est à Gambetta₂), et l'icône remontait d'un tour.
    private func isEarlierLoopPassage(_ index: Int, ahead: Int) -> Bool {
        let stops = scheduledStopTimesForRealtime()
        guard stops.indices.contains(index) else { return false }
        let start = max(0, ahead - 1)
        guard start < stops.count else { return false }
        return (start..<stops.count).contains {
            CitywaySDHTimelineAnchor.areHomonymStops(stops[index], stops[$0])
        }
    }

    /// Dernier arrêt que le bus a atteint de façon acquise (partie entière du
    /// plancher). Tout ce qui est avant est derrière lui, définitivement.
    private var acquiredStopProgressIndex: Int {
        guard let floor = timelineBusFloor else { return 0 }
        return min(max(0, Int(floor.rounded(.down))), max(0, timelineStops.count - 1))
    }

    /// Index du 1er arrêt encore annoncé dans la `StopTimeList` Server R de
    /// cette course. Le SAE n'y laisse que les arrêts **restants** : ce qui
    /// précède est desservi, dans l'ordre du `StopPointOrder`, même si le tracé
    /// repasse ensuite devant le poteau. `nil` = pas de liste exploitable.
    private func citywayAnnouncedLimitIndex() -> Int? {
        let key = anchorCacheKey
        if cachedCitywayAnnouncedLimitKey == key { return cachedCitywayAnnouncedLimit }
        let limit = resolveCitywayAnnouncedLimitIndex()
        cachedCitywayAnnouncedLimitKey = key
        cachedCitywayAnnouncedLimit = limit
        return limit
    }

    private func resolveCitywayAnnouncedLimitIndex() -> Int? {
        guard isToday, prefersCitywayDelays || usesCitywayVehicles else { return nil }
        guard !isCurrentTripLiveGpsOverride else { return nil }
        guard let vehicle = currentTripVehicle,
              !stopTimeList(for: vehicle).isEmpty else { return nil }
        let rows = timelineStops
        guard rows.count > 1 else { return nil }
        guard let limit = rows.indices.first(where: { citywayStopTime(for: rows[$0]) != nil }),
              limit > 0 else { return nil }
        return limit
    }

    /// Arrêt retiré de la `StopTimeList` alors que son horaire est passé :
    /// desservi, quoi qu'en dise le GPS. Sur A1 TOHM le tracé revient à 39 m du
    /// poteau Hôpital après Seuris ; la proximité seule le rallumait « à
    /// l'arrêt » et l'ordre des arrêts n'était plus respecté.
    private func isServedByCitywaySequence(
        _ stop: LineScheduleTimelineStop,
        at index: Int
    ) -> Bool {
        guard let limit = citywayAnnouncedLimitIndex(), index < limit else { return false }
        guard hasReachedScheduledTime(stop) else { return false }
        guard hasIconReachedTimelineStop(index) else { return false }
        return !isBerthedAtTimelineStop(index)
    }

    /// Icône bus déjà à cet arrêt ou plus loin. La `StopTimeList` peut annoncer
    /// deux arrêts devant la position réelle (ligne B AXO : liste à Bas des Tufs
    /// alors que le bus est encore à Moulin à Vent) : un arrêt que l'icône n'a
    /// pas atteint n'est pas desservi.
    private func hasIconReachedTimelineStop(_ index: Int) -> Bool {
        guard let floor = timelineBusFloor else { return false }
        return Double(index) <= floor
    }

    /// Bus encore vraiment à quai à cet arrêt : `VehicleAtStop` Server R, GPS au
    /// poteau et icône qui n'a pas entamé le segment suivant. Le SAE retire
    /// parfois l'arrêt de la `StopTimeList` dès l'arrivée — sans cette garde on
    /// perdrait le « à l'arrêt » au lieu de corriger un poteau croisé au retour.
    private func isBerthedAtTimelineStop(_ index: Int) -> Bool {
        guard let vehicle = currentTripVehicle, isVehicleStopped(vehicle) else { return false }
        if let floor = timelineBusFloor, floor > Double(index) + 0.12 { return false }
        return isParkedAtTimelineStop(index, vehicle: vehicle, rows: timelineStops)
    }

    /// L'ancre ne peut pas rester sur un arrêt déjà retiré de la `StopTimeList` :
    /// icône, compteur de distance et grisé repartiraient en arrière. Plafonnée
    /// à un cran devant l'icône, sinon le compteur de distance saute l'arrêt
    /// que le bus vise vraiment (ligne B AXO).
    private func advancedPastServedStops(_ index: Int) -> Int {
        let rows = timelineStops
        guard rows.indices.contains(index),
              isServedByCitywaySequence(rows[index], at: index),
              let limit = citywayAnnouncedLimitIndex() else { return index }
        let bound = max(index, acquiredStopProgressIndex) + 1
        return min(limit, bound, rows.count - 1)
    }

    /// Plancher sticky : après Gambetta₁, ne plus chercher Gambetta₂ depuis l’index 0.
    private func timelineAnchorFloorIndex() -> Int {
        let rows = timelineStops
        guard !rows.isEmpty else { return 0 }
        guard let floor = timelineBusFloor else { return 0 }
        let index = Int(floor.rounded(.down))
        let target = floor - Double(index) < 0.001 ? index : index + 1
        return min(max(0, target), rows.count - 1)
    }

    private func gpsTimelineStopIndex() -> Int? {
        guard let vehicle = currentTripVehicle, let coord = vehicle.coordinate else { return nil }
        let stops = scheduledStopTimesForRealtime()
        guard !stops.isEmpty else { return nil }
        let floor = timelineAnchorFloorIndex()
        let list = isCurrentTripLiveGpsOverride ? [] : stopTimeList(for: vehicle)
        var idx: Int
        if let resolved = CitywaySDHTimelineAnchor.resolve(
            coordinate: coord,
            vehicleStatus: isCurrentTripLiveGpsOverride ? "IN_TRANSIT_TO" : vehicle.currentStatus,
            rawCitywayOrder: isCurrentTripLiveGpsOverride ? nil : vehicle.stopSequence,
            stopTimeList: list.isEmpty ? nil : list,
            stops: stops,
            minIndex: floor,
            networkId: route.networkId
        ) {
            idx = resolved.stopIndex
        } else if let gps = CitywaySDHTimelineAnchor.gpsNextStopIndex(
            coordinate: coord, stops: stops, minIndex: floor
        ) {
            idx = gps
        } else {
            return nil
        }
        let rows = timelineStops
        let acquired = acquiredStopProgressIndex
        // GPS encore collé au poteau précédent (Hôpital à 40 m) alors que le
        // segment visé est déjà Seuris → Marie Bray : ne pas redescendre.
        if idx > acquired,
           isParkedAtTimelineStop(idx - 1, vehicle: vehicle, rows: rows)
            || isStillAtTimelineStop(idx - 1, vehicle: vehicle, rows: rows) {
            idx -= 1
        }
        // SAE encore à un arrêt dont l’heure n’est pas due : ne pas sauter
        // (pause à quelques mètres du départ, StopTimeList encore au 1er arrêt).
        // Ne pas reculer vers un arrêt déjà acquis, ni vers le 1er homonyme.
        if !isCurrentTripLiveGpsOverride,
           let seq = sequenceAnchorIndex(), seq < idx, seq >= acquired, rows.indices.contains(seq) {
            if seq == 0 || !hasReachedScheduledTime(rows[seq]) {
                let homonym = stops.indices.contains(seq)
                    && stops.indices.contains(idx)
                    && CitywaySDHTimelineAnchor.areHomonymStops(stops[seq], stops[idx])
                if !homonym {
                    idx = seq
                }
            }
        }
        // Un `Expected` figé dans le passé garde le SAE sur un arrêt déjà quitté
        // (A1 TOHM : Seuris encore annoncé à 14:41 pour 14:37). Le tracé, lui,
        // sait que le bus roule vers Marie Bray : l'ancre suit.
        if let fix = currentTripShapeFix() {
            while idx < rows.count - 1, fix.hasPassed(stopIndex: idx) == true {
                idx += 1
            }
        }
        if isCurrentTripLiveGpsOverride {
            return monotoneAnchorIndex(idx)
        }
        return advancedPastServedStops(monotoneAnchorIndex(idx))
    }

    /// Même algorithme que `TimetableView.resolveTimelineVehicleStopIndex`.
    private func gtfsTimelineVehicleStopIndex() -> Int? {
        let vehicle = currentTripVehicle
        var hasher = Hasher()
        hasher.combine(vehicle?.id ?? "")
        hasher.combine(vehicle?.coordinate.map { Int(($0.latitude * 10_000).rounded()) } ?? 0)
        hasher.combine(vehicle?.coordinate.map { Int(($0.longitude * 10_000).rounded()) } ?? 0)
        hasher.combine(vehicle?.currentStatus ?? "")
        hasher.combine(vehicle?.stopSequence ?? -1)
        hasher.combine(vehicle?.stopId ?? "")
        hasher.combine(currentTrip?.id ?? -1)
        hasher.combine(timelineStops.count)
        hasher.combine(tripShapeMatcher != nil)
        hasher.combine(Int(currentTripShapeFix()?.offset ?? -1))
        hasher.combine(timelineBusFloor ?? -1)
        let key = hasher.finalize()
        if key == cachedGtfsVehicleStopKey { return cachedGtfsVehicleStopIndex }
        // `nil` = pas de position fiable ce tick : les appelants basculent sur
        // l'horaire, il ne faut donc pas le transformer en index.
        let idx = resolveGtfsTimelineVehicleStopIndex().map(monotoneAnchorIndex)
        cachedGtfsVehicleStopKey = key
        cachedGtfsVehicleStopIndex = idx
        return idx
    }

    private func resolveGtfsTimelineVehicleStopIndex() -> Int? {
        guard isToday, !currentTripCancelled else { return nil }
        let rows = timelineStops
        guard !rows.isEmpty,
              let vehicle = currentTripVehicle,
              !VehicleLastMovedStore.shouldDropFromMap(vehicle) else { return nil }

        if !gtfsTripHasStarted {
            guard let first = rows.first else { return nil }
            if vehicle.coordinate != nil, gtfsDistance(vehicle, to: first.stop) > 200 {
                return nil
            }
            return 0
        }

        let approximate = vehicle.isApproximatePosition
        if !approximate, let fix = currentTripShapeFix() {
            let shapeIdx = min(max(0, fix.nextStopIndex ?? (rows.count - 1)), rows.count - 1)
            if shapeIdx > 0, isParkedAtTimelineStop(shapeIdx - 1, vehicle: vehicle, rows: rows) {
                return shapeIdx - 1
            }
            if isParkedAtTimelineStop(shapeIdx, vehicle: vehicle, rows: rows) {
                return shapeIdx
            }
            return shapeIdx
        }
        // Tracé chargé mais projection absente ce tick : ne pas retomber sur
        // les droites entre arrêts (boucle / demi-tour).
        if !approximate, tripShapeMatcher != nil {
            return nil
        }

        let announced = gtfsAnnouncedStopIndexes(vehicle)
        if isVehicleStopped(vehicle), !announced.isEmpty {
            let candidate = announced.count == 1
                ? (gtfsIsStopValidByTime(at: announced[0]) ? announced[0] : nil)
                : gtfsBestStopByTime(announced)
            if let candidate, !gtfsVehicleHasLeftStop(vehicle, index: candidate) {
                return candidate
            }
        }

        let anchor = gtfsBestStopByTime(announced)
        if !approximate, vehicle.coordinate != nil, rows.count > 1 {
            if let anchor,
               let found = gtfsBestGpsSegmentEnd(
                   vehicle: vehicle,
                   stopRange: max(0, anchor - 2)...min(rows.count - 1, anchor + 1)
               ) {
                return found
            }
            let anchorIsPlausible: Bool = {
                guard let anchor else { return false }
                guard gtfsDistance(vehicle, to: rows[anchor].stop) <= 200 else { return false }
                return !gtfsVehicleHasLeftStop(vehicle, index: anchor)
            }()
            if !anchorIsPlausible,
               let found = gtfsBestGpsSegmentEnd(
                   vehicle: vehicle,
                   stopRange: 0...(rows.count - 1)
               ) {
                return found
            }
        }

        guard var target = anchor else { return nil }
        if !approximate {
            while target < rows.count - 1, gtfsVehicleHasLeftStop(vehicle, index: target) {
                target += 1
            }
        }
        return target
    }

    /// Départ théorique + retard trip, comme `TimetableView.isCurrentTripStarted`.
    private var gtfsTripHasStarted: Bool {
        guard let first = timelineStops.first else { return false }
        let delayMin: Int = {
            if isCurrentTripManuallyDelayed { return currentTripManualDelayMinutes }
            return realtimeTripDelay ?? 0
        }()
        var effective = first.cell.date.addingTimeInterval(Double(delayMin * 60))
        if let end = timelineStops.last?.cell.date, end > first.cell.date, effective > end {
            effective = end
        }
        return Date() >= effective
    }

    private func gtfsEffectiveDeparture(at idx: Int) -> Date? {
        guard let row = timelineStops[safe: idx] else { return nil }
        let delay = stopTimeDelay(for: row) ?? 0
        return row.cell.date.addingTimeInterval(Double(delay * 60))
    }

    private func gtfsIsStopValidByTime(at idx: Int) -> Bool {
        guard timelineStops.indices.contains(idx) else { return false }
        guard let dep = gtfsEffectiveDeparture(at: idx) else { return true }
        let minutes = dep.timeIntervalSinceNow / 60
        return minutes >= -15 && minutes <= 30
    }

    private func gtfsBestStopByTime(_ candidates: [Int]) -> Int? {
        guard candidates.count > 1 else { return candidates.first }
        struct Ranked {
            let idx: Int
            let isPast: Bool
            let gap: TimeInterval
            let isNearFuture: Bool
        }
        let now = Date()
        let ranked: [Ranked] = candidates.map { idx in
            guard let dep = gtfsEffectiveDeparture(at: idx) else {
                return Ranked(idx: idx, isPast: false, gap: .greatestFiniteMagnitude, isNearFuture: false)
            }
            let delta = dep.timeIntervalSince(now)
            let minutes = delta / 60
            return Ranked(
                idx: idx,
                isPast: delta < 0,
                gap: abs(delta),
                isNearFuture: minutes >= -5 && minutes <= 15
            )
        }
        if let near = ranked.filter({ $0.isNearFuture }).min(by: { $0.gap < $1.gap }) {
            return near.idx
        }
        if let future = ranked.filter({ !$0.isPast }).min(by: { $0.gap < $1.gap }) {
            return future.idx
        }
        if let past = ranked.filter({ $0.isPast }).min(by: { $0.gap < $1.gap }) {
            return past.idx
        }
        return candidates.first
    }

    private func gtfsAnnouncedStopIndexes(_ vehicle: ActiveVehiclePosition) -> [Int] {
        let rows = timelineStops
        if let stopId = gtfsFeedStopId(of: vehicle) {
            var exact: [Int] = []
            var loose: [Int] = []
            for (idx, row) in rows.enumerated() {
                if gtfsStopCode(row.stop, matches: stopId) {
                    exact.append(idx)
                } else {
                    let code = row.stop.code?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let needle = stopId.lowercased()
                    let candidate = code.lowercased()
                    if !code.isEmpty, candidate.contains(needle) || needle.contains(candidate) {
                        loose.append(idx)
                    }
                }
            }
            let matches = exact.isEmpty ? loose : exact
            if matches.count > 1, let seq = vehicle.stopSequence {
                let pinned = matches.filter { (rows[$0].stop.gtfsSequence ?? rows[$0].stop.order) == seq }
                if pinned.count == 1 { return pinned }
            }
            if !matches.isEmpty { return matches }
        }
        guard let seq = vehicle.stopSequence else { return [] }
        return rows.indices.filter { (rows[$0].stop.gtfsSequence ?? rows[$0].stop.order) == seq }
    }

    private func gtfsDistance(_ vehicle: ActiveVehiclePosition, to stop: CitywayScheduleStop) -> CLLocationDistance {
        guard let coord = vehicle.coordinate else { return .greatestFiniteMagnitude }
        return CLLocation(latitude: coord.latitude, longitude: coord.longitude)
            .distance(from: CLLocation(latitude: stop.latitude, longitude: stop.longitude))
    }

    private func gtfsVehicleHasLeftStop(_ vehicle: ActiveVehiclePosition, index: Int) -> Bool {
        let rows = timelineStops
        guard rows.indices.contains(index) else { return false }
        guard gtfsDistance(vehicle, to: rows[index].stop) > 120 else { return false }
        return gtfsHasLeftAlongRoute(vehicle, stopIndex: index)
    }

    private func gtfsHasLeftAlongRoute(_ vehicle: ActiveVehiclePosition, stopIndex: Int) -> Bool {
        if let passed = currentTripShapeFix()?.hasPassed(stopIndex: stopIndex) {
            return passed
        }
        let rows = timelineStops
        guard rows.indices.contains(stopIndex), stopIndex < rows.count - 1,
              let coord = vehicle.coordinate else { return false }
        let from = CLLocation(latitude: rows[stopIndex].stop.latitude, longitude: rows[stopIndex].stop.longitude)
        let to = CLLocation(
            latitude: rows[stopIndex + 1].stop.latitude,
            longitude: rows[stopIndex + 1].stop.longitude
        )
        let vehicleLoc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        let segment = from.distance(from: to)
        guard segment > 1 else { return false }
        let dFrom = vehicleLoc.distance(from: from)
        let dTo = vehicleLoc.distance(from: to)
        let past = (segment * segment + dFrom * dFrom - dTo * dTo) / (2 * segment)
        return past >= 15
    }

    private func gtfsBestGpsSegmentEnd(
        vehicle: ActiveVehiclePosition,
        stopRange: ClosedRange<Int>
    ) -> Int? {
        guard let coord = vehicle.coordinate else { return nil }
        let rows = timelineStops
        let vehicleLoc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        var candidates: [(end: Int, score: CLLocationDistance)] = []
        for i in stopRange.lowerBound..<stopRange.upperBound {
            guard rows.indices.contains(i), rows.indices.contains(i + 1) else { continue }
            if let dep = gtfsEffectiveDeparture(at: i + 1) {
                let minutes = dep.timeIntervalSinceNow / 60
                if minutes > 20 || minutes < -10 { continue }
            }
            let startLoc = CLLocation(latitude: rows[i].stop.latitude, longitude: rows[i].stop.longitude)
            let endLoc = CLLocation(latitude: rows[i + 1].stop.latitude, longitude: rows[i + 1].stop.longitude)
            let segment = startLoc.distance(from: endLoc)
            guard segment > 0 else { continue }
            let detour = vehicleLoc.distance(from: startLoc)
                + vehicleLoc.distance(from: endLoc)
                - segment
            if abs(detour) <= segment * 0.3 {
                candidates.append((i + 1, abs(detour)))
            }
        }
        guard !candidates.isEmpty else { return nil }
        let validByTime = candidates.filter { gtfsIsStopValidByTime(at: $0.end) }
        let pool = validByTime.isEmpty ? candidates : validByTime
        guard let best = pool.min(by: { $0.score < $1.score }) else { return nil }
        let sameSpot = pool.filter { gtfsIsSameStopLocation($0.end, best.end) }
        guard sameSpot.count > 1 else { return best.end }
        return gtfsBestStopByTime(sameSpot.map(\.end)) ?? best.end
    }

    private func gtfsIsSameStopLocation(_ lhs: Int, _ rhs: Int) -> Bool {
        if lhs == rhs { return true }
        let rows = timelineStops
        guard let a = rows[safe: lhs], let b = rows[safe: rhs] else { return false }
        if let ac = a.stop.code, let bc = b.stop.code, !ac.isEmpty, ac == bc { return true }
        return CLLocation(latitude: a.stop.latitude, longitude: a.stop.longitude)
            .distance(from: CLLocation(latitude: b.stop.latitude, longitude: b.stop.longitude)) < 120
    }

    private func gtfsVehicleIsInTransit(_ vehicle: ActiveVehiclePosition, target: Int) -> Bool {
        let status = vehicle.currentStatus?.uppercased() ?? ""
        if status.isEmpty { return target > 0 }
        if status.contains("IN_TRANSIT") || status.contains("INCOMING") { return true }
        return status == "0" || status == "2"
    }

    /// Progression icône : `TimetableView.busProgress(forTarget:)`.
    private func gtfsBusProgress(forTarget target: Int) -> Double? {
        guard isToday, !currentTripCancelled else { return nil }
        guard let vehicle = currentTripVehicle,
              !VehicleLastMovedStore.shouldDropFromMap(vehicle) else { return nil }
        let rows = timelineStops
        guard rows.indices.contains(target) else { return nil }

        if !gtfsTripHasStarted { return Double(target) }
        if isParkedAtTimelineStop(target, vehicle: vehicle, rows: rows) { return Double(target) }
        let stopped = isVehicleStopped(vehicle)
        if stopped, target == 0 { return 0 }
        guard gtfsVehicleIsInTransit(vehicle, target: target) || stopped, target > 0 else { return nil }
        let from = target - 1
        if rows[from].stop.order >= rows[target].stop.order { return nil }
        if !vehicle.isApproximatePosition, let progress = currentTripShapeFix()?.stopProgress {
            return min(max(progress, Double(from)), Double(target))
        }
        guard let coord = vehicle.coordinate else { return Double(from) + 0.5 }
        return Double(from) + gtfsTimelineSegmentProgress(from: from, to: target, coord: coord)
    }

    private func gtfsTimelineSegmentProgress(
        from: Int,
        to: Int,
        coord: CLLocationCoordinate2D
    ) -> Double {
        let rows = timelineStops
        guard let start = rows[safe: from], let end = rows[safe: to] else { return 0.5 }
        let vehicleLoc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        let startLoc = CLLocation(latitude: start.stop.latitude, longitude: start.stop.longitude)
        let endLoc = CLLocation(latitude: end.stop.latitude, longitude: end.stop.longitude)
        let segment = startLoc.distance(from: endLoc)
        guard segment > 0 else { return 0.5 }
        let fromStart = vehicleLoc.distance(from: startLoc)
        let toEnd = vehicleLoc.distance(from: endLoc)
        if abs(fromStart + toEnd - segment) <= segment * 0.1 {
            return max(0, min(1, fromStart / segment))
        }
        let past = (segment * segment + fromStart * fromStart - toEnd * toEnd) / (2 * segment)
        if past >= segment { return 1 }
        if past <= 0 { return 0 }
        return 0.5
    }

    /// Indexe les arrêts de la course sur le GeoJSON (Amétis) ou le shape GTFS.
    /// Même source que `RouteMapView.fetchTripShape` : JSON local KEOL si pas de `shape_id`.
    ///
    /// Indépendant de la source des horaires : un réseau servi par l'API Cityway
    /// (TOHM) a lui aussi un tracé — celui déjà dessiné sur la carte, via les
    /// géométries du bundle ou `fetchRouteShapes`. `TripShapeMatcher.best`
    /// refuse de lui-même un tracé qui ne colle pas aux arrêts, donc l'absence
    /// de tracé exploitable se traduit par `nil` et un repli sur les cordes.
    private func ensureTripShapeMatcher() {
        let rows = timelineStops
        guard let trip = currentTrip, rows.count >= 2 else { return }
        let key = tripShapeCacheKey(tripId: trip.id, stopCount: rows.count)
        if tripShapeMatcherKey == key { return }
        tripShapeTask?.cancel()
        tripShapeMatcherKey = key
        cachedShapeFix = nil
        cachedShapeFixKey = nil
        let coords: [CLLocationCoordinate2D?] = rows.map {
            CLLocationCoordinate2D(latitude: $0.stop.latitude, longitude: $0.stop.longitude)
        }
        if ManualNetworkShapes.usesManualShapes(networkId: route.networkId) {
            let shapes = ManualNetworkShapes.routeShapes(
                networkId: route.networkId,
                routeShortName: route.routeShortName ?? route.routeId
            )
            tripShapeMatcher = TripShapeMatcher.best(shapes: shapes, stops: coords)
            return
        }
        let gtfsId = currentGtfsShapeTripId()
        if let cached = tripShapePointsCache[gtfsId], !cached.isEmpty {
            tripShapeMatcher = TripShapeMatcher.best(shapes: cached, stops: coords)
            return
        }
        var fallback: [[CLLocationCoordinate2D]] = []
        if let geos = bundle?.geometries {
            for geo in geos.values {
                fallback.append(contentsOf: geo.polylines.filter { $0.count >= 2 })
            }
        }
        if LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) {
            let resolved = IDFMEstimatedVehicleShape.resolve(shapes: fallback, stops: coords)
            idfmShapeIsApproximate = resolved?.isApproximate ?? true
            tripShapeMatcher = resolved?.matcher
        } else {
            idfmShapeIsApproximate = false
            tripShapeMatcher = TripShapeMatcher.best(shapes: fallback, stops: coords)
        }
        loadTripShapeMatcherAsync(key: key, tripId: gtfsId, coords: coords)
    }

    private func tripShapeCacheKey(tripId: Int, stopCount: Int) -> String {
        let base = "\(tripId)|\(stopCount)"
        // The same course can be refreshed with a different branch/shape.
        guard LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) else { return base }
        return "\(base)|\(citywayDirection)|\(scheduleVersion)|\(idfmNativeVersion)"
    }

    private func loadTripShapeMatcherAsync(
        key: String,
        tripId: String,
        coords: [CLLocationCoordinate2D?]
    ) {
        guard !LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) else { return }
        tripShapeTask = Task { [weak self] in
            guard let self else { return }
            let shapes: [[CLLocationCoordinate2D]]
            if GTFSAppSource.isEnabled(networkId: self.route.networkId) {
                shapes = (try? await GTFSAppDataService.shared.tripShapes(
                    networkId: self.route.networkId, tripId: tripId
                )) ?? []
            } else {
                shapes = await SupabaseService.shared.fetchTripShape(
                    networkId: self.route.networkId,
                    tripId: tripId,
                    routeId: self.route.routeId,
                    routeShortName: self.route.routeShortName
                )
            }
            guard !Task.isCancelled, self.tripShapeMatcherKey == key else { return }
            if self.tripShapePointsCache.count > 8 { self.tripShapePointsCache = [:] }
            if !tripId.isEmpty { self.tripShapePointsCache[tripId] = shapes }
            if let matcher = TripShapeMatcher.best(shapes: shapes, stops: coords) {
                self.tripShapeMatcher = matcher
            }
            self.cachedShapeFix = nil
            self.cachedShapeFixKey = nil
            self.cachedTimelineRowSignature = nil
            self.updateBusRailProgress()
        }
    }

    private func currentGtfsShapeTripId() -> String {
        if let trip = currentTrip, let id = gtfsTripIdByInt[trip.id], !id.isEmpty {
            return id
        }
        if let id = resolvedGtfsTripId, !id.isEmpty { return id }
        return currentTripVehicle?.tripId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// Tolérance autour de l'abscisse déduite de l'horaire. Un bus dérive de
    /// quelques centaines de mètres sur son horaire sans que ce soit un autre
    /// passage ; deux passages ambigus sur une boucle sont distants de plusieurs
    /// kilomètres. La marge tranche donc sans rigidifier la progression.
    ///
    /// Plus large vers l'arrière : quand le SAE ne fournit aucun retard, un bus
    /// en retard se retrouve derrière son horaire, et c'est bien plus fréquent
    /// qu'un bus en avance.
    private static let scheduleExpectationEarlySlackMeters: CLLocationDistance = 1_200
    private static let scheduleExpectationLateSlackMeters: CLLocationDistance = 1_800

    /// Abscisse attendue d'après l'horaire, pour départager deux projections
    /// géométriquement équivalentes quand aucune position n'a été mémorisée.
    ///
    /// Sur une boucle (A2 TOHM, boucle de Sarron) la même rue est parcourue à
    /// l'aller et au retour : le match libre retient le premier passage, donc à
    /// l'ouverture de la fiche le bus repartait au début de la course alors
    /// qu'il rentrait de Grégoire. L'horaire, lui, est sans ambiguïté.
    ///
    /// Jamais de plancher dur : ce n'est qu'une estimation, elle pénalise le
    /// score sans exclure un candidat. Le retard est repris par arrêt pour que
    /// l'estimation suive un bus en avance ou en retard. `realtimeDelay` est
    /// hors de portée ici : son repli course-entière lit l'ancre, qui dépend de
    /// cette projection.
    private func scheduleShapeExpectation(
        _ matcher: TripShapeMatcher,
        now: Date = Date()
    ) -> TripShapeMatcher.Expectation? {
        guard isToday, !currentTripCancelled else { return nil }
        let rows = timelineStops
        guard rows.count == matcher.stopCount else { return nil }
        var previous: (offset: CLLocationDistance, date: Date)?
        for (index, row) in rows.enumerated() {
            guard let offset = matcher.stopOffsets[index] else { continue }
            let delay = stopTimeDelay(for: row) ?? row.cell.delayMinutes ?? 0
            let date = row.cell.date.addingTimeInterval(Double(delay * 60))
            guard date <= now else {
                // Premier arrêt encore à venir : le bus est entre lui et le
                // précédent. Course pas commencée = rien à départager.
                guard let previous else { return nil }
                let span = date.timeIntervalSince(previous.date)
                let ratio = span > 1
                    ? min(1, max(0, now.timeIntervalSince(previous.date) / span))
                    : 0
                return scheduleExpectation(
                    at: previous.offset + (offset - previous.offset) * ratio
                )
            }
            previous = (offset, date)
        }
        guard let previous else { return nil }
        return scheduleExpectation(at: previous.offset)
    }

    private func scheduleExpectation(
        at offset: CLLocationDistance
    ) -> TripShapeMatcher.Expectation {
        TripShapeMatcher.Expectation(
            offset: offset,
            forwardSlack: Self.scheduleExpectationEarlySlackMeters,
            backwardSlack: Self.scheduleExpectationLateSlackMeters
        )
    }

    /// Projection du bus sur le **tracé réel** de la course.
    ///
    /// Le seul prérequis est un tracé qui colle aux arrêts, quelle que soit la
    /// source des horaires : la corde arrêt→arrêt ne suit pas la route sur un
    /// aller-retour, et la projection y reste collée au poteau déjà quitté
    /// (A1 TOHM, icône figée sur Seuris pendant tout le segment vers Marie Bray).
    private func currentTripShapeFix() -> TripShapeFix? {
        guard !isCurrentTripApproximate,
              let matcher = tripShapeMatcher,
              matcher.stopCount == timelineStops.count,
              let vehicle = currentTripVehicle,
              let coord = vehicle.coordinate else {
            cachedShapeFix = nil
            cachedShapeFixKey = nil
            return nil
        }
        let tripId = tripShapeProgressKey()
        var hasher = Hasher()
        hasher.combine(vehicle.id)
        hasher.combine(Int((coord.latitude * 10_000).rounded()))
        hasher.combine(Int((coord.longitude * 10_000).rounded()))
        hasher.combine(tripId)
        hasher.combine(matcher.stopCount)
        let key = hasher.finalize()
        if key == cachedShapeFixKey { return cachedShapeFix }
        // L'historique est la meilleure attente : il porte le plancher des
        // arrêts réellement longés. À froid il n'existe pas — l'horaire évite
        // alors de repartir au premier passage d'une boucle.
        let expected = matcher.expectation(vehicleKey: vehicle.globalMapKey, tripId: tripId)
            ?? scheduleShapeExpectation(matcher)
        let fix = matcher.fix(for: coord, expected: expected)
        cachedShapeFixKey = key
        cachedShapeFix = fix
        return fix
    }

    /// Clé du magasin d'abscisses, à ne pas confondre avec celle du tracé.
    ///
    /// Elle doit rester **stable** sur toute la vie de la course :
    /// `currentGtfsShapeTripId()` renvoie l'identifiant de course Cityway puis
    /// le `trip_id` GTFS dès que la résolution asynchrone aboutit, et l'abscisse
    /// mémorisée avant la bascule devenait introuvable après. C'est au retour
    /// sur la fiche que ça compte : la vue repart sans plancher, donc la
    /// première projection fait foi pour tout le reste de la course.
    ///
    /// Le `tripId` du flux est préféré au numéro de course interne : c'est le
    /// repli utilisé par la carte, qui partage ce magasin.
    private func tripShapeProgressKey() -> String {
        if let trip = currentTrip, let id = gtfsTripIdByInt[trip.id], !id.isEmpty { return id }
        let feed = currentTripVehicle?.tripId?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !feed.isEmpty { return feed }
        return currentTrip.map { String($0.id) } ?? ""
    }

    /// Mémorise l'abscisse pour armer le plancher anti-recul : sans elle le
    /// match libre peut retomber sur l'aller d'un aller-retour, et un retour sur
    /// la fiche ligne replaçait le bus au début de la course.
    private func rememberGtfsShapeProgress() {
        guard let vehicle = currentTripVehicle else { return }
        let tripId = tripShapeProgressKey()
        guard !tripId.isEmpty, let fix = currentTripShapeFix() else { return }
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

    /// Arrêt à quai : GTFS-RT uniquement si le feed dit `STOPPED_AT` (KEOL n’a
    /// souvent pas de `stop_sequence`). On n’invente jamais le statut par GPS.
    /// Cityway : on ignore un `STOPPED_AT` SAE coincé sur un arrêt déjà passé.
    func resolvedAtStopIndex() -> Int? {
        let key = anchorCacheKey
        if cachedAtStopIndexKey == key { return cachedAtStopIndex }
        let index = monotoneAtStopIndex(resolveAtStopIndex())
        cachedAtStopIndexKey = key
        cachedAtStopIndex = index
        return index
    }

    /// Un « à l'arrêt » derrière la progression déjà acquise = SAE coincé sur un
    /// arrêt déjà desservi (Hôpital rallumé alors que le bus est à Seuris).
    /// On répond « en transit » : l'arrêt reste grisé, l'icône continue.
    private func monotoneAtStopIndex(_ resolved: Int?) -> Int? {
        guard let resolved else { return nil }
        guard resolved >= acquiredStopProgressIndex else { return nil }
        if let floor = timelineBusFloor, floor > Double(resolved) + 0.12 {
            return nil
        }
        let rows = timelineStops
        if rows.indices.contains(resolved),
           isServedByCitywaySequence(rows[resolved], at: resolved) {
            return nil
        }
        return resolved
    }

    private func resolveAtStopIndex() -> Int? {
        guard let vehicle = currentTripVehicle else { return nil }
        let rows = timelineStops
        if usesGtfsSource, !usesCitywayVehicles {
            return gtfsFeedAtStopIndex(vehicle: vehicle, rows: rows)
        }
        if usesGpsTimelinePlacement {
            guard let idx = gpsTimelineStopIndex() else { return nil }
            let acquired = acquiredStopProgressIndex
            if isParkedAtTimelineStop(idx, vehicle: vehicle, rows: rows) { return idx }
            if idx > acquired, isParkedAtTimelineStop(idx - 1, vehicle: vehicle, rows: rows) {
                return idx - 1
            }
            if let seq = sequenceAnchorIndex(),
               seq >= acquired,
               isParkedAtTimelineStop(seq, vehicle: vehicle, rows: rows) {
                return seq
            }
            return nil
        }
        guard let resolved = timelineVehicleAnchor() else { return nil }
        let status = resolved.currentStatus.uppercased()
        guard status.contains("STOPPED_AT") || status == "STOPPED" || status == "1" else {
            return nil
        }
        return resolved.stopIndex
    }

    /// `true` seulement si le VehiclePosition GTFS-RT / SIRI porte `STOPPED_AT`.
    /// Champ absent / `IN_TRANSIT_TO` / `INCOMING_AT` → pas à quai.
    private func isVehicleStopped(_ vehicle: ActiveVehiclePosition) -> Bool {
        Self.gtfsRtStatusIsStopped(vehicle.currentStatus)
    }

    static func gtfsRtStatusIsStopped(_ raw: String?) -> Bool {
        let status = raw?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        guard !status.isEmpty else { return false }
        return status.contains("STOPPED_AT") || status == "STOPPED" || status == "1"
    }

    /// « à l'arrêt » dès que le VehiclePosition GTFS-RT / SIRI dit `STOPPED_AT`.
    /// KEOL n’a souvent ni `stop_sequence` ni un `stopId` utilisable (`"80"` =
    /// id réseau) : on choisit l’arrêt GPS le plus proche, sans veto de distance.
    private func gtfsFeedAtStopIndex(
        vehicle: ActiveVehiclePosition,
        rows: [LineScheduleTimelineStop]
    ) -> Int? {
        guard isVehicleStopped(vehicle), !rows.isEmpty else { return nil }

        let target = gtfsTimelineVehicleStopIndex()
        let floor = acquiredStopProgressIndex

        if vehicle.coordinate != nil {
            if let idx = gtfsNearestTimelineStopIndex(
                vehicle: vehicle,
                rows: rows,
                maxMeters: .greatestFiniteMagnitude,
                fromIndex: floor
            ) {
                return idx
            }
            if let idx = gtfsNearestTimelineStopIndex(
                vehicle: vehicle,
                rows: rows,
                maxMeters: .greatestFiniteMagnitude
            ) {
                return idx
            }
        }

        let stops = scheduledStopTimesForRealtime()
        if let announced = gtfsAnnouncedStopIndex(vehicle: vehicle, stops: stops, rows: rows),
           rows.indices.contains(announced) {
            return announced
        }
        if let seq = vehicle.stopSequence,
           let i = rows.firstIndex(where: { ($0.stop.gtfsSequence ?? $0.stop.order) == seq }) {
            return i
        }
        if let target, rows.indices.contains(target) { return target }
        return min(floor, rows.count - 1)
    }

    private func gtfsNearestTimelineStopIndex(
        vehicle: ActiveVehiclePosition,
        rows: [LineScheduleTimelineStop],
        maxMeters: CLLocationDistance,
        fromIndex: Int = 0
    ) -> Int? {
        guard let coord = vehicle.coordinate else { return nil }
        let loc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        var best: (idx: Int, dist: CLLocationDistance)?
        let start = min(max(0, fromIndex), rows.count)
        for i in start..<rows.count {
            let d = loc.distance(
                from: CLLocation(latitude: rows[i].stop.latitude, longitude: rows[i].stop.longitude)
            )
            guard d <= maxMeters else { continue }
            if best.map({ d < $0.dist }) ?? true {
                best = (i, d)
            }
        }
        return best?.idx
    }

    /// Prochain arrêt SAE uniquement : `StopPointOrder` / `stop_sequence`.
    /// Repli sans GPS (GTFS-RT / SIRI, ou Cityway sans coordonnée).
    private func sequenceAnchorIndex() -> Int? {
        timelineVehicleAnchor()?.stopIndex
    }

    private func citywayTimelineAnchor() -> CitywaySDHTimelineAnchor.Resolved? {
        timelineVehicleAnchor()
    }

    private func timelineVehicleAnchor() -> CitywaySDHTimelineAnchor.Resolved? {
        guard isToday, let vehicle = currentTripVehicle else {
            cachedTimelineAnchor = nil
            cachedTimelineAnchorKey = nil
            return nil
        }
        let rows = timelineStops
        guard !rows.isEmpty else { return nil }
        let cityway = prefersCitywayDelays || usesCitywayVehicles
        let list = cityway ? stopTimeList(for: vehicle) : []
        let next = list.first
        var hasher = Hasher()
        hasher.combine(vehicle.id)
        hasher.combine(vehicle.coordinate.map { Int(($0.latitude * 10_000).rounded()) } ?? 0)
        hasher.combine(vehicle.coordinate.map { Int(($0.longitude * 10_000).rounded()) } ?? 0)
        hasher.combine(vehicle.currentStatus ?? "")
        hasher.combine(vehicle.stopSequence ?? -1)
        hasher.combine(next?.stopPointOrder ?? -1)
        hasher.combine(currentTrip?.id ?? -1)
        hasher.combine(rows.count)
        let key = hasher.finalize()
        if key == cachedTimelineAnchorKey { return cachedTimelineAnchor }

        let stops = scheduledStopTimesForRealtime()
        guard let idx = announcedTimelineStopIndex(vehicle: vehicle, list: list, stops: stops, rows: rows),
              rows.indices.contains(idx) else {
            cachedTimelineAnchorKey = key
            cachedTimelineAnchor = nil
            return nil
        }
        let mapped = stops.indices.contains(idx) ? stops[idx] : nil
        let parked = isParkedAtTimelineStop(idx, vehicle: vehicle, rows: rows)
        let status: String
        if usesGtfsSource, !usesCitywayVehicles {
            if isVehicleStopped(vehicle) {
                status = "STOPPED_AT"
            } else if let raw = vehicle.currentStatus?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !raw.isEmpty {
                status = raw
            } else {
                status = "IN_TRANSIT_TO"
            }
        } else {
            status = parked ? "STOPPED_AT" : "IN_TRANSIT_TO"
        }
        let resolved = CitywaySDHTimelineAnchor.Resolved(
            stopId: mapped?.stopId ?? String(rows[idx].stop.id),
            stopSequence: mapped?.stopSequence ?? rows[idx].stop.gtfsSequence ?? rows[idx].stop.order,
            currentStatus: status,
            stopIndex: idx
        )
        cachedTimelineAnchorKey = key
        cachedTimelineAnchor = resolved
        return resolved
    }

    /// Prochain arrêt annoncé par le feed, mappé sur la timeline.
    /// Cityway : StopTimeList / `StopPointOrder`. GTFS-RT / SIRI : `stop_sequence`.
    private func announcedTimelineStopIndex(
        vehicle: ActiveVehiclePosition,
        list: [CitywaySDHStopTime],
        stops: [StopTimeEntry],
        rows: [LineScheduleTimelineStop]
    ) -> Int? {
        func mapped(_ order: Int?, next: CitywaySDHStopTime?) -> Int? {
            if !stops.isEmpty,
               let idx = CitywaySDHTimelineAnchor.mapCitywayNextIndex(
                rawOrder: order,
                next: next,
                stops: stops,
                gtfsSequences: Set(stops.compactMap(\.stopSequence)),
                floorIndex: timelineAnchorFloorIndex(),
                networkId: route.networkId
               ) {
                return idx
            }
            if let order {
                let floor = timelineAnchorFloorIndex()
                if let i = rows.indices.first(where: {
                    $0 >= floor && (rows[$0].stop.gtfsSequence ?? rows[$0].stop.order) == order
                }) {
                    return i
                }
                if let i = rows.firstIndex(where: { ($0.stop.gtfsSequence ?? $0.stop.order) == order }) {
                    return i
                }
            }
            return nil
        }
        let fromList = mapped(list.first?.stopPointOrder, next: list.first)
        let fromSeq = mapped(vehicle.stopSequence, next: nil)
        let fromStopId = usesGtfsSource
            ? gtfsAnnouncedStopIndex(vehicle: vehicle, stops: stops, rows: rows)
            : nil
        let feed: Int? = {
            switch (fromList, fromSeq) {
            case let (a?, b?): return max(a, b)
            case let (a?, nil): return a
            case let (nil, b?): return b
            case (nil, nil): return nil
            }
        }()
        switch (feed, fromStopId) {
        case let (a?, b?):
            // `stop_id` GTFS-RT = arrêt courant / visé. Ne pas avancer au-delà
            // si `stop_sequence` a déjà sauté à l’arrêt suivant.
            return min(a, b)
        case let (a?, nil): return a
        case let (nil, b?): return b
        case (nil, nil): return nil
        }
    }

    private func gtfsAnnouncedStopIndex(
        vehicle: ActiveVehiclePosition,
        stops: [StopTimeEntry],
        rows: [LineScheduleTimelineStop]
    ) -> Int? {
        guard let sid = gtfsFeedStopId(of: vehicle) else { return nil }
        if let i = rows.firstIndex(where: { gtfsStopCode($0.stop, matches: sid) }) {
            return i
        }
        return stops.firstIndex { stop in
            guard let stopId = stop.stopId, !stopId.isEmpty else { return false }
            return stopId == sid || stopId.hasSuffix(sid) || sid.hasSuffix(stopId)
        }
    }

    /// `stopId` du VehiclePosition, en ignorant l’id réseau Instant System (KEOL `"80"`).
    private func gtfsFeedStopId(of vehicle: ActiveVehiclePosition) -> String? {
        let sid = vehicle.stopId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !sid.isEmpty else { return nil }
        if let source = InstantSystemNetworkSource.source(forTumNetworkId: route.networkId),
           sid == String(source.networkId) {
            return nil
        }
        return sid
    }

    private func gtfsStopCode(_ stop: CitywayScheduleStop, matches sid: String) -> Bool {
        let code = stop.code?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !code.isEmpty else { return false }
        if code == sid { return true }
        // KEOL envoie `stopId: "80"` : un suffixe numérique collerait trop d’arrêts.
        if sid.count <= 4, sid.allSatisfy(\.isNumber) {
            if let last = code.split(separator: ":").last, last == sid { return true }
            return code == String(stop.id) || String(stop.id) == sid
        }
        return code.hasSuffix(sid) || sid.hasSuffix(code)
    }

    private func isParkedAtTimelineStop(
        _ index: Int,
        vehicle: ActiveVehiclePosition,
        rows: [LineScheduleTimelineStop]
    ) -> Bool {
        guard rows.indices.contains(index) else { return false }
        let stop = rows[index].stop
        guard let coord = vehicle.coordinate else {
            if vehicleHasLeftTimelineStop(index, vehicle: vehicle, rows: rows) { return false }
            return isVehicleStopped(vehicle)
        }
        let loc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        let d = loc.distance(from: CLLocation(latitude: stop.latitude, longitude: stop.longitude))
        if index + 1 < rows.count {
            let next = rows[index + 1].stop
            let toward = loc.distance(from: CLLocation(latitude: next.latitude, longitude: next.longitude))
            if toward + 20 < d { return false }
        }
        // Pause avant départ : quelques mètres le long du segment ≠ déjà parti.
        if index == 0, d <= 100, !hasReachedScheduledTime(rows[index]) {
            return true
        }
        if vehicleHasLeftTimelineStop(index, vehicle: vehicle, rows: rows) { return false }
        if d < 40 { return true }
        if isVehicleStopped(vehicle) && d <= 80 { return true }
        return false
    }

    func isBusAtStop(at index: Int) -> Bool {
        resolvedAtStopIndex() == index
    }

    func realtimeDelay(for stop: LineScheduleTimelineStop) -> Int? {
        if LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) {
            guard let call = idfmPrimCall(for: stop), call.isCancelled != true else { return nil }
            return IDFMLineRealtimeOverlay.delay(call)
        }
        if currentTripCancelled { return nil }
        if isTimelineStopCanceled(stop) { return nil }
        if isCurrentTripLiveGpsOverride, let delay = gpsOverrideDelayMinutes() {
            return delay
        }
        if isCurrentTripManuallyDelayed { return currentTripManualDelayMinutes }
        guard isToday else { return nil }
        if let delay = stopTimeDelay(for: stop) { return delay }
        if prefersCitywayDelays || usesCitywayVehicles {
            if isCurrentTripVehicleConnected, let tripDelay = tripWideDelayMinutes() {
                return tripDelay
            }
            return stop.cell.delayMinutes
        }
        if usesGtfsSource, let realtimeTripDelay { return realtimeTripDelay }
        if isCurrentTripVehicleConnected, let tripDelay = tripWideDelayMinutes() {
            return tripDelay
        }
        return stop.cell.delayMinutes
    }

    private func stopTimeDelay(for stop: LineScheduleTimelineStop) -> Int? {
        if LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) { return realtimeDelay(for: stop) }
        if prefersCitywayDelays || usesCitywayVehicles {
            if let st = citywayStopTime(for: stop), st.isCancelled != true {
                if let aimed = st.aimedDate, let expected = st.expectedDate {
                    let delay = Int((expected.timeIntervalSince(aimed) / 60.0).rounded())
                    if abs(delay) <= 120 { return delay }
                }
                if let expected = st.expectedDate {
                    let delay = Int((expected.timeIntervalSince(stop.cell.date) / 60.0).rounded())
                    if abs(delay) <= 120 { return delay }
                }
            }
            return stop.cell.delayMinutes
        }
        if usesGtfsSource {
            return gtfsStopDelay(for: stop)
        }
        guard let st = citywayStopTime(for: stop), st.isCancelled != true else {
            return stop.cell.delayMinutes
        }
        if let aimed = st.aimedDate, let expected = st.expectedDate {
            let delay = Int((expected.timeIntervalSince(aimed) / 60.0).rounded())
            if abs(delay) <= 120 { return delay }
        }
        if let expected = st.expectedDate {
            let delay = Int((expected.timeIntervalSince(stop.cell.date) / 60.0).rounded())
            if abs(delay) <= 120 { return delay }
        }
        return stop.cell.delayMinutes
    }

    private func gtfsStopDelay(for stop: LineScheduleTimelineStop) -> Int? {
        if let delay = realtimeStopDelaysBySequence[stop.stop.gtfsSequence ?? stop.stop.order] { return delay }
        let code = stop.stop.code?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !code.isEmpty {
            if let delay = realtimeStopDelaysByStopId[code] { return delay }
            if let delay = realtimeStopDelaysByStopId.first(where: { key, _ in
                SupabaseService.tripIdsMatch(key, code)
            })?.value {
                return delay
            }
        }
        return realtimeStopDelaysByStopId[String(stop.stop.id)]
    }

    private func tripWideDelayMinutes() -> Int? {
        let key = anchorCacheKey
        if cachedTripWideDelayKey == key { return cachedTripWideDelay }
        let delay = resolveTripWideDelayMinutes()
        cachedTripWideDelayKey = key
        cachedTripWideDelay = delay
        return delay
    }

    private func resolveTripWideDelayMinutes() -> Int? {
        if isCurrentTripLiveGpsOverride { return gpsOverrideDelayMinutes() }
        guard let vehicle = currentTripVehicle else { return nil }
        let list = stopTimeList(for: vehicle)
        let now = Date()
        let upcoming = list.first { st in
            if st.isCancelled == true { return false }
            guard let date = st.expectedDate ?? st.aimedDate else { return true }
            return date.timeIntervalSince(now) > -60
        }
        for st in [upcoming].compactMap({ $0 }) + list {
            if st.isCancelled == true { continue }
            if let aimed = st.aimedDate, let expected = st.expectedDate {
                let delay = Int((expected.timeIntervalSince(aimed) / 60.0).rounded())
                if abs(delay) <= 120 { return delay }
            }
        }
        let rows = timelineStops
        let start = min(max(vehicleAnchorIndex, 0), max(0, rows.count - 1))
        for idx in start..<rows.count {
            if let delay = stopTimeDelay(for: rows[idx]) { return delay }
        }
        return nil
    }

    private func gpsOverrideDelayMinutes() -> Int? {
        guard isToday, isCurrentTripLiveGpsOverride else { return nil }
        let rows = timelineStops
        guard !rows.isEmpty else { return nil }
        let progress = rawBusTimelineProgress()
            ?? Double(min(max(vehicleAnchorIndex, 0), rows.count - 1))
        let clamped = min(max(progress, 0), Double(rows.count - 1))
        let idx = min(Int(clamped.rounded(.down)), rows.count - 1)
        let frac = clamped - Double(idx)
        let scheduled: Date
        if frac < 0.12 || idx + 1 >= rows.count {
            scheduled = rows[idx].cell.date
        } else {
            let t0 = rows[idx].cell.date.timeIntervalSince1970
            let t1 = rows[idx + 1].cell.date.timeIntervalSince1970
            scheduled = Date(timeIntervalSince1970: t0 + (t1 - t0) * frac)
        }
        let minutes = Int((Date().timeIntervalSince(scheduled) / 60.0).rounded())
        if minutes == 0 { return 0 }
        return min(max(minutes, -180), 180)
    }

    func distanceLabel(for stop: LineScheduleTimelineStop, at index: Int) -> String? {
        guard isToday, isCurrentTripVehicleConnected else { return nil }
        if isBusAtStop(at: index) { return nil }
        guard index >= timelinePassedLimit else { return nil }
        guard let meters = oneWayDistanceMeters(to: stop, at: index) else { return nil }
        if meters < 1000 {
            return "\(Int(meters.rounded())) m"
        }
        return String(format: "%.1f km", meters / 1000)
    }

    func isStopPassed(_ stop: LineScheduleTimelineStop, at index: Int) -> Bool {
        guard isToday else { return false }
        if LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) {
            if let sample = busRail.idfmSample {
                return index < sample.passedStopCount
            }
            let expected = idfmPrimCall(for: stop).flatMap(IDFMLineRealtimeOverlay.expectedDate)
            return (expected ?? stop.cell.date).timeIntervalSinceNow < -30
        }
        if (selectedDepotLegProgress ?? 0) > 0 { return true }
        if isCurrentTripManuallyDelayed {
            return stop.cell.date.addingTimeInterval(Double(currentTripManualDelayMinutes * 60)).timeIntervalSinceNow < -30
        }
        // Jamais griser devant l'icône : le prochain arrêt annoncé par le SAE
        // peut être deux crans plus loin que la position réelle, et l'ancre
        // grisait alors tout ce qui la précède (ligne B AXO : Delacroix grisé
        // alors que le bus est encore à Moulin à Vent). Plancher inconnu =
        // aucune position acquise : on laisse l'horaire décider.
        if isCurrentTripVehicleConnected, let floor = timelineBusFloor, Double(index) > floor {
            return false
        }
        // Invariant : un arrêt strictement derrière la progression déjà acquise
        // est desservi, quoi qu'en disent le GPS ou le SAE. Deux poteaux proches
        // suffisaient sinon à faire repasser un arrêt en temps réel (Hôpital
        // rallumé « à l'arrêt » alors que le bus était à Seuris).
        if isCurrentTripVehicleConnected, index < acquiredStopProgressIndex {
            return true
        }
        // Le SAE ne l'annonce plus et son horaire est passé : desservi. Sinon un
        // tracé qui revient sur ses pas (A1 TOHM : Hôpital à 39 m alors que le
        // bus vise Seuris) rallume l'arrêt par simple proximité GPS.
        if isCurrentTripVehicleConnected, isServedByCitywaySequence(stop, at: index) {
            return true
        }
        if isCurrentTripVehicleConnected,
           let vehicle = currentTripVehicle,
           !VehicleLastMovedStore.shouldDropFromMap(vehicle),
           isWaitingAtTimelineStop(index, vehicle: vehicle, rows: timelineStops) {
            return false
        }
        if usesGtfsTimelinePlacement {
            if isCurrentTripVehicleConnected,
               let vehicle = currentTripVehicle,
               !VehicleLastMovedStore.shouldDropFromMap(vehicle),
               let target = gtfsTimelineVehicleStopIndex() {
                if resolvedAtStopIndex() == index { return false }
                if index < target,
                   timelineStops.indices.contains(target),
                   Self.isSamePhysicalStop(stop.stop, timelineStops[target].stop) {
                    return true
                }
                // Uniquement l’arrêt courant / déjà derrière : sinon une boucle
                // (Gambetta ×2, même GPS) « quitte » Stephenson/Gare trop tôt.
                if index <= target,
                   vehicleHasLeftTimelineStop(index, vehicle: vehicle, rows: timelineStops) {
                    return true
                }
                if target == 0 { return false }
                let rows = timelineStops
                let parked = isParkedAtTimelineStop(target, vehicle: vehicle, rows: rows)
                let stopSeq = stop.stop.order
                let targetSeq = rows[safe: target]?.stop.order ?? target
                if parked { return stopSeq < targetSeq }
                if let prevSeq = rows[safe: target - 1]?.stop.order {
                    return stopSeq <= prevSeq
                }
                return index <= target - 1
            }
            if isCurrentTripVehicleConnected {
                if let delay = realtimeDelay(for: stop) {
                    return stop.cell.date.addingTimeInterval(Double(delay * 60)).timeIntervalSinceNow < -30
                }
                return stop.cell.date.timeIntervalSinceNow < -30
            }
        }
        if isCurrentTripVehicleConnected {
            if resolvedAtStopIndex() == index { return false }
            let rows = timelineStops
            let target = vehicleAnchorIndex
            // Même poteau plus tard (Gambetta₂) : le 1er passage est derrière,
            // même si le GPS est encore « collé » au 1er (même coordonnées).
            if index < target,
               rows.indices.contains(target),
               Self.isSamePhysicalStop(rows[index].stop, rows[target].stop) {
                return true
            }
            if let vehicle = currentTripVehicle,
               isStillAtTimelineStop(index, vehicle: vehicle, rows: rows) {
                return false
            }
            // Déjà repartí (~15 m) : griser CET arrêt, pas ceux encore devant
            // (boucle Gambetta₁ = Gambetta₂ au GPS → faux « passé » au milieu).
            if let vehicle = currentTripVehicle,
               index <= target,
               vehicleHasLeftTimelineStop(index, vehicle: vehicle, rows: rows) {
                return true
            }
            // Cityway : encore dans StopTimeList (arrêts restants) → pas desservi.
            if prefersCitywayDelays || usesCitywayVehicles {
                if let st = citywayStopTime(for: stop), st.isCancelled != true {
                    return false
                }
                if let vehicle = currentTripVehicle {
                    let list = stopTimeList(for: vehicle)
                    if let firstOrder = list.first(where: { $0.isCancelled != true })?.stopPointOrder,
                       stop.stop.order > 0, stop.stop.order < firstOrder,
                       index <= target {
                        return true
                    }
                }
            }
            if target == 0 { return false }
            let stopped = resolvedAtStopIndex() == target
                || currentTripVehicle.map { isParkedAtTimelineStop(target, vehicle: $0, rows: rows) } == true
            let stopSeq = stop.stop.order
            let targetSeq = rows[safe: target]?.stop.order ?? target
            if stopped { return stopSeq < targetSeq }
            if let prevSeq = rows[safe: target - 1]?.stop.order {
                return stopSeq <= prevSeq
            }
            return index < target
        }
        if let delay = realtimeDelay(for: stop) {
            return stop.cell.date.addingTimeInterval(Double(delay * 60)).timeIntervalSinceNow < -30
        }
        return stop.cell.date.timeIntervalSinceNow < -30
    }

    /// Heure SAE (théorique + retard) déjà atteinte.
    private func hasReachedScheduledTime(_ stop: LineScheduleTimelineStop) -> Bool {
        let delay = stopTimeDelay(for: stop) ?? stop.cell.delayMinutes ?? 0
        return stop.cell.date.addingTimeInterval(Double(delay * 60)).timeIntervalSinceNow <= 45
    }

    /// Encore au quai avant l'heure — ne pas griser (attente au terminus).
    private func isWaitingAtTimelineStop(
        _ index: Int,
        vehicle: ActiveVehiclePosition,
        rows: [LineScheduleTimelineStop]
    ) -> Bool {
        guard rows.indices.contains(index) else { return false }
        guard index >= acquiredStopProgressIndex else { return false }
        guard !hasReachedScheduledTime(rows[index]) else { return false }
        return isParkedAtTimelineStop(index, vehicle: vehicle, rows: rows)
            || isStillAtTimelineStop(index, vehicle: vehicle, rows: rows)
    }

    /// GPS encore au poteau — Cityway et GTFS-RT.
    private func isStillAtTimelineStop(
        _ index: Int,
        vehicle: ActiveVehiclePosition,
        rows: [LineScheduleTimelineStop]
    ) -> Bool {
        if vehicleHasLeftTimelineStop(index, vehicle: vehicle, rows: rows) { return false }
        return isGtfsStillAtTimelineStop(index, vehicle: vehicle, rows: rows)
    }

    /// Bus repartí de cet arrêt le long du segment vers le suivant (~15 m).
    private func vehicleHasLeftTimelineStop(
        _ index: Int,
        vehicle: ActiveVehiclePosition,
        rows: [LineScheduleTimelineStop]
    ) -> Bool {
        guard rows.indices.contains(index), let coord = vehicle.coordinate else { return false }
        let stop = rows[index].stop
        let loc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        let d = loc.distance(from: CLLocation(latitude: stop.latitude, longitude: stop.longitude))
        let closerToNext: Bool = {
            guard index + 1 < rows.count else { return false }
            let next = rows[index + 1].stop
            let toward = loc.distance(
                from: CLLocation(latitude: next.latitude, longitude: next.longitude)
            )
            return toward + 25 < d
        }()
        // Au poteau, 15 m sur le segment = bruit GPS / stationnement, pas un départ.
        if !closerToNext {
            if d < 40 { return false }
            if index == 0, d <= 100, !hasReachedScheduledTime(rows[index]) { return false }
        }
        // Tracé réel : seul verdict fiable sur un aller-retour, où la corde
        // arrêt→arrêt donne un « toujours au poteau » alors que le bus roule.
        if usesGpsTimelinePlacement,
           let passed = currentTripShapeFix()?.hasPassed(stopIndex: index) {
            return passed
        }
        let stops = scheduledStopTimesForRealtime()
        guard stops.indices.contains(index) else { return false }
        return CitywaySDHTimelineAnchor.vehicleHasLeftStop(
            coordinate: coord, stops: stops, index: index
        )
    }

    /// GTFS-RT : le bus est encore à cet arrêt (GPS), même si l’horaire / la
    /// séquence SAE ont déjà avancé.
    private func isGtfsStillAtTimelineStop(
        _ index: Int,
        vehicle: ActiveVehiclePosition,
        rows: [LineScheduleTimelineStop]
    ) -> Bool {
        guard rows.indices.contains(index) else { return false }
        if isParkedAtTimelineStop(index, vehicle: vehicle, rows: rows) { return true }
        guard let coord = vehicle.coordinate else { return false }
        let stop = rows[index].stop
        let loc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        let d = loc.distance(from: CLLocation(latitude: stop.latitude, longitude: stop.longitude))
        guard d <= 80 else { return false }
        if index + 1 < rows.count {
            let next = rows[index + 1].stop
            let toward = loc.distance(
                from: CLLocation(latitude: next.latitude, longitude: next.longitude)
            )
            if toward + 25 < d { return false }
        }
        return true
    }

    /// Arrêts strictement avant la position GPS / icône (pas le `stop_sequence` du feed).
    private var timelinePassedLimit: Int {
        let rows = timelineStops
        guard !rows.isEmpty else { return 0 }
        return min(max(0, vehicleAnchorIndex), rows.count - 1)
    }

    /// Nombre de passages au même poteau sur la course (Gambetta ×2). Table
    /// construite en une passe : le calcul était refait pour chaque ligne.
    private func homonymCountOnTrip(for stop: CitywayScheduleStop) -> Int {
        let key = tripKey
        if cachedHomonymCountsKey != key {
            cachedHomonymCountsKey = key
            cachedHomonymCounts = [:]
        }
        if let cached = cachedHomonymCounts[stop.id] { return cached }
        let count = timelineStops.reduce(into: 0) { total, row in
            if row.stop.id == stop.id || Self.isSamePhysicalStop(row.stop, stop) {
                total += 1
            }
        }
        cachedHomonymCounts[stop.id] = count
        return count
    }

    /// StopTimeList de **cette** course (`VJourneyId`), jamais d’un autre bus.
    private func citywayStopTime(for stop: LineScheduleTimelineStop) -> CitywaySDHStopTime? {
        let list: [CitywaySDHStopTime]
        if let vehicle = currentTripVehicle,
           let tripId = currentTrip?.id,
           vehicleMatchesTrip(vehicle, tripId: tripId) {
            list = stopTimeList(for: vehicle)
        } else if let tripId = currentTrip?.id,
                  let cached = stopTimesByJourneyId[tripId], !cached.isEmpty {
            list = cached
        } else {
            return nil
        }
        if list.isEmpty { return nil }
        if let hit = list.first(where: { $0.stopPointOrder == stop.stop.order }) { return hit }
        // StopTimeList tronquée : un seul Gambetta restant (= 2e passage).
        // Matcher le 1er par stopPointId le garderait « encore à desservir ».
        if homonymCountOnTrip(for: stop.stop) <= 1 {
            let idHits = list.filter { $0.stopPointId == stop.stop.id }
            if idHits.count == 1 { return idHits[0] }
        }
        let name = CitywaySDHTimelineAnchor.normalizeStopName(stop.stop.name)
        guard !name.isEmpty else { return nil }
        let cal = Calendar.current
        let schedMins = cal.component(.hour, from: stop.cell.date) * 60 + cal.component(.minute, from: stop.cell.date)
        return list.first { st in
            let stName = CitywaySDHTimelineAnchor.normalizeStopName(st.stopPointName ?? "")
            guard !stName.isEmpty, stName == name else { return false }
            guard let aimed = st.aimedDate else { return false }
            var aimedMins = cal.component(.hour, from: aimed) * 60 + cal.component(.minute, from: aimed)
            if aimedMins < 180, schedMins > 20 * 60 { aimedMins += 24 * 60 }
            if schedMins < 180, aimedMins > 20 * 60 { aimedMins -= 24 * 60 }
            return abs(aimedMins - schedMins) <= 2
        }
    }

    private func oneWayDistanceMeters(to target: LineScheduleTimelineStop, at targetIndex: Int) -> CLLocationDistance? {
        let rows = timelineStops
        guard let vehicle = currentTripVehicle, let coord = vehicle.coordinate, !rows.isEmpty else { return nil }
        let tripId = currentTrip?.id
        if smoothedDistanceTripId != tripId || smoothedDistanceVehicleId != vehicle.id {
            smoothedDistanceByStopId = [:]
            lastDistanceCoordinate = nil
            smoothedDistanceTripId = tripId
            smoothedDistanceVehicleId = vehicle.id
        }
        let vehicleLoc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        if let stamp = lastDistanceCoordinate {
            let moved = CLLocation(latitude: stamp.latitude, longitude: stamp.longitude)
                .distance(from: vehicleLoc)
            if moved < 8, let cached = smoothedDistanceByStopId[targetIndex] {
                return cached
            }
            if moved >= 8 {
                smoothedDistanceByStopId = [:]
                lastDistanceCoordinate = coord
            }
        } else {
            lastDistanceCoordinate = coord
        }
        let startIdx = min(max(timelinePassedLimit, 0), rows.count - 1)
        guard targetIndex >= startIdx else { return nil }
        let start = rows[startIdx].stop
        var raw = vehicleLoc.distance(from: CLLocation(latitude: start.latitude, longitude: start.longitude))
        if targetIndex > startIdx {
            for idx in startIdx..<targetIndex {
                let a = rows[idx].stop
                let b = rows[idx + 1].stop
                raw += CLLocation(latitude: a.latitude, longitude: a.longitude)
                    .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
            }
        }
        raw = max(0, raw)
        if let previous = smoothedDistanceByStopId[targetIndex], raw > previous + 20 {
            raw = previous
        }
        if targetIndex > startIdx, let prevDist = smoothedDistanceByStopId[targetIndex - 1] {
            raw = max(raw, prevDist)
        }
        smoothedDistanceByStopId[targetIndex] = raw
        return raw
    }

    func load(force: Bool = false) async {
        scheduleLoadGeneration &+= 1
        let generation = scheduleLoadGeneration
        // Only the latest load owns the loading indicator, including cancellation.
        defer { if generation == scheduleLoadGeneration { isLoading = false } }
        // Cancel old hydration before a same-day publication can install new trip IDs.
        invalidateTripHydration()
        gtfsTripTimesCache = [:]
        if force {
            nextDayPrefetch?.cancel()
            nextDayPrefetch = nil
        }
        error = nil
        startLineDisruptionUpdates()
        let dayKey = CitywayLineScheduleService.dayKey(selectedDate)
        let day = calendar.startOfDay(for: selectedDate)
        let previousStopIds = directionMapStops.map(\.id)
        let skipCityway = !(await LineScheduleRoutingCache.shared.usesCitywayMap(
            networkId: route.networkId,
            networkType: networkType
        ))
        guard !Task.isCancelled, generation == scheduleLoadGeneration else { return }

        if skipCityway {
            citywayDelayRefreshTask?.cancel()
            citywayDelayRefreshTask = nil
            usesCitywayVehicles = false
            beginGtfsVehiclePolling()
            let showSpinner = bundle == nil
            if showSpinner { isLoading = true }
            if loadedDayKey != dayKey, let existing = bundle,
               showSpinner || GTFSAppSource.isEnabled(networkId: route.networkId) {
                bundle = existing.withEmptyTrips()
                selectedTripId = nil
                invalidateTripHydration()
                gtfsTripTimesCache = [:]
                nextDayPrefetch?.cancel()
                nextDayPrefetch = nil
            }
            await loadGtfsSchedule(day: day, dayKey: dayKey, previousStopIds: previousStopIds, generation: generation)
            guard !Task.isCancelled, generation == scheduleLoadGeneration else { return }
            isLoading = false
            if usesGtfsSource {
                await hydrateCurrentTripStopTimes()
            }
            return
        }

        usesCitywayVehicles = !LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId)
        startVehicleTracking()
        if !force, bundle == nil,
           let cached = await CitywayLineScheduleService.shared.cachedIfFresh(
            networkId: route.networkId,
            routeId: route.routeId,
            date: day
           ) {
            usesGtfsSource = false
            applyLoadedBundle(cached, dayKey: dayKey, previousStopIds: previousStopIds)
        }
        let showSpinner = bundle == nil
        if showSpinner { isLoading = true }
        if loadedDayKey != dayKey, let existing = bundle,
           showSpinner || LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) {
            bundle = existing.withEmptyTrips()
            selectedTripId = nil
        }
        gtfsStopIdByCitywayId = [:]
        async let cityway = CitywayLineScheduleService.shared.load(
            networkId: route.networkId,
            routeShortName: route.routeShortName ?? route.routeId,
            routeId: route.routeId,
            date: day,
            force: force
        )
        async let gtfsStops = fetchGtfsLayoutStops()
        async let gtfsShapes = fetchGtfsLayoutShapes()
        let layoutStops = await gtfsStops
        let layoutShapes = await gtfsShapes
        do {
            let loaded = try await cityway
            if LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) {
                guard !Task.isCancelled, dayKey == CitywayLineScheduleService.dayKey(selectedDate) else { return }
            }
            usesGtfsSource = false
            usesCitywayVehicles = !LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId)
            let citywayHadStops = loaded.schedules.values.contains { !$0.stops.isEmpty }
            let merged = mergeStaticLayoutIfNeeded(
                loaded,
                stops: layoutStops,
                shapes: layoutShapes
            )
            applyLoadedBundle(
                merged,
                dayKey: dayKey,
                previousStopIds: previousStopIds,
                prefetchConnections: citywayHadStops
            )
            await CitywayScheduleMapStore.preloadStopMap(networkId: route.networkId)
            bindFavoriteGtfsStopIds(from: layoutStops)
        } catch CitywayLineScheduleError.unsupportedNetwork {
            if LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) {
                guard !Task.isCancelled, dayKey == CitywayLineScheduleService.dayKey(selectedDate) else { return }
                bundle = nil
                self.error = "Les horaires de cette ligne sont momentanément indisponibles. Réessayez."
            } else {
                await loadGtfsSchedule(day: day, dayKey: dayKey, previousStopIds: previousStopIds, generation: generation)
            }
        } catch CitywayLineScheduleError.empty {
            if LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) {
                guard !Task.isCancelled, dayKey == CitywayLineScheduleService.dayKey(selectedDate) else { return }
            }
            usesGtfsSource = false
            usesCitywayVehicles = !LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId)
            let skeleton = bundle?.withEmptyTrips() ?? CitywayLineScheduleBundle(
                lineId: 0,
                baseURL: CitywayService.defaultBaseUrl,
                lineNumber: route.routeShortName ?? route.routeId,
                schedules: [:],
                geometries: [:],
                directionNames: [:]
            )
            applyLoadedBundle(
                mergeStaticLayoutIfNeeded(skeleton, stops: layoutStops, shapes: layoutShapes),
                dayKey: dayKey,
                previousStopIds: previousStopIds,
                prefetchConnections: false
            )
            await CitywayScheduleMapStore.preloadStopMap(networkId: route.networkId)
            bindFavoriteGtfsStopIds(from: layoutStops)
        } catch {
            if error is CancellationError { return }
            if LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) {
                guard !Task.isCancelled, dayKey == CitywayLineScheduleService.dayKey(selectedDate) else { return }
                bundle = nil
            }
            self.error = error.localizedDescription
        }
        isLoading = false
        if usesGtfsSource {
            await hydrateCurrentTripStopTimes()
        }
    }

    private func loadGtfsSchedule(day: Date, dayKey: String, previousStopIds: [Int], generation: Int) async {
        let preservedTripId = !allowAutoLiveTrip && loadedDayKey == dayKey
            ? currentTrip.flatMap { trip in gtfsTripIdByInt[trip.id].map { "\(GTFSAppSource.serviceDateString(on: currentServiceDate))|\($0)" } } : nil
        do {
            let loaded = try await GtfsLineScheduleService.shared.load(
                networkId: route.networkId,
                routeId: route.routeId,
                routeShortName: route.routeShortName,
                date: day,
                gtfsDirections: preloadedDirections
            )
            guard !Task.isCancelled, generation == scheduleLoadGeneration,
                  dayKey == CitywayLineScheduleService.dayKey(selectedDate) else { return }
            usesGtfsSource = true
            usesCitywayVehicles = false
            useLegacyFallback = false
            error = nil
            gtfsTripIdByInt = loaded.tripIdByInt
            intByGtfsTripId = loaded.intByTripId
            gtfsServiceDateByInt = loaded.serviceDateByInt
            intByGtfsServiceIdentity = loaded.intByServiceIdentity
            gtfsTripTimesCache = [:]
            applyLoadedBundle(
                loaded.bundle,
                dayKey: dayKey,
                previousStopIds: previousStopIds,
                prefetchConnections: false,
                preferredTripId: preservedTripId.flatMap { loaded.intByServiceIdentity[$0] ?? loaded.intByTripId[$0] }
            )
        } catch CitywayLineScheduleError.empty {
            guard !Task.isCancelled, generation == scheduleLoadGeneration,
                  dayKey == CitywayLineScheduleService.dayKey(selectedDate) else { return }
            usesGtfsSource = true
            usesCitywayVehicles = false
            useLegacyFallback = false
            error = nil
            applyLoadedBundle(
                mergeStaticLayoutIfNeeded(
                    CitywayLineScheduleBundle(
                        lineId: 0,
                        baseURL: "",
                        lineNumber: route.routeShortName ?? route.routeId,
                        schedules: [:],
                        geometries: [:],
                        directionNames: [:]
                    ),
                    stops: await fetchGtfsLayoutStops(),
                    shapes: await fetchGtfsLayoutShapes()
                ),
                dayKey: dayKey,
                previousStopIds: previousStopIds,
                prefetchConnections: false
            )
        } catch {
            if error is CancellationError || generation != scheduleLoadGeneration
                || dayKey != CitywayLineScheduleService.dayKey(selectedDate) { return }
            self.error = error.localizedDescription
        }
    }

    func applyCalendarSelection() async {
        allowAutoLiveTrip = isLiveClock
        let dayKey = CitywayLineScheduleService.dayKey(selectedDate)
        if loadedDayKey != dayKey {
            // Each IDFM day has its own cache key; returning to a recently
            // opened day should not download its four theoretical grids again.
            await load(force: !LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId))
            return
        }
        if let id = liveTripId(), let idx = trips.firstIndex(where: { $0.id == id }) {
            selectTrip(at: idx, lockLiveTrip: !isLiveClock, preserveScroll: false)
        }
    }

    func loadNextAvailableDay() async {
        guard !isFindingNextDay else { return }
        let requestedDate = selectedDate
        let generation = scheduleLoadGeneration
        let direction = citywayDirection
        isFindingNextDay = true
        defer { isFindingNextDay = false }
        let next: Date?
        if let nextDayPrefetch {
            next = await nextDayPrefetch.value
        } else if usesGtfsSource {
            next = await GtfsLineScheduleService.shared.nextServiceDate(
                networkId: route.networkId,
                routeId: route.routeId,
                from: requestedDate,
                gtfsDirections: preloadedDirections.map(\.directionId)
            )
        } else {
            next = await CitywayLineScheduleService.shared.nextServiceDate(
                networkId: route.networkId,
                routeShortName: route.routeShortName ?? route.routeId,
                routeId: route.routeId,
                from: requestedDate,
                preferredDirection: direction
            )
        }
        guard !Task.isCancelled, selectedDate == requestedDate,
              generation == scheduleLoadGeneration, citywayDirection == direction else { return }
        nextDayPrefetch = nil
        guard let next else { return }
        selectedDate = next
        hasExplicitTime = false
        await load(force: false)
    }

    private func startNextDayPrefetch() {
        guard nextDayPrefetch == nil else { return }
        let from = selectedDate
        let direction = citywayDirection
        let gtfs = usesGtfsSource
        let gtfsDirs = preloadedDirections.map(\.directionId)
        nextDayPrefetch = Task { [route] in
            if gtfs {
                return await GtfsLineScheduleService.shared.nextServiceDate(
                    networkId: route.networkId,
                    routeId: route.routeId,
                    from: from,
                    gtfsDirections: gtfsDirs
                )
            }
            guard let next = await CitywayLineScheduleService.shared.nextServiceDate(
                networkId: route.networkId,
                routeShortName: route.routeShortName ?? route.routeId,
                routeId: route.routeId,
                from: from,
                preferredDirection: direction
            ) else { return nil }
            await CitywayLineScheduleService.shared.prefetch(
                networkId: route.networkId,
                routeShortName: route.routeShortName ?? route.routeId,
                routeId: route.routeId,
                date: next
            )
            return next
        }
    }

    private func mergeStaticLayoutIfNeeded(
        _ loaded: CitywayLineScheduleBundle,
        stops: [CitywayScheduleStop],
        shapes: [[CLLocationCoordinate2D]]
    ) -> CitywayLineScheduleBundle {
        let missingStops = loaded.schedules.values.allSatisfy { $0.stops.isEmpty }
        let missingShapes = !loaded.geometries.values.contains { $0.polylines.contains { $0.count >= 2 } }
        let missingNames = loaded.directionNames.values.allSatisfy {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard missingStops || missingShapes || missingNames else { return loaded }
        return loaded.fillingStaticLayout(
            stops: stops,
            polylines: shapes,
            directionNames: gtfsDirectionNames
        )
    }

    private var gtfsDirectionNames: [Int: String] {
        var names: [Int: String] = [:]
        for item in preloadedDirections {
            let name = item.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let dir = item.directionId == 0 ? 1 : (item.directionId == 1 ? 2 : item.directionId)
            names[dir] = name
        }
        return names
    }

    private func fetchGtfsLayoutStops() async -> [CitywayScheduleStop] {
        guard !LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) else { return [] }
        if GTFSAppSource.isEnabled(networkId: route.networkId) {
            let rows = (try? await GTFSAppDataService.shared.routeStops(
                networkId: route.networkId, routeId: route.routeId
            )) ?? []
            return rows.enumerated().compactMap { index, row in
                guard let id = row.stopId, let stop = row.stops,
                      let latitude = stop.stopLat, let longitude = stop.stopLon else { return nil }
                return CitywayScheduleStop(
                    id: Self.stableLayoutStopId(id), logicalId: nil, code: id,
                    name: stop.stopName ?? id, locality: stop.city,
                    latitude: latitude, longitude: longitude, order: index + 1,
                    isFirst: index == 0, isLast: index == rows.count - 1
                )
            }
        }
        let items = (try? await SupabaseService.shared.fetchRouteAllStops(
            networkId: route.networkId,
            routeId: route.routeId,
            preferAll: false
        )) ?? []
        return items.enumerated().map { index, item in
            CitywayScheduleStop(
                id: Self.stableLayoutStopId(item.stopId),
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

    private func fetchGtfsLayoutShapes() async -> [[CLLocationCoordinate2D]] {
        guard !LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) else { return [] }
        if GTFSAppSource.isEnabled(networkId: route.networkId) {
            return (try? await GTFSAppDataService.shared.routeShapes(
                networkId: route.networkId, routeId: route.routeId
            )) ?? []
        }
        return (try? await SupabaseService.shared.fetchRouteShapes(
            networkId: route.networkId,
            routeId: route.routeId,
            routeShortName: route.routeShortName,
            allowMapboxGeneration: false
        )) ?? []
    }

    private static func stableLayoutStopId(_ raw: String) -> Int {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value = Int(trimmed), value > 0 { return value }
        var hash: UInt64 = 5381
        for byte in trimmed.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        return Int(hash & 0x7fff_ffff)
    }

    private func applyLoadedBundle(
        _ loaded: CitywayLineScheduleBundle,
        dayKey: String,
        previousStopIds: [Int],
        prefetchConnections: Bool = true,
        preferredTripId: Int? = nil
    ) {
        clearRealtimeDelays()
        bundle = loaded
        loadedDayKey = dayKey
        citywayDirection = Self.pickCitywayDirection(
            bundle: loaded,
            gtfsDirectionId: gtfsDirectionId,
            gtfsDirections: preloadedDirections
        )
        if let preferredTripId, availableTrips(in: citywayDirection).contains(where: { $0.id == preferredTripId }) {
            selectedTripId = preferredTripId
            resetResolvedGtfsTripId(for: preferredTripId)
            allowAutoLiveTrip = false
        } else if let pending = pendingVehicleSelection {
            pendingVehicleSelection = nil
            selectedStopId = nil
            allowAutoLiveTrip = false
            preferTimelineStart = false
            applyLiveVehicle(pending)
        } else {
            selectedTripId = liveTripId()
            resetResolvedGtfsTripId(for: selectedTripId)
            selectedStopId = nil
            allowAutoLiveTrip = true
            preferTimelineStart = false
            timelineScrollStopId = nil
            timelineFocusToken += 1
            syncSelectedVehicleFromCurrentTrip()
        }
        if previousStopIds != directionMapStops.map(\.id) {
            mapFitToken += 1
        }
        useLegacyFallback = false
        if usesCitywayVehicles { clearRealtimeDelays() }
        if let cached = SharedSuppressionCache.load(networkId: route.networkId, date: currentServiceDate) {
            manualStopSuppressionLookup = cached
        }
        if vehicleTask == nil {
            startVehicleTracking()
        }
        if prefetchConnections {
            Task { await self.loadEndpointConnections() }
        }
        Task {
            await refreshResolvedGtfsTripId()
            await refreshManualTripStatus()
        }
        if trips.isEmpty {
            startNextDayPrefetch()
        } else {
            nextDayPrefetch?.cancel()
            nextDayPrefetch = nil
        }
        ensureTripShapeMatcher()
        startCitywayScheduleDelayRefresh()
    }

    private func invalidateTripHydration() {
        gtfsHydrationGeneration &+= 1
        tripHydrationState = .idle
    }

    func resumeTripScheduleIfNeeded() async {
        guard usesGtfsSource, timelineStops.isEmpty, !tripHydrationState.isLoading else { return }
        await hydrateCurrentTripStopTimes()
    }

    func retryCurrentTripSchedule() async {
        guard !isLoading, !tripHydrationState.isLoading else { return }
        if usesGtfsSource, let trip = currentTrip, gtfsTripIdByInt[trip.id] != nil {
            await hydrateCurrentTripStopTimes()
        } else {
            await load(force: true)
        }
    }

    private func hydrateCurrentTripStopTimes() async {
        // A canceled caller must not supersede a newer, still active request.
        guard !Task.isCancelled else { return }
        invalidateTripHydration()
        guard usesGtfsSource, let trip = currentTrip else { return }
        guard let gtfsId = gtfsTripIdByInt[trip.id] else {
            tripHydrationState = .unavailable(LineScheduleTripHydrationState.unavailableMessage)
            return
        }
        let hydration = gtfsHydrationGeneration
        let generation = scheduleLoadGeneration
        let source = sourceVersion
        let requestedDate = selectedDate
        let serviceDate = currentServiceDate
        let direction = citywayDirection
        let name = activeDirectionName
        let key = gtfsHydrationCacheKey(tripId: trip.id, rawTripId: gtfsId, direction: direction)
        tripHydrationState = .loading
        defer {
            // An old request never clears a newer request's spinner or error.
            if hydration == gtfsHydrationGeneration, tripHydrationState.isLoading {
                tripHydrationState = .idle
            }
        }
        let isCurrent: @MainActor @Sendable () -> Bool = { [self, expectedTripId = trip.id] in
            !Task.isCancelled && hydration == gtfsHydrationGeneration
                && generation == scheduleLoadGeneration && source == sourceVersion
                && requestedDate == selectedDate && serviceDate == currentServiceDate && direction == citywayDirection
                && currentTrip?.id == expectedTripId && usesGtfsSource
        }
        func apply(_ schedule: CitywayLineSchedule) -> Bool {
            guard schedule.stops.contains(where: { schedule.cell(stop: $0, tripId: trip.id) != nil }) else {
                tripHydrationState = .unavailable(LineScheduleTripHydrationState.unavailableMessage)
                return false
            }
            gtfsTripTimesCache[key] = schedule
            applyGtfsTripSchedule(schedule)
            tripHydrationState = .idle
            return true
        }
        func refreshServices(for schedule: CitywayLineSchedule) async {
            guard isCurrent() else { return }
            // Start realtime now; a slow stop-connection batch must not delay
            // the first measured departures shown on the timeline.
            async let connections: Void = loadGtfsConnections(for: schedule.stops, isCurrent: isCurrent)
            if !usesCitywayVehicles, !prefersCitywayDelays {
                await refreshGtfsTripRealtime()
            }
            await connections
            guard isCurrent() else { return }
            prefetchNeighborGtfsTrips()
        }
        await withTaskCancellationHandler {
            if let cached = gtfsTripTimesCache[key] {
                guard isCurrent(), apply(cached) else { return }
                await refreshServices(for: cached)
                return
            }
            do {
                let loaded = try await GtfsLineScheduleService.shared.tripSchedule(
                    networkId: route.networkId,
                    tripId: gtfsId,
                    direction: direction,
                    directionName: name,
                    date: calendar.startOfDay(for: serviceDate)
                )
                guard isCurrent() else { return }
                guard let loaded else {
                    tripHydrationState = .unavailable(LineScheduleTripHydrationState.unavailableMessage)
                    return
                }
                let enriched = await enrichGtfsSchedule(loaded)
                guard isCurrent(), apply(enriched) else { return }
                await refreshServices(for: enriched)
            } catch {
                guard isCurrent(), !(error is CancellationError) else { return }
                tripHydrationState = .unavailable(error.localizedDescription)
            }
        } onCancel: { [weak self] in
            Task { @MainActor in
                guard let self, hydration == self.gtfsHydrationGeneration else { return }
                self.invalidateTripHydration()
            }
        }
    }

    private func prefetchNeighborGtfsTrips() {
        guard usesGtfsSource else { return }
        let idx = currentTripIndex
        let neighbors = [idx - 1, idx + 1, idx + 2].compactMap { index -> (id: Int, raw: String, date: Date)? in
            guard trips.indices.contains(index), let raw = gtfsTripIdByInt[trips[index].id] else { return nil }
            return (trips[index].id, raw, gtfsServiceDateByInt[trips[index].id] ?? selectedDate)
        }
        let generation = scheduleLoadGeneration
        let source = sourceVersion
        let requestedDate = selectedDate
        let direction = citywayDirection
        let name = activeDirectionName
        Task {
            for neighbor in neighbors {
                let gtfsId = neighbor.raw
                let serviceDate = neighbor.date
                guard !Task.isCancelled, generation == scheduleLoadGeneration,
                      source == sourceVersion, requestedDate == selectedDate else { return }
                let key = gtfsHydrationCacheKey(tripId: neighbor.id, rawTripId: gtfsId, direction: direction)
                guard gtfsTripTimesCache[key] == nil else { continue }
                guard let loaded = try? await GtfsLineScheduleService.shared.tripSchedule(
                    networkId: route.networkId,
                    tripId: gtfsId,
                    direction: direction,
                    directionName: name,
                    date: calendar.startOfDay(for: serviceDate)
                ) else { continue }
                let enriched = await enrichGtfsSchedule(loaded)
                guard !Task.isCancelled, generation == scheduleLoadGeneration,
                      source == sourceVersion, requestedDate == selectedDate else { return }
                gtfsTripTimesCache[key] = enriched
            }
        }
    }

    private func enrichGtfsSchedule(_ schedule: CitywayLineSchedule) async -> CitywayLineSchedule {
        if GTFSAppSource.isEnabled(networkId: route.networkId) { return schedule }
        let known = cityByStopId
        let cities = await withTaskGroup(of: (Int, String).self, returning: [Int: String].self) { group in
            for stop in schedule.stops {
                if let cached = known[stop.id], !cached.isEmpty { continue }
                group.addTask {
                    let rpcCity: String? = try? await SupabaseService.shared.rpcOne(
                        "get_city_at_point",
                        params: ["p_lat": stop.latitude, "p_lon": stop.longitude]
                    )
                    let city = (rpcCity?.isEmpty == false ? rpcCity : nil) ?? stop.locality
                    return (stop.id, city ?? "")
                }
            }
            var map = known
            for await (id, city) in group where !city.isEmpty {
                map[id] = city
            }
            return map
        }
        cityByStopId.merge(cities, uniquingKeysWith: { _, new in new })
        let stops = schedule.stops.map { stop in
            let city = cities[stop.id] ?? stop.locality
            return CitywayScheduleStop(
                id: stop.id,
                logicalId: stop.logicalId,
                code: stop.code,
                name: TimetableStopCity.displayStopName(stop.name, city: city),
                locality: city,
                latitude: stop.latitude,
                longitude: stop.longitude,
                order: stop.order,
                isFirst: stop.isFirst,
                isLast: stop.isLast
            )
        }
        return CitywayLineSchedule(
            direction: schedule.direction,
            directionName: schedule.directionName,
            stops: stops,
            trips: schedule.trips,
            cells: schedule.cells
        )
    }

    private func loadGtfsConnections(for stops: [CitywayScheduleStop], isCurrent: @MainActor @Sendable () -> Bool) async {
        guard isCurrent() else { return }
        var merged = endpointConnections
        var pending: [CitywayScheduleStop] = []
        for stop in stops {
            if let code = stop.code, let cached = gtfsConnectionsByCode[code] {
                merged[stop.id] = cached
            } else if merged[stop.id] == nil {
                pending.append(stop)
            }
        }
        if merged != endpointConnections {
            endpointConnections = merged
        }
        guard !pending.isEmpty else { return }

        if GTFSAppSource.isEnabled(networkId: route.networkId) {
            let codes = Array(Set(pending.compactMap(\.code).filter { !$0.isEmpty })).sorted()
            guard !codes.isEmpty else { return }
            do {
                let routesByStop = try await GTFSAppDataService.shared.stopRoutes(
                    networkId: route.networkId, stopIds: codes
                )
                guard isCurrent() else { return }
                for stop in pending {
                    guard let code = stop.code, let routes = routesByStop[code] else { continue }
                    let lines = routes.filter { $0.routeId != route.routeId && $0.iconRouteType != 715 }
                        .map { StopConnectionLine(routeId: $0.routeId, displayName: $0.displayName, routeColorHex: $0.routeColor) }
                        .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
                    merged[stop.id] = lines
                    gtfsConnectionsByCode[code] = lines
                }
                endpointConnections = merged
            } catch {
                // A failed batch is not an authoritative empty result. Keep
                // known connections and let a later hydration retry the misses.
            }
            return
        }

        var index = 0
        let batch = 14
        while index < pending.count {
            guard isCurrent() else { return }
            let end = min(index + batch, pending.count)
            let chunk = Array(pending[index..<end])
            index = end
            await withTaskGroup(of: (Int, String, [StopConnectionLine]).self) { group in
                for stop in chunk {
                    group.addTask {
                        let code = stop.code ?? ""
                        let lines = await self.fetchGtfsStopConnections(stopId: code)
                        return (stop.id, code, lines)
                    }
                }
                for await (id, code, lines) in group {
                    guard isCurrent() else { group.cancelAll(); return }
                    merged[id] = lines
                    if !code.isEmpty {
                        gtfsConnectionsByCode[code] = lines
                    }
                }
            }
        }
        guard isCurrent() else { return }
        endpointConnections = merged
    }

    private func fetchGtfsStopConnections(stopId: String) async -> [StopConnectionLine] {
        guard !stopId.isEmpty else { return [] }
        if GTFSAppSource.isEnabled(networkId: route.networkId) {
            let routes = (try? await GTFSAppDataService.shared.stopRoutes(
                networkId: route.networkId, stopId: stopId
            )) ?? []
            return routes.filter { $0.routeId != route.routeId && $0.iconRouteType != 715 }
                .map { StopConnectionLine(routeId: $0.routeId, displayName: $0.displayName, routeColorHex: $0.routeColor) }
                .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        }
        struct StopMapRouteRow: Decodable {
            let routeId: String?
            let routeShortName: String?
            let routeColor: String?
            let routeType: Int?
            let routeLongName: String?
            let routeDesc: String?
        }
        let rows: [StopMapRouteRow] = (try? await SupabaseService.shared.rpc(
            "stopmap_get_routes",
            params: ["p_network_id": route.networkId, "p_stop_id": stopId]
        )) ?? []
        var seen = Set<String>()
        return rows.compactMap { row -> StopConnectionLine? in
            guard let routeId = row.routeId, !routeId.isEmpty else { return nil }
            let haystack = [row.routeShortName, row.routeLongName, row.routeDesc]
                .compactMap { $0?.folding(options: .diacriticInsensitive, locale: .current).lowercased() }
                .joined(separator: " ")
            let isOnDemand = row.routeType == 715
                || haystack.contains("transport a la demande")
                || haystack.contains("tad")
            if isOnDemand { return nil }
            if routeId == route.routeId { return nil }
            if !seen.insert(routeId).inserted { return nil }
            let name = (row.routeShortName?.isEmpty == false ? (row.routeShortName ?? routeId) : routeId)
            return StopConnectionLine(
                routeId: routeId,
                displayName: name,
                routeColorHex: row.routeColor
            )
        }
        .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    private func applyGtfsTripSchedule(_ schedule: CitywayLineSchedule) {
        guard let bundle else { return }
        self.bundle = bundle.replacingSchedule(schedule)
        ensureTripShapeMatcher()
    }

    func selectCitywayDirection(_ direction: Int) {
        guard direction != citywayDirection else { return }
        if selectedDepotDestination != nil { selectedVehicleId = nil }
        cachedTimelineRowSignature = nil
        allowAutoLiveTrip = true
        preferTimelineStart = false
        ignoreLiveScrollUntil = Date.distantPast
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            applyDirection(direction, tripId: liveTripId(in: direction), clearStop: true)
        }
        restartIDFMRealtimeForSelection()
    }

    func selectTrip(at index: Int, lockLiveTrip: Bool = true, preserveScroll: Bool = true) {
        guard trips.indices.contains(index) else { return }
        if selectedDepotDestination != nil { selectedVehicleId = nil }
        if LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId), lockLiveTrip { allowAutoLiveTrip = false }
        if trips[index].id == selectedTripId {
            if !preserveScroll {
                selectedVehicleId = currentTripVehicle?.id
                preserveTimelineScroll = false
                preferTimelineStart = false
                focusTimelineOnUpcomingStop()
            }
            return
        }
        cachedTimelineRowSignature = nil
        if usesGtfsSource, let gtfsId = gtfsTripIdByInt[trips[index].id],
           let cached = gtfsTripTimesCache[gtfsHydrationCacheKey(tripId: trips[index].id, rawTripId: gtfsId, direction: citywayDirection)] {
            applyGtfsTripSchedule(cached)
        }
        if lockLiveTrip { allowAutoLiveTrip = false }
        preserveTimelineScroll = preserveScroll
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            selectedTripId = trips[index].id
            resetResolvedGtfsTripId(for: selectedTripId)
            selectedStopId = nil
            smoothedDistanceByStopId = [:]
            lastDistanceCoordinate = nil
            selectedVehicleId = currentTripVehicle?.id
            adoptCurrentTripVehicleDetails()
            timelineScrollStopId = nil
            timelineBusFloor = nil
            timelineBusFloorTripId = nil
            updateBusRailProgress()
            if !preserveScroll {
                timelineFocusToken += 1
            }
        }
        if usesGtfsSource { clearRealtimeDelays() }
        refreshDisruptionSkippedStops()
        if currentTripVehicle != nil {
            preserveTimelineScroll = false
            preferTimelineStart = false
            focusTimelineOnUpcomingStop()
        }
        Task { await refreshResolvedGtfsTripId(); await refreshManualTripStatus() }
        if usesGtfsSource {
            Task { await hydrateCurrentTripStopTimes() }
        } else if usesCitywayVehicles {
            Task { await refreshCitywayScheduleDelays() }
        }
        restartIDFMRealtimeForSelection()
    }

    func selectVehicle(_ vehicle: ActiveVehiclePosition) {
        if !isToday {
            pendingVehicleSelection = vehicle
            selectedVehicleId = vehicle.id
            allowAutoLiveTrip = false
            selectedDate = Date()
            hasExplicitTime = false
            Task { await load(force: false) }
            return
        }
        applyLiveVehicle(vehicle)
    }

    private func applyLiveVehicle(_ vehicle: ActiveVehiclePosition) {
        allowAutoLiveTrip = false
        preserveTimelineScroll = false
        preferTimelineStart = false
        selectedVehicleId = vehicle.id
        let tripId = timetableTripId(forVehicle: vehicle)
        if depotDestination(for: vehicle) != nil,
           tripId.flatMap({ citywayDirection(containingTrip: $0) }) == nil {
            // Sans course connue pour le dépôt, conserver la timeline affichée.
            selectedStopId = nil
            return
        }

        let dir = tripId.flatMap { citywayDirection(containingTrip: $0) }
            ?? directionByVehicleId[vehicle.id]
            ?? vehicle.directionId.map { $0 + 1 }

        if let tripId, citywayDirection(containingTrip: tripId) == nil {
            Task { await self.attachOvernightTripIfNeeded(vehicleJourneyId: tripId, preferredDirection: dir) }
        }

        if let dir, dir != citywayDirection,
           bundle?.schedules[dir] != nil || bundle?.directionNames[dir] != nil {
            applyDirection(dir, tripId: tripId, clearStop: false)
        }

        selectedVehicleId = vehicle.id
        if let tripId, let index = trips.firstIndex(where: { $0.id == tripId }) {
            selectTrip(at: index, lockLiveTrip: true, preserveScroll: false)
        } else if let index = trips.firstIndex(where: { vehicleMatchesTrip(vehicle, tripId: $0.id) }) {
            selectTrip(at: index, lockLiveTrip: true, preserveScroll: false)
        } else if let tripId, selectedTripId != tripId {
            selectedTripId = tripId
            resetResolvedGtfsTripId(for: tripId)
            smoothedDistanceByStopId = [:]
            lastDistanceCoordinate = nil
        }
        selectedVehicleId = vehicle.id
        preserveTimelineScroll = false
        preferTimelineStart = false
        focusTimelineOnUpcomingStop()
        Task { await refreshCurrentTripVehicleDetails() }
    }

    /// Id de course de la timeline (GTFS hashé ou VJourneyId Cityway).
    private func timetableTripId(forVehicle vehicle: ActiveVehiclePosition) -> Int? {
        if GTFSAppSource.isEnabled(networkId: route.networkId), let raw = vehicle.tripId {
            if let serviceDay = vehicle.gtfsServiceDay {
                return intByGtfsServiceIdentity["\(serviceDay)|\(raw)"]
            }
            return intByGtfsTripId[raw]
        }
        let vj = vehicleJourneyId(for: vehicle)
            ?? journeyByVehicleId[vehicle.id]
            ?? Int(vehicle.tripId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        guard let vj else { return nil }
        if let hashed = hashedTripIdByJourneyId[vj] { return hashed }
        if let hashed = intByGtfsTripId[String(vj)] { return hashed }
        if trips.contains(where: { $0.id == vj }) { return vj }
        if let match = bundle?.schedules.first(where: { _, schedule in
            schedule.trips.contains(where: { $0.id == vj })
        }) {
            return match.value.trips.first(where: { $0.id == vj })?.id ?? vj
        }
        return vj
    }

    private func attachOvernightTripIfNeeded(vehicleJourneyId: Int, preferredDirection: Int?) async {
        guard !GTFSAppSource.isEnabled(networkId: route.networkId) else { return }
        guard citywayDirection(containingTrip: vehicleJourneyId) == nil else { return }
        let previous = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: selectedDate)) ?? selectedDate
        guard let loaded = try? await CitywayLineScheduleService.shared.load(
            networkId: route.networkId,
            routeShortName: route.routeShortName ?? route.routeId,
            routeId: route.routeId,
            date: previous,
            force: false
        ) else { return }
        let match = loaded.schedules.first { _, schedule in
            schedule.trips.contains { $0.id == vehicleJourneyId }
        }
        guard let match else { return }
        await MainActor.run {
            if let current = bundle {
                bundle = current.embeddingOvernight(
                    match.value,
                    direction: match.key,
                    onto: calendar.startOfDay(for: selectedDate)
                )
            } else {
                bundle = loaded
            }
            applyDirection(match.key, tripId: vehicleJourneyId, clearStop: false)
            preserveTimelineScroll = false
            preferTimelineStart = false
            focusTimelineOnUpcomingStop()
        }
    }

    private func applyDirection(_ direction: Int, tripId: Int?, clearStop: Bool) {
        let directionChanged = direction != citywayDirection
        let tripChanged = tripId != selectedTripId
        cachedTimelineRowSignature = nil
        citywayDirection = direction
        selectedTripId = tripId
        resetResolvedGtfsTripId(for: tripId)
        smoothedDistanceByStopId = [:]
        lastDistanceCoordinate = nil
        resetTimelineBusFloor()
        updateBusRailProgress()
        if clearStop || directionChanged {
            selectedStopId = nil
            timelineScrollStopId = nil
        }
        if directionChanged || tripChanged {
            timelineFocusToken += 1
        }
        syncSelectedVehicleFromCurrentTrip()
        adoptCurrentTripVehicleDetails()
        if directionChanged {
            updateGtfsDirection(for: direction)
        }
        if directionChanged || tripChanged {
            Task { await refreshResolvedGtfsTripId() }
        }
        guard directionChanged else { return }
        Task { await loadEndpointConnections() }
        if usesGtfsSource {
            Task { await hydrateCurrentTripStopTimes() }
        }
        refreshDisruptionSkippedStops()
    }

    private func updateGtfsDirection(for direction: Int) {
        if let match = preloadedDirections.first(where: { gtfs in
            Self.score(directionName: bundle?.directionNames[direction] ?? "", gtfs: gtfs) > 0
        }) {
            gtfsDirectionId = match.directionId
        } else if direction == 1 {
            gtfsDirectionId = 0
        } else if direction == 2 {
            gtfsDirectionId = 1
        }
    }

    private func citywayDirection(containingTrip tripId: Int) -> Int? {
        if let match = bundle?.schedules.first(where: { _, schedule in
            schedule.trips.contains { $0.id == tripId }
        })?.key {
            return match
        }
        if let hashed = hashedTripIdByJourneyId[tripId],
           let match = bundle?.schedules.first(where: { _, schedule in
               schedule.trips.contains { $0.id == hashed }
           })?.key {
            return match
        }
        return nil
    }

    private func firstUpcomingTimelineStopId() -> Int? {
        let rows = timelineStops
        return rows.indices.first {
            !isStopPassed(rows[$0], at: $0) && !isTimelineStopCanceled(rows[$0])
        }.map { rows[$0].id } ?? rows.last?.id
    }

    private func upcomingStopId(for vehicle: ActiveVehiclePosition) -> Int? {
        let rows = timelineStops
        guard !rows.isEmpty else { return nil }

        func isUpcoming(_ row: LineScheduleTimelineStop, at index: Int) -> Bool {
            !isStopPassed(row, at: index) && !isTimelineStopCanceled(row)
        }

        if let resolved = citywayTimelineAnchor(), rows.indices.contains(resolved.stopIndex) {
            let idx = resolved.stopIndex
            if isUpcoming(rows[idx], at: idx) { return rows[idx].stop.id }
            if idx + 1 < rows.count, isUpcoming(rows[idx + 1], at: idx + 1) {
                return rows[idx + 1].stop.id
            }
        }

        if let order = vehicle.stopSequence ?? stopTimeList(for: vehicle).first?.stopPointOrder,
           let idx = rows.firstIndex(where: { ($0.stop.gtfsSequence ?? $0.stop.order) == order }),
           isUpcoming(rows[idx], at: idx) {
            return rows[idx].stop.id
        }

        let list = stopTimeList(for: vehicle)
        let next = list.first { st in
            if st.isCancelled == true { return false }
            if let date = st.expectedDate ?? st.aimedDate, date.timeIntervalSinceNow < -45 {
                return false
            }
            return true
        }
        if let next {
            let matched: LineScheduleTimelineStop? = {
                if let order = next.stopPointOrder,
                   let row = rows.first(where: { ($0.stop.gtfsSequence ?? $0.stop.order) == order }) {
                    return row
                }
                if let id = next.stopPointId, let row = rows.first(where: { $0.stop.id == id }) {
                    return row
                }
                return nil
            }()
            if let matched, let idx = rows.firstIndex(where: { $0.id == matched.id }),
               isUpcoming(matched, at: idx) {
                return matched.stop.id
            }
        }

        return firstUpcomingTimelineStopId()
    }

    var isLiveClock: Bool {
        !hasExplicitTime && calendar.isDateInToday(selectedDate)
    }

    func tripPickReferenceDate() -> Date {
        if hasExplicitTime { return selectedDate }
        if calendar.isDateInToday(selectedDate) { return Date() }
        return calendar.startOfDay(for: selectedDate)
    }

    func liveTripId() -> Int? {
        liveTripId(in: citywayDirection)
    }

    func liveTripId(in direction: Int) -> Int? {
        let schedule = bundle?.schedules[direction]
        let list = availableTrips(in: direction)
        guard !list.isEmpty else { return nil }
        let reference = tripPickReferenceDate()
        let nearNow = isLiveClock
        if nearNow {
            let now = Date()
            if LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) {
                let fresh = Set(idfmPrimMatches.filter { match in
                    match.direction == direction && match.callsByStopOrder.values.contains {
                        $0.isFreshRealtime(at: now) && ($0.expectedDeparture ?? $0.expectedArrival ?? .distantPast) >= now
                    }
                }.map(\.tripId))
                // Keep an automatically followed course until it really ends.
                // A refresh must not jump to another train merely because its
                // predictions arrived later than those of the current course.
                if direction == citywayDirection,
                   let selectedTripId, let selected = list.first(where: { $0.id == selectedTripId }),
                   fresh.contains(selected.id), tripIsRunning(selected, now: now, schedule: schedule) {
                    return selected.id
                }
                if let running = list.first(where: { fresh.contains($0.id) && tripIsRunning($0, now: now, schedule: schedule) }) {
                    return running.id
                }
                if let next = list.first(where: { fresh.contains($0.id) && $0.firstDate >= now }) { return next.id }
                if direction == citywayDirection, let selectedTripId,
                   let selected = list.first(where: { $0.id == selectedTripId && $0.idfmGTFSJourneyRef == nil }),
                   tripIsRunning(selected, now: now, schedule: schedule) { return selected.id }
                let theoretical = list.filter { $0.idfmGTFSJourneyRef == nil }
                if let running = theoretical.first(where: { tripIsRunning($0, now: now, schedule: schedule) }) {
                    return running.id
                }
                return theoretical.first(where: { $0.firstDate >= now })?.id ?? theoretical.last?.id
            }
            let vehicleTripIds = hashedVehicleTripIds()
            if let runningLive = list.first(where: { vehicleTripIds.contains($0.id) && tripIsRunning($0, now: now, schedule: schedule) }) {
                return runningLive.id
            }
            if let live = list.first(where: { vehicleTripIds.contains($0.id) }) {
                return live.id
            }
            if let running = list.first(where: { tripIsRunning($0, now: now, schedule: schedule) }) {
                return running.id
            }
        }
        let threshold = calendar.date(byAdding: .minute, value: -2, to: reference) ?? reference
        return list.first(where: { $0.firstDate >= threshold })?.id ?? list.last?.id
    }

    private func tripIsRunning(_ trip: CitywayScheduleTrip, now: Date, schedule: CitywayLineSchedule? = nil) -> Bool {
        let native = LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) ? idfmNativeCourses[trip.id]?.schedule : nil
        let schedule = native ?? schedule ?? activeSchedule
        guard let schedule else { return false }
        let rows = schedule.stops.compactMap { stop -> (stop: CitywayScheduleStop, date: Date)? in
            guard let cell = schedule.cell(stop: stop, tripId: trip.id) else { return nil }
            return (stop, cell.date)
        }
        let dates = rows.map(\.date)
        guard let first = dates.min(), let last = dates.max() else { return false }
        if LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) {
            let terminal = rows.max { lhs, rhs in
                lhs.date == rhs.date ? lhs.stop.order < rhs.stop.order : lhs.date < rhs.date
            }
            let calls = IDFMLineRealtimeOverlay.calls(
                snapshot: idfmPrimSnapshot, matches: idfmPrimMatches,
                tripId: trip.id, direction: schedule.direction, at: now
            )
            let terminalCall = terminal.flatMap { calls[$0.stop.order] }
            let expectedEnd = terminalCall.flatMap { call in
                call.isCancelled == true ? nil : IDFMLineRealtimeOverlay.expectedDate(call)
            }
            // A delay may extend this exact course only when its terminal has
            // a fresh, uniquely matched prediction. No arbitrary grace period.
            return first <= now.addingTimeInterval(120) && (expectedEnd ?? last) >= now
        }
        return first <= now.addingTimeInterval(120) && last.addingTimeInterval(20 * 60) >= now
    }

    private func hashedVehicleTripIds() -> Set<Int> {
        var ids: Set<Int> = []
        for vehicle in mapVehicles {
            if GTFSAppSource.isEnabled(networkId: route.networkId), let selected = timetableTripId(forVehicle: vehicle) {
                ids.insert(selected)
            }
            if let vj = vehicleJourneyId(for: vehicle) {
                ids.insert(vj)
                if let hashed = hashedTripIdByJourneyId[vj] {
                    ids.insert(hashed)
                }
            }
        }
        return ids
    }

    /// `VJourneyId` Server R — c’est l’id de course de l’API horaires Oise Mob.
    private func vehicleJourneyId(for vehicle: ActiveVehiclePosition) -> Int? {
        if let vj = journeyByVehicleId[vehicle.id] { return vj }
        let cityway = usesCitywayVehicles || prefersCitywayDelays
        guard cityway,
              let raw = vehicle.tripId?.trimmingCharacters(in: .whitespacesAndNewlines),
              CitywaySDHVehicleMatching.looksLikeCitywayVJourneyId(raw, citywayActive: true)
        else { return nil }
        return Int(raw)
    }

    private func stopTimeList(for vehicle: ActiveVehiclePosition) -> [CitywaySDHStopTime] {
        // D’abord la liste de CE bus : sinon un autre véhicule de la ligne
        // écrase `stopTimesByJourneyId` et les horaires / retards se mélangent.
        if let list = stopTimesByVehicleId[vehicle.id], !list.isEmpty {
            return list
        }
        if let vj = vehicleJourneyId(for: vehicle),
           let list = stopTimesByJourneyId[vj], !list.isEmpty {
            return list
        }
        return []
    }

    /// Cityway : uniquement `VJourneyId` = id de course de l’API horaires.
    /// GTFS-RT : `trip_id` exact, jamais un suffixe numérique.
    private func vehicleMatchesTrip(_ vehicle: ActiveVehiclePosition, tripId: Int) -> Bool {
        if usesCitywayVehicles || prefersCitywayDelays {
            return vehicleJourneyId(for: vehicle) == tripId
        }
        if let vj = vehicleJourneyId(for: vehicle) {
            if vj == tripId { return true }
            if hashedTripIdByJourneyId[vj] == tripId { return true }
            return false
        }
        guard let raw = vehicle.tripId?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        if GTFSAppSource.isEnabled(networkId: route.networkId) {
            guard gtfsTripIdByInt[tripId] == raw else { return false }
            if let day = vehicle.gtfsServiceDay {
                guard let serviceDate = gtfsServiceDateByInt[tripId] else { return false }
                return day == GTFSAppSource.serviceDateString(on: serviceDate)
            }
            // An undated vehicle cannot prove one of two occurrences of the same trip.
            return intByGtfsTripId[raw] == tripId
        }
        if intByGtfsTripId[raw] == tripId { return true }
        if let gtfs = gtfsTripIdByInt[tripId] {
            return SupabaseService.tripIdsMatch(raw, gtfs)
        }
        return Int(raw) == tripId
    }

    private func loadEndpointConnections() async {
        // Published connections are hydrated by the bounded VPS stopRoutes batch.
        guard !GTFSAppSource.isEnabled(networkId: route.networkId) else { return }
        guard let bundle else { return }
        var seen = Set<Int>()
        var allStops: [CitywayScheduleStop] = []
        for schedule in bundle.schedules.values {
            for stop in schedule.stops where seen.insert(stop.id).inserted {
                allStops.append(stop)
            }
        }
        let missing = allStops.filter { endpointConnections[$0.id] == nil }
        guard !missing.isEmpty else { return }

        let currentIds = Set(directionMapStops.map(\.id))
        let first = missing.filter { currentIds.contains($0.id) }
        let rest = missing.filter { !currentIds.contains($0.id) }

        if !first.isEmpty {
            await fetchAndMergeConnections(first, bundle: bundle)
        }
        if !rest.isEmpty {
            await fetchAndMergeConnections(rest, bundle: bundle)
        }
    }

    private func fetchAndMergeConnections(
        _ stops: [CitywayScheduleStop],
        bundle: CitywayLineScheduleBundle
    ) async {
        let excludingNumber = bundle.lineNumber ?? route.routeShortName ?? route.routeId
        let fetched = await CitywayLineScheduleService.shared.linesServing(
            stops: stops,
            baseURL: bundle.baseURL,
            excludingLineId: bundle.lineId,
            excludingLineNumber: excludingNumber
        )
        var merged = endpointConnections
        for (id, lines) in fetched {
            merged[id] = lines.map {
                StopConnectionLine(
                    routeId: String($0.id),
                    displayName: $0.number,
                    routeColorHex: $0.colorHex
                )
            }
        }
        endpointConnections = merged
    }

    func connectionLines(for stop: CitywayScheduleStop) -> [StopConnectionLine] {
        if let lines = endpointConnections[stop.id], !lines.isEmpty { return lines }
        // Résolu une fois par arrêt puis mémoïsé : appelé pour chaque ligne de
        // la timeline, et le fallback balaie tous les arrêts de la carte.
        let key = tripKey &* 1_000_003 &+ endpointConnections.count
        if cachedConnectionLinesKey != key {
            cachedConnectionLinesKey = key
            cachedConnectionLines = [:]
        }
        if let cached = cachedConnectionLines[stop.id] { return cached }
        var resolved: [StopConnectionLine] = []
        if let match = directionMapStops.first(where: { Self.isSamePhysicalStop($0, stop) }),
           let lines = endpointConnections[match.id], !lines.isEmpty {
            resolved = lines
        }
        cachedConnectionLines[stop.id] = resolved
        return resolved
    }

    func makeTimelineRowModels(
        stops: [LineScheduleTimelineStop],
        selectedStopId: Int?
    ) -> [LineScheduleTimelineRowModel] {
        let today = isToday
        let connected = today
            && (isCurrentTripVehicleConnected || isCurrentTripLiveGpsOverride)
            && !isCurrentTripManuallyDelayed
        let anchor = vehicleAnchorIndex
        let onDepotLeg = (selectedDepotLegProgress ?? 0) > 0
        let idfmSample = LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) ? busRail.idfmSample : nil
        let atStopIndex = idfmSample?.atStopIndex ?? (connected && !onDepotLeg ? resolvedAtStopIndex() : nil)
        let passedLimit = idfmSample?.passedStopCount ?? (onDepotLeg ? stops.count : (connected ? timelinePassedLimit : 0))
        let fallbackDelay = connected ? tripWideDelayMinutes() : nil
        let manualDelay = isCurrentTripManuallyDelayed ? currentTripManualDelayMinutes : nil
        let signature = timelineRowCacheSignature(
            stops: stops,
            selectedStopId: selectedStopId,
            connected: connected,
            atStopIndex: atStopIndex,
            passedLimit: passedLimit,
            fallbackDelay: fallbackDelay,
            manualDelay: manualDelay
        )
        if signature == cachedTimelineRowSignature, !cachedTimelineRowModels.isEmpty {
            return cachedTimelineRowModels
        }
        let distances = connected && !onDepotLeg
            ? sequentialDistanceLabels(stops: stops, atStopIndex: atStopIndex, passedLimit: passedLimit)
            : [:]
        let railCenter = atStopIndex ?? max(anchor, passedLimit)
        // L'icône est positionnée depuis `busRail.progress`, qui peut pointer un
        // cran avant l'ancre. Si ce point n'est pas mesuré, `busPoint` est nil
        // et l'icône disparaît : on élargit la fenêtre pour toujours l'inclure.
        let progressIndex = busRailProgress.map {
            min(max(0, Int($0.rounded(.down))), max(0, stops.count - 1))
        }
        let measureLo = max(0, min(railCenter - 1, progressIndex ?? railCenter - 1))
        let measureHi = min(stops.count - 1, max(railCenter + 2, (progressIndex ?? 0) + 1))
        var nextIndex: Int?
        var models: [LineScheduleTimelineRowModel] = []
        models.reserveCapacity(stops.count)
        for (index, row) in stops.enumerated() {
            let passed: Bool
            if !today {
                passed = false
            } else {
                passed = isStopPassed(row, at: index)
            }
            let canceled = isTimelineStopCanceled(row)
            if nextIndex == nil, !passed, !canceled {
                nextIndex = index
            }
            let isNext = index == nextIndex && index > 0 && atStopIndex != index
            let delay: Int?
            if canceled {
                delay = nil
            } else if isCurrentTripLiveGpsOverride {
                delay = passed ? nil : gpsOverrideDelayMinutes()
            } else if let manualDelay {
                delay = manualDelay
            } else if !today || passed {
                delay = nil
            } else {
                let raw = stopTimeDelay(for: row)
                    ?? (connected ? fallbackDelay : nil)
                    ?? (prefersCitywayDelays || usesCitywayVehicles
                        ? row.cell.delayMinutes
                        : (usesGtfsSource ? realtimeTripDelay : nil))
                delay = IDFMLineRealtimeOverlay.displayedDelay(
                    raw: raw, connected: connected || hasFreshPublishedIDFMForecast, primCall: idfmPrimCall(for: row),
                    scheduledDate: row.cell.hasScheduledTime ? row.cell.date : nil
                )
            }
            models.append(
                LineScheduleTimelineRowModel(
                    id: "dir\(citywayDirection)-i\(index)-stop-\(row.id)",
                    stopId: row.id,
                    index: index,
                    name: row.stop.name,
                    subtitle: row.stop.displaySubtitle,
                    scheduled: row.cell.hasScheduledTime || idfmPrimCall(for: row) != nil
                        || (currentTrip?.idfmGTFSJourneyRef != nil && row.cell.date <= Date())
                        ? row.cell.displayTime : "—",
                    date: row.cell.date,
                    isCanceled: canceled,
                    isDisrupted: isStopDisrupted(row.stop) || canceled,
                    passed: passed,
                    isFirst: index == 0,
                    isLast: index == stops.count - 1,
                    isNext: isNext,
                    isSelected: row.id == selectedStopId
                        && (atStopIndex == index || (atStopIndex == nil && !passed)),
                    delay: delay,
                    atStop: atStopIndex == index,
                    distanceText: distances[index],
                    connected: connected,
                    connections: connectionLines(for: row.stop),
                    measureRail: (connected || idfmSample != nil) && index >= measureLo && index <= measureHi,
                    primExpectedDate: !passed && !canceled
                        ? idfmPrimCall(for: row).flatMap(IDFMLineRealtimeOverlay.expectedDate) : nil
                )
            )
        }
        cachedTimelineRowSignature = signature
        cachedTimelineRowModels = models
        return models
    }

    private func timelineRowCacheSignature(
        stops: [LineScheduleTimelineStop],
        selectedStopId: Int?,
        connected: Bool,
        atStopIndex: Int?,
        passedLimit: Int,
        fallbackDelay: Int?,
        manualDelay: Int?
    ) -> Int {
        // Empreinte hachée : la version texte allouait ~30 chaînes + une par
        // arrêt à chaque appel, alors qu'elle sert seulement de comparaison.
        let vehicle = currentTripVehicle
        let shapeFix = currentTripShapeFix()
        var hasher = Hasher()
        hasher.combine(citywayDirection)
        hasher.combine(selectedStopId ?? -1)
        hasher.combine(stops.count)
        hasher.combine(stops.first?.id ?? 0)
        hasher.combine(stops.last?.id ?? 0)
        hasher.combine(connected)
        hasher.combine(isToday)
        hasher.combine(vehicle?.id ?? "")
        hasher.combine(vehicle?.coordinate.map { Int(($0.latitude * 4_000).rounded()) } ?? 0)
        hasher.combine(vehicle?.coordinate.map { Int(($0.longitude * 4_000).rounded()) } ?? 0)
        hasher.combine(vehicle?.currentStatus ?? "")
        hasher.combine(vehicle?.stopSequence ?? -1)
        hasher.combine(vehicle?.stopId ?? "")
        hasher.combine(passedLimit)
        hasher.combine(atStopIndex ?? -9)
        // Index entier seulement : la fraction bouge en continu et ne change
        // pas quelles lignes doivent être mesurées.
        hasher.combine(busRailProgress.map { Int($0.rounded(.down)) } ?? -9)
        hasher.combine(Int(shapeFix?.offset ?? -1))
        hasher.combine(shapeFix?.nextStopIndex ?? -9)
        hasher.combine(fallbackDelay ?? 0)
        hasher.combine(realtimeTripDelay ?? 0)
        hasher.combine(endpointConnections.count)
        hasher.combine(realtimeSkippedStopIds.count)
        hasher.combine(realtimeSkippedStopSequences.count)
        hasher.combine(disruptionSkippedStops.skippedStopIds.count)
        hasher.combine(disruptionSkippedStops.skippedNames.count)
        hasher.combine(manualStatusVersion)
        hasher.combine(currentTripCancelled)
        hasher.combine(manualDelay ?? 0)
        hasher.combine(manualStopSuppressionLookup.count)
        hasher.combine(resolvedGtfsTripId ?? "")
        hasher.combine(realtimeTripCanceled)
        hasher.combine(hasFreshPublishedIDFMForecast)
        hasher.combine(idfmPrimVersion)
        hasher.combine(isCurrentTripLiveGpsOverride)
        hasher.combine(adminGpsFix.map { Int($0.updatedAt.timeIntervalSince1970) } ?? 0)
        hasher.combine(gpsOverrideDelayMinutes() ?? 0)
        for row in stops { hasher.combine(row.cell.delayMinutes ?? 999) }
        return hasher.finalize()
    }

    private func sequentialDistanceLabels(
        stops: [LineScheduleTimelineStop],
        atStopIndex: Int?,
        passedLimit: Int
    ) -> [Int: String] {
        guard let vehicle = currentTripVehicle, let coord = vehicle.coordinate, !stops.isEmpty else {
            return [:]
        }
        let tripId = currentTrip?.id
        if smoothedDistanceTripId != tripId || smoothedDistanceVehicleId != vehicle.id {
            smoothedDistanceByStopId = [:]
            lastDistanceCoordinate = nil
            smoothedDistanceTripId = tripId
            smoothedDistanceVehicleId = vehicle.id
        }
        let vehicleLoc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        if let stamp = lastDistanceCoordinate {
            let moved = CLLocation(latitude: stamp.latitude, longitude: stamp.longitude)
                .distance(from: vehicleLoc)
            if moved >= 8 {
                smoothedDistanceByStopId = [:]
                lastDistanceCoordinate = coord
            }
        } else {
            lastDistanceCoordinate = coord
        }
        let startIdx: Int = {
            if isCurrentTripLiveGpsOverride, let progress = busRailProgress {
                let idx = min(max(0, Int(progress.rounded(.down))), max(0, stops.count - 1))
                let frac = progress - Double(idx)
                if atStopIndex == idx || frac < 0.05 {
                    return idx
                }
                return min(idx + 1, max(0, stops.count - 1))
            }
            return min(max(0, passedLimit), stops.count)
        }()
        guard startIdx < stops.count else { return [:] }
        let start = stops[startIdx].stop
        var raw = vehicleLoc.distance(from: CLLocation(latitude: start.latitude, longitude: start.longitude))
        raw = max(0, raw)
        var labels: [Int: String] = [:]
        func store(index: Int, meters: CLLocationDistance) {
            var value = meters
            if let previous = smoothedDistanceByStopId[index], value > previous + 20 {
                value = previous
            }
            smoothedDistanceByStopId[index] = value
            guard atStopIndex != index, index >= startIdx else { return }
            labels[index] = value < 1000
                ? "\(Int(value.rounded())) m"
                : String(format: "%.1f km", value / 1000)
        }
        store(index: startIdx, meters: raw)
        if startIdx + 1 < stops.count {
            for idx in startIdx..<(stops.count - 1) {
                let a = stops[idx].stop
                let b = stops[idx + 1].stop
                raw += CLLocation(latitude: a.latitude, longitude: a.longitude)
                    .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
                if let prev = smoothedDistanceByStopId[idx] {
                    raw = max(raw, prev)
                }
                store(index: idx + 1, meters: raw)
            }
        }
        return labels
    }

    private func beginGtfsVehiclePolling() {
        usesCitywayVehicles = false
        if vehicleTask?.isCancelled == true {
            vehicleTask = nil
        }
        guard vehicleTask == nil else { return }
        vehicleTask = Task { [weak self] in
            guard let self else { return }
            await CitywaySDHPositionCache.shared.clear(
                networkId: self.route.networkId,
                routeId: self.route.routeId
            )
            await self.pollGtfsVehicles()
        }
    }

    func refreshDepotCatalog() async {
        guard !IDFMTransportSource.matches(route.networkId) else { return }
        await CitywayDepotCatalog.shared.refresh(force: true)
    }

    private func startDepotCatalogUpdates() {
        guard depotCatalogTask == nil else { return }
        depotCatalogTask = Task {
            await CitywayDepotCatalog.shared.refresh(force: true)
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 300_000_000_000) }
                catch { return }
                guard !Task.isCancelled else { return }
                if UIApplication.shared.applicationState == .active {
                    await CitywayDepotCatalog.shared.refresh()
                }
            }
        }
    }

    func startVehicleTracking() {
        guard !LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) else {
            usesCitywayVehicles = false
            startIDFMRealtime()
            return
        }
        if !IDFMTransportSource.matches(route.networkId) { startDepotCatalogUpdates() }
        startManualStatusUpdates()
        if vehicleTask?.isCancelled == true {
            vehicleTask = nil
        }
        guard vehicleTask == nil else { return }
        // Amétis / Ilévia / horaires déjà GTFS : GTFS-RT tout de suite.
        // STAR et les autres GTFS-RT passent par `usesCitywayMap` (comme Destination).
        if usesGtfsSource
            || InstantSystemNetworkSource.source(forTumNetworkId: route.networkId) != nil
            || IleviaTrafficSource.matches(tumNetworkId: route.networkId) {
            beginGtfsVehiclePolling()
            return
        }
        vehicleTask = Task { [weak self] in
            guard let self else { return }
            let useCityway = await LineScheduleRoutingCache.shared.usesCitywayMap(
                networkId: route.networkId,
                networkType: networkType
            )
            if Task.isCancelled { return }
            if !useCityway {
                await CitywaySDHPositionCache.shared.clear(
                    networkId: self.route.networkId,
                    routeId: self.route.routeId
                )
                await MainActor.run { self.usesCitywayVehicles = false }
                await self.pollGtfsVehicles()
                return
            }
            let shortName = route.routeShortName ?? route.routeId
            async let resolvedTask = CitywaySDHLineResolver.resolve(
                networkId: route.networkId,
                routeShortName: shortName,
                routeId: route.routeId
            )
            async let snapTask = CitywaySDHPositionCache.shared.snapshot(
                networkId: route.networkId, routeId: route.routeId
            )
            guard let resolved = await resolvedTask else {
                await MainActor.run {
                    self.usesCitywayVehicles = false
                    self.vehicleTask = nil
                    guard self.usesGtfsSource else { return }
                    self.beginGtfsVehiclePolling()
                }
                return
            }
            if Task.isCancelled { return }
            await MainActor.run {
                self.usesCitywayVehicles = true
                self.startCitywayScheduleDelayRefresh()
            }

            let snap = await snapTask
            if Task.isCancelled { return }
            await MainActor.run {
                self.applyCachedVehicleSnapshot(snap)
            }

            await CitywaySDHPositionCache.shared.markPreferred(
                networkId: route.networkId,
                routeId: route.routeId
            )

            let fleet = await CitywaySDHLineBroker.shared.fleetSnapshot(
                lineId: resolved.lineId,
                baseURL: resolved.baseURL
            )
            for event in fleet {
                await self.handleVehicleEvent(event, expectedLineId: resolved.lineId, publish: false)
            }
            await MainActor.run { self.publishVehicles() }

            while !Task.isCancelled {
                let stream = await CitywaySDHLineBroker.shared.subscribe(
                    lineId: resolved.lineId,
                    baseURL: resolved.baseURL,
                    directions: [1, 2]
                )
                for await event in stream {
                    guard !Task.isCancelled else { return }
                    await self.handleVehicleEvent(event, expectedLineId: resolved.lineId)
                }
                guard !Task.isCancelled else { return }
                await CitywaySDHLineBroker.shared.reviveStaleSessions()
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }

    func stopVehicleTracking() {
        invalidateTripHydration()
        clearIDFMRealtime()
        depotCatalogTask?.cancel()
        depotCatalogTask = nil
        manualStatusTask?.cancel()
        manualStatusTask = nil
        manualStatusGeneration &+= 1
        tripIdentityGeneration &+= 1
        vehicleTask?.cancel()
        vehicleTask = nil
        citywayDelayRefreshTask?.cancel()
        citywayDelayRefreshTask = nil
        timelinePublishTask?.cancel()
        timelinePublishTask = nil
        persistVehiclesTask?.cancel()
        persistVehiclesTask = nil
        publishVehiclesTask?.cancel()
        publishVehiclesTask = nil
        pendingPublishForce = false
        let dropped = pendingDroppedVehicleKeys
        let live = vehicles
        pendingDroppedVehicleKeys = []
        if !dropped.isEmpty || !live.isEmpty {
            Task {
                if !dropped.isEmpty {
                    await CitywaySDHPositionCache.shared.remove(
                        vehicleKeys: dropped,
                        networkId: self.route.networkId,
                        routeId: self.route.routeId
                    )
                }
                if !live.isEmpty {
                    await CitywaySDHPositionCache.shared.store(
                        live, networkId: self.route.networkId, routeId: self.route.routeId
                    )
                }
            }
        }
    }

    func setIDFMRealtimeActive(_ active: Bool) {
        guard LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) else { return }
        if active { startIDFMRealtime() } else { clearIDFMRealtime() }
    }

    private func clearIDFMRealtime() {
        clearIDFMTimelineRail()
        idfmPrimGeneration &+= 1
        idfmPrimTask?.cancel()
        idfmPrimTask = nil
        idfmPrimSnapshot = nil
        idfmPrimMatches = []
        // Lifecycle pauses invalidate predictions, not the manually chosen
        // course identity. A day change clears this dictionary before calling.
        let retainedNative = selectedTripId.flatMap { idfmNativeCourses[$0] }
        idfmNativeCourses = retainedNative.map { [$0.tripID: $0] } ?? [:]
        idfmNativeVersion &+= 1
        isIDFMRealtimeInitialLoading = false
        invalidateIDFMRealtimeRows()
    }

    private func invalidateIDFMRealtimeRows() {
        cachedTimelineRowSignature = nil
        idfmPrimVersion &+= 1
    }

    private func updateIDFMRealtimeMatches() {
        if let snapshot = idfmPrimSnapshot, let bundle, isToday {
            idfmPrimMatches = IDFMPrimMatcher.matches(
                snapshot: snapshot, routeId: route.routeId,
                schedules: Array(bundle.schedules.values)
            )
            idfmPrimMatches += idfmNativeCourses.values.map(\.match)
        } else {
            idfmPrimMatches = []
        }
        invalidateIDFMRealtimeRows()
    }

    private func acceptIDFMRealtimeSnapshot(_ snapshot: IDFMPrimSnapshot,
        prepared: IDFMRealtimeService.PreparedSnapshot? = nil, at date: Date = Date()) {
        guard LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId), isToday,
              UIApplication.shared.applicationState == .active else { return }
        var matches = prepared?.matches ?? bundle.map {
            IDFMPrimMatcher.matches(snapshot: snapshot, routeId: route.routeId,
                                    schedules: Array($0.schedules.values), at: date)
        } ?? []
        let native = prepared?.nativeCourses ?? bundle.map {
            IDFMGTFSNativeSchedule.nativeCourses(snapshot: snapshot, routeId: route.routeId,
                metadata: Array($0.schedules.values), at: date)
        } ?? []
        let identifiedJourneys = Set(matches.filter { $0.tripId > 0 }.map(\.journeyRef))
        let nativeCourses = native.filter { !identifiedJourneys.contains($0.journeyRef) }
        matches += nativeCourses.map(\.match)
        let previousCalls = IDFMLineRealtimeOverlay.calls(
            snapshot: idfmPrimSnapshot, matches: idfmPrimMatches,
            tripId: currentTrip?.id, direction: citywayDirection, at: date)
        let incomingCalls = IDFMLineRealtimeOverlay.calls(
            snapshot: snapshot, matches: matches,
            tripId: currentTrip?.id, direction: citywayDirection, at: date)
        let previousJourneys = Set(previousCalls.values.map(\.journeyRef))
        let previousStops = previousCalls.values.reduce(into: Set<String>()) {
            $0.formUnion($1.matchingStopRefs)
        }
        let cancelsPreviousJourney = snapshot.freshCalls(at: date).contains {
            $0.isCancelled == true && $0.lineRef == IDFMPrimIdentity.lineRef(routeId: route.routeId)
                && previousJourneys.contains($0.journeyRef)
                && !$0.matchingStopRefs.isDisjoint(with: previousStops)
        }
        isIDFMRealtimeInitialLoading = false
        // A partial first provider response must not erase a still-valid course
        // from the previous refresh. Retain its original snapshot and expiry;
        // a matched update or explicit cancellation always takes precedence.
        guard previousCalls.isEmpty || !incomingCalls.isEmpty || cancelsPreviousJourney else { return }
        var nextNative = Dictionary(uniqueKeysWithValues: nativeCourses.map { ($0.tripID, $0) })
        // Retain a manually selected course's identity/rows after it leaves the
        // feed, but never retain its forecasts or marker beyond their expiry.
        if let selectedTripId, nextNative[selectedTripId] == nil,
           let previous = idfmNativeCourses[selectedTripId] { nextNative[selectedTripId] = previous }
        idfmNativeCourses = nextNative
        idfmNativeVersion &+= 1
        idfmPrimSnapshot = snapshot
        idfmPrimMatches = matches
        invalidateIDFMRealtimeRows()
        if currentTrip != nil {
            ensureTripShapeMatcher()
            refreshIDFMTimelineRail(at: date)
        }
    }

    private var currentIDFMPrimCalls: [Int: IDFMPrimCall] {
        guard LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId), isToday,
              UIApplication.shared.applicationState == .active else { return [:] }
        return IDFMLineRealtimeOverlay.calls(
            snapshot: idfmPrimSnapshot, matches: idfmPrimMatches,
            tripId: currentTrip?.id, direction: citywayDirection, at: Date()
        )
    }

    private func idfmPrimCall(for row: LineScheduleTimelineStop) -> IDFMPrimCall? {
        currentIDFMPrimCalls[row.stop.order]
    }

    var hasIDFMRealtimeForecast: Bool { !currentIDFMPrimCalls.isEmpty }

    var hasIDFMUnmatchedForecasts: Bool {
        guard LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId), isToday,
              UIApplication.shared.applicationState == .active else { return false }
        return IDFMLineRealtimeOverlay.hasUnmatchedForecasts(
            snapshot: idfmPrimSnapshot, routeId: route.routeId,
            stops: timelineStops.map(\.stop), at: Date()
        )
    }

    /// A fresh-forecast estimate for the selected course, never a GPS vehicle.
    /// The map samples this immutable plan locally; animation adds no API calls
    /// and does not invalidate the whole SwiftUI timetable on every frame.
    var idfmEstimatedJourney: IDFMEstimatedVehicleJourney? {
        guard LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId), isToday,
              UIApplication.shared.applicationState == .active,
              loadedDayKey == CitywayLineScheduleService.dayKey(selectedDate),
              hasIDFMRealtimeForecast,
              !currentTripCancelled, let trip = currentTrip else { return nil }
        let rows = timelineStops
        guard rows.count >= 2, let matcher = tripShapeMatcher,
              matcher.stopCount == rows.count,
              tripShapeMatcherKey == tripShapeCacheKey(tripId: trip.id, stopCount: rows.count)
        else { return nil }

        var hasher = Hasher()
        hasher.combine(tripKey)
        hasher.combine(tripShapeVersion)
        hasher.combine(idfmPrimVersion)
        let key = hasher.finalize()
        if cachedIDFMEstimatedJourneyKey == key { return cachedIDFMEstimatedJourney }
        let match = idfmPrimMatches.first { $0.tripId == trip.id && $0.direction == citywayDirection }
        let matchedCallIds = Set(match?.callsByStopOrder.values.map(\.id) ?? [])
        // Keep only this course's delivered calls in the animation plan. A line
        // snapshot can contain hundreds of other trains, irrelevant per frame.
        let journeySnapshot = idfmPrimSnapshot.map {
            IDFMPrimSnapshot(calls: $0.calls.filter { matchedCallIds.contains($0.id) },
                             fetchedAt: $0.fetchedAt, expiresAt: $0.expiresAt)
        }
        // Offsets can change when earlier stops arrive. Compute this once per
        // immutable plan so a glide never mixes two geometry coordinate systems.
        var geometryHasher = Hasher()
        for coordinate in matcher.pathBetweenStops ?? [] {
            geometryHasher.combine(coordinate.latitude)
            geometryHasher.combine(coordinate.longitude)
        }
        for offset in matcher.stopOffsets { geometryHasher.combine(offset) }
        for row in rows { geometryHasher.combine(row.stop.order) }
        let journey = IDFMEstimatedVehicleJourney(
            id: "\(route.routeId)|\(loadedDayKey ?? "")|\(citywayDirection)|\(trip.id)",
            stops: rows.map {
                IDFMVehicleProgress.Stop(order: $0.stop.order, arrival: $0.cell.arrivalDate,
                                         departure: $0.cell.date, isCancelled: $0.cell.isCanceled)
            },
            calls: match?.callsByStopOrder ?? [:],
            snapshot: journeySnapshot,
            matcher: matcher,
            serviceDay: calendar.dateInterval(of: .day, for: selectedDate),
            geometryID: geometryHasher.finalize()
        )
        cachedIDFMEstimatedJourney = journey
        cachedIDFMEstimatedJourneyKey = key
        return journey
    }

    /// The complete stop sequence can grow when history arrives. A previous
    /// local row index must never be reused against the new sequence.
    var idfmTimelineLayoutKey: String {
        guard LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId), let trip = currentTrip else { return "" }
        return "\(route.routeId)|\(loadedDayKey ?? "")|\(citywayDirection)|\(trip.id)|"
            + timelineStops.map { "\($0.stop.order):\($0.stop.id)" }.joined(separator: ",")
    }

    func refreshIDFMTimelineRail(at date: Date = Date()) {
        guard LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) else { return }
        guard let sample = idfmEstimatedJourney?.timelineProgress(at: date) else {
            clearIDFMTimelineRail()
            return
        }
        let key = idfmTimelineLayoutKey
        guard idfmRailLayoutKey != key || idfmRailUpdatedAt.map({
            date < $0 || date.timeIntervalSince($0) >= IDFMEstimatedMarkerMotion.positionInterval
        }) ?? true else { return }
        idfmRailLayoutKey = key
        idfmRailUpdatedAt = date
        cachedTimelineRowSignature = nil
        busRail.idfmSample = sample
        busRail.progress = sample.progress
    }

    func clearIDFMTimelineRail() {
        guard LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) else { return }
        idfmRailLayoutKey = nil
        idfmRailUpdatedAt = nil
        if busRail.idfmSample != nil {
            cachedTimelineRowSignature = nil
            busRail.idfmSample = nil
        }
        if busRail.progress != nil { busRail.progress = nil }
    }

    private func restartIDFMRealtimeForSelection() {
        guard LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId), isToday else { return }
        idfmPrimGeneration &+= 1
        idfmPrimTask?.cancel()
        idfmPrimTask = nil
        // Keep fresh predictions for this line while resolving the new course.
        startIDFMRealtime()
    }

    private func startIDFMRealtime() {
        guard LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId), isToday,
              UIApplication.shared.applicationState == .active,
              idfmPrimTask == nil else { return }
        let generation = idfmPrimGeneration
        isIDFMRealtimeInitialLoading = true
        let routeID = route.routeId
        idfmPrimTask = Task { [weak self] in
            // Start the shared line request while Cityway is still loading.
            // Its cache/coalescing avoids a second request when the grid arrives.
            let prefetch = Task { await IDFMRealtimeService.shared.preload(routeId: routeID) }
            defer { prefetch.cancel() }
            // A return after a day/app-state change must not leave a completed
            // handle blocking the next start. An older task never clears its replacement.
            defer {
                if let self, generation == self.idfmPrimGeneration {
                    self.idfmPrimTask = nil
                    self.isIDFMRealtimeInitialLoading = false
                }
            }
            while !Task.isCancelled {
                guard let self, self.isToday,
                      UIApplication.shared.applicationState == .active else { return }
                // The timetable supplies official stop identities and the exact
                // course signature needed by both realtime providers.
                let requestedDayKey = CitywayLineScheduleService.dayKey(self.selectedDate)
                guard let bundle = self.bundle, !bundle.schedules.isEmpty,
                      self.loadedDayKey == requestedDayKey else {
                    do { try await Task.sleep(nanoseconds: 500_000_000) }
                    catch { return }
                    continue
                }
                let requestStartedAt = Date()
                let requestedTripID = self.currentTrip?.id
                let requestedDirection = self.citywayDirection
                let requestedScheduleVersion = self.scheduleVersion
                do {
                    _ = try await IDFMRealtimeService.shared.lineSnapshot(routeId: self.route.routeId,
                        schedules: Array(bundle.schedules.values), preferredTripID: requestedTripID,
                        preferredDirection: requestedDirection,
                        allowNativeCourses: self.allowAutoLiveTrip && self.isLiveClock || (requestedTripID ?? 0) < 0,
                        onPreparedUpdate: { [weak self] prepared in
                            guard !Task.isCancelled, let model = self else { return }
                            await MainActor.run {
                                guard generation == model.idfmPrimGeneration,
                                      requestedScheduleVersion == model.scheduleVersion,
                                      model.loadedDayKey == requestedDayKey,
                                      CitywayLineScheduleService.dayKey(model.selectedDate) == requestedDayKey,
                                      model.isToday, UIApplication.shared.applicationState == .active else { return }
                                model.acceptIDFMRealtimeSnapshot(prepared.snapshot, prepared: prepared)
                                model.adoptLiveTripIfNeeded()
                            }
                        })
                    guard !Task.isCancelled, generation == self.idfmPrimGeneration,
                          self.isToday, UIApplication.shared.applicationState == .active else { return }
                    // The prepared callback already published this response.
                    // Do not rematch/rebuild the whole line on the main thread.
                } catch {
                    guard !Task.isCancelled, generation == self.idfmPrimGeneration else { return }
                    self.idfmPrimSnapshot = IDFMLineRealtimeOverlay.retainedAfterFailure(self.idfmPrimSnapshot, at: Date())
                    self.isIDFMRealtimeInitialLoading = false
                    self.updateIDFMRealtimeMatches()
                }
                self.adoptLiveTripIfNeeded()
                if self.scheduleVersion != requestedScheduleVersion { continue }
                if self.currentTrip?.id != requestedTripID || self.citywayDirection != requestedDirection { continue }
                // Count from request start, not completion. Renew before the
                // selected course expires, leaving time for a slow provider.
                let expiry = self.currentIDFMPrimCalls.values.compactMap(\.realtimeValidUntil).min()
                    ?? self.idfmPrimSnapshot?.expiresAt
                let refreshAt = max(Date().addingTimeInterval(5),
                    min(requestStartedAt.addingTimeInterval(30), expiry?.addingTimeInterval(-15) ?? .distantFuture))
                while Date() < refreshAt {
                    let wait = min(5, max(0.05, refreshAt.timeIntervalSinceNow))
                    do { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
                    catch { return }
                    guard !Task.isCancelled, generation == self.idfmPrimGeneration else { return }
                    self.invalidateIDFMRealtimeRows()
                    self.adoptLiveTripIfNeeded()
                    if self.currentTrip?.id != requestedTripID || self.citywayDirection != requestedDirection { break }
                }
            }
        }
    }

    private func startManualStatusUpdates() {
        guard manualStatusTask == nil else { return }
        manualStatusTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 10_000_000_000) }
                catch { break }
                guard let self, !Task.isCancelled else { break }
                await self.refreshManualTripStatus()
                // Une identité absente peut devenir résoluble après une reconnexion.
                if self.currentTrip?.id != nil,
                   self.resolvedGtfsTripId == nil || self.resolvedGtfsTripId == self.currentTrip.map({ String($0.id) }) {
                    await self.refreshResolvedGtfsTripId()
                }
            }
        }
    }

    func startLineDisruptionUpdates() {
        guard !LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) else { return }
        guard disruptionRefreshTask == nil else { return }
        disruptionRefreshTask = Task { [weak self] in
            await self?.loadLineDisruptions()
            while !Task.isCancelled {
                let isIDFM = IDFMTransportSource.matches(self?.route.networkId ?? "")
                let delay = isIDFM ? await IDFMTrafficService.shared.refreshDelay() : 300
                do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                catch { break }
                guard !Task.isCancelled else { break }
                self?.loadedLineDisruptions.removeAll { !OiseMobDisruptionFormatting.isRelevant($0) }
                await self?.loadLineDisruptions()
            }
        }
    }

    func loadLineDisruptions() async {
        guard !LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) else { return }
        let lineNumber = route.routeShortName ?? route.routeId
        let all = await OiseMobDisruptionService.shared.disruptionsForLine(
            networkId: route.networkId,
            routeShortName: lineNumber,
            routeId: route.routeId,
            activeOnlyAt: nil
        )
        guard !Task.isCancelled else { return }
        let now = Date()
        loadedLineDisruptions = all.disruptions.filter { OiseMobDisruptionFormatting.isRelevant($0, at: now) }
        lineDisruptionNetworkId = all.citywayNetworkId
        lineDisruptionsForStopMatching = all.disruptions
        refreshDisruptionSkippedStops()
    }

    func refreshDisruptionSkippedStops() {
        guard let citywayId = lineDisruptionNetworkId else {
            disruptionSkippedStops = .empty
            return
        }
        let lineNumber = route.routeShortName ?? route.routeId
        disruptionSkippedStops = OiseMobDisruptionSkippedStops.compute(
            disruptions: lineDisruptionsForStopMatching,
            citywayNetworkId: citywayId,
            routeShortName: lineNumber,
            routeId: route.routeId,
            directionId: gtfsDirectionId,
            tripHeadsign: currentTrip?.destination,
            stopTimes: favoriteStopTimes,
            referenceDate: timelineStops.first?.cell.date ?? selectedDate
        )
    }

    private func startCitywayScheduleDelayRefresh() {
        citywayDelayRefreshTask?.cancel()
        guard usesCitywayVehicles, !usesGtfsSource, (bundle?.lineId ?? 0) > 0 else { return }
        citywayDelayRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshCitywayScheduleDelays()
                try? await Task.sleep(nanoseconds: 40_000_000_000)
            }
        }
    }

    /// Retards SAE Cityway (Schedules/Line realTime), même sans véhicule GPS.
    private func refreshCitywayScheduleDelays() async {
        guard !isCurrentTripLiveGpsOverride else { return }
        guard usesCitywayVehicles, !usesGtfsSource, isToday else { return }
        guard let trip = currentTrip, let bundle, bundle.lineId > 0 else { return }
        let tripId = trip.id
        let direction = citywayDirection
        citywayDelayGeneration += 1
        let generation = citywayDelayGeneration
        let hours = await CitywayLineScheduleService.shared.tripRealtimeHours(
            lineId: bundle.lineId,
            direction: direction,
            vehicleJourneyId: tripId,
            date: selectedDate,
            baseURL: bundle.baseURL
        )
        guard generation == citywayDelayGeneration,
              currentTrip?.id == tripId,
              !hours.isEmpty,
              let schedule = activeSchedule
        else { return }
        let updated = schedule.applyingTripRealtime(tripId: tripId, hours: hours)
        guard updated != schedule, let current = self.bundle else { return }
        withAnimation(.spring(duration: 0.4)) {
            self.bundle = current.replacingSchedule(updated)
            cachedTimelineRowSignature = nil
        }
    }

    private func pollGtfsVehicles() async {
        while !Task.isCancelled {
            async let vehiclesTask = fetchGtfsLineVehicles()
            async let realtimeTask: Void = refreshGtfsTripRealtime()
            let list = await vehiclesTask
            await realtimeTask
            var next: [String: ActiveVehiclePosition] = [:]
            for vehicle in list {
                if shouldSuppressFeedVehicle(vehicle) {
                    rememberHijackedFeedVehicle(vehicle)
                }
                next[vehicle.id] = vehicle
            }
            liveVehicles = next
            publishVehicles()
            try? await Task.sleep(nanoseconds: 8_000_000_000)
        }
    }

    private func clearRealtimeDelays() {
        publishedForecastExpiryTask?.cancel()
        publishedForecastExpiryTask = nil
        publishedIDFMForecast = nil
        publishedIDFMForecastContext = nil
        realtimeGeneration += 1
        realtimeStopDelaysByStopId = [:]
        realtimeStopDelaysBySequence = [:]
        realtimeTripDelay = nil
        realtimeSkippedStopIds = []
        realtimeSkippedStopSequences = []
        realtimeTripCanceled = false
        cachedTimelineRowSignature = nil
    }

    private func scheduledStopTimesForRealtime() -> [StopTimeEntry] {
        let key = tripKey
        if cachedRealtimeStopTimesKey == key { return cachedRealtimeStopTimes }
        let entries = buildScheduledStopTimesForRealtime()
        cachedRealtimeStopTimesKey = key
        cachedRealtimeStopTimes = entries
        return entries
    }

    private func buildScheduledStopTimesForRealtime() -> [StopTimeEntry] {
        let cal = Calendar.current
        return timelineStops.enumerated().map { index, row in
            let comps = cal.dateComponents([.hour, .minute, .second], from: row.cell.date)
            let clock = String(
                format: "%02d:%02d:%02d",
                comps.hour ?? 0,
                comps.minute ?? 0,
                comps.second ?? 0
            )
            let stopId = row.stop.code?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedId = (stopId?.isEmpty == false ? stopId : nil) ?? String(row.stop.id)
            return StopTimeEntry(
                stopId: resolvedId,
                arrivalTime: clock,
                departureTime: clock,
                stopSequence: row.stop.gtfsSequence ?? (row.stop.order > 0 ? row.stop.order : index + 1),
                stops: StopInfo(
                    stopId: resolvedId,
                    stopName: row.stop.name,
                    city: row.stop.locality,
                    stopDesc: nil,
                    stopLat: row.stop.latitude,
                    stopLon: row.stop.longitude
                )
            )
        }
    }

    private func refreshGtfsTripRealtime() async {
        guard !isCurrentTripLiveGpsOverride else { return }
        guard usesGtfsSource, !usesCitywayVehicles, !prefersCitywayDelays, isToday else { return }
        guard let trip = currentTrip, let gtfsId = gtfsTripIdByInt[trip.id] else { return }
        let generation = realtimeGeneration
        let tripKey = trip.id
        let requestedDate = selectedDate
        let requestedServiceDate = currentServiceDate
        let requestedDirection = citywayDirection
        let source = sourceVersion
        let scheduleGeneration = scheduleLoadGeneration
        func isCurrent() -> Bool {
            !Task.isCancelled && generation == realtimeGeneration
                && currentTrip?.id == tripKey && selectedDate == requestedDate
                && currentServiceDate == requestedServiceDate
                && citywayDirection == requestedDirection && sourceVersion == source
                && scheduleLoadGeneration == scheduleGeneration
                && usesGtfsSource && !usesCitywayVehicles && !prefersCitywayDelays
        }
        let published: Bool
        do { published = try await GTFSAppSource.resolve(networkId: route.networkId) }
        catch { return }
        guard isCurrent() else { return }
        let scheduled: [StopTimeEntry]
        let result: TripRealtimeSnapshot?
        if published {
            // Keep the feed's raw IDs, sequence zero and 25h+ clocks.
            do { scheduled = try await GTFSAppDataService.shared.tripStopTimes(networkId: route.networkId, tripId: gtfsId) }
            catch { return }
            guard isCurrent() else { return }
            result = await PublishedGTFSMapRealtime.snapshot(networkId: route.networkId, tripId: gtfsId,
                stops: scheduled, expectedServiceDate: requestedServiceDate, routeId: route.routeId)
        } else {
            scheduled = scheduledStopTimesForRealtime()
            guard !scheduled.isEmpty else { return }
            result = await VehicleRealtimeService.fetchTripRealtime(networkId: route.networkId,
                routeId: route.routeId, tripId: gtfsId, scheduledStopTimes: scheduled)
        }
        guard isCurrent() else { return }
        guard let snapshot = result, snapshot.isFresh() else {
            if published { clearRealtimeDelays() }
            return
        }

        if LineScheduleSourcePolicy.isPublishedIDFM(networkId: route.networkId) {
            publishedForecastExpiryTask?.cancel()
            publishedIDFMForecastContext = (gtfsId, GTFSAppSource.serviceDateString(on: requestedServiceDate))
            publishedIDFMForecast = snapshot
            if let expiry = snapshot.expiresAt {
                let wait = max(0, expiry.timeIntervalSinceNow)
                publishedForecastExpiryTask = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: UInt64(min(wait, 86_400) * 1_000_000_000)) }
                    catch { return }
                    guard let self, self.currentTrip?.id == tripKey,
                          self.publishedIDFMForecast?.expiresAt == expiry else { return }
                    self.clearRealtimeDelays()
                    self.cachedTimelineRowSignature = nil
                }
            }
        }

        var bySeq = snapshot.delayByStopSequence
        var byId = snapshot.delayByStopId
        let skippedSeq = Set(snapshot.skippedByStopSequence.compactMap { $0.value ? $0.key : nil })
        let skippedIds = Set(snapshot.skippedByStopId.compactMap { $0.value ? $0.key : nil })
        let publishedIDFM = LineScheduleSourcePolicy.isPublishedIDFM(networkId: route.networkId)
        // The official IDFM adapter proves each stop occurrence independently.
        // Do not propagate one prediction through the rest of a static course.
        let sanitizedTrip = publishedIDFM ? nil : TripRealtimeDelaySanitizer.sanitize(
            delayByStopSequence: &bySeq,
            delayByStopId: &byId,
            scheduledStopTimes: scheduled,
            tripDelayMinutes: snapshot.tripDelayMinutes,
            skippedStopSequences: skippedSeq,
            skippedStopIds: skippedIds
        )
        var mergedId = published ? [:] : realtimeStopDelaysByStopId
        var mergedSeq = published ? [:] : realtimeStopDelaysBySequence
        for (sid, delay) in byId { mergedId[sid] = delay }
        for (seq, delay) in bySeq { mergedSeq[seq] = delay }
        withAnimation(.spring(duration: 0.4)) {
            realtimeStopDelaysByStopId = mergedId
            realtimeStopDelaysBySequence = mergedSeq
            realtimeTripDelay = publishedIDFM ? nil : (sanitizedTrip ?? snapshot.tripDelayMinutes)
            realtimeSkippedStopIds = skippedIds
            realtimeSkippedStopSequences = skippedSeq
            realtimeTripCanceled = snapshot.tripCanceled
            // A new snapshot can move the suppression to another visit without
            // changing the number of skipped stops used by the previous cache.
            cachedTimelineRowSignature = nil
        }
    }

    private func fetchGtfsLineVehicles() async -> [ActiveVehiclePosition] {
        if cachedHasVehicleApi == nil {
            cachedHasVehicleApi = await VehicleRealtimeService.hasVehicleApi(networkId: route.networkId)
        }
        let raw: [ActiveVehiclePosition]
        if cachedHasVehicleApi == false {
            raw = await VehicleRealtimeService.fetchApproximateVehiclePositions(
                networkId: route.networkId,
                routeId: route.routeId
            )
        } else {
            var live = await VehicleRealtimeService.fetchVehiclePositions(networkId: route.networkId)
            if live.isEmpty {
                live = (try? await SupabaseService.shared.fetchActiveVehicles(
                    networkId: route.networkId,
                    minutesAgo: 5
                )) ?? []
            }
            raw = live
        }
        return raw.filter { vehicle in
            guard !VehicleLastMovedStore.shouldDropFromMap(vehicle) else { return false }
            if GTFSAppSource.isEnabled(networkId: route.networkId) { return vehicle.routeId == route.routeId }
            return SupabaseService.routeIdsMatch(vehicle.routeId, route.routeId)
        }
    }

    private func handleVehicleEvent(
        _ event: CitywaySDHVehicleEvent,
        expectedLineId: Int,
        publish: Bool = true
    ) async {
        if let channel = event.effectiveLineId, channel != expectedLineId { return }
        let shortName = route.routeShortName ?? route.routeId
        guard CitywaySDHVehicleMatching.payloadBelongsToRoute(
            event.payload,
            routeShortName: shortName,
            directionName: activeDirectionName
        ) else { return }

        switch event {
        case .obsolete:
            if let vehicle = event.payload.toActiveVehiclePosition(
                networkId: route.networkId, routeId: route.routeId
            ) {
                dropVehicleRealtime(vehicle.id, journeyId: event.payload.vJourneyId)
                if selectedVehicleId == vehicle.id { selectedVehicleId = nil }
                if publish { requestPublishVehicles() }
                Task {
                    await CitywaySDHPositionCache.shared.remove(
                        vehicleKeys: [vehicle.id, vehicle.globalMapKey],
                        networkId: route.networkId,
                        routeId: route.routeId
                    )
                }
            }
        case .upsert:
            guard let vehicle = event.payload.toActiveVehiclePosition(
                networkId: route.networkId, routeId: route.routeId
            ) else { return }
            let vj = event.payload.vJourneyId
            if shouldSuppressCitywayJourney(vj) || shouldSuppressFeedVehicle(vehicle) {
                rememberHijackedFeedVehicle(vehicle)
            }
            if let existing = liveVehicles[vehicle.id],
               Self.isFresherVehicle(existing, than: vehicle) {
                storeStopTimes(event.payload.stopTimeList ?? [], vehicleId: vehicle.id, journeyId: vj)
                return
            }
            let previousDestination = depotDestination(for: vehicle)
            let previousVj = journeyByVehicleId[vehicle.id]
            if let previousVj, let vj, previousVj != vj {
                destinationByVehicleId.removeValue(forKey: vehicle.id)
            }
            if let destination = event.payload.destination?.trimmingCharacters(in: .whitespacesAndNewlines),
               !destination.isEmpty {
                destinationByVehicleId[vehicle.id] = destination
            }
            if let existing = liveVehicles[vehicle.id], Self.isSameLiveFix(existing, vehicle),
               previousVj == vj {
                storeStopTimes(event.payload.stopTimeList ?? [], vehicleId: vehicle.id, journeyId: vj)
                if let dir = event.payload.direction {
                    directionByVehicleId[vehicle.id] = dir
                }
                if publish, previousDestination != depotDestination(for: vehicle) {
                    requestPublishVehicles(forceSwiftUI: true)
                }
                return
            }
            VehicleLastMovedStore.noteHeard(for: vehicle)
            liveVehicles[vehicle.id] = vehicle
            if let vj {
                journeyByVehicleId[vehicle.id] = vj
                if let previousVj, previousVj != vj {
                    stopTimesByVehicleId.removeValue(forKey: vehicle.id)
                    stopTimesByJourneyId.removeValue(forKey: previousVj)
                    smoothedDistanceByStopId = [:]
                    lastDistanceCoordinate = nil
                    smoothedDistanceVehicleId = nil
                }
                if usesGtfsSource, hashedTripIdByJourneyId[vj] == nil {
                    Task { await self.bindCitywayJourneyToGtfsTrip(vj) }
                }
            }
            if let dir = event.payload.direction {
                directionByVehicleId[vehicle.id] = dir
            }
            storeStopTimes(event.payload.stopTimeList ?? [], vehicleId: vehicle.id, journeyId: vj)
            if publish {
                requestPublishVehicles(forceSwiftUI: previousDestination != depotDestination(for: vehicle))
            }
        }
    }

    private func applyCachedVehicleSnapshot(_ snap: [ActiveVehiclePosition]) {
        let filtered = snap.filter { vehicle in
            guard SupabaseService.routeIdsMatch(vehicle.routeId, route.routeId) else { return false }
            guard !VehicleLastMovedStore.shouldDropFromMap(vehicle) else { return false }
            if let age = vehicle.elapsedSeconds, age >= 90 { return false }
            return true
        }
        guard !filtered.isEmpty else { return }
        for item in filtered {
            if shouldSuppressFeedVehicle(item) {
                rememberHijackedFeedVehicle(item)
            }
            if let existing = liveVehicles[item.id],
               Self.isFresherVehicle(existing, than: item) {
                continue
            }
            liveVehicles[item.id] = item
        }
        publishVehicles()
    }

    private func requestPublishVehicles(forceSwiftUI: Bool = false) {
        pendingPublishForce = pendingPublishForce || forceSwiftUI
        if publishVehiclesTask != nil { return }
        publishVehiclesTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 48_000_000)
            guard let self, !Task.isCancelled else { return }
            self.publishVehiclesTask = nil
            let force = self.pendingPublishForce
            self.pendingPublishForce = false
            self.publishVehicles(forceSwiftUI: force)
        }
    }

    private func isAdminGpsOverrideVehicle(_ vehicle: ActiveVehiclePosition) -> Bool {
        AdminTripLiveGpsStore.isOverrideVehicle(vehicle)
    }

    private func shouldSuppressFeedVehicle(_ vehicle: ActiveVehiclePosition) -> Bool {
        guard let fix = adminGpsFix else { return false }
        if AdminTripLiveGpsStore.isOverrideVehicle(vehicle) { return false }
        if let hijacked = hijackedFeedVehicleId,
           vehicle.id == hijacked || vehicle.vehicleId == hijacked {
            return true
        }
        if let cityway = fix.citywayTripId {
            if vehicleJourneyId(for: vehicle) == cityway { return true }
            let raw = vehicle.tripId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if raw == String(cityway) || Int(raw) == cityway { return true }
        }
        let sessionTrip = fix.tripId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sessionTrip.isEmpty else { return false }
        let raw = vehicle.tripId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if raw == sessionTrip { return true }
        if let vj = vehicleJourneyId(for: vehicle) {
            if String(vj) == sessionTrip { return true }
            if let hashed = hashedTripIdByJourneyId[vj] {
                if String(hashed) == sessionTrip { return true }
                if let gtfs = gtfsTripIdByInt[hashed], gtfs == sessionTrip { return true }
            }
            if let gtfs = gtfsTripIdByInt[vj], gtfs == sessionTrip { return true }
        }
        return false
    }

    private func shouldSuppressCitywayJourney(_ vJourneyId: Int?) -> Bool {
        guard let fix = adminGpsFix, let vJourneyId else { return false }
        if vJourneyId == fix.citywayTripId { return true }
        if let hashed = hashedTripIdByJourneyId[vJourneyId] {
            if String(hashed) == fix.tripId { return true }
            if let gtfs = gtfsTripIdByInt[hashed], gtfs == fix.tripId { return true }
        }
        return false
    }

    private func rememberHijackedFeedVehicle(_ vehicle: ActiveVehiclePosition) {
        guard hijackedFeedVehicleId == nil else { return }
        let id = vehicle.vehicleId ?? vehicle.id
        guard !id.isEmpty, !id.hasPrefix("trip-"), !id.hasPrefix("coord-"),
              !id.hasPrefix(AdminTripLiveGpsStore.vehicleIdPrefix) else { return }
        hijackedFeedVehicleId = id
    }

    private func captureHijackedFeedVehicleIfNeeded() {
        guard hijackedFeedVehicleId == nil else { return }
        if let vehicle = currentTripVehicle, !isAdminGpsOverrideVehicle(vehicle) {
            rememberHijackedFeedVehicle(vehicle)
        }
        guard hijackedFeedVehicleId == nil, adminGpsFix != nil else { return }
        for vehicle in liveVehicles.values where shouldSuppressFeedVehicle(vehicle) {
            rememberHijackedFeedVehicle(vehicle)
            if hijackedFeedVehicleId != nil { return }
        }
    }

    private func mergedLiveVehicles() -> [ActiveVehiclePosition] {
        guard let fix = adminGpsFix else {
            return Array(liveVehicles.values)
        }
        captureHijackedFeedVehicleIfNeeded()
        var live = Array(liveVehicles.values)
        live.removeAll { shouldSuppressFeedVehicle($0) || AdminTripLiveGpsStore.isOverrideVehicle($0) }
        let matchId = fix.citywayTripId.map(String.init) ?? fix.tripId
        let override = fix.asVehiclePosition(
            fallbackVehicleId: nil,
            tripId: matchId,
            directionId: fix.directionId ?? gtfsDirectionId
        )
        VehicleLastMovedStore.noteHeard(for: override)
        VehicleLastMovedStore.observe(override)
        if let cityway = fix.citywayTripId {
            journeyByVehicleId[override.id] = cityway
        }
        live.append(override)
        return live
    }

    private func storeStopTimes(_ list: [CitywaySDHStopTime], vehicleId: String, journeyId: Int?) {
        guard !list.isEmpty else { return }
        stopTimesByVehicleId[vehicleId] = list
        if let journeyId {
            let ownedByOther = journeyByVehicleId.contains { id, vj in
                vj == journeyId && id != vehicleId && liveVehicles[id] != nil
            }
            if !ownedByOther {
                stopTimesByJourneyId[journeyId] = list
            }
        }
    }

    private func dropVehicleRealtime(_ vehicleId: String, journeyId: Int?) {
        liveVehicles.removeValue(forKey: vehicleId)
        if let vj = journeyId ?? journeyByVehicleId[vehicleId] {
            stopTimesByJourneyId.removeValue(forKey: vj)
        }
        destinationByVehicleId.removeValue(forKey: vehicleId)
        journeyByVehicleId.removeValue(forKey: vehicleId)
        directionByVehicleId.removeValue(forKey: vehicleId)
        stopTimesByVehicleId.removeValue(forKey: vehicleId)
    }

    private func bindCitywayJourneyToGtfsTrip(_ vJourneyId: Int) async {
        if let hashed = intByGtfsTripId[String(vJourneyId)] {
            hashedTripIdByJourneyId[vJourneyId] = hashed
            if currentTrip?.id == vJourneyId || currentTrip?.id == hashed,
               let gtfs = gtfsTripIdByInt[hashed], !gtfs.isEmpty {
                setResolvedGtfsTripId(gtfs, for: currentTrip?.id ?? hashed)
            }
            return
        }
        guard let gtfs = await CitywayScheduleMapStore.tripId(
            networkId: route.networkId,
            vJourneyId: vJourneyId
        ) else { return }
        if currentTrip?.id == vJourneyId {
            setResolvedGtfsTripId(gtfs, for: vJourneyId)
        }
        let hashed = intByGtfsTripId[gtfs]
            ?? intByGtfsTripId.first(where: { key, _ in
                SupabaseService.tripIdsMatch(key, gtfs)
            })?.value
        guard let hashed else { return }
        hashedTripIdByJourneyId[vJourneyId] = hashed
        if currentTrip?.id == vJourneyId || currentTrip?.id == hashed {
            setResolvedGtfsTripId(gtfs, for: currentTrip?.id ?? hashed)
        }
        publishVehicles(forceSwiftUI: true)
    }

    private func publishVehicles(forceSwiftUI: Bool = false) {
        var dropped: [String] = []
        for (id, vehicle) in liveVehicles where VehicleLastMovedStore.shouldDropFromMap(vehicle) {
            if AdminTripLiveGpsStore.isOverrideVehicle(vehicle) { continue }
            dropVehicleRealtime(id, journeyId: journeyByVehicleId[id])
            dropped.append(id)
            dropped.append(vehicle.globalMapKey)
        }
        let live = mergedLiveVehicles()
        vehicles = live

        let ids = Set(live.map(\.id))
        let membershipChanged = ids != publishedVehicleIds
        publishedVehicleIds = ids
        let timelineKey = currentTripTimelineKey()
        let timelineChanged = timelineKey != lastTimelineVehicleKey

        pushVehiclesToMap(live)
        updateBusRailProgress()

        if membershipChanged || forceSwiftUI {
            lastTimelineVehicleKey = timelineKey
            timelinePublishTask?.cancel()
            timelinePublishTask = nil
            cachedTimelineRowSignature = nil
            adoptLiveTripIfNeeded()
            objectWillChange.send()
            scheduleVehicleMetadataRefresh(for: live)
            scheduleVehiclePersist(live: live, dropped: dropped)
            return
        }

        if timelineChanged {
            scheduleCoalescedTimelinePublish(live: live, dropped: dropped)
        } else {
            scheduleVehiclePersist(live: live, dropped: dropped)
        }
    }

    private func currentTripTimelineKey() -> String {
        if let destination = selectedDepotDestination, let vehicle = selectedDepotVehicle {
            return "depot|\(vehicle.id)|\(destination)|\(vehicle.timestamp ?? "")|\(vehicle.coordinate?.latitude ?? 0)|\(vehicle.coordinate?.longitude ?? 0)"
        }
        guard let vehicle = currentTripVehicle else {
            return "none|\(selectedTripId ?? -1)"
        }
        let scale = isCurrentTripLiveGpsOverride ? 100_000.0 : 4_000.0
        let lat = vehicle.coordinate.map { Int(($0.latitude * scale).rounded()) } ?? 0
        let lon = vehicle.coordinate.map { Int(($0.longitude * scale).rounded()) } ?? 0
        let gpsTick = adminGpsFix.map { Int($0.updatedAt.timeIntervalSince1970) } ?? 0
        return "\(vehicle.id)|\(lat)|\(lon)|\(vehicle.currentStatus ?? "")|\(vehicle.stopSequence ?? -1)|\(vehicle.stopId ?? "")|\(vehicleAnchorIndex)|\(resolvedAtStopIndex() ?? -9)|\(gpsOverrideDelayMinutes() ?? 0)|\(gpsTick)"
    }

    private func pushVehiclesToMap(_ live: [ActiveVehiclePosition]) {
        vehicleMapApplier?.applyLiveVehicles(
            live,
            types: vehicleTypesMap,
            selectedId: selectedVehicleId,
            routeType: route.iconRouteType,
            routeColor: route.lineMapUIColor
        )
    }

    private func scheduleCoalescedTimelinePublish(
        live: [ActiveVehiclePosition],
        dropped: [String]
    ) {
        scheduleVehiclePersist(live: live, dropped: dropped)
        guard timelinePublishTask == nil else { return }
        timelinePublishTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard let self, !Task.isCancelled else { return }
            self.timelinePublishTask = nil
            self.lastTimelineVehicleKey = self.currentTripTimelineKey()
            self.cachedTimelineRowSignature = nil
            self.updateBusRailProgress()
            self.adoptLiveTripIfNeeded()
            self.objectWillChange.send()
            self.scheduleVehicleMetadataRefresh(for: self.vehicles)
        }
    }

    private func scheduleVehicleMetadataRefresh(for live: [ActiveVehiclePosition]) {
        var ids = Set<String>()
        for vehicle in live {
            guard let id = vehicle.vehicleId?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty else { continue }
            ids.insert(id)
        }
        if ids != lastVehicleTypeRequestIds {
            lastVehicleTypeRequestIds = ids
            Task { await refreshVehicleTypes(for: live) }
        }
        let currentId = fleetVehicleIdForDetails()
        if currentId != lastDetailsVehicleId {
            lastDetailsVehicleId = currentId
            Task { await refreshCurrentTripVehicleDetails() }
        }
    }

    private func scheduleVehiclePersist(live: [ActiveVehiclePosition], dropped: [String]) {
        pendingDroppedVehicleKeys.append(contentsOf: dropped)
        persistVehiclesTask?.cancel()
        persistVehiclesTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, !Task.isCancelled else { return }
            let toRemove = self.pendingDroppedVehicleKeys
            self.pendingDroppedVehicleKeys = []
            if !toRemove.isEmpty {
                await CitywaySDHPositionCache.shared.remove(
                    vehicleKeys: toRemove,
                    networkId: self.route.networkId,
                    routeId: self.route.routeId
                )
            }
            let persistable = live.filter { !AdminTripLiveGpsStore.isOverrideVehicle($0) }
            if !persistable.isEmpty {
                await CitywaySDHPositionCache.shared.store(
                    persistable, networkId: self.route.networkId, routeId: self.route.routeId
                )
            }
        }
    }

    /// `lhs` est plus récent que `rhs` d’après `RecordedAtTime` — ignore un push périmé.
    private static func isFresherVehicle(_ lhs: ActiveVehiclePosition, than rhs: ActiveVehiclePosition) -> Bool {
        guard let left = VehicleLastMovedStore.feedDate(from: lhs),
              let right = VehicleLastMovedStore.feedDate(from: rhs) else {
            return false
        }
        return left > right.addingTimeInterval(1.5)
    }

    private static func isSameLiveFix(_ lhs: ActiveVehiclePosition, _ rhs: ActiveVehiclePosition) -> Bool {
        let lat0 = lhs.coordinate?.latitude ?? 0
        let lon0 = lhs.coordinate?.longitude ?? 0
        let lat1 = rhs.coordinate?.latitude ?? 0
        let lon1 = rhs.coordinate?.longitude ?? 0
        return abs(lat0 - lat1) < 0.000008
            && abs(lon0 - lon1) < 0.000008
            && lhs.currentStatus == rhs.currentStatus
            && lhs.stopSequence == rhs.stopSequence
            && lhs.stopId == rhs.stopId
            && lhs.bearing == rhs.bearing
    }

    private func adoptLiveTripIfNeeded() {
        if LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) {
            guard allowAutoLiveTrip, isLiveClock,
                  loadedDayKey == CitywayLineScheduleService.dayKey(selectedDate),
                  let live = liveTripId(), live != selectedTripId,
                  let index = trips.firstIndex(where: { $0.id == live }) else { return }
            selectTrip(at: index, lockLiveTrip: false, preserveScroll: false)
            return
        }
        guard allowAutoLiveTrip, isToday else {
            syncSelectedVehicleFromCurrentTrip()
            return
        }
        if let live = liveTripId(), live != selectedTripId, !isCurrentTripVehicleConnected {
            selectedTripId = live
            resetTimelineBusFloor()
            updateBusRailProgress()
            timelineScrollStopId = nil
            timelineFocusToken += 1
            if usesGtfsSource && !usesCitywayVehicles {
                clearRealtimeDelays()
                Task { await hydrateCurrentTripStopTimes() }
            }
        }
        syncSelectedVehicleFromCurrentTrip()
    }

    /// Même sélection que Suivant / Précédent : le bus de la course affichée.
    private func syncSelectedVehicleFromCurrentTrip() {
        // Un retour au dépôt n'a pas forcément de course dans les horaires.
        guard selectedDepotDestination == nil else { return }
        let id = currentTripVehicle?.id
        if selectedVehicleId != id {
            selectedVehicleId = id
            adoptCurrentTripVehicleDetails()
        }
    }

    /// Reprend marque / modèle du bus affiché tout de suite (cache), sinon fetch.
    /// Sans ça, un changement de direction laisse `lastDetailsVehicleId` sur
    /// l’ancien bus et le footer reste figé sur « En ligne ».
    private func adoptCurrentTripVehicleDetails() {
        guard currentTripVehicle != nil else {
            if currentTripVehicleDetails != nil {
                currentTripVehicleDetails = nil
            }
            lastDetailsVehicleId = nil
            return
        }
        let normalized = fleetVehicleIdForDetails()
        lastDetailsVehicleId = normalized
        guard let normalized else {
            // Hijack GPS sans ID flotte : garder marque / modèle déjà affichés.
            if isCurrentTripLiveGpsOverride { return }
            if currentTripVehicleDetails != nil {
                currentTripVehicleDetails = nil
            }
            return
        }
        if currentTripVehicleDetails?.vehicleId == normalized {
            applyVehicleType(from: currentTripVehicleDetails, vehicleId: normalized)
            return
        }
        if let cached = vehicleDetailsCache[normalized] {
            currentTripVehicleDetails = cached
            applyVehicleType(from: cached, vehicleId: normalized)
            return
        }
        if vehicleDetailsMisses.contains(normalized) {
            if !isCurrentTripLiveGpsOverride, currentTripVehicleDetails != nil {
                currentTripVehicleDetails = nil
            }
            return
        }
        Task { await refreshCurrentTripVehicleDetails() }
    }

    private func updateBusRailProgress() {
        if LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) {
            ensureTripShapeMatcher()
            refreshIDFMTimelineRail()
            return
        }
        defer { syncLiveGpsActivityProgress() }
        updateDepotLegProgress()
        ensureTripShapeMatcher()
        rememberGtfsShapeProgress()
        guard let raw = rawBusTimelineProgress(), let tripId = currentTrip?.id else {
            if busRailProgress != nil { busRailProgress = nil }
            return
        }
        if usesGpsTimelinePlacement || usesGtfsTimelinePlacement {
            let next = advancedBusFloor(raw: raw, tripId: tripId)
            timelineBusFloor = next
            setBusRailProgress(next)
            return
        }
        let target = Double(max(0, vehicleAnchorIndex))
        let minP = Double(max(0, vehicleAnchorIndex - 1))
        let onSegment = min(max(raw, minP), target)
        let next = advancedBusFloor(
            raw: resolvedAtStopIndex().map { min(Double($0), target) } ?? onSegment,
            tripId: tripId
        )
        timelineBusFloor = next
        setBusRailProgress(next)
    }

    private func syncLiveGpsActivityProgress() {
        guard isCurrentTripLiveGpsOverride else { return }
        let rows = timelineStops
        guard !rows.isEmpty else { return }
        let lastIndex = max(rows.count - 1, 0)
        let progressValue = busRailProgress
            ?? Double(min(max(vehicleAnchorIndex, 0), lastIndex))
        let clamped = min(max(progressValue, 0), Double(lastIndex))
        let fraction = lastIndex == 0 ? 1 : clamped / Double(lastIndex)
        let idx = min(Int(clamped.rounded(.down)), lastIndex)
        let nextIdx = min(idx + 1, lastIndex)
        let nextName = rows[nextIdx].stop.name
        let delay = gpsOverrideDelayMinutes() ?? 0
        let eta = rows[lastIndex].cell.date.addingTimeInterval(TimeInterval(delay * 60))
        let minutes = max(0, Int(ceil(eta.timeIntervalSinceNow / 60)))
        AdminTripLiveGpsStore.shared.updateLiveActivityProgress(
            nextStopName: nextName,
            minutesToTerminus: minutes,
            progress: fraction,
            passedStops: idx,
            totalStops: rows.count
        )
    }

    /// Progression monotone du bus sur la timeline.
    ///
    /// Le SAE comme le GPS recollent régulièrement un arrêt déjà desservi
    /// (`STOPPED_AT` périmé, GPS à 40 m d'Hôpital alors que le bus est parti
    /// vers Seuris). Le seuil 0,75 arrêt **autorisait** ce recul d'un cran :
    /// l'icône remontait et l'arrêt se réactivait. Un recul n'est suivi que
    /// s'il saute au moins 2 arrêts et n'est pas un homonyme.
    private func advancedBusFloor(raw: Double, tripId: Int) -> Double {
        guard timelineBusFloorTripId == tripId, let floor = timelineBusFloor else {
            timelineBusFloorTripId = tripId
            return raw
        }
        if raw >= floor { return raw }
        let last = max(0, timelineStops.count - 1)
        let floorIdx = min(max(0, Int(floor.rounded(.down))), last)
        let rawIdx = min(max(0, Int(raw.rounded(.down))), last)
        guard floorIdx - rawIdx >= 2 else { return floor }
        if isEarlierLoopPassage(rawIdx, ahead: floorIdx) { return floor }
        return raw
    }

    private func setBusRailProgress(_ next: Double) {
        if let prev = busRailProgress, abs(prev - next) < 0.008 { return }
        busRailProgress = next
    }

    private func resetTimelineBusFloor() {
        clearIDFMTimelineRail()
        timelineBusFloor = nil
        timelineBusFloorTripId = nil
        busRailProgress = nil
        cachedTimelineAnchor = nil
        cachedTimelineAnchorKey = nil
        cachedGtfsVehicleStopIndex = nil
        cachedGtfsVehicleStopKey = nil
        cachedShapeFix = nil
        cachedShapeFixKey = nil
    }

    /// Progression GPS le long des arrêts (index + fraction), même coordonnée que le compteur m/km.
    func displayedBusTimelineProgress() -> Double? {
        if usesGtfsTimelinePlacement || usesGpsTimelinePlacement {
            return busRailProgress ?? rawBusTimelineProgress()
        }
        guard let raw = rawBusTimelineProgress() else { return busRailProgress }
        let target = Double(max(0, vehicleAnchorIndex))
        let minP = Double(max(0, vehicleAnchorIndex - 1))
        return min(max(raw, minP), target)
    }

    private func rawBusTimelineProgress() -> Double? {
        guard isToday, let vehicle = currentTripVehicle, let coord = vehicle.coordinate else { return nil }
        let rows = timelineStops
        guard !rows.isEmpty else { return nil }
        if rows.count < 2 { return 0 }
        if usesGtfsTimelinePlacement {
            guard let target = gtfsTimelineVehicleStopIndex() else { return nil }
            return gtfsBusProgress(forTarget: target)
        }
        if usesGpsTimelinePlacement {
            // Tracé réel d'abord : sur un aller-retour la corde arrêt→arrêt ne
            // passe pas par la route, la projection retombe à 0 et l'icône reste
            // plantée sur le poteau quitté (A1 TOHM Seuris → Marie Bray).
            if let progress = currentTripShapeFix()?.stopProgress {
                return min(max(0, progress), Double(rows.count - 1))
            }
            let stops = scheduledStopTimesForRealtime()
            if let progress = CitywaySDHTimelineAnchor.gpsRailProgress(
                coordinate: coord,
                stops: stops,
                minIndex: timelineAnchorFloorIndex()
            ) {
                return min(max(0, progress), Double(rows.count - 1))
            }
        }
        if let at = resolvedAtStopIndex() { return Double(at) }

        let nextIdx = min(max(vehicleAnchorIndex, 0), rows.count - 1)
        let prevIdx = max(0, nextIdx - 1)
        if nextIdx == 0 { return 0 }

        let progress = Double(prevIdx) + fractionOnSegment(
            from: rows[prevIdx].stop,
            to: rows[nextIdx].stop,
            coord: coord
        )
        return clampProgress(progress, rows: rows)
    }

    private func fractionOnSegment(
        from a: CitywayScheduleStop,
        to b: CitywayScheduleStop,
        coord: CLLocationCoordinate2D
    ) -> Double {
        let loc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        let aLoc = CLLocation(latitude: a.latitude, longitude: a.longitude)
        let bLoc = CLLocation(latitude: b.latitude, longitude: b.longitude)
        let seg = max(aLoc.distance(from: bLoc), 1)
        let dA = loc.distance(from: aLoc)
        let dB = loc.distance(from: bLoc)
        var t = (dA * dA + seg * seg - dB * dB) / (2 * seg * seg)
        t = max(0, min(1, t))
        return t
    }

    /// Hors Cityway : reste sur le segment de l’arrêt annoncé. Cityway : GPS libre.
    private func clampProgress(
        _ progress: Double,
        rows: [LineScheduleTimelineStop]
    ) -> Double {
        if usesGpsTimelinePlacement {
            return min(max(progress, 0), Double(max(0, rows.count - 1)))
        }
        if let at = resolvedAtStopIndex() { return Double(at) }
        let idx = min(max(vehicleAnchorIndex, 0), rows.count - 1)
        let minP = Double(max(0, idx - 1))
        let maxP = Double(idx)
        return min(max(progress, minP), maxP)
    }

    /// Types `vehicle_details` pour les icônes carte (navette / bus / tram).
    private func refreshVehicleTypes(for onRoute: [ActiveVehiclePosition]) async {
        var seen = Set<String>()
        var missing: [String] = []
        for vehicle in onRoute {
            guard let id = vehicle.vehicleId?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty,
                  !id.hasPrefix("approx_"),
                  !id.hasPrefix("trip-"),
                  !id.hasPrefix("coord-") else { continue }
            if vehicleTypesMap.keys.contains(id) { continue }
            if seen.insert(id).inserted { missing.append(id) }
        }
        guard !missing.isEmpty else { return }
        let types = await SupabaseService.shared.fetchVehicleTypes(
            networkId: route.networkId,
            vehicleIds: missing
        )
        vehicleTypesMap.merge(types) { _, new in new }
        for id in missing where vehicleTypesMap[id] == nil {
            vehicleTypesMap[id] = ""
        }
        if let type = currentTripVehicleDetails?.vehicleType,
           let id = currentTripVehicleDetails?.vehicleId,
           !type.isEmpty {
            vehicleTypesMap[id] = type
        }
    }

    /// Marque / modèle Supabase pour le bus du trajet affiché (cache local).
    private func refreshCurrentTripVehicleDetails() async {
        guard currentTripVehicle != nil,
              let vehicleId = fleetVehicleIdForDetails() else {
            if !isCurrentTripLiveGpsOverride, currentTripVehicleDetails != nil {
                currentTripVehicleDetails = nil
            }
            return
        }
        if currentTripVehicleDetails?.vehicleId == vehicleId {
            applyVehicleType(from: currentTripVehicleDetails, vehicleId: vehicleId)
            return
        }
        if let cached = vehicleDetailsCache[vehicleId] {
            currentTripVehicleDetails = cached
            applyVehicleType(from: cached, vehicleId: vehicleId)
            return
        }
        if vehicleDetailsMisses.contains(vehicleId) {
            if !isCurrentTripLiveGpsOverride, currentTripVehicleDetails != nil {
                currentTripVehicleDetails = nil
            }
            return
        }
        let details = await SupabaseService.shared.fetchVehicleDetails(
            networkId: route.networkId,
            vehicleId: vehicleId
        )
        if let details {
            vehicleDetailsCache[vehicleId] = details
            applyVehicleType(from: details, vehicleId: vehicleId)
        } else {
            vehicleDetailsMisses.insert(vehicleId)
            if vehicleTypesMap[vehicleId] == nil {
                vehicleTypesMap[vehicleId] = ""
            }
        }
        let stillSame = fleetVehicleIdForDetails() == vehicleId
            || hijackedFeedVehicleId == vehicleId
        guard stillSame else { return }
        currentTripVehicleDetails = details
    }

    private func refreshFeedAfterGpsHijackEnded() async {
        cachedTimelineRowSignature = nil
        if usesGtfsSource && !usesCitywayVehicles {
            await refreshGtfsTripRealtime()
        } else if usesCitywayVehicles {
            await refreshCitywayScheduleDelays()
        }
        cachedTimelineRowSignature = nil
        objectWillChange.send()
    }

    private func applyVehicleType(from details: VehicleDetails?, vehicleId: String) {
        guard let type = details?.vehicleType?.trimmingCharacters(in: .whitespacesAndNewlines),
              !type.isEmpty else { return }
        if vehicleTypesMap[vehicleId] != type {
            vehicleTypesMap[vehicleId] = type
        }
    }

    private static func pickCitywayDirection(
        bundle: CitywayLineScheduleBundle,
        gtfsDirectionId: Int,
        gtfsDirections: [RouteDirection]
    ) -> Int {
        let keys = (bundle.schedules.isEmpty
            ? Array(bundle.directionNames.keys)
            : Array(bundle.schedules.keys)).sorted()
        guard let first = keys.first else { return 1 }
        let mapped = gtfsDirectionId == 0 ? 1 : 2
        if let gtfs = gtfsDirections.first(where: { $0.directionId == gtfsDirectionId }) {
            let ranked = keys.map { dir -> (Int, Int) in
                (dir, score(directionName: bundle.directionNames[dir] ?? bundle.schedules[dir]?.directionName ?? "", gtfs: gtfs))
            }
            .sorted { $0.1 > $1.1 }
            if let best = ranked.first, best.1 > 0 {
                let runnerUp = ranked.dropFirst().first?.1 ?? 0
                if best.1 > runnerUp { return best.0 }
            }
        }
        if keys.contains(mapped) { return mapped }
        return first
    }

    private static func score(directionName: String, gtfs: RouteDirection) -> Int {
        let hay = normalize(directionName)
        guard !hay.isEmpty else { return 0 }
        return gtfs.terminusNames.reduce(0) { acc, name in
            let needle = normalize(name)
            guard needle.count >= 3 else { return acc }
            return acc + ((hay.contains(needle) || needle.contains(hay)) ? 2 : 0)
        }
    }

    private static func normalize(_ raw: String) -> String {
        raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    func isDirectionTerminus(_ stop: CitywayScheduleStop) -> Bool {
        directionEndpointStopIds.contains(stop.id)
    }

    /// Uniquement le 1er arrêt et le terminus le plus loin sur le tracé.
    static func endpointStopIds(from stops: [CitywayScheduleStop]) -> Set<Int> {
        guard let first = stops.first else { return [] }
        if stops.count == 1 { return [first.id] }
        if let last = stops.last, isSamePhysicalStop(first, last) {
            return [first.id]
        }

        var traveled: CLLocationDistance = 0
        var prev = first
        var farthestId = first.id
        var farthestDistance: CLLocationDistance = 0
        for stop in stops.dropFirst() {
            traveled += CLLocation(latitude: prev.latitude, longitude: prev.longitude)
                .distance(from: CLLocation(latitude: stop.latitude, longitude: stop.longitude))
            if traveled > farthestDistance {
                farthestDistance = traveled
                farthestId = stop.id
            }
            prev = stop
        }
        if farthestId == first.id, let last = stops.last {
            return [first.id, last.id]
        }
        return [first.id, farthestId]
    }

    func selectMapStop(_ stop: CitywayScheduleStop) {
        if let match = timelineStops.first(where: { Self.isSamePhysicalStop($0.stop, stop) }) {
            selectedStopId = match.stop.id
            return
        }
        selectedStopId = stop.id
        if let schedule = activeSchedule,
           let trip = trips.first(where: { trip in
               schedule.stops.contains {
                   ($0.id == stop.id || Self.isSamePhysicalStop($0, stop))
                       && schedule.cell(stop: $0, tripId: trip.id) != nil
               }
           }) {
            selectTrip(at: trips.firstIndex(where: { $0.id == trip.id }) ?? currentTripIndex)
            if let match = timelineStops.first(where: { Self.isSamePhysicalStop($0.stop, stop) }) {
                selectedStopId = match.stop.id
            }
        }
    }

    func selectTimelineStop(id: Int) {
        timelineScrollStopId = nil
        if selectedStopId == id {
            selectedStopId = nil
            return
        }
        selectedStopId = id
    }

    /// Tap icône bus : ramène la timeline au prochain arrêt si la course a commencé.
    func focusTimelineOnUpcomingStop() {
        selectedStopId = nil
        if LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId), let sample = busRail.idfmSample,
           timelineStops.indices.contains(sample.nextStopIndex) {
            let stop = timelineStops[sample.nextStopIndex].stop
            timelineScrollStopId = stop.id
            timelineScrollStopOrder = stop.order
            timelineFocusToken += 1
            return
        }
        if isCurrentTripStarted {
            if let vehicle = currentTripVehicle {
                timelineScrollStopId = upcomingStopId(for: vehicle)
            } else {
                timelineScrollStopId = firstUpcomingTimelineStopId()
            }
        } else {
            timelineScrollStopId = timelineStops.first?.id
        }
        timelineFocusToken += 1
    }

    var mapSelectedStopId: Int? {
        guard let selected = selectedStopId else { return nil }
        let key = tripKey &* 1_000_003 &+ selected
        if cachedMapSelectedStopIdKey == key { return cachedMapSelectedStopId }
        let resolved: Int = {
            if directionMapStops.contains(where: { $0.id == selected }) { return selected }
            let ref = timelineStops.first(where: { $0.stop.id == selected })?.stop
                ?? activeSchedule?.stops.first(where: { $0.id == selected })
            guard let ref else { return selected }
            return directionMapStops.first(where: { Self.isSamePhysicalStop($0, ref) })?.id ?? selected
        }()
        cachedMapSelectedStopIdKey = key
        cachedMapSelectedStopId = resolved
        return resolved
    }

    static func groupedPhysicalStops(_ stops: [CitywayScheduleStop]) -> [CitywayScheduleStop] {
        var grouped: [CitywayScheduleStop] = []
        for stop in stops.sorted(by: { $0.order < $1.order }) {
            if let idx = grouped.firstIndex(where: { isSamePhysicalStop($0, stop) }) {
                let current = grouped[idx]
                if (stop.isLast && !current.isLast) || (stop.isFirst && !current.isFirst && !current.isLast) {
                    grouped[idx] = stop
                }
                continue
            }
            grouped.append(stop)
        }
        return grouped
    }

    static func isSamePhysicalStop(_ lhs: CitywayScheduleStop, _ rhs: CitywayScheduleStop) -> Bool {
        if lhs.id == rhs.id { return true }
        // Rejet sans allouer de CLLocation : au-delà de ~200 m aucun des seuils
        // (22 m / 70 m) ne peut passer, et c'est le cas de la quasi-totalité des
        // paires comparées par les boucles carte / timeline.
        let dLat = lhs.latitude - rhs.latitude
        if abs(dLat) > 0.0018 { return false }
        let cosLat = max(0.15, cos(lhs.latitude * .pi / 180))
        if abs(lhs.longitude - rhs.longitude) > 0.0018 / cosLat { return false }
        let a = CLLocation(latitude: lhs.latitude, longitude: lhs.longitude)
        let b = CLLocation(latitude: rhs.latitude, longitude: rhs.longitude)
        let meters = a.distance(from: b)
        if meters < 22 { return true }
        let nameA = CitywaySDHTimelineAnchor.normalizeStopName(lhs.name)
        let nameB = CitywaySDHTimelineAnchor.normalizeStopName(rhs.name)
        guard !nameA.isEmpty, !nameB.isEmpty else { return false }
        let similar = nameA == nameB || nameA.contains(nameB) || nameB.contains(nameA)
        return similar && meters < 70
    }
}

struct LineScheduleTimelineStop: Identifiable {
    var id: Int { stop.id }
    let stop: CitywayScheduleStop
    let cell: CitywayScheduleCell
}

struct LineScheduleTimelineRowModel: Identifiable, Equatable {
    let id: String
    let stopId: Int
    let index: Int
    let name: String
    let subtitle: String?
    let scheduled: String
    let date: Date
    let isCanceled: Bool
    let isDisrupted: Bool
    let passed: Bool
    let isFirst: Bool
    let isLast: Bool
    let isNext: Bool
    let isSelected: Bool
    let delay: Int?
    let atStop: Bool
    let distanceText: String?
    let connected: Bool
    let connections: [StopConnectionLine]
    let measureRail: Bool
    var primExpectedDate: Date? = nil
}

private struct LineScheduleDelayBadge: View {
    let delay: Int

    var body: some View {
        let label: String
        let bg: Color
        let fg: Color
        if delay > 0 {
            label = "+\(delay) min"
            bg = Color.red.opacity(0.12)
            fg = .red
        } else if delay < 0 {
            label = "\(delay) min"
            bg = Color.orange.opacity(0.15)
            fg = .orange
        } else {
            label = "À l'heure"
            bg = Color.green.opacity(0.15)
            fg = .green
        }
        return Text(label)
            .font(.system(size: 8, weight: .bold))
            .contentTransition(.numericText(countsDown: delay > 0))
            .animation(.spring(duration: 0.4), value: delay)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(bg, in: Rectangle())
            .foregroundStyle(fg)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }
}

private enum LineSchedulePanelDetent: CaseIterable {
    case peek, half, full

    func height(in screenHeight: CGFloat) -> CGFloat {
        switch self {
        case .peek: return max(208, screenHeight * 0.28)
        case .half: return screenHeight * 0.48
        case .full: return screenHeight * 0.92
        }
    }

    static func nearest(height: CGFloat, screenHeight: CGFloat) -> LineSchedulePanelDetent {
        allCases.min { lhs, rhs in
            abs(lhs.height(in: screenHeight) - height) < abs(rhs.height(in: screenHeight) - height)
        } ?? .half
    }
}

@MainActor
private final class LineScheduleSheetController: ObservableObject {
    @Published private(set) var settledHeight: CGFloat
    private(set) var liveHeight: CGFloat
    private(set) var isDragging = false
    var minHeight: CGFloat = 196
    var maxHeight: CGFloat = 800
    var fullHeight: CGFloat = 700
    var screenHeight: CGFloat = UIScreen.main.bounds.height
    weak var clip: LineScheduleSheetClipView?
    weak var mapView: MKMapView?
    private var dragOrigin: CGFloat?

    func zoomMap(zoomIn: Bool) {
        guard let map = mapView else { return }
        let factor = zoomIn ? 0.5 : 2.0
        let covered = clip?.visibleHeight ?? liveHeight
        let visH = max(120, map.bounds.height - covered)
        let focus = CGPoint(x: map.bounds.midX, y: map.bounds.minY + visH * 0.5)
        var region = map.region
        region.center = map.convert(focus, toCoordinateFrom: map)
        region.span.latitudeDelta = min(max(region.span.latitudeDelta * factor, 0.0005), 80)
        region.span.longitudeDelta = min(max(region.span.longitudeDelta * factor, 0.0005), 80)
        map.setRegion(region, animated: true)
    }

    func centerOnUserLocation(_ coordinate: CLLocationCoordinate2D) {
        guard let map = mapView, CLLocationCoordinate2DIsValid(coordinate) else { return }
        map.showsUserLocation = true
        let covered = clip?.visibleHeight ?? liveHeight
        let region = MKCoordinateRegion(
            center: coordinate,
            latitudinalMeters: 1_100,
            longitudinalMeters: 1_100
        )
        let a = MKMapPoint(
            CLLocationCoordinate2D(
                latitude: region.center.latitude + region.span.latitudeDelta / 2,
                longitude: region.center.longitude - region.span.longitudeDelta / 2
            )
        )
        let b = MKMapPoint(
            CLLocationCoordinate2D(
                latitude: region.center.latitude - region.span.latitudeDelta / 2,
                longitude: region.center.longitude + region.span.longitudeDelta / 2
            )
        )
        let rect = MKMapRect(
            x: min(a.x, b.x),
            y: min(a.y, b.y),
            width: abs(a.x - b.x),
            height: abs(a.y - b.y)
        )
        map.setVisibleMapRect(
            rect,
            edgePadding: UIEdgeInsets(top: 36, left: 28, bottom: covered + 16, right: 28),
            animated: true
        )
    }

    init() {
        let height = LineSchedulePanelDetent.half.height(in: UIScreen.main.bounds.height)
        settledHeight = height
        liveHeight = height
        fullHeight = LineSchedulePanelDetent.full.height(in: UIScreen.main.bounds.height)
    }

    func configure(minHeight: CGFloat, maxHeight: CGFloat, screenHeight: CGFloat) {
        self.minHeight = minHeight
        self.maxHeight = maxHeight
        self.screenHeight = screenHeight
        fullHeight = LineSchedulePanelDetent.full.height(in: screenHeight)
        clip?.minHeight = minHeight
        clip?.maxHeight = maxHeight
        clip?.fullHeight = fullHeight
    }

    func dragChanged(translation: CGFloat) {
        if dragOrigin == nil {
            isDragging = true
            dragOrigin = liveHeight
        }
        let newHeight = min(maxHeight, max(minHeight, (dragOrigin ?? liveHeight) - translation))
        liveHeight = newHeight
        clip?.setVisibleHeight(newHeight, animated: false)
    }

    func dragEnded(predictedTranslation: CGFloat, stickToFull: Bool = false) {
        let origin = dragOrigin ?? liveHeight
        dragOrigin = nil
        isDragging = false
        if stickToFull {
            settle(to: fullHeight, animated: true)
            return
        }
        let predicted = origin - predictedTranslation
        let snapped = LineSchedulePanelDetent.nearest(
            height: predicted,
            screenHeight: screenHeight
        ).height(in: screenHeight)
        settle(to: snapped, animated: true)
    }

    func settle(to height: CGFloat, animated: Bool) {
        let clamped = min(maxHeight, max(minHeight, height))
        liveHeight = clamped
        clip?.setVisibleHeight(clamped, animated: animated)
        if abs(settledHeight - clamped) > 0.5 {
            settledHeight = clamped
        }
    }
}

private final class LineScheduleSheetClipView: UIView, UIGestureRecognizerDelegate {
    var minHeight: CGFloat = 196
    var maxHeight: CGFloat = 800
    var fullHeight: CGFloat = 700
    private(set) var visibleHeight: CGFloat = 208
    weak var controller: LineScheduleSheetController?

    private var isFullyExpanded: Bool {
        visibleHeight >= fullHeight - 14
    }

    private let clipView = UIView()
    private var hostingView: UIView?
    private var zoomView: UIView?
    private var pan: UIPanGestureRecognizer?
    private let zoomControlSize = CGSize(width: 44, height: 181)
    private var capturing = false
    private var expandedAtStart = false
    private var startedOnChrome = false
    private var heightAtStart: CGFloat = 0
    private var scrollYAtStart: CGFloat = 0
    private weak var wiredScroll: UIScrollView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        clipView.clipsToBounds = true
        clipView.backgroundColor = UIColor.systemBackground
        clipView.layer.cornerRadius = 18
        clipView.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        addSubview(clipView)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.12
        layer.shadowRadius = 18
        layer.shadowOffset = CGSize(width: 0, height: -4)
        layer.masksToBounds = false
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleCardPan))
        pan.delegate = self
        pan.cancelsTouchesInView = false
        pan.maximumNumberOfTouches = 1
        clipView.addGestureRecognizer(pan)
        self.pan = pan
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        layoutZoomControl()
    }

    func embed(_ view: UIView) {
        hostingView?.removeFromSuperview()
        hostingView = view
        view.backgroundColor = .clear
        view.translatesAutoresizingMaskIntoConstraints = false
        clipView.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: clipView.topAnchor),
            view.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: clipView.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: clipView.bottomAnchor)
        ])
        setNeedsLayout()
    }

    func embedZoom(_ view: UIView) {
        zoomView?.removeFromSuperview()
        zoomView = view
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = true
        addSubview(view)
        layoutZoomControl()
        setNeedsLayout()
    }

    func setVisibleHeight(_ height: CGFloat, animated: Bool) {
        visibleHeight = min(maxHeight, max(minHeight, height))
        let apply = { self.applyFrames() }
        if animated, window != nil {
            UIView.animate(
                withDuration: 0.32,
                delay: 0,
                usingSpringWithDamping: 0.86,
                initialSpringVelocity: 0.4,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                apply()
            }
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            apply()
            CATransaction.commit()
        }
    }

    private var lastBoundsSize: CGSize = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != lastBoundsSize else { return }
        lastBoundsSize = bounds.size
        applyFrames()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let zoom = zoomView,
           zoom.isUserInteractionEnabled,
           zoom.alpha > 0.05,
           zoom.frame.contains(point) {
            return zoom.hitTest(zoom.convert(point, from: self), with: event)
        }
        guard clipView.frame.contains(point) else { return nil }
        return super.hitTest(point, with: event)
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: clipView)
        guard abs(velocity.y) > abs(velocity.x) else { return false }
        wireScrollIfNeeded()
        if isInSheetChrome(pan.location(in: clipView)) { return true }
        let pullingDown = velocity.y > 0 || pan.translation(in: clipView).y > 1
        return isScrollAtTop(findScrollView()) && pullingDown
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy other: UIGestureRecognizer
    ) -> Bool {
        false
    }

    private func applyFrames() {
        let height = min(maxHeight, max(minHeight, visibleHeight))
        clipView.frame = CGRect(
            x: 0,
            y: bounds.height - height,
            width: bounds.width,
            height: height
        )
        layer.shadowPath = UIBezierPath(
            roundedRect: clipView.frame,
            byRoundingCorners: [.topLeft, .topRight],
            cornerRadii: CGSize(width: 18, height: 18)
        ).cgPath
        layoutZoomControl()
        wireScrollIfNeeded()
    }

    private func layoutZoomControl() {
        guard let zoomView else { return }
        let trailing: CGFloat = 16
        let gap: CGFloat = 12
        let x = bounds.width - trailing - zoomControlSize.width
        let aboveCard = clipView.frame.minY - gap - zoomControlSize.height
        let windowTop = window?.safeAreaInsets.top ?? safeAreaInsets.top
        let minY = windowTop + 44 + 8
        zoomView.frame = CGRect(
            origin: CGPoint(x: x, y: max(minY, aboveCard)),
            size: zoomControlSize
        )
        let expanded = isFullyExpanded
        zoomView.alpha = expanded ? 0 : 1
        zoomView.isUserInteractionEnabled = !expanded
    }

    private func findScrollView() -> UIScrollView? {
        guard let root = hostingView else { return nil }
        return findScrollView(in: root)
    }

    private func findScrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView { return scroll }
        for child in view.subviews {
            if let scroll = findScrollView(in: child) { return scroll }
        }
        return nil
    }

    private func isScrollAtTop(_ scroll: UIScrollView?) -> Bool {
        guard let scroll else { return true }
        let minY = -scroll.adjustedContentInset.top
        return scroll.contentOffset.y <= minY + 8
    }

    private func isInSheetChrome(_ point: CGPoint) -> Bool {
        point.y < 124 || point.y > clipView.bounds.height - 78
    }

    private func lockScrollToTop(_ scroll: UIScrollView?) {
        guard let scroll else { return }
        let top = CGPoint(x: -scroll.adjustedContentInset.left, y: -scroll.adjustedContentInset.top)
        scroll.setContentOffset(top, animated: false)
    }

    private func wireScrollIfNeeded() {
        guard let pan, let scroll = findScrollView(), wiredScroll !== scroll else { return }
        wiredScroll = scroll
        scroll.panGestureRecognizer.require(toFail: pan)
    }

    private func applyNestedTimelineScroll(_ scroll: UIScrollView?, translation: CGFloat) {
        guard let scroll, !startedOnChrome else { return }
        let extra = (heightAtStart - translation) - fullHeight
        let minY = -scroll.adjustedContentInset.top
        let maxY = max(
            minY,
            scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
        )
        if extra > 0 {
            let y = min(maxY, max(minY, scrollYAtStart + extra))
            scroll.setContentOffset(
                CGPoint(x: -scroll.adjustedContentInset.left, y: y),
                animated: false
            )
        } else if scrollYAtStart <= minY + 8 {
            lockScrollToTop(scroll)
        }
    }

    @objc private func handleCardPan(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: self).y
        let scroll = findScrollView()
        wireScrollIfNeeded()

        switch gesture.state {
        case .began:
            expandedAtStart = isFullyExpanded
            startedOnChrome = isInSheetChrome(gesture.location(in: clipView))
            heightAtStart = visibleHeight
            scrollYAtStart = scroll?.contentOffset.y ?? 0
            let pullingDown = translation > 0 || gesture.velocity(in: self).y > 0
            capturing = !expandedAtStart || startedOnChrome || (isScrollAtTop(scroll) && pullingDown)
            if capturing {
                if expandedAtStart, !startedOnChrome {
                    scroll?.isScrollEnabled = false
                    scroll?.bounces = false
                    lockScrollToTop(scroll)
                    scrollYAtStart = scroll?.contentOffset.y ?? 0
                }
                controller?.dragChanged(translation: translation)
                applyNestedTimelineScroll(scroll, translation: translation)
            }
        case .changed:
            if !capturing, expandedAtStart, isScrollAtTop(scroll), translation > 6 {
                capturing = true
                heightAtStart = visibleHeight
                scrollYAtStart = scroll?.contentOffset.y ?? 0
                scroll?.isScrollEnabled = false
                scroll?.bounces = false
                lockScrollToTop(scroll)
                scrollYAtStart = scroll?.contentOffset.y ?? 0
            }
            if capturing {
                controller?.dragChanged(translation: translation)
                applyNestedTimelineScroll(scroll, translation: translation)
            }
        case .ended, .cancelled, .failed:
            if capturing {
                let keepFull = !isScrollAtTop(scroll) && visibleHeight >= fullHeight - 20
                if keepFull {
                    controller?.dragEnded(predictedTranslation: 0, stickToFull: true)
                } else {
                    let predicted = translation + gesture.velocity(in: self).y * 0.18
                    controller?.dragEnded(predictedTranslation: predicted)
                }
            }
            capturing = false
            startedOnChrome = false
            scroll?.isScrollEnabled = true
            scroll?.bounces = true
        default:
            break
        }
    }
}

private struct LineScheduleZoomButtons: View {
    var isReportEnabled: Bool
    var reportUnavailableHint: String
    var onReport: () -> Void
    var onLocate: () -> Void
    var onZoomIn: () -> Void
    var onZoomOut: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Button(action: onReport) {
                Image(systemName: "megaphone.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isReportEnabled ? Color.orange : Color.primary.opacity(0.28))
                    .frame(width: 44, height: 44)
                    .background(.regularMaterial, in: Circle())
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                    .opacity(isReportEnabled ? 1 : 0.55)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isReportEnabled ? "Signaler" : "Signaler indisponible")
            .accessibilityHint(isReportEnabled ? "" : reportUnavailableHint)

            Button(action: onLocate) {
                Image(systemName: "location.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 44, height: 44)
                    .background(.regularMaterial, in: Circle())
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Me localiser")

            VStack(spacing: 0) {
                Button(action: onZoomIn) {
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

                Button(action: onZoomOut) {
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
        .frame(width: 44, height: 181, alignment: .top)
    }
}

private struct LineScheduleSheetHost<Content: View>: UIViewRepresentable {
    var sheet: LineScheduleSheetController
    var minHeight: CGFloat
    var maxHeight: CGFloat
    var screenHeight: CGFloat
    var chromeKey: Int
    var isReportEnabled: Bool
    var reportUnavailableHint: String
    var onLocate: () -> Void
    var onReport: () -> Void
    @ViewBuilder var content: () -> Content

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> LineScheduleSheetClipView {
        let clip = LineScheduleSheetClipView()
        clip.controller = sheet
        clip.minHeight = minHeight
        clip.maxHeight = maxHeight
        clip.fullHeight = LineSchedulePanelDetent.full.height(in: screenHeight)
        sheet.configure(minHeight: minHeight, maxHeight: maxHeight, screenHeight: screenHeight)
        let host = UIHostingController(rootView: content())
        host.view.backgroundColor = .clear
        host.safeAreaRegions = []
        host.sizingOptions = []
        host.view.insetsLayoutMarginsFromSafeArea = false
        clip.embed(host.view)
        context.coordinator.host = host
        // Indirection par le coordinator : le rootView des boutons zoom reste
        // identique d'une passe à l'autre, donc pas de re-rendu à chaque tick.
        let coordinator = context.coordinator
        coordinator.onLocate = onLocate
        coordinator.onReport = onReport
        coordinator.isReportEnabled = isReportEnabled
        coordinator.reportUnavailableHint = reportUnavailableHint
        let zoom = UIHostingController(rootView: zoomButtons(coordinator: coordinator))
        zoom.view.backgroundColor = .clear
        zoom.safeAreaRegions = []
        zoom.sizingOptions = []
        zoom.view.insetsLayoutMarginsFromSafeArea = false
        zoom.view.clipsToBounds = false
        clip.embedZoom(zoom.view)
        context.coordinator.zoomHost = zoom
        sheet.clip = clip
        clip.setVisibleHeight(sheet.liveHeight, animated: false)
        return clip
    }

    func updateUIView(_ clip: LineScheduleSheetClipView, context: Context) {
        clip.controller = sheet
        clip.minHeight = minHeight
        clip.maxHeight = maxHeight
        clip.fullHeight = LineSchedulePanelDetent.full.height(in: screenHeight)
        sheet.configure(minHeight: minHeight, maxHeight: maxHeight, screenHeight: screenHeight)
        sheet.clip = clip
        context.coordinator.onLocate = onLocate
        context.coordinator.onReport = onReport
        if context.coordinator.isReportEnabled != isReportEnabled
            || context.coordinator.reportUnavailableHint != reportUnavailableHint {
            context.coordinator.isReportEnabled = isReportEnabled
            context.coordinator.reportUnavailableHint = reportUnavailableHint
            context.coordinator.zoomHost?.rootView = zoomButtons(coordinator: context.coordinator)
        }
        if context.coordinator.chromeKey != chromeKey {
            context.coordinator.chromeKey = chromeKey
            if !sheet.isDragging {
                context.coordinator.host?.rootView = content()
            }
        }
        if !sheet.isDragging {
            if abs(clip.visibleHeight - sheet.liveHeight) > 0.5 {
                clip.setVisibleHeight(sheet.liveHeight, animated: false)
            }
        }
    }

    final class Coordinator {
        var host: UIHostingController<Content>?
        var zoomHost: UIHostingController<LineScheduleZoomButtons>?
        var chromeKey: Int = .min
        var onLocate: () -> Void = {}
        var onReport: () -> Void = {}
        var isReportEnabled = false
        var reportUnavailableHint = ""
    }

    private func zoomButtons(coordinator: Coordinator) -> LineScheduleZoomButtons {
        LineScheduleZoomButtons(
            isReportEnabled: isReportEnabled,
            reportUnavailableHint: reportUnavailableHint,
            onReport: { coordinator.onReport() },
            onLocate: { coordinator.onLocate() },
            onZoomIn: { sheet.zoomMap(zoomIn: true) },
            onZoomOut: { sheet.zoomMap(zoomIn: false) }
        )
    }
}

private enum LineScheduleLocationHelpAlert {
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
            return "Activez les services de localisation dans Réglages pour vous positionner et publier un signalement sur la carte."
        case .denied:
            return "Vous avez refusé l’accès à votre position. Autorisez-le dans Réglages pour vous localiser et afficher votre avatar sur un signalement."
        }
    }
}

private struct LineScheduleFavoriteToast: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let isSuccess: Bool
}

private struct LineSchedulePanelHeader: View, Equatable {
    let route: BusRoute
    let dateLabel: String
    let isToday: Bool
    let showsLiveClock: Bool
    let lineColor: Color
    let isTripFavorite: Bool
    let canFavoriteTrip: Bool
    let isFavoriteLoading: Bool
    let isAuthenticated: Bool
    let hasDisruption: Bool
    let onPickDate: () -> Void
    let onFavoriteTrip: () -> Void
    let onRemoveFavoriteTrip: () -> Void

    static func == (lhs: LineSchedulePanelHeader, rhs: LineSchedulePanelHeader) -> Bool {
        lhs.route.routeId == rhs.route.routeId
            && lhs.route.routeType == rhs.route.routeType
            && lhs.route.routeDesc == rhs.route.routeDesc
            && lhs.route.routeLongName == rhs.route.routeLongName
            && lhs.route.routeShortName == rhs.route.routeShortName
            && lhs.dateLabel == rhs.dateLabel
            && lhs.isToday == rhs.isToday
            && lhs.showsLiveClock == rhs.showsLiveClock
            && lhs.isTripFavorite == rhs.isTripFavorite
            && lhs.canFavoriteTrip == rhs.canFavoriteTrip
            && lhs.isFavoriteLoading == rhs.isFavoriteLoading
            && lhs.isAuthenticated == rhs.isAuthenticated
            && lhs.hasDisruption == rhs.hasDisruption
    }

    private var badgeLabel: String {
        IDFMTransportSource.matches(route.networkId)
            ? IDFMTransportSource.badgeLabel(for: route) : (route.routeShortName ?? route.displayName)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 3) {
                    if let symbol = IDFMTransportSource.badgeSymbol(forMode: IDFMTransportSource.badgeMode(for: route)) {
                        Image(systemName: symbol)
                            .font(.system(size: 10, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                    Text(badgeLabel)
                }
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(route.badgeTextColor)
                    .lineLimit(1)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .frame(minWidth: 28)
                    .background(route.badgeColor, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                    .overlay(alignment: .topTrailing) {
                        if hasDisruption {
                            LineDisruptionDot(size: 11)
                                .offset(x: 4, y: -4)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(
                        hasDisruption
                            ? "\(IDFMTransportSource.badgeMode(for: route) ?? "Ligne") \(badgeLabel), perturbée"
                            : "\(IDFMTransportSource.badgeMode(for: route) ?? "Ligne") \(badgeLabel)"
                    )
                AdaptiveMarqueeText(
                    text: route.routeLongName ?? route.displayName,
                    textStyle: .subheadline,
                    fontWeight: .semibold,
                    foregroundStyle: .primary,
                    lineHeight: 20,
                    edgeFadeWidth: 8,
                    scrollSpeed: 28,
                    mode: .bounce
                )
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                if isTripFavorite {
                    Menu {
                        Button("Retirer de Mes trajets", systemImage: "bookmark.slash", role: .destructive, action: onRemoveFavoriteTrip)
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 20)
                            .contentShape(Rectangle())
                    }
                    .disabled(isFavoriteLoading)
                    .accessibilityLabel("Autres actions du trajet favori")
                }
            }
            HStack(spacing: 8) {
                Button(action: onPickDate) {
                    HStack(spacing: 4) {
                        Image(systemName: "calendar")
                            .font(.system(size: 11, weight: .semibold))
                        Group {
                            if showsLiveClock {
                                TimelineView(.periodic(from: .now, by: 30)) { context in
                                    Text(Self.clockLabel(from: context.date))
                                }
                            } else {
                                Text(dateLabel)
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                    }
                    .foregroundStyle(isToday ? Color.primary : lineColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(minWidth: 0, maxWidth: .infinity)
                    .background(
                        (isToday ? Color(.secondarySystemFill) : lineColor.opacity(0.16)),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
                .accessibilityLabel("Changer la date, \(showsLiveClock ? Self.clockLabel(from: Date()) : dateLabel)")

                Button(action: onFavoriteTrip) {
                    HStack(spacing: 4) {
                        if isFavoriteLoading {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: isTripFavorite ? "bookmark.fill" : (isAuthenticated ? "bookmark" : "lock.fill"))
                                .font(.system(size: 11, weight: .semibold))
                        }
                        Text(isTripFavorite ? "Modifier le favori" : "Enregistrer ce trajet")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(minWidth: 0, maxWidth: .infinity)
                    .background(Color.accentColor.opacity(0.09), in: Capsule())
                    // La pastille reste compacte, avec une zone tactile confortable.
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(minWidth: 0, maxWidth: .infinity)
                .disabled(!canFavoriteTrip || isFavoriteLoading)
                .opacity(canFavoriteTrip ? 1 : 0.45)
                .accessibilityLabel(isTripFavorite ? "Modifier le favori" : "Enregistrer ce trajet")
                .accessibilityHint("Choisir les arrêts, les jours et les notifications dans Mes trajets")


            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private static func clockLabel(from date: Date) -> String {
        let time = DateFormatter.localizedString(from: date, dateStyle: .none, timeStyle: .short)
        return "Aujourd'hui à \(time)"
    }
}

private struct LineScheduleTrafficBanner: View {
    let disruptions: [OiseMobDisruption]
    let onOpen: () -> Void

    private let cardRed = Color(red: 0.72, green: 0.09, blue: 0.11)

    private var footerItems: [TrafficFooterItem] {
        let items = disruptions.compactMap { disruption -> TrafficFooterItem? in
            let title = OiseMobDisruptionFormatting.stripHTML(disruption.title)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            return TrafficFooterItem(
                title: title,
                status: OiseMobDisruptionFormatting.statusOf(disruption)
            )
        }
        return items.isEmpty
            ? [TrafficFooterItem(title: "Info trafic", status: .active)]
            : items
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                AlternatingTrafficFooterLabel(items: footerItems, compact: true)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white.opacity(0.9))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(cardRed, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Alertes ligne")
        .accessibilityHint("Afficher le détail des perturbations")
    }
}

private struct LineScheduleInstantGpsBadge: View {
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "location.fill")
                .font(.system(size: 11, weight: .semibold))
            Text("Ce trajet est mis à jour instantanément")
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 0.10, green: 0.62, blue: 0.38), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityLabel("Ce trajet est mis à jour instantanément")
    }
}

// MARK: - Panel

private struct LineSchedulePanel: View {
    let route: BusRoute
    @ObservedObject var vm: LineScheduleMapViewModel
    var isExpanded: Bool = false
    let safeBottom: CGFloat
    @Binding var showDatePicker: Bool
    @Binding var showLegacyTimetable: Bool
    var onOpenStopSchedule: (CitywayScheduleStop) -> Void
    var onOpenLineDisruptions: () -> Void
    var onFavoriteTrip: () -> Void
    var onRemoveFavoriteTrip: () -> Void

    @ObservedObject private var auth = AuthStore.shared

    private var lineColor: Color { route.badgeColor }

    var body: some View {
        VStack(spacing: 0) {
            grabber
            directionTabs
            Rectangle()
                .fill(Color(.separator).opacity(0.5))
                .frame(height: 0.5)
            content
                .padding(.top, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            tripNavButtons
        }
        .padding(.bottom, safeBottom)
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            UnevenRoundedRectangle(
                topLeadingRadius: 18,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 18,
                style: .continuous
            )
            .fill(Color(.systemBackground))
            .ignoresSafeArea(edges: .bottom)
        }
        .overlay(alignment: .top) {
            Capsule()
                .fill(Color.secondary.opacity(0.28))
                .frame(width: 36, height: 4)
                .padding(.top, 8)
                .allowsHitTesting(false)
        }
    }

    private var grabber: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 20)
            header
        }
        .accessibilityLabel("Déplacer le panneau")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            LineSchedulePanelHeader(
                route: route,
                dateLabel: dateLabel,
                isToday: vm.isToday,
                showsLiveClock: vm.isLiveClock,
                lineColor: lineColor,
                isTripFavorite: vm.existingFavoriteTrip != nil,
                canFavoriteTrip: vm.selectedDepotDestination == nil && vm.currentTrip != nil && vm.canBuildFavoriteStopTimes,
                isFavoriteLoading: vm.isFavoriteTripLoading,
                isAuthenticated: auth.isAuthenticated,
                hasDisruption: !vm.lineDisruptions.isEmpty,
                onPickDate: { showDatePicker = true },
                onFavoriteTrip: onFavoriteTrip,
                onRemoveFavoriteTrip: onRemoveFavoriteTrip
            )
            .equatable()
            if !vm.lineDisruptions.isEmpty {
                LineScheduleTrafficBanner(
                    disruptions: vm.lineDisruptions,
                    onOpen: onOpenLineDisruptions
                )
                .padding(.horizontal, 16)
            }
            if vm.isCurrentTripLiveGpsOverride {
                LineScheduleInstantGpsBadge()
                    .padding(.horizontal, 16)
            }
        }
    }

    @ViewBuilder
    private var directionTabs: some View {
        if vm.availableDirections.count > 1 {
            HStack(spacing: 0) {
                ForEach(vm.availableDirections, id: \.id) { item in
                    let selected = item.id == vm.citywayDirection
                    Button {
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) {
                            vm.selectCitywayDirection(item.id)
                        }
                    } label: {
                        Text(item.name)
                            .font(.caption.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? lineColor : .secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .contentShape(Rectangle())
                    .overlay(alignment: .bottom) {
                        Rectangle()
                            .fill(selected ? lineColor : Color.clear)
                            .frame(height: 2)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, -2)
            .padding(.bottom, 2)
            .frame(maxWidth: .infinity)
        }
    }

    private var dateLabel: String {
        if vm.hasExplicitTime {
            let time = DateFormatter.localizedString(from: vm.selectedDate, dateStyle: .none, timeStyle: .short)
            if vm.isToday { return "Aujourd'hui à \(time)" }
            if Calendar.current.isDateInTomorrow(vm.selectedDate) { return "Demain à \(time)" }
            return "\(formattedDay) à \(time)"
        }
        if vm.isToday { return "Aujourd'hui" }
        if Calendar.current.isDateInTomorrow(vm.selectedDate) { return "Demain" }
        return formattedDay
    }

    /// Créer un `DateFormatter` coûte ~1 ms : il était reconstruit à chaque
    /// évaluation du panneau via `dateLabel`.
    private static let dayFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "fr_FR")
        df.calendar = Calendar.current
        df.timeZone = Calendar.current.timeZone
        df.setLocalizedDateFormatFromTemplate("EEE d MMM")
        return df
    }()

    private var formattedDay: String {
        Self.dayFormatter.string(from: vm.selectedDate)
            .replacingOccurrences(of: ".", with: "")
            .capitalized(with: Locale(identifier: "fr_FR"))
    }

    private var tripNavButtons: some View {
        let idx = vm.currentTripIndex
        let canPrev = idx > 0
        let canNext = idx < vm.trips.count - 1
        return VStack(spacing: 0) {
            Rectangle()
                .fill(Color(.separator).opacity(0.5))
                .frame(height: 0.5)
            HStack(spacing: 0) {
                Button { vm.selectTrip(at: idx - 1) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 15, weight: .semibold))
                        Text("Préc")
                            .font(.body.weight(.semibold))
                    }
                    .foregroundStyle(canPrev ? Color.primary : Color(.tertiaryLabel))
                    .padding(.horizontal, 10)
                    .frame(height: 56)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canPrev)
                .accessibilityLabel("Précédent")

                Rectangle()
                    .fill(Color(.separator).opacity(0.5))
                    .frame(width: 0.5, height: 28)

                tripStatusCaption
                    .frame(maxWidth: .infinity)

                Rectangle()
                    .fill(Color(.separator).opacity(0.5))
                    .frame(width: 0.5, height: 28)

                Button { vm.selectTrip(at: idx + 1) } label: {
                    HStack(spacing: 4) {
                        Text("Suiv")
                            .font(.body.weight(.semibold))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .foregroundStyle(canNext ? Color.primary : Color(.tertiaryLabel))
                    .padding(.horizontal, 10)
                    .frame(height: 56)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canNext)
                .accessibilityLabel("Suivant")
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
        }
    }

    @ViewBuilder
    private var tripStatusCaption: some View {
        if let vehicle = vm.selectedDepotVehicle {
            if let label = vehicle.vehicleLabel ?? vehicle.vehicleId {
                VehicleNumberBadge(number: label)
            }
        } else if vm.currentTripCancelled {
            LineScheduleTripStatusCaption(
                primaryText: "Trajet supprimé",
                reason: vm.cancellationReason
            )
        } else if vm.isCurrentTripManuallyDelayed, let delay = vm.currentTripManualDelayInfo {
            LineScheduleTripStatusCaption(
                primaryText: "Retard +\(delay.delayMinutes) min",
                reason: delay.reason ?? ""
            )
        } else if let vehicle = vm.currentTripVehicle, !vehicle.isApproximatePosition {
            LineScheduleOnlineVehicleCaption(
                details: vm.currentTripVehicleDetails,
                vehicleId: vm.currentTripFleetVehicleId,
                showsInstantPosition: vm.isCurrentTripLiveGpsOverride
            )
            .id("\(vm.selectedTripId ?? 0)-\(vm.currentTripFleetVehicleId ?? "")")
        } else if LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) {
            switch IDFMLineRealtimeStatus.resolve(
                isToday: vm.isToday, hasFreshCalls: vm.hasIDFMRealtimeForecast,
                isInitialLoading: vm.isIDFMRealtimeInitialLoading, isFinished: vm.isCurrentTripFinished,
                hasUnmatchedForecasts: vm.hasIDFMUnmatchedForecasts
            ) {
            case .finished:
                Text("Course terminée")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            case .live:
                Label("En ligne", systemImage: "dot.radiowaves.left.and.right")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            case .loading:
                Text("Chargement du temps réel…")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            case .unmatched, .unavailable:
                VStack(spacing: 1) {
                    Text(vm.currentTrip?.idfmGTFSJourneyRef == nil ? "Horaires théoriques" : "Prévisions expirées")
                        .font(.caption.weight(.medium))
                    Text(vm.hasIDFMUnmatchedForecasts ? "Temps réel non associé à ce trajet" : "Temps réel indisponible")
                        .font(.caption2)
                }
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            case .theoretical:
                Text("Horaires théoriques")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        } else if vm.hasFreshPublishedIDFMForecast {
            Label("En ligne", systemImage: "dot.radiowaves.left.and.right")
                .font(.caption.weight(.medium))
                .foregroundStyle(.green)
                .lineLimit(1)
        } else if vm.isCurrentTripFinished {
            Text("Terminé")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        } else if vm.currentTripVehicle?.isApproximatePosition == true
            || LineScheduleSourcePolicy.isPublishedIDFM(networkId: route.networkId) {
            Text("Horaires théoriques")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        } else {
            Text("Hors ligne")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var content: some View {
        if let message = vm.error,
           vm.bundle == nil || GTFSAppSource.isEnabled(networkId: route.networkId),
           vm.selectedDepotDestination == nil {
            VStack(spacing: 10) {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                if vm.useLegacyFallback {
                    Text("Horloge en haut à droite pour l’horaire classique.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if GTFSAppSource.isEnabled(networkId: route.networkId) {
                    Button("Réessayer") { Task { await vm.load(force: true) } }
                        .buttonStyle(.borderedProminent)
                        .disabled(vm.isLoading)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        } else if vm.timelineStops.isEmpty, vm.selectedDepotDestination == nil {
            if vm.isLoading || vm.tripHydrationState.isLoading {
                ProgressView()
                    .controlSize(.regular)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !vm.trips.isEmpty {
                VStack(spacing: 12) {
                    Text(vm.tripHydrationState.message ?? LineScheduleTripHydrationState.unavailableMessage)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Réessayer") { Task { await vm.retryCurrentTripSchedule() } }
                        .buttonStyle(.borderedProminent)
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 16) {
                    Text("Aucun passage ce jour.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if vm.isFindingNextDay {
                        ProgressView()
                            .controlSize(.regular)
                    } else {
                        Button {
                            Task { await vm.loadNextAvailableDay() }
                        } label: {
                            Label("Voir les prochains départs", systemImage: "clock.arrow.circlepath")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(route.badgeTextColor)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .background(route.badgeColor, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            LineScheduleTimeline(
                route: route,
                vm: vm,
                busRail: vm.busRail,
                stops: vm.timelineStops,
                selectedStopId: $vm.selectedStopId,
                isSheetExpanded: isExpanded,
                onOpenStopSchedule: onOpenStopSchedule
            )
        }
    }
}

private struct LineScheduleTripStatusCaption: View {
    let primaryText: String
    let reason: String

    @State private var showReason = false

    private var trimmedReason: String {
        reason.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasReason: Bool { !trimmedReason.isEmpty }

    var body: some View {
        ZStack {
            Text(primaryText)
                .opacity(showReason && hasReason ? 0 : 1)
            if hasReason {
                Text(trimmedReason)
                    .opacity(showReason ? 1 : 0)
            }
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.red)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .animation(.easeInOut(duration: 0.4), value: showReason)
        .task(id: "\(primaryText)|\(reason)") {
            showReason = false
            guard hasReason else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard !Task.isCancelled else { break }
                showReason = true
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard !Task.isCancelled else { break }
                showReason = false
            }
        }
    }
}

/// Marque, puis modèle, puis « ID : xxx » — un libellé à la fois.
/// Ouverture : point vert au centre, le texte se dévoile, le point se parque
/// en haut à droite du libellé (pas sur Suiv).
private struct LineScheduleOnlineVehicleCaption: View {
    let details: VehicleDetails?
    let vehicleId: String?
    var showsInstantPosition = false

    private enum Phase: Hashable {
        case brand
        case model
        case fleetId
        case instant
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false
    @State private var phaseIndex = 0
    @State private var textOpened = false
    @State private var badgeParked = false
    @State private var badgeVisible = false

    private var brand: String? {
        let value = details?.brand?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : value
    }

    private var model: String? {
        let value = details?.model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : value
    }

    private var fleetId: String? {
        TimelineFleetIdentifier.usable(vehicleId)
    }

    private var phases: [Phase] {
        var list: [Phase] = []
        if brand != nil { list.append(.brand) }
        if model != nil { list.append(.model) }
        if fleetId != nil { list.append(.fleetId) }
        if showsInstantPosition { list.append(.instant) }
        return list
    }

    private var identityKey: String {
        [brand, model, fleetId, showsInstantPosition ? "instant" : nil]
            .compactMap { $0 }
            .joined(separator: "|")
    }

    private var currentPhase: Phase? {
        let list = phases
        guard !list.isEmpty else { return nil }
        return list[phaseIndex % list.count]
    }

    var body: some View {
        let phase = currentPhase
        HStack {
            Spacer(minLength: 4)
            ZStack {
                if let brand {
                    Text(brand)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color(.label))
                        .opacity(phase == .brand ? 1 : 0)
                }
                if let model {
                    Text(model)
                        .font(.caption.weight(.regular))
                        .foregroundStyle(Color(.secondaryLabel))
                        .opacity(phase == .model ? 1 : 0)
                }
                if let fleetId {
                    Text("ID : \(fleetId)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(.label))
                        .opacity(phase == .fleetId ? 1 : 0)
                }
                if showsInstantPosition {
                    Text("Position instantanée")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                        .opacity(phase == .instant ? 1 : 0)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .mask {
                Rectangle()
                    .scaleEffect(x: textOpened ? 1 : 0.001, y: 1, anchor: .center)
            }
            .overlay {
                GeometryReader { geo in
                    Circle()
                        .fill(Color.green)
                        .frame(width: 6, height: 6)
                        .scaleEffect(pulse ? 1.0 : 0.55)
                        .opacity(pulse ? 1.0 : 0.5)
                        .animation(
                            .easeInOut(duration: 0.9).repeatForever(autoreverses: true),
                            value: pulse
                        )
                        .opacity(badgeVisible ? 1 : 0)
                        .position(
                            x: badgeParked ? geo.size.width + 2 : geo.size.width / 2,
                            y: badgeParked ? 1 : geo.size.height / 2
                        )
                }
                .allowsHitTesting(false)
            }
            .padding(.trailing, 8)
            .padding(.top, 5)
            Spacer(minLength: 4)
        }
        .frame(maxWidth: .infinity)
        .clipped()
        .onAppear { pulse = true }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .task(id: identityKey) {
            phaseIndex = 0
            await playOpening(collapseFirst: false)
            guard phases.count > 1 else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_800_000_000)
                guard !Task.isCancelled else { break }
                await playOpening(collapseFirst: true)
            }
        }
    }

    @MainActor
    private func playOpening(collapseFirst: Bool) async {
        if reduceMotion {
            if collapseFirst {
                let count = max(phases.count, 1)
                phaseIndex = (phaseIndex + 1) % count
            }
            textOpened = true
            badgeParked = true
            badgeVisible = true
            return
        }
        if collapseFirst {
            withAnimation(.easeInOut(duration: 0.34)) {
                badgeParked = false
                badgeVisible = true
                textOpened = false
            }
            try? await Task.sleep(nanoseconds: 340_000_000)
            guard !Task.isCancelled else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                let count = max(phases.count, 1)
                phaseIndex = (phaseIndex + 1) % count
            }
            try? await Task.sleep(nanoseconds: 420_000_000)
            guard !Task.isCancelled else { return }
        } else {
            textOpened = false
            badgeParked = false
            badgeVisible = true
            try? await Task.sleep(nanoseconds: 420_000_000)
            guard !Task.isCancelled else { return }
        }
        withAnimation(.easeOut(duration: 0.22)) {
            badgeVisible = false
        }
        withAnimation(.easeOut(duration: 0.42)) {
            textOpened = true
        }
        try? await Task.sleep(nanoseconds: 400_000_000)
        guard !Task.isCancelled else { return }
        badgeParked = true
        withAnimation(.easeInOut(duration: 0.28)) {
            badgeVisible = true
        }
    }

    private var accessibilityText: String {
        switch currentPhase {
        case .brand: return brand ?? ""
        case .model: return model ?? ""
        case .fleetId: return fleetId.map { "ID : \($0)" } ?? ""
        case .instant: return "Position instantanée"
        case nil: return "Bus connecté"
        }
    }
}

private struct LineScheduleConnectionBadges: View {
    let connections: [StopConnectionLine]
    private let maxShown = 4

    var body: some View {
        let shown = Array(connections.prefix(maxShown))
        let extra = connections.count - shown.count
        HStack(spacing: 3) {
            ForEach(shown) { line in
                Text(line.displayName)
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(line.badgeTextColor)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(line.badgeColor, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
            }
            if extra > 0 {
                Text("+\(extra)")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(Color(.secondaryLabel))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
            }
        }
        .lineLimit(1)
    }
}

/// Coordonne le panneau et le scroll : la feuille se déplace depuis le haut
/// ou un tirage vers le bas en haut de liste ; la timeline reste scrollable
/// au format milieu comme en plein écran.
private struct LineScheduleScrollSheetBridge: UIViewRepresentable {
    var isExpanded: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> LineScheduleScrollFinderView {
        let view = LineScheduleScrollFinderView()
        view.coordinator = context.coordinator
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: LineScheduleScrollFinderView, context: Context) {
        context.coordinator.isExpanded = isExpanded
        uiView.coordinator = context.coordinator
        uiView.attachIfNeeded()
        context.coordinator.applyScrollEnabled()
    }

    final class Coordinator: NSObject {
        var isExpanded = false
        weak var scrollView: UIScrollView?

        func attach(to scrollView: UIScrollView) {
            if self.scrollView === scrollView { return }
            self.scrollView = scrollView
            applyScrollEnabled()
        }

        func applyScrollEnabled() {
            guard let scrollView else { return }
            scrollView.isScrollEnabled = true
            scrollView.bounces = true
        }
    }
}

private final class LineScheduleScrollFinderView: UIView {
    var coordinator: LineScheduleScrollSheetBridge.Coordinator?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            DispatchQueue.main.async { [weak self] in
                self?.attachIfNeeded()
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        attachIfNeeded()
    }

    func attachIfNeeded() {
        guard window != nil, let coordinator else { return }
        if let existing = coordinator.scrollView, existing.window != nil {
            return
        }
        if let scroll = findNearbyScrollView() {
            coordinator.attach(to: scroll)
        }
    }

    private func findNearbyScrollView() -> UIScrollView? {
        var current: UIView? = self
        while let node = current {
            if let scroll = node as? UIScrollView { return scroll }
            if let scroll = node.subviews.first(where: { $0 is UIScrollView }) as? UIScrollView {
                return scroll
            }
            current = node.superview
        }
        return nil
    }
}

private struct LineScheduleRailDotKey: PreferenceKey {
    static var defaultValue: [Int: CGPoint] = [:]
    static func reduce(value: inout [Int: CGPoint], nextValue: () -> [Int: CGPoint]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

private enum LineScheduleTimelineRail {
    static let rowPadding: CGFloat = 16
    static let timeWidth: CGFloat = 72
    static let spacing: CGFloat = 10
    static let width: CGFloat = 16
    static let lineWidth: CGFloat = 2
    static var centerX: CGFloat { rowPadding + timeWidth + spacing + width / 2 }
    /// Or Naolib / bus-connect (#e7a500) — même teinte que TimetableView.
    static let realtimeTint = Color(red: 0.906, green: 0.647, blue: 0)
}

private struct LineScheduleTimelineBusIcon: View {
    static let size: CGFloat = 18
    static let hitSize: CGFloat = 44
    let color: Color
    var iconType: VehicleIconType = .bus

    var body: some View {
        ZStack {
            Circle()
                .fill(color)
            VehicleTypeIcon(
                iconType: iconType,
                size: 9,
                color: color.readableTextColor
            )
        }
        .frame(width: Self.size, height: Self.size)
        .shadow(color: .black.opacity(0.22), radius: 1.5, y: 1)
    }
}

private struct LineScheduleAtStopPulse: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lit = false

    var body: some View {
        color
            .opacity(reduceMotion ? 0.06 : (lit ? 0.10 : 0.02))
            .onAppear { startPulse() }
    }

    private func startPulse() {
        if reduceMotion {
            lit = true
            return
        }
        lit = false
        var transaction = Transaction(
            animation: .easeInOut(duration: 1.2).repeatForever(autoreverses: true)
        )
        transaction.disablesAnimations = false
        withTransaction(transaction) {
            lit = true
        }
    }
}

private struct LineScheduleTimelineRow: View, Equatable {
    let model: LineScheduleTimelineRowModel
    let lineColor: Color
    var continuesToDepot = false
    let onSelect: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model == rhs.model && lhs.continuesToDepot == rhs.continuesToDepot
    }

    var body: some View {
        let dot: CGFloat = (model.isFirst || model.isLast || model.isNext) ? 10 : 8
        Button(action: onSelect) {
            HStack(alignment: .center, spacing: LineScheduleTimelineRail.spacing) {
                timeColumn

                ZStack {
                    VStack(spacing: 0) {
                        Rectangle()
                            .fill(model.isFirst ? Color.clear : lineColor)
                            .frame(width: LineScheduleTimelineRail.lineWidth)
                        Rectangle()
                            .fill(model.isLast && !continuesToDepot ? Color.clear : lineColor)
                            .frame(width: LineScheduleTimelineRail.lineWidth)
                    }
                    Group {
                        if model.isDisrupted {
                            Image(systemName: "exclamationmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(Color.white, Color(red: 1, green: 0.18, blue: 0.18))
                                .font(.system(size: dot + 6, weight: .bold))
                                .shadow(color: .black.opacity(0.16), radius: 2, y: 1)
                        } else {
                            Circle()
                                .fill(dotFill)
                                .overlay(
                                    Circle().stroke(lineColor, lineWidth: (model.isFirst || model.isLast) ? 2.5 : 2)
                                )
                        }
                    }
                    .frame(width: dot, height: dot)
                    .background {
                            if model.measureRail || continuesToDepot {
                                GeometryReader { geo in
                                    let frame = geo.frame(in: .named("lineScheduleTimeline"))
                                    Color.clear.preference(
                                        key: LineScheduleRailDotKey.self,
                                        value: [model.index: CGPoint(x: frame.midX, y: frame.midY)]
                                    )
                                }
                            }
                        }
                }
                .frame(width: LineScheduleTimelineRail.width)
                .frame(maxHeight: .infinity)

                VStack(alignment: .leading, spacing: 1) {
                    Text(model.name)
                        .font(.system(size: 14, weight: model.isNext ? .semibold : .regular))
                        .foregroundStyle(model.passed ? Color(.tertiaryLabel) : Color(.label))
                        .lineLimit(1)
                    if let city = model.subtitle {
                        Text(city)
                            .font(.system(size: 11))
                            .foregroundStyle(Color(.tertiaryLabel))
                            .lineLimit(1)
                    }
                    if !model.connections.isEmpty {
                        LineScheduleConnectionBadges(connections: model.connections)
                            .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(model.passed ? 0.45 : 1)

                if model.connected, !model.passed, !model.isCanceled, model.atStop {
                    Text("à l'arrêt")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(.label))
                        .multilineTextAlignment(.trailing)
                        .fixedSize()
                } else if model.connected, !model.passed, !model.isCanceled, let distanceText = model.distanceText,
                          let parsed = parseDistance(distanceText) {
                    VStack(alignment: .trailing, spacing: -1) {
                        Text(parsed.value)
                            .font(.system(size: 16, weight: .bold, design: .rounded))
                            .foregroundStyle(Color(.label))
                            .lineLimit(1)
                            .contentTransition(.numericText(countsDown: true))
                        Text(parsed.unit)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color(.secondaryLabel))
                            .lineLimit(1)
                            .contentTransition(.interpolate)
                    }
                    .fixedSize()
                    .animation(.spring(duration: 0.4), value: distanceText)
                }
            }
            .padding(.horizontal, LineScheduleTimelineRail.rowPadding)
            .frame(minHeight: 56)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background {
                if model.atStop, model.connected {
                    LineScheduleAtStopPulse(color: lineColor)
                } else {
                    rowBackground
                }
            }
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
    }

    private var dotFill: Color {
        if model.passed { return .black }
        if model.atStop { return lineColor }
        return Color(.systemBackground)
    }

    @ViewBuilder
    private var timeColumn: some View {
        Group {
            if model.isCanceled {
                Text(model.scheduled)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .strikethrough()
                    .foregroundStyle(Color(red: 1, green: 0.18, blue: 0.18))
            } else if let expected = model.primExpectedDate {
                VStack(alignment: .trailing, spacing: 2) {
                    HStack(spacing: 3) {
                        Text(CitywayLineScheduleService.clock(from: expected))
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                        NaolibRealtimeIcon(
                            tint: LineScheduleTimelineRail.realtimeTint,
                            animated: true,
                            lineWidth: 1.6
                        )
                        .frame(width: 10, height: 10)
                    }
                    // Green denotes a fresh forecast. An unknown difference
                    // stays unknown: only a published baseline yields a badge.
                    .foregroundStyle(model.delay.map { $0 > 0 ? Color.red : ($0 < 0 ? Color.orange : Color.green) } ?? Color.green)
                    .accessibilityLabel("Prévision en temps réel : \(CitywayLineScheduleService.clock(from: expected))")
                    if CitywayLineScheduleService.clock(from: expected) != model.scheduled {
                        Text(model.scheduled)
                            .font(.system(size: 10, design: .monospaced))
                            .strikethrough()
                            .foregroundStyle(Color(.tertiaryLabel))
                    }
                    if let delay = model.delay, delay != 0 {
                        LineScheduleDelayBadge(delay: delay)
                    }
                }
            } else if let delay = model.delay {
                VStack(alignment: .trailing, spacing: 2) {
                    if delay != 0 {
                        Text(clockWithDelay(model.date, delay: delay))
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundStyle(delay > 0 ? Color.red : Color.orange)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .contentTransition(.numericText(countsDown: delay > 0))
                            .animation(.spring(duration: 0.4), value: clockWithDelay(model.date, delay: delay))
                        Text(model.scheduled)
                            .font(.system(size: 10, design: .monospaced))
                            .strikethrough()
                            .foregroundStyle(Color(.tertiaryLabel))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        LineScheduleDelayBadge(delay: delay)
                    } else if model.connected {
                        Text(model.scheduled)
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color.green)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .contentTransition(.numericText(countsDown: false))
                            .animation(.spring(duration: 0.4), value: model.scheduled)
                    } else {
                        Text(model.scheduled)
                            .font(.system(size: 13, weight: model.isNext ? .bold : .medium, design: .monospaced))
                            .foregroundStyle(model.passed ? Color(.tertiaryLabel) : Color(.label))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .contentTransition(.numericText(countsDown: false))
                            .animation(.spring(duration: 0.4), value: model.scheduled)
                    }
                }
                .padding(.trailing, showsRealtimeIcon ? 12 : 0)
                .overlay(alignment: .topTrailing) {
                    if showsRealtimeIcon {
                        NaolibRealtimeIcon(
                            tint: LineScheduleTimelineRail.realtimeTint,
                            animated: true,
                            lineWidth: 1.6
                        )
                        .frame(width: 10, height: 10)
                        .offset(x: 3, y: -1)
                        .accessibilityLabel("Horaire en direct")
                    }
                }
                .animation(.spring(duration: 0.4), value: delay)
            } else {
                Text(model.scheduled)
                    .font(.system(size: 13, weight: model.isNext ? .bold : .medium, design: .monospaced))
                    .foregroundStyle(model.passed ? Color(.tertiaryLabel) : Color(.label))
                    .contentTransition(.numericText(countsDown: false))
                    .animation(.spring(duration: 0.4), value: model.scheduled)
            }
        }
        .frame(width: LineScheduleTimelineRail.timeWidth, alignment: .trailing)
    }

    /// Comme TimetableView : icône RT si véhicule connecté, arrêt à venir, horaire temps réel.
    private var showsRealtimeIcon: Bool {
        !model.isCanceled && !model.passed && model.connected && model.delay != nil
    }

    private var rowBackground: Color {
        if model.isSelected { return lineColor.opacity(0.10) }
        if let delay = model.delay, !model.passed {
            if delay > 0 { return Color.red.opacity(0.05) }
            if delay < 0 { return Color.orange.opacity(0.06) }
            if model.connected { return Color.green.opacity(0.05) }
        }
        if model.atStop { return lineColor.opacity(0.08) }
        if model.isNext { return lineColor.opacity(0.05) }
        return .clear
    }

    private func clockWithDelay(_ date: Date, delay: Int) -> String {
        CitywayLineScheduleService.clock(from: date.addingTimeInterval(Double(delay * 60)))
    }

    private func parseDistance(_ text: String) -> (value: String, unit: String)? {
        let parts = text.components(separatedBy: " ")
        guard parts.count == 2 else { return nil }
        let unit = parts[1] == "m" ? "mètres" : parts[1]
        return (parts[0], unit)
    }
}

/// Point de destination annoncé en direct : aucune heure ni faux arrêt GTFS.
private struct LineScheduleDepotTimelineRow: View {
    let destination: String
    let city: String?
    let lineColor: Color
    let hasPreviousStop: Bool
    let railIndex: Int

    var body: some View {
        VStack(spacing: 0) {
            if hasPreviousStop {
                HStack(spacing: LineScheduleTimelineRail.spacing) {
                    Color.clear.frame(width: LineScheduleTimelineRail.timeWidth)
                    Rectangle()
                        .fill(lineColor)
                        .frame(width: LineScheduleTimelineRail.lineWidth)
                        .frame(width: LineScheduleTimelineRail.width)
                    Color.clear.frame(maxWidth: .infinity)
                }
                .padding(.horizontal, LineScheduleTimelineRail.rowPadding)
                .frame(height: 180)
                .accessibilityHidden(true)
            }
            HStack(spacing: LineScheduleTimelineRail.spacing) {
                Color.clear
                    .frame(width: LineScheduleTimelineRail.timeWidth)
                    .accessibilityHidden(true)

                ZStack {
                    VStack(spacing: 0) {
                        Rectangle()
                            .fill(hasPreviousStop ? lineColor : Color.clear)
                        Color.clear
                    }
                    .frame(width: LineScheduleTimelineRail.lineWidth)
                    Circle()
                        .fill(Color(.systemBackground))
                        .overlay(Circle().stroke(lineColor, lineWidth: 2.5))
                        .frame(width: 10, height: 10)
                        .background {
                            GeometryReader { geo in
                                let frame = geo.frame(in: .named("lineScheduleTimeline"))
                                Color.clear.preference(
                                    key: LineScheduleRailDotKey.self,
                                    value: [railIndex: CGPoint(x: frame.midX, y: frame.midY)]
                                )
                            }
                        }
                }
                .frame(width: LineScheduleTimelineRail.width)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Vers \(destination.uppercased(with: Locale(identifier: "fr_FR")))")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color(.label))
                        .lineLimit(2)
                    if let city {
                        Text(city)
                            .font(.system(size: 11))
                            .foregroundStyle(Color(.secondaryLabel))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, LineScheduleTimelineRail.rowPadding)
            .frame(height: 64)
        }
    }
}

// MARK: - Timeline course

private struct LineScheduleTimeline: View {
    let route: BusRoute
    @ObservedObject var vm: LineScheduleMapViewModel
    @ObservedObject var busRail: LineScheduleBusRail
    let stops: [LineScheduleTimelineStop]
    @Binding var selectedStopId: Int?
    var isSheetExpanded: Bool = false
    var onOpenStopSchedule: (CitywayScheduleStop) -> Void
    @State private var railDotCenters: [Int: CGPoint] = [:]
    @State private var lastStopTap: (id: Int, at: Date)?
    @State private var snapBusIcon = false

    private var lineColor: Color { route.badgeColor }
    private var rowModels: [LineScheduleTimelineRowModel] {
        vm.makeTimelineRowModels(stops: stops, selectedStopId: selectedStopId)
    }
    private var nextIndex: Int? {
        stops.indices.first { index in
            !vm.isStopPassed(stops[index], at: index) && !vm.isTimelineStopCanceled(stops[index])
        }
    }

    private var busPoint: CGPoint? {
        if let progress = vm.selectedDepotLegProgress, !stops.isEmpty {
            guard let origin = railDotCenters[stops.count - 1],
                  let depot = railDotCenters[stops.count] else { return nil }
            return CGPoint(
                x: LineScheduleTimelineRail.centerX,
                y: origin.y + (depot.y - origin.y) * CGFloat(progress)
            )
        }
        let progress = busRail.progress ?? vm.displayedBusTimelineProgress()
        guard let progress, !stops.isEmpty else { return nil }
        let maxP = Double(max(0, stops.count - 1))
        let p = min(max(0, progress), maxP)
        let idx = min(Int(p.rounded(.down)), stops.count - 1)
        let frac = p - Double(idx)
        guard let p0 = railDotCenters[idx] else { return nil }
        let y: CGFloat
        if idx >= stops.count - 1 {
            y = p0.y
        } else if let p1 = railDotCenters[idx + 1] {
            y = p0.y + (p1.y - p0.y) * CGFloat(frac)
        } else {
            y = p0.y
        }
        return CGPoint(x: LineScheduleTimelineRail.centerX, y: y)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rowModels) { model in
                        LineScheduleTimelineRow(
                            model: model,
                            lineColor: lineColor,
                            continuesToDepot: model.isLast && vm.selectedDepotDestination != nil,
                            onSelect: { handleTimelineStopTap(model.stopId) }
                        )
                        .equatable()
                        .id(model.id)
                    }
                    if let destination = vm.selectedDepotDestination {
                        LineScheduleDepotTimelineRow(
                            destination: destination,
                            city: vm.selectedDepotLocation?.city,
                            lineColor: lineColor,
                            hasPreviousStop: !stops.isEmpty,
                            railIndex: stops.count
                        )
                        .id("depot-destination")
                    }
                }
                .coordinateSpace(name: "lineScheduleTimeline")
                .onPreferenceChange(LineScheduleRailDotKey.self) { value in
                    guard !value.isEmpty else { return }
                    var merged = railDotCenters
                    merged.merge(value, uniquingKeysWith: { $1 })
                    guard merged != railDotCenters else { return }
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        railDotCenters = merged
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let point = busPoint,
                       vm.selectedDepotLegProgress != nil
                        || busRail.idfmSample != nil
                        || (vm.isCurrentTripVehicleConnected
                            && !vm.currentTripCancelled && !vm.isCurrentTripManuallyDelayed) {
                        let hit = LineScheduleTimelineBusIcon.hitSize
                        Color.clear
                            .frame(width: 1, height: 1)
                            .overlay(alignment: .topLeading) {
                                LineScheduleTimelineBusIcon(
                                    color: lineColor,
                                    iconType: vm.selectedDepotVehicle.map {
                                        VehicleIconType(typeString: vm.resolvedVehicleIconType(for: $0))
                                    } ?? vm.currentTripVehicleIconType
                                )
                                    .frame(width: hit, height: hit, alignment: .center)
                                    .contentShape(Circle())
                                    .highPriorityGesture(
                                        TapGesture().onEnded {
                                            vm.focusTimelineOnUpcomingStop()
                                            withAnimation(.easeInOut(duration: 0.35)) {
                                                scrollToUpcomingStop(proxy)
                                            }
                                        }
                                    )
                                    .accessibilityAddTraits(.isButton)
                                    .accessibilityLabel(busRail.idfmSample != nil
                                        ? "Position estimée selon les prévisions. Aller au prochain arrêt"
                                        : (vm.selectedDepotLegProgress != nil
                                            ? "Suivre le bus vers le dépôt" : "Aller au prochain arrêt"))
                                    .offset(x: -hit / 2, y: -hit / 2)
                            }
                            .offset(x: point.x, y: point.y)
                            .animation(
                                snapBusIcon
                                    ? nil
                                    : (vm.isCurrentTripVehicleConnected || busRail.idfmSample != nil
                                        ? .easeInOut(duration: 1.2) : nil),
                                value: busRail.progress
                            )
                            .animation(snapBusIcon ? nil : .easeInOut(duration: 1.2),
                                       value: vm.selectedDepotLegProgress)
                    }
                }
            }
            .background {
                LineScheduleScrollSheetBridge(isExpanded: isSheetExpanded)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
            }
            .onChange(of: vm.isCurrentTripLiveGpsOverride) { _ in
                snapBusIcon = true
                DispatchQueue.main.async {
                    snapBusIcon = false
                }
            }
            .onChange(of: vm.citywayDirection) { _ in
                railDotCenters = [:]
            }
            .onChange(of: vm.idfmTimelineLayoutKey) { _ in
                if LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) {
                    snapBusIcon = true
                    railDotCenters = [:]
                    DispatchQueue.main.async { snapBusIcon = false }
                }
            }
            .task(id: vm.idfmTimelineLayoutKey) {
                guard LineScheduleSourcePolicy.usesLegacyIDFM(networkId: route.networkId) else { return }
                while !Task.isCancelled {
                    // Local expiry check each second; progress is sampled every
                    // twelve seconds by the model, with no additional API call.
                    vm.refreshIDFMTimelineRail()
                    do { try await Task.sleep(nanoseconds: 1_000_000_000) }
                    catch { return }
                }
            }
            .onDisappear { vm.clearIDFMTimelineRail() }
            .onAppear { scrollTimelineAfterLayout(proxy) }
            .onChange(of: selectedStopId) { stopId in
                guard let stopId else { return }
                withAnimation(.easeInOut(duration: 0.25)) {
                    proxy.scrollTo(scrollId(for: stopId), anchor: .center)
                }
            }
            .onChange(of: vm.isCurrentTripVehicleConnected) { connected in
                guard connected, !vm.shouldPreserveTimelineScroll else { return }
                scrollTimelineAfterLayout(proxy)
            }
            .onChange(of: vm.selectedVehicleId) { id in
                guard id != nil, !vm.shouldPreserveTimelineScroll else { return }
                scrollTimelineAfterLayout(proxy)
            }
            .onChange(of: vm.timelineFocusToken) { _ in
                scrollTimelineAfterLayout(proxy)
            }
            .onChange(of: vm.selectedDepotLegProgress != nil) { onDepotLeg in
                if onDepotLeg { scrollTimelineAfterLayout(proxy) }
            }
        }
    }

    private func handleTimelineStopTap(_ stopId: Int) {
        let now = Date()
        if let last = lastStopTap, last.id == stopId, now.timeIntervalSince(last.at) < 0.45,
           let stop = stops.first(where: { $0.id == stopId })?.stop {
            lastStopTap = nil
            onOpenStopSchedule(stop)
            return
        }
        lastStopTap = (stopId, now)
        vm.selectTimelineStop(id: stopId)
    }

    private func scrollId(for stopId: Int, index: Int? = nil) -> String {
        if let index {
            return "dir\(vm.citywayDirection)-i\(index)-stop-\(stopId)"
        }
        if let idx = stops.firstIndex(where: { $0.id == stopId }) {
            return "dir\(vm.citywayDirection)-i\(idx)-stop-\(stopId)"
        }
        return "dir\(vm.citywayDirection)-stop-\(stopId)"
    }

    private func upcomingScrollIndex() -> Int? {
        if let id = vm.timelineScrollStopId, let idx = stops.firstIndex(where: {
            $0.id == id && (vm.timelineScrollStopOrder == nil || $0.stop.order == vm.timelineScrollStopOrder)
        }) {
            return idx
        }
        if let nextIndex { return nextIndex }
        if !stops.isEmpty {
            return min(max(vm.vehicleAnchorIndex, 0), stops.count - 1)
        }
        return nil
    }

    private func scrollToUpcomingStop(_ proxy: ScrollViewProxy) {
        if vm.selectedDepotLegProgress != nil {
            proxy.scrollTo("depot-destination", anchor: .center)
            return
        }
        if vm.shouldPinTimelineToStart, let first = stops.first {
            proxy.scrollTo(scrollId(for: first.id, index: 0), anchor: .top)
            return
        }
        guard let idx = upcomingScrollIndex(), stops.indices.contains(idx) else { return }
        proxy.scrollTo(scrollId(for: stops[idx].id, index: idx), anchor: .center)
    }

    private func scrollTimelineAfterLayout(_ proxy: ScrollViewProxy) {
        let vehicleId = vm.selectedVehicleId
        func attempt(animated: Bool) {
            if let vehicleId {
                guard vm.selectedVehicleId == vehicleId else { return }
            }
            scrollToLive(proxy, animated: animated)
        }
        DispatchQueue.main.async {
            attempt(animated: true)
            DispatchQueue.main.async {
                attempt(animated: true)
            }
        }
    }

    private func scrollToLive(_ proxy: ScrollViewProxy, animated: Bool = true) {
        let pinStart = vm.shouldPinTimelineToStart && !vm.isCurrentTripVehicleConnected
        let jump = {
            if vm.selectedDepotLegProgress != nil || vm.isCurrentTripVehicleConnected {
                scrollToUpcomingStop(proxy)
            } else if pinStart, let first = stops.first {
                proxy.scrollTo(scrollId(for: first.id, index: 0), anchor: .top)
            } else if let selected = selectedStopId, vm.timelineScrollStopId == nil {
                proxy.scrollTo(scrollId(for: selected), anchor: .center)
            } else {
                scrollToUpcomingStop(proxy)
            }
            if pinStart {
                vm.preferTimelineStart = false
            }
        }
        if animated {
            withAnimation(.easeInOut(duration: 0.32)) {
                jump()
            }
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction, jump)
        }
    }
}

// MARK: - Carte

protocol LineScheduleVehicleMapApplying: AnyObject {
    func applyLiveVehicles(
        _ vehicles: [ActiveVehiclePosition],
        types: [String: String],
        selectedId: String?,
        routeType: Int,
        routeColor: UIColor
    )
}

private final class LineScheduleLayoutMapView: MKMapView {
    var onValidLayout: ((MKMapView) -> Void)?
    var onWindowChanged: (() -> Void)?
    private var lastReported: CGSize = .zero

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindowChanged?()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        guard size.width > 8, size.height > 220 else { return }
        guard abs(size.width - lastReported.width) > 1 || abs(size.height - lastReported.height) > 1 else {
            return
        }
        lastReported = size
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onValidLayout?(self)
        }
    }
}

private struct LineScheduleDepotMapEndpoint: Equatable {
    let name: String
    let city: String
    let latitude: Double
    let longitude: Double
    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

private struct LineScheduleDepotRouteRequest: Equatable {
    let networkId: String
    let routeId: String
    let originLatitude: Double
    let originLongitude: Double
    let destination: LineScheduleDepotMapEndpoint
    var origin: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: originLatitude, longitude: originLongitude)
    }
}

private final class LineScheduleDepotAnnotation: NSObject, MKAnnotation {
    let destination: LineScheduleDepotMapEndpoint
    var coordinate: CLLocationCoordinate2D { destination.coordinate }
    init(destination: LineScheduleDepotMapEndpoint) { self.destination = destination }
}

/// Local display cadence; this never requests another forecast or GPS fix.
private enum IDFMEstimatedMarkerMotion {
    static let positionInterval: TimeInterval = 12

    static func shouldUpdatePosition(lastUpdate: TimeInterval?, now: TimeInterval) -> Bool {
        guard let lastUpdate else { return true }
        return now < lastUpdate || now - lastUpdate >= positionInterval
    }
    static func shouldAnimate(hasJourney: Bool, isVisible: Bool, isActive: Bool) -> Bool {
        hasJourney && isVisible && isActive
    }

    static func bearing(from previous: Double?, to target: Double, elapsed: TimeInterval) -> Double {
        func normalized(_ value: Double) -> Double {
            (value.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        }
        guard target.isFinite else { return previous.map(normalized) ?? 0 }
        let target = normalized(target)
        guard let previous, previous.isFinite else { return target }
        let current = normalized(previous)
        let delta = (target - current + 540).truncatingRemainder(dividingBy: 360) - 180
        let fraction = 1 - exp(-max(0, min(elapsed, 0.25)) / 0.16)
        return normalized(current + delta * fraction)
    }
}

private final class LineScheduleEstimatedVehicleAnnotation: NSObject, MKAnnotation {
    let journeyId: String
    @objc dynamic var coordinate: CLLocationCoordinate2D
    var bearing: Double
    var basisAccessibilityLabel: String

    init(journeyId: String, position: IDFMEstimatedVehiclePosition) {
        self.journeyId = journeyId
        coordinate = position.coordinate
        bearing = position.bearing
        basisAccessibilityLabel = Self.accessibilityLabel(for: position.basis)
        super.init()
    }

    static func accessibilityLabel(for basis: IDFMVehiclePositionBasis) -> String {
        switch basis {
        case .primForecast: return "Position estimée selon les prévisions de passage, sans localisation GPS"
        case .timetable: return "Position théorique selon les horaires théoriques, sans localisation GPS"
        }
    }
}

/// A distinct, non-selectable annotation: it never enters the GPS vehicle flow.
private final class LineScheduleEstimatedVehicleView: MKAnnotationView {
    static let reuseId = "line-schedule-idfm-estimated-vehicle"
    private let marker = VehicleAnnotationView(annotation: nil, reuseIdentifier: nil)

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = false
        isEnabled = false
        displayPriority = .required
        collisionMode = .none
        zPriority = .max
        layer.zPosition = 20_500
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        marker.isUserInteractionEnabled = false
        marker.isAccessibilityElement = false
        addSubview(marker)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        annotation: LineScheduleEstimatedVehicleAnnotation,
        routeType: Int,
        routeColor: UIColor,
        mapHeading: Double
    ) {
        marker.configure(
            color: routeColor,
            textColor: routeColor.readableIconColor,
            vehicleType: VehicleIconType(routeType: routeType).rawValue,
            bearing: annotation.bearing,
            mapHeading: mapHeading
        )
        accessibilityLabel = annotation.basisAccessibilityLabel
        let iconSize = marker.bounds.size
        guard bounds.size != iconSize else { return }
        // IDFM shows only the mode icon and heading, centred on the route.
        UIView.performWithoutAnimation {
            bounds = CGRect(origin: .zero, size: iconSize)
            centerOffset = .zero
            marker.center = CGPoint(x: iconSize.width / 2, y: iconSize.height / 2)
        }
    }
}

private struct LineScheduleMKMap: UIViewRepresentable {
    let polylines: [[CLLocationCoordinate2D]]
    let depot: LineScheduleDepotMapEndpoint?
    let stops: [CitywayScheduleStop]
    let terminusStopIds: Set<Int>
    let endpointTitles: [Int: String]
    let endpointCities: [Int: String]
    let connectionsByStopId: [Int: [StopConnectionLine]]
    let passedStopIds: Set<Int>
    let disruptedStopIds: Set<Int>
    let vehicles: [ActiveVehiclePosition]
    let idfmEstimatedJourney: IDFMEstimatedVehicleJourney?
    let vehicleTypesMap: [String: String]
    let routeType: Int
    let selectedStopId: Int?
    let selectedVehicleId: String?
    let routeColor: UIColor
    let bottomInset: CGFloat
    let panelHeight: CGFloat
    let fitToken: Int
    let stopFocusToken: Int
    let onSelectStop: (CitywayScheduleStop) -> Void
    let onSelectVehicle: (ActiveVehiclePosition) -> Void
    let liveReports: [MapLiveReport]
    let arrivalEffectIds: Set<String>
    let defersArrivalEffect: Bool
    let onSelectReport: (MapLiveReport) -> Void
    let onConsumeArrival: (String) -> Void
    var mapOwner: LineScheduleSheetController
    var bindVehicleApplier: ((LineScheduleVehicleMapApplying) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onSelectStop: onSelectStop,
            onSelectVehicle: onSelectVehicle,
            onSelectReport: onSelectReport
        )
    }

    func makeUIView(context: Context) -> MKMapView {
        let map = LineScheduleLayoutMapView()
        map.delegate = context.coordinator
        map.pointOfInterestFilter = .excludingAll
        map.mapType = .mutedStandard
        map.showsCompass = true
        map.showsUserLocation = false
        context.coordinator.mapView = map
        context.coordinator.routeColor = routeColor
        context.coordinator.lineColor = Color(uiColor: routeColor)
        let coordinator = context.coordinator
        map.onValidLayout = { [weak coordinator] map in
            coordinator?.refitIfLayoutChanged(on: map)
        }
        map.onWindowChanged = { [weak coordinator] in
            coordinator?.refreshEstimatedVehicleLifecycle()
        }
        coordinator.syncDepot(depot, on: map)
        coordinator.installRoute(
            on: map,
            polylines: polylines,
            stops: stops,
            terminusStopIds: terminusStopIds,
            bottomInset: bottomInset,
            panelHeight: panelHeight,
            fitToken: fitToken
        )
        map.userTrackingMode = .none
        mapOwner.mapView = map
        bindVehicleApplier?(coordinator)
        coordinator.syncEstimatedJourney(idfmEstimatedJourney, routeType: routeType)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        mapOwner.mapView = map
        context.coordinator.mapView = map
        bindVehicleApplier?(context.coordinator)
        context.coordinator.onSelectStop = onSelectStop
        context.coordinator.onSelectVehicle = onSelectVehicle
        context.coordinator.onSelectReport = onSelectReport
        context.coordinator.onConsumeArrival = onConsumeArrival
        context.coordinator.arrivalEffectIds = arrivalEffectIds
        context.coordinator.defersArrivalEffect = defersArrivalEffect
        context.coordinator.routeColor = routeColor
        context.coordinator.lineColor = Color(uiColor: routeColor)
        context.coordinator.terminusStopIds = terminusStopIds
        context.coordinator.endpointTitles = endpointTitles
        context.coordinator.endpointCities = endpointCities
        context.coordinator.connectionsByStopId = connectionsByStopId
        context.coordinator.passedStopIds = passedStopIds
        context.coordinator.disruptedStopIds = disruptedStopIds
        context.coordinator.selectedVehicleId = selectedVehicleId
        context.coordinator.rememberFitInputs(polylines: polylines, stops: stops, bottomInset: bottomInset, panelHeight: panelHeight)

        let polyKey = Coordinator.polylineSignature(polylines)
        var shouldFit = context.coordinator.syncDepot(depot, on: map)
        var animateFit = false
        if polyKey != context.coordinator.lastPolyKey {
            context.coordinator.lastPolyKey = polyKey
            map.removeOverlays(map.overlays)
            for coords in polylines where coords.count >= 2 {
                map.addOverlay(MKPolyline(coordinates: coords, count: coords.count), level: .aboveRoads)
            }
            if !context.coordinator.hasFitted || depot != nil {
                shouldFit = true
            }
        }
        context.coordinator.applyPolylineColorIfNeeded(on: map)

        let stopKey = Coordinator.stopSignature(stops: stops, terminusStopIds: terminusStopIds)
        if stopKey != context.coordinator.lastStopIds {
            context.coordinator.lastStopIds = stopKey
            context.coordinator.stops = Dictionary(uniqueKeysWithValues: stops.map { ($0.id, $0) })
            context.coordinator.replaceStopAnnotations(on: map, stops: stops, terminusStopIds: terminusStopIds)
            if !context.coordinator.hasFitted {
                shouldFit = true
            }
        }

        if context.coordinator.hasTrackedVehicles {
            context.coordinator.syncVehicleChrome(
                types: vehicleTypesMap,
                selectedId: selectedVehicleId,
                routeType: routeType,
                routeColor: routeColor
            )
        } else {
            context.coordinator.applyLiveVehicles(
                vehicles,
                types: vehicleTypesMap,
                selectedId: selectedVehicleId,
                routeType: routeType,
                routeColor: routeColor
            )
        }

        let insetKey = Int((bottomInset / 10).rounded())
        context.coordinator.lastPanelKey = Int((panelHeight / 8).rounded())
        if fitToken != context.coordinator.lastFitToken {
            context.coordinator.lastFitToken = fitToken
            context.coordinator.lastLayoutKey = insetKey
            context.coordinator.lastFocusedStopId = nil
            context.coordinator.lastFocusToken = -1
            shouldFit = true
        } else if insetKey != context.coordinator.lastLayoutKey {
            context.coordinator.lastLayoutKey = insetKey
            if context.coordinator.lastFocusedStopId == nil {
                shouldFit = true
                animateFit = context.coordinator.hasFitted
            }
        }
        if shouldFit {
            context.coordinator.fitRoute(
                on: map,
                polylines: polylines,
                stops: stops,
                bottomInset: bottomInset,
                animated: animateFit
            )
        }

        context.coordinator.syncSelection(on: map, selectedStopId: selectedStopId)
        context.coordinator.lastFocusToken = stopFocusToken
        context.coordinator.showStopCallout(on: map, selectedStopId: selectedStopId)

        // Empreinte numérique : la version texte reconstruisait une chaîne par
        // terminus (+ deux tris) à chaque passe d'`updateUIView`.
        var endpointHasher = Hasher()
        for id in endpointTitles.keys.sorted() {
            endpointHasher.combine(id)
            endpointHasher.combine(endpointTitles[id] ?? "")
            endpointHasher.combine(endpointCities[id] ?? "")
            endpointHasher.combine(connectionsByStopId[id]?.count ?? 0)
        }
        endpointHasher.combine(passedStopIds)
        endpointHasher.combine(disruptedStopIds)
        let endpointSignature = endpointHasher.finalize()
        if endpointSignature != context.coordinator.lastEndpointSignature {
            context.coordinator.lastEndpointSignature = endpointSignature
            context.coordinator.markEndpointContentChanged()
        }
        context.coordinator.refreshEndpointBadgeLayout(on: map)
        context.coordinator.syncLiveReports(liveReports, on: map)
        context.coordinator.syncEstimatedJourney(idfmEstimatedJourney, routeType: routeType)
    }

    static func dismantleUIView(_ map: MKMapView, coordinator: Coordinator) {
        (map as? LineScheduleLayoutMapView)?.onValidLayout = nil
        (map as? LineScheduleLayoutMapView)?.onWindowChanged = nil
        coordinator.dismantle()
        map.delegate = nil
    }

    final class Coordinator: NSObject, MKMapViewDelegate, LineScheduleVehicleMapApplying {
        var onSelectStop: (CitywayScheduleStop) -> Void
        var onSelectVehicle: (ActiveVehiclePosition) -> Void
        var onSelectReport: (MapLiveReport) -> Void
        var onConsumeArrival: ((String) -> Void)?
        var arrivalEffectIds: Set<String> = []
        var defersArrivalEffect = false
        weak var mapView: MKMapView?
        var stops: [Int: CitywayScheduleStop] = [:]
        var routeColor: UIColor = .systemBlue
        var lineColor: Color = .blue
        var lastPolyKey = -1
        var lastStopIds = 0
        var lastFitToken = -1
        var lastLayoutKey = Int.min
        var terminusStopIds: Set<Int> = []
        var endpointTitles: [Int: String] = [:]
        var endpointCities: [Int: String] = [:]
        var connectionsByStopId: [Int: [StopConnectionLine]] = [:]
        var passedStopIds: Set<Int> = []
        var disruptedStopIds: Set<Int> = []
        var selectedVehicleId: String?
        var isSyncingSelection = false
        var hasFitted = false
        var lastFitSize: CGSize = .zero
        var pendingPolylines: [[CLLocationCoordinate2D]] = []
        var pendingStops: [CitywayScheduleStop] = []
        var pendingBottomInset: CGFloat = 0
        var pendingPanelHeight: CGFloat = 0
        var lastFocusedStopId: Int?
        var lastPanelKey = Int.min
        var lastFocusToken = -1
        var lastEndpointSignature = 0
        var lastBadgeLayoutKey = 0
        private var lastBadgeLayoutAt: CFTimeInterval = 0
        private var badgeLayoutCatchUpScheduled = false
        private var lastVehicleVisualKey: [String: String] = [:]
        private var lastVehicleIds: Set<String> = []
        var hasTrackedVehicles: Bool { !lastVehicleIds.isEmpty }
        private var vehicleAnnotations: [String: ActiveVehicleAnnotation] = [:]
        private var vehicleGlides: [String: VehicleGlide] = [:]
        private var vehicleDisplayLink: CADisplayLink?
        private let glideClock = VehicleGlideClock()
        private var estimatedJourney: IDFMEstimatedVehicleJourney?
        private var estimatedAnnotation: LineScheduleEstimatedVehicleAnnotation?
        private var estimatedRouteType = 3
        private var estimatedRefreshTimer: Timer?
        private var estimatedDisplayLink: CADisplayLink?
        private var estimatedGlide: IDFMEstimatedVehicleGlide?
        private var estimatedShapeOffset: Double?
        private var estimatedLastFrame: CFTimeInterval?
        private let estimatedClock = EstimatedVehicleClock()
        private var lastEstimatedTick: CFTimeInterval?
        private var estimatedLifecycleObservers: [NSObjectProtocol] = []
        private var cachedTerminusCoordinates: [CLLocationCoordinate2D] = []
        private var lastTerminusSignature = 0
        private var lastStrokeColor: UIColor?
        /// Les badges terminus sont relayoutés à chaque frame de zoom : garder
        /// la liste évite de balayer toutes les annotations (arrêts + bus).
        private var depotAnnotation: LineScheduleDepotAnnotation?
        private var endpointAnnotations: [LineScheduleStopAnnotation] = []
        private var stopAnnotations: [LineScheduleStopAnnotation] = []
        private var liveReportAnnotations: [String: MapLiveReportAnnotation] = [:]
        private var lastLiveReportSignature = 0
        private var arrivalRetryWork: DispatchWorkItem?

        static func polylineSignature(_ polylines: [[CLLocationCoordinate2D]]) -> Int {
            var hasher = Hasher()
            for line in polylines {
                hasher.combine(line.count)
                for coordinate in line {
                    hasher.combine(coordinate.latitude)
                    hasher.combine(coordinate.longitude)
                }
            }
            return hasher.finalize()
        }

        @discardableResult
        func syncDepot(_ destination: LineScheduleDepotMapEndpoint?, on map: MKMapView) -> Bool {
            guard destination != depotAnnotation?.destination else {
                if let annotation = depotAnnotation,
                   let view = map.view(for: annotation) as? LineScheduleEndpointAnnotationView {
                    view.configure(name: annotation.destination.name, city: annotation.destination.city, color: routeColor)
                }
                return false
            }
            lastFocusedStopId = nil
            lastFocusToken = -1
            if let annotation = depotAnnotation { map.removeAnnotation(annotation) }
            depotAnnotation = destination.map { LineScheduleDepotAnnotation(destination: $0) }
            if let annotation = depotAnnotation { map.addAnnotation(annotation) }
            return true
        }

        /// Empreinte bon marché : recalculée à chaque `updateUIView`.
        static func stopSignature(
            stops: [CitywayScheduleStop],
            terminusStopIds: Set<Int>
        ) -> Int {
            var hasher = Hasher()
            for stop in stops {
                hasher.combine(stop.id)
                hasher.combine(terminusStopIds.contains(stop.id))
            }
            return hasher.finalize()
        }

        init(
            onSelectStop: @escaping (CitywayScheduleStop) -> Void,
            onSelectVehicle: @escaping (ActiveVehiclePosition) -> Void,
            onSelectReport: @escaping (MapLiveReport) -> Void
        ) {
            self.onSelectStop = onSelectStop
            self.onSelectVehicle = onSelectVehicle
            self.onSelectReport = onSelectReport
            super.init()
            glideClock.owner = self
            estimatedClock.owner = self
            for name in [UIApplication.didBecomeActiveNotification, UIApplication.willResignActiveNotification] {
                estimatedLifecycleObservers.append(
                    NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                        guard let self else { return }
                        if note.name == UIApplication.willResignActiveNotification {
                            self.stopEstimatedVehicleAnimation()
                        } else {
                            self.refreshEstimatedVehicleLifecycle()
                        }
                    }
                )
            }
        }

        deinit {
            vehicleDisplayLink?.invalidate()
            estimatedRefreshTimer?.invalidate()
            estimatedDisplayLink?.invalidate()
            estimatedLifecycleObservers.forEach(NotificationCenter.default.removeObserver)
            arrivalRetryWork?.cancel()
        }

        func dismantle() {
            stopVehicleGlides()
            stopEstimatedVehicleAnimation()
            estimatedJourney = nil
            estimatedLifecycleObservers.forEach(NotificationCenter.default.removeObserver)
            estimatedLifecycleObservers.removeAll()
            arrivalRetryWork?.cancel()
            arrivalRetryWork = nil
            mapView = nil
        }

        private final class EstimatedVehicleClock: NSObject {
            weak var owner: Coordinator?
            @objc func tick(_ timer: Timer) {
                owner?.tickEstimatedVehicle()
            }
            @objc func frame(_ link: CADisplayLink) {
                owner?.tickEstimatedVehicleFrame(link)
            }
        }

        func syncEstimatedJourney(_ journey: IDFMEstimatedVehicleJourney?, routeType: Int) {
            if estimatedJourney?.id != journey?.id {
                removeEstimatedVehicleAnnotation()
                lastEstimatedTick = nil
            } else if estimatedJourney?.geometryID != journey?.geometryID {
                stopEstimatedVehicleGlide()
                estimatedShapeOffset = nil
                lastEstimatedTick = nil
            }
            // Keep the annotation for the same journey, but adopt fresh forecasts.
            estimatedJourney = journey
            estimatedRouteType = routeType
            refreshEstimatedVehicleLifecycle()
        }

        func refreshEstimatedVehicleLifecycle() {
            guard IDFMEstimatedMarkerMotion.shouldAnimate(
                hasJourney: estimatedJourney != nil,
                isVisible: mapView?.window != nil,
                isActive: UIApplication.shared.applicationState == .active
            ) else {
                stopEstimatedVehicleAnimation()
                return
            }
            if estimatedRefreshTimer == nil {
                // Check expiry every second. A short local glide runs only
                // when a new twelve-second position is displayed.
                let timer = Timer(timeInterval: 1, target: estimatedClock,
                    selector: #selector(EstimatedVehicleClock.tick(_:)), userInfo: nil, repeats: true)
                RunLoop.main.add(timer, forMode: .common)
                estimatedRefreshTimer = timer
            }
            updateEstimatedVehicle(at: Date(), timestamp: CACurrentMediaTime())
        }

        private func stopEstimatedVehicleAnimation() {
            estimatedRefreshTimer?.invalidate()
            estimatedRefreshTimer = nil
            lastEstimatedTick = nil
            removeEstimatedVehicleAnnotation()
        }

        private func removeEstimatedVehicleAnnotation() {
            stopEstimatedVehicleGlide()
            estimatedShapeOffset = nil
            if let annotation = estimatedAnnotation { mapView?.removeAnnotation(annotation) }
            estimatedAnnotation = nil
        }

        private func tickEstimatedVehicle() {
            guard IDFMEstimatedMarkerMotion.shouldAnimate(
                hasJourney: estimatedJourney != nil,
                isVisible: mapView?.window != nil,
                isActive: UIApplication.shared.applicationState == .active
            ) else {
                stopEstimatedVehicleAnimation()
                return
            }
            updateEstimatedVehicle(at: Date(), timestamp: CACurrentMediaTime())
        }

        private func updateEstimatedVehicle(at date: Date, timestamp: CFTimeInterval) {
            guard let map = mapView, let journey = estimatedJourney else { return }
            guard let position = journey.position(at: date), position.basis == .primForecast else {
                removeEstimatedVehicleAnnotation()
                lastEstimatedTick = nil
                // A future journey can become active while the map stays open.
                return
            }
            guard estimatedAnnotation == nil || IDFMEstimatedMarkerMotion.shouldUpdatePosition(
                lastUpdate: lastEstimatedTick, now: timestamp) else { return }
            lastEstimatedTick = timestamp
            if let annotation = estimatedAnnotation {
                if let from = estimatedShapeOffset, let to = position.shapeOffset,
                   abs(to - from) > 0.01 {
                    startEstimatedVehicleGlide(IDFMEstimatedVehicleGlide(
                        fromOffset: from, toOffset: to, startedAt: timestamp, journey: journey))
                } else {
                    stopEstimatedVehicleGlide()
                    applyEstimatedVehiclePosition(position, on: annotation, elapsed: nil)
                }
            } else {
                let annotation = LineScheduleEstimatedVehicleAnnotation(journeyId: journey.id, position: position)
                estimatedAnnotation = annotation
                estimatedShapeOffset = position.shapeOffset
                map.addAnnotation(annotation)
            }
            refreshEstimatedVehicleStyle(on: map)
        }

        private func startEstimatedVehicleGlide(_ glide: IDFMEstimatedVehicleGlide) {
            stopEstimatedVehicleGlide()
            estimatedGlide = glide
            estimatedLastFrame = glide.startedAt
            let link = CADisplayLink(target: estimatedClock, selector: #selector(EstimatedVehicleClock.frame(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 60, preferred: 30)
            link.add(to: .main, forMode: .common)
            estimatedDisplayLink = link
        }

        private func stopEstimatedVehicleGlide() {
            estimatedDisplayLink?.invalidate()
            estimatedDisplayLink = nil
            estimatedGlide = nil
            estimatedLastFrame = nil
        }

        private func tickEstimatedVehicleFrame(_ link: CADisplayLink) {
            guard IDFMEstimatedMarkerMotion.shouldAnimate(
                hasJourney: estimatedJourney != nil, isVisible: mapView?.window != nil,
                isActive: UIApplication.shared.applicationState == .active) else {
                stopEstimatedVehicleAnimation()
                return
            }
            advanceEstimatedVehicleGlide(at: Date(), timestamp: link.timestamp)
        }

        private func advanceEstimatedVehicleGlide(at date: Date, timestamp: CFTimeInterval) {
            guard let glide = estimatedGlide, let map = mapView, let annotation = estimatedAnnotation else { return }
            guard let journey = estimatedJourney, journey.id == glide.journey.id,
                  journey.geometryID == glide.journey.geometryID,
                  journey.position(at: date)?.basis == .primForecast,
                  let position = glide.position(at: date, timestamp: timestamp) else {
                removeEstimatedVehicleAnnotation()
                lastEstimatedTick = nil
                return
            }
            let finished = glide.isFinished(at: timestamp)
            let elapsed = timestamp - (estimatedLastFrame ?? timestamp)
            estimatedLastFrame = timestamp
            applyEstimatedVehiclePosition(position, on: annotation, elapsed: finished ? nil : elapsed)
            refreshEstimatedVehicleStyle(on: map)
            if finished { stopEstimatedVehicleGlide() }
        }

        private func applyEstimatedVehiclePosition(_ position: IDFMEstimatedVehiclePosition,
                                                   on annotation: LineScheduleEstimatedVehicleAnnotation,
                                                   elapsed: TimeInterval?) {
            annotation.bearing = IDFMEstimatedMarkerMotion.bearing(
                from: elapsed == nil ? nil : annotation.bearing,
                to: position.bearing, elapsed: elapsed ?? 0)
            annotation.basisAccessibilityLabel = LineScheduleEstimatedVehicleAnnotation.accessibilityLabel(for: position.basis)
            estimatedShapeOffset = position.shapeOffset
            // Each frame follows the route itself; interpolating lat/lon would
            // cut across corners and branches of the same line.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            annotation.coordinate = position.coordinate
            CATransaction.commit()
        }

        private func refreshEstimatedVehicleStyle(on map: MKMapView) {
            guard let annotation = estimatedAnnotation,
                  let view = map.view(for: annotation) as? LineScheduleEstimatedVehicleView else { return }
            view.configure(annotation: annotation, routeType: estimatedRouteType,
                           routeColor: routeColor, mapHeading: map.camera.heading)
        }

        private final class VehicleGlideClock: NSObject {
            weak var owner: Coordinator?
            @objc func tick(_ link: CADisplayLink) {
                owner?.tickVehicleGlides(link)
            }
        }

        private struct VehicleGlide {
            var fromLat: Double
            var fromLon: Double
            var toLat: Double
            var toLon: Double
            var start: CFTimeInterval
            var duration: TimeInterval
        }

        func applyLiveVehicles(
            _ vehicles: [ActiveVehiclePosition],
            types: [String: String],
            selectedId: String?,
            routeType: Int,
            routeColor: UIColor
        ) {
            guard let map = mapView else { return }
            selectedVehicleId = selectedId
            self.routeColor = routeColor
            refreshTerminusCache()
            let targetIds = Set(vehicles.map(\.id))
            let membershipChanged = targetIds != lastVehicleIds
            lastVehicleIds = targetIds
            let selectionChanged = lastVehicleVisualKey["__sel"] != (selectedId ?? "")
            lastVehicleVisualKey["__sel"] = selectedId ?? ""

            if membershipChanged {
                var removed: [MKAnnotation] = []
                for (id, annotation) in vehicleAnnotations where !targetIds.contains(id) {
                    removed.append(annotation)
                    vehicleAnnotations.removeValue(forKey: id)
                    vehicleGlides.removeValue(forKey: id)
                    lastVehicleVisualKey.removeValue(forKey: id)
                }
                if !removed.isEmpty {
                    map.removeAnnotations(removed)
                }
            }

            var toAdd: [MKAnnotation] = []
            toAdd.reserveCapacity(4)
            let visible = map.visibleMapRect.insetBy(
                dx: -map.visibleMapRect.size.width * 0.2,
                dy: -map.visibleMapRect.size.height * 0.2
            )

            for vehicle in vehicles {
                guard let coordinate = vehicle.coordinate else { continue }
                let vType = VehicleIconType.mapMarkerTypeString(
                    vehicle: vehicle,
                    vehicleTypesMap: types,
                    routeType: routeType
                )
                let bearingBucket = Int(((vehicle.bearing ?? 0) / 8).rounded()) * 8
                let visualKey = "\(vType)|\(bearingBucket)|\(vehicle.id == selectedId ? 1 : 0)"
                if let current = vehicleAnnotations[vehicle.id] {
                    current.vehicle = vehicle
                    current.resolvedBearing = vehicle.bearing
                    current.resolvedVehicleType = vType
                    moveVehicleAnnotation(current, to: coordinate, visibleRect: visible)
                    if lastVehicleVisualKey[vehicle.id] != visualKey {
                        lastVehicleVisualKey[vehicle.id] = visualKey
                        if let view = map.view(for: current) as? VehicleAnnotationView {
                            applyVehicleIconStyle(view, annotation: current, on: map)
                        }
                    }
                } else {
                    lastVehicleVisualKey[vehicle.id] = visualKey
                    let annotation = ActiveVehicleAnnotation(vehicle: vehicle, coordinate: coordinate)
                    annotation.resolvedBearing = vehicle.bearing
                    annotation.resolvedVehicleType = vType
                    annotation.routeColor = Color(uiColor: routeColor)
                    vehicleAnnotations[vehicle.id] = annotation
                    toAdd.append(annotation)
                }
            }
            if !toAdd.isEmpty {
                map.addAnnotations(toAdd)
            }
            if membershipChanged || selectionChanged {
                raiseVehicleViews(on: map)
            }
        }

        func syncVehicleChrome(
            types: [String: String],
            selectedId: String?,
            routeType: Int,
            routeColor: UIColor
        ) {
            guard let map = mapView else { return }
            selectedVehicleId = selectedId
            self.routeColor = routeColor
            let selectionChanged = lastVehicleVisualKey["__sel"] != (selectedId ?? "")
            lastVehicleVisualKey["__sel"] = selectedId ?? ""
            var restyle = selectionChanged
            for (id, annotation) in vehicleAnnotations {
                let vType = VehicleIconType.mapMarkerTypeString(
                    vehicle: annotation.vehicle,
                    vehicleTypesMap: types,
                    routeType: routeType
                )
                let bearingBucket = Int(((annotation.resolvedBearing ?? annotation.vehicle.bearing ?? 0) / 8).rounded()) * 8
                let visualKey = "\(vType)|\(bearingBucket)|\(id == selectedId ? 1 : 0)"
                guard lastVehicleVisualKey[id] != visualKey else { continue }
                lastVehicleVisualKey[id] = visualKey
                annotation.resolvedVehicleType = vType
                restyle = true
                if let view = map.view(for: annotation) as? VehicleAnnotationView {
                    applyVehicleIconStyle(view, annotation: annotation, on: map)
                }
            }
            if restyle {
                raiseVehicleViews(on: map)
            }
        }

        private func refreshTerminusCache() {
            var hasher = Hasher()
            hasher.combine(terminusStopIds)
            hasher.combine(pendingStops.count)
            let signature = hasher.finalize()
            guard signature != lastTerminusSignature else { return }
            lastTerminusSignature = signature
            cachedTerminusCoordinates = pendingStops
                .filter { terminusStopIds.contains($0.id) }
                .map(\.coordinate)
        }

        private func moveVehicleAnnotation(
            _ annotation: ActiveVehicleAnnotation,
            to coordinate: CLLocationCoordinate2D,
            visibleRect: MKMapRect
        ) {
            let from = annotation.coordinate
            guard abs(from.latitude - coordinate.latitude) > 0.000001
                || abs(from.longitude - coordinate.longitude) > 0.000001 else { return }
            let travel = Self.approxMeters(from, coordinate)
            if cachedTerminusCoordinates.count >= 2, travel > 80 {
                let nearFrom = cachedTerminusCoordinates.filter { Self.approxMeters(from, $0) < 90 }
                let nearTo = cachedTerminusCoordinates.filter { Self.approxMeters(coordinate, $0) < 90 }
                if let start = nearFrom.first,
                   nearTo.contains(where: { Self.approxMeters($0, start) > 60 }) {
                    return
                }
            }
            let id = annotation.vehicle.id
            if travel > 1_200
                || !visibleRect.contains(MKMapPoint(from)) && !visibleRect.contains(MKMapPoint(coordinate)) {
                vehicleGlides.removeValue(forKey: id)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                annotation.coordinate = coordinate
                CATransaction.commit()
                return
            }
            let duration = min(2.0, max(0.32, travel / 16.0))
            vehicleGlides[id] = VehicleGlide(
                fromLat: from.latitude,
                fromLon: from.longitude,
                toLat: coordinate.latitude,
                toLon: coordinate.longitude,
                start: CACurrentMediaTime(),
                duration: duration
            )
            startVehicleGlides()
        }

        private static func approxMeters(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> CLLocationDistance {
            let dLat = (a.latitude - b.latitude) * 111_320
            let dLon = (a.longitude - b.longitude) * 111_320 * cos(a.latitude * .pi / 180)
            return hypot(dLat, dLon)
        }

        private func startVehicleGlides() {
            tuneVehicleGlideFrameRate()
            guard vehicleDisplayLink == nil else { return }
            let link = CADisplayLink(target: glideClock, selector: #selector(VehicleGlideClock.tick))
            link.add(to: .main, forMode: .common)
            vehicleDisplayLink = link
            tuneVehicleGlideFrameRate()
        }

        private func tuneVehicleGlideFrameRate() {
            let many = vehicleGlides.count > 8
            vehicleDisplayLink?.preferredFrameRateRange = many
                ? CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
                : CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        }

        private func stopVehicleGlides() {
            vehicleDisplayLink?.invalidate()
            vehicleDisplayLink = nil
        }

        @objc private func tickVehicleGlides(_ link: CADisplayLink) {
            guard !vehicleGlides.isEmpty else {
                stopVehicleGlides()
                return
            }
            let now = link.timestamp
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            var finished: [String] = []
            finished.reserveCapacity(4)
            for (id, glide) in vehicleGlides {
                guard let annotation = vehicleAnnotations[id] else {
                    finished.append(id)
                    continue
                }
                let t = min(1, max(0, (now - glide.start) / max(glide.duration, 0.001)))
                annotation.coordinate = CLLocationCoordinate2D(
                    latitude: glide.fromLat + (glide.toLat - glide.fromLat) * t,
                    longitude: glide.fromLon + (glide.toLon - glide.fromLon) * t
                )
                if t >= 1 { finished.append(id) }
            }
            CATransaction.commit()
            for id in finished { vehicleGlides.removeValue(forKey: id) }
            if vehicleGlides.isEmpty {
                stopVehicleGlides()
            }
        }

        /// Sans sélection : tous les bus restent nets. Avec un bus choisi : les autres sont un peu atténués.
        func applyVehicleIconStyle(
            _ view: VehicleAnnotationView,
            annotation: ActiveVehicleAnnotation,
            on map: MKMapView
        ) {
            let isSelected = annotation.vehicle.id == selectedVehicleId
            view.configure(
                color: routeColor,
                textColor: routeColor.readableIconColor,
                vehicleType: annotation.resolvedVehicleType,
                bearing: annotation.resolvedBearing ?? annotation.vehicle.bearing,
                mapHeading: map.camera.heading,
                prominent: isSelected
            )
            let dimUnselected = selectedVehicleId != nil && !isSelected
            view.alpha = dimUnselected ? 0.46 : 1
            applyVehicleStacking(view, selected: isSelected)
        }

        func rememberFitInputs(
            polylines: [[CLLocationCoordinate2D]],
            stops: [CitywayScheduleStop],
            bottomInset: CGFloat,
            panelHeight: CGFloat
        ) {
            pendingPolylines = polylines
            pendingStops = stops
            pendingBottomInset = bottomInset
            pendingPanelHeight = panelHeight
        }

        func refreshEndpointBadgeLayout(on map: MKMapView) {
            let heading = Int((map.camera.heading / 3).rounded())
            // Palier de zoom logarithmique : un pinch faisait varier le span à
            // chaque frame et relançait donc tout le layout 60 fois/seconde.
            let latitudeDelta = map.region.span.latitudeDelta
            let zoomStep = latitudeDelta > 0 ? Int((log2(latitudeDelta) * 4).rounded()) : 0
            var hasher = Hasher()
            hasher.combine(heading)
            hasher.combine(zoomStep)
            hasher.combine(Int(map.bounds.width))
            hasher.combine(Int(map.bounds.height))
            hasher.combine(lastEndpointSignature)
            let key = hasher.finalize()
            guard key != lastBadgeLayoutKey else { return }

            // `mapViewDidChangeVisibleRegion` est appelé à chaque frame du geste :
            // une passe au plus toutes les 80 ms, avec un rattrapage final pour
            // que les badges finissent toujours bien placés.
            let now = CACurrentMediaTime()
            guard now - lastBadgeLayoutAt >= 0.08 else {
                scheduleBadgeLayoutCatchUp(on: map)
                return
            }
            lastBadgeLayoutAt = now
            lastBadgeLayoutKey = key

            var items: [(stop: CitywayScheduleStop, view: LineScheduleEndpointAnnotationView)] = []
            for stopAnn in endpointAnnotations {
                guard let view = map.view(for: stopAnn) as? LineScheduleEndpointAnnotationView
                else { continue }
                items.append((stopAnn.stop, view))
            }
            if items.isEmpty {
                raiseVehicleViews(on: map)
                return
            }
            // `map.convert` est cher et le tracé est le même pour les 2 badges :
            // une seule projection par passe de layout.
            let routePoints = projectedRouteSamples(on: map)
            var directions = items.map {
                badgeDirection(for: $0.stop, on: map, routePoints: routePoints)
            }
            applyEndpointDirections(items, directions: directions, on: map)
            resolveOverlappingEndpointBadges(items: items, directions: &directions, on: map)
            raiseEndpointBadges(items, on: map)
        }

        /// Un changement de données (terminus, arrêts passés) doit repasser tout
        /// de suite : seul le relayout dû aux gestes est throttlé.
        func markEndpointContentChanged() {
            lastBadgeLayoutKey = 0
            lastBadgeLayoutAt = 0
        }

        private func scheduleBadgeLayoutCatchUp(on map: MKMapView) {
            guard !badgeLayoutCatchUpScheduled else { return }
            badgeLayoutCatchUpScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) { [weak self, weak map] in
                guard let self else { return }
                self.badgeLayoutCatchUpScheduled = false
                guard let map else { return }
                self.refreshEndpointBadgeLayout(on: map)
            }
        }

        private func applyEndpointDirections(
            _ items: [(stop: CitywayScheduleStop, view: LineScheduleEndpointAnnotationView)],
            directions: [CGPoint],
            on map: MKMapView
        ) {
            for (index, item) in items.enumerated() {
                item.view.configure(
                    name: endpointTitles[item.stop.id] ?? item.stop.name,
                    city: endpointCities[item.stop.id],
                    color: routeColor,
                    connections: connectionsByStopId[item.stop.id] ?? [],
                    passed: passedStopIds.contains(item.stop.id),
                    disrupted: disruptedStopIds.contains(item.stop.id),
                    badgeDirection: directions[safe: index] ?? CGPoint(x: 0, y: -1)
                )
                raiseEndpointView(item.view, on: map)
            }
        }

        private func resolveOverlappingEndpointBadges(
            items: [(stop: CitywayScheduleStop, view: LineScheduleEndpointAnnotationView)],
            directions: inout [CGPoint],
            on map: MKMapView
        ) {
            guard items.count >= 2 else { return }
            for i in 0..<items.count {
                for j in (i + 1)..<items.count {
                    let closeStops = screenDistance(items[i].stop.coordinate, items[j].stop.coordinate, on: map) < 72
                    let overlap = items[i].view.cardRect(in: map)
                        .insetBy(dx: -10, dy: -10)
                        .intersects(items[j].view.cardRect(in: map).insetBy(dx: -10, dy: -10))
                    guard closeStops || overlap else { continue }

                    let iIsOrigin = (endpointTitles[items[i].stop.id] ?? "")
                        .localizedCaseInsensitiveContains("De")
                    if iIsOrigin {
                        directions[i] = CGPoint(x: -0.9, y: -1)
                        directions[j] = CGPoint(x: 0.9, y: 1)
                    } else {
                        directions[i] = CGPoint(x: 0.9, y: 1)
                        directions[j] = CGPoint(x: -0.9, y: -1)
                    }
                    applyEndpointDirections(items, directions: directions, on: map)
                    if items[i].view.cardRect(in: map)
                        .insetBy(dx: -8, dy: -8)
                        .intersects(items[j].view.cardRect(in: map).insetBy(dx: -8, dy: -8)) {
                        directions[i] = CGPoint(x: -1, y: -0.35)
                        directions[j] = CGPoint(x: 1, y: 0.35)
                        applyEndpointDirections(items, directions: directions, on: map)
                    }
                }
            }
        }

        private func screenDistance(
            _ a: CLLocationCoordinate2D,
            _ b: CLLocationCoordinate2D,
            on map: MKMapView
        ) -> CGFloat {
            let p = map.convert(a, toPointTo: map)
            let q = map.convert(b, toPointTo: map)
            return hypot(p.x - q.x, p.y - q.y)
        }

        private static let endpointZPriority = MKAnnotationViewZPriority(
            rawValue: (MKAnnotationViewZPriority.min.rawValue + MKAnnotationViewZPriority.max.rawValue) / 2
        )
        /// En dessous du bus choisi, au-dessus des badges terminus (`endpointZPriority` ≈ 625).
        private static let unselectedVehicleZPriority = MKAnnotationViewZPriority(rawValue: 900)

        private func applyVehicleStacking(_ view: VehicleAnnotationView, selected: Bool) {
            view.displayPriority = .required
            view.collisionMode = .none
            view.zPriority = selected ? .max : Self.unselectedVehicleZPriority
            view.layer.zPosition = selected ? 30_000 : 25_000
        }

        private func raiseEndpointView(_ view: LineScheduleEndpointAnnotationView, on map: MKMapView) {
            view.displayPriority = .required
            view.collisionMode = .none
            view.zPriority = Self.endpointZPriority
            view.layer.zPosition = 18_500
            promoteView(view, on: map)
        }

        private func raiseVehicleView(_ view: VehicleAnnotationView, on map: MKMapView, selected: Bool) {
            applyVehicleStacking(view, selected: selected)
            if selected {
                promoteView(view, on: map)
            }
        }

        func raiseVehicleViews(on map: MKMapView) {
            var selectedView: VehicleAnnotationView?
            for annotation in vehicleAnnotations.values {
                guard let view = map.view(for: annotation) as? VehicleAnnotationView else { continue }
                let selected = annotation.vehicle.id == selectedVehicleId
                raiseVehicleView(view, on: map, selected: selected)
                if selected { selectedView = view }
            }
            // Un bus ajouté après, ou un badge terminus `bringSubviewToFront`,
            // peut recouvrir la sélection : on la replace tout à la fin.
            if let selectedView {
                promoteView(selectedView, on: map)
            }
        }

        private func promoteView(_ view: UIView, on map: MKMapView) {
            var current = view
            while let parent = current.superview, parent !== map {
                parent.bringSubviewToFront(current)
                current = parent
            }
            map.bringSubviewToFront(current)
        }

        private func raiseEndpointBadges(
            _ items: [(stop: CitywayScheduleStop, view: LineScheduleEndpointAnnotationView)],
            on map: MKMapView
        ) {
            for item in items {
                raiseEndpointView(item.view, on: map)
            }
            raiseVehicleViews(on: map)
        }

        /// Échantillons du tracé projetés en coordonnées écran (1 arrêt sur ~24
        /// par polyligne, comme le calcul de direction d'origine).
        private func projectedRouteSamples(on map: MKMapView) -> [CGPoint] {
            var points: [CGPoint] = []
            for line in pendingPolylines {
                let step = max(1, line.count / 24)
                var index = 0
                while index < line.count {
                    points.append(map.convert(line[index], toPointTo: map))
                    index += step
                }
            }
            return points
        }

        /// Direction écran : à l’opposé du tracé, pour que le badge reste dehors.
        func badgeDirection(
            for stop: CitywayScheduleStop,
            on map: MKMapView,
            routePoints: [CGPoint]? = nil
        ) -> CGPoint {
            let origin = map.convert(stop.coordinate, toPointTo: map)
            var away = CGPoint.zero
            var samples = 0
            let reach: CGFloat = 280
            for point in routePoints ?? projectedRouteSamples(on: map) {
                let dx = origin.x - point.x
                let dy = origin.y - point.y
                let dist = hypot(dx, dy)
                if dist > 6, dist < reach {
                    away.x += dx
                    away.y += dy
                    samples += 1
                }
            }
            if samples >= 2, hypot(away.x, away.y) > 8 {
                return CGPoint(x: away.x / CGFloat(samples), y: away.y / CGFloat(samples))
            }

            let neighbors = pendingStops.filter { $0.id != stop.id }
            if let neighbor = neighbors.min(by: {
                hypot($0.latitude - stop.latitude, $0.longitude - stop.longitude)
                    < hypot($1.latitude - stop.latitude, $1.longitude - stop.longitude)
            }) {
                let other = map.convert(neighbor.coordinate, toPointTo: map)
                let dx = origin.x - other.x
                let dy = origin.y - other.y
                if hypot(dx, dy) > 4 {
                    return CGPoint(x: dx, y: dy)
                }
            }
            return CGPoint(x: 0, y: -1)
        }

        func refitIfLayoutChanged(on map: MKMapView) {
            let size = map.bounds.size
            guard size.width > 8, size.height > 220 else { return }
            if hasFitted,
               abs(size.width - lastFitSize.width) < 2,
               abs(size.height - lastFitSize.height) < 2 {
                markEndpointContentChanged()
                refreshEndpointBadgeLayout(on: map)
                return
            }
            if let focusedId = lastFocusedStopId,
               let stop = pendingStops.first(where: { $0.id == focusedId }) ?? stops[focusedId] {
                focusStop(on: map, coordinate: stop.coordinate, panelHeight: pendingPanelHeight, animated: false)
                return
            }
            fitRoute(
                on: map,
                polylines: pendingPolylines,
                stops: pendingStops,
                bottomInset: pendingBottomInset,
                animated: hasFitted
            )
        }

        func applyPolylineColorIfNeeded(on map: MKMapView) {
            if lastStrokeColor == routeColor { return }
            lastStrokeColor = routeColor
            applyPolylineColor(on: map)
        }

        func applyPolylineColor(on map: MKMapView) {
            for overlay in map.overlays {
                guard let renderer = map.renderer(for: overlay) as? MKPolylineRenderer else { continue }
                renderer.strokeColor = routeColor
                renderer.setNeedsDisplay()
            }
        }

        func installRoute(
            on map: MKMapView,
            polylines: [[CLLocationCoordinate2D]],
            stops: [CitywayScheduleStop],
            terminusStopIds: Set<Int>,
            bottomInset: CGFloat,
            panelHeight: CGFloat,
            fitToken: Int
        ) {
            lastPolyKey = Self.polylineSignature(polylines)
            lastStopIds = Self.stopSignature(stops: stops, terminusStopIds: terminusStopIds)
            lastFitToken = fitToken
            lastLayoutKey = Int((bottomInset / 10).rounded())
            lastFocusedStopId = nil
            self.terminusStopIds = terminusStopIds
            self.stops = Dictionary(uniqueKeysWithValues: stops.map { ($0.id, $0) })
            rememberFitInputs(polylines: polylines, stops: stops, bottomInset: bottomInset, panelHeight: panelHeight)
            map.removeOverlays(map.overlays)
            for coords in polylines where coords.count >= 2 {
                map.addOverlay(MKPolyline(coordinates: coords, count: coords.count), level: .aboveRoads)
            }
            replaceStopAnnotations(on: map, stops: stops, terminusStopIds: terminusStopIds)
            applyPolylineColor(on: map)
            fitRoute(on: map, polylines: polylines, stops: stops, bottomInset: bottomInset, animated: false)
            map.userTrackingMode = .none
        }

        func replaceStopAnnotations(
            on map: MKMapView,
            stops: [CitywayScheduleStop],
            terminusStopIds: Set<Int>
        ) {
            map.removeAnnotations(map.annotations.filter { $0 is LineScheduleStopAnnotation })
            let annotations = stops.map { stop in
                LineScheduleStopAnnotation(stop: stop, isEndpoint: terminusStopIds.contains(stop.id))
            }
            stopAnnotations = annotations
            endpointAnnotations = annotations.filter(\.isEndpoint)
            map.addAnnotations(annotations)
        }

        func syncLiveReports(_ reports: [MapLiveReport], on map: MKMapView) {
            var hasher = Hasher()
            hasher.combine(reports.count)
            for report in reports {
                hasher.combine(report.id)
                hasher.combine(report.reportType.rawValue)
                hasher.combine(Int((report.latitude * 100_000).rounded()))
                hasher.combine(Int((report.longitude * 100_000).rounded()))
                hasher.combine(report.authorAvatarUrl ?? "")
                hasher.combine(report.detailHeadline)
            }
            let signature = hasher.finalize()
            if signature != lastLiveReportSignature {
                lastLiveReportSignature = signature
                applyLiveReportDiff(reports, on: map)
            }
            playPendingArrivalEffects(on: map)
        }

        private func applyLiveReportDiff(_ reports: [MapLiveReport], on map: MKMapView) {
            let incomingIds = Set(reports.map(\.id))
            let existingIds = Set(liveReportAnnotations.keys)

            let removed = existingIds.subtracting(incomingIds).compactMap { id -> MapLiveReportAnnotation? in
                liveReportAnnotations.removeValue(forKey: id)
            }
            if !removed.isEmpty {
                map.removeAnnotations(removed)
            }

            var added: [MapLiveReportAnnotation] = []
            added.reserveCapacity(reports.count)
            for report in reports {
                if let annotation = liveReportAnnotations[report.id] {
                    let moved = abs(annotation.coordinate.latitude - report.latitude) > 0.00001
                        || abs(annotation.coordinate.longitude - report.longitude) > 0.00001
                    let restyled = annotation.report.reportType != report.reportType
                        || annotation.report.authorAvatarUrl != report.authorAvatarUrl
                        || annotation.report.detailHeadline != report.detailHeadline
                        || annotation.report.authorFirstName != report.authorFirstName
                    if moved || restyled {
                        annotation.report = report
                        annotation.coordinate = report.coordinate
                        if let view = map.view(for: annotation) as? MapLiveReportAnnotationView {
                            view.configure(with: report)
                        }
                    }
                    continue
                }
                let annotation = MapLiveReportAnnotation(report: report)
                liveReportAnnotations[report.id] = annotation
                added.append(annotation)
            }
            if !added.isEmpty {
                map.addAnnotations(added)
            }
        }

        private func playPendingArrivalEffects(on map: MKMapView) {
            let pendingOnMap = arrivalEffectIds.filter { liveReportAnnotations[$0] != nil }
            guard !pendingOnMap.isEmpty else { return }
            if defersArrivalEffect {
                scheduleArrivalRetry()
                return
            }
            var played: [String] = []
            for id in pendingOnMap {
                guard let annotation = liveReportAnnotations[id],
                      let view = map.view(for: annotation) as? MapLiveReportAnnotationView
                else { continue }
                view.playArrivalEffect()
                played.append(id)
            }
            if played.isEmpty {
                scheduleArrivalRetry()
                return
            }
            arrivalRetryWork?.cancel()
            DispatchQueue.main.async { [weak self] in
                played.forEach { self?.onConsumeArrival?($0) }
            }
        }

        private func scheduleArrivalRetry() {
            arrivalRetryWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, let map = self.mapView else { return }
                self.playPendingArrivalEffects(on: map)
            }
            arrivalRetryWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
        }

        func syncSelection(on map: MKMapView, selectedStopId: Int?) {
            // On garde la liste des annotations d'arrêt : balayer `map.annotations`
            // à chaque passe traversait aussi bus et badges terminus.
            for stopAnn in stopAnnotations {
                guard let dot = map.view(for: stopAnn) as? LineScheduleStopDotView else { continue }
                dot.configure(
                    color: routeColor,
                    selected: stopAnn.stop.id == selectedStopId,
                    passed: passedStopIds.contains(stopAnn.stop.id),
                    disrupted: disruptedStopIds.contains(stopAnn.stop.id)
                )
            }
        }

        func showStopCallout(on map: MKMapView, selectedStopId: Int?) {
            isSyncingSelection = true
            defer { isSyncingSelection = false }
            let selected = map.selectedAnnotations.compactMap { $0 as? LineScheduleStopAnnotation }
            guard let selectedStopId else {
                selected.forEach { map.deselectAnnotation($0, animated: true) }
                return
            }
            guard let target = stopAnnotations.first(where: { $0.stop.id == selectedStopId }),
                  !target.isEndpoint else {
                selected.forEach { map.deselectAnnotation($0, animated: false) }
                return
            }
            if selected.contains(where: { $0.stop.id == target.stop.id }) { return }
            selected.forEach { map.deselectAnnotation($0, animated: false) }
            map.selectAnnotation(target, animated: true)
        }

        func focusStop(
            on map: MKMapView,
            coordinate: CLLocationCoordinate2D,
            panelHeight: CGFloat,
            animated: Bool
        ) {
            guard map.bounds.width > 8, map.bounds.height > 160 else { return }
            let span: CLLocationDistance = 420
            map.setRegion(
                MKCoordinateRegion(center: coordinate, latitudinalMeters: span, longitudinalMeters: span),
                animated: false
            )
            let topPad: CGFloat = 84
            let bottomPad = min(max(panelHeight, 24), map.bounds.height - 108)
            let visibleTop = topPad
            let visibleBottom = map.bounds.height - bottomPad
            let targetY: CGFloat
            if visibleBottom - visibleTop < 48 {
                targetY = visibleTop + 28
            } else {
                targetY = visibleTop + (visibleBottom - visibleTop) * 0.5
            }
            let targetPoint = CGPoint(x: map.bounds.midX, y: targetY)
            let coordinatePoint = map.convert(coordinate, toPointTo: map)
            let currentCenterPoint = map.convert(map.centerCoordinate, toPointTo: map)
            let adjustedCenterPoint = CGPoint(
                x: currentCenterPoint.x + (coordinatePoint.x - targetPoint.x),
                y: currentCenterPoint.y + (coordinatePoint.y - targetPoint.y)
            )
            let adjusted = map.convert(adjustedCenterPoint, toCoordinateFrom: map)
            map.setCenter(adjusted, animated: animated)
            lastFitSize = map.bounds.size
        }

        func fitRoute(
            on map: MKMapView,
            polylines: [[CLLocationCoordinate2D]],
            stops: [CitywayScheduleStop],
            bottomInset: CGFloat,
            animated: Bool
        ) {
            rememberFitInputs(polylines: polylines, stops: stops, bottomInset: bottomInset, panelHeight: pendingPanelHeight)
            let coords = polylines.flatMap { $0 } + stops.map(\.coordinate)
                + (depotAnnotation.map { [$0.coordinate] } ?? [])
            guard !coords.isEmpty else { return }
            guard map.bounds.width > 8, map.bounds.height > 220 else { return }
            var rect = MKPolyline(coordinates: coords, count: coords.count).boundingMapRect
            rect = rect.insetBy(dx: -max(500, rect.size.width * 0.10), dy: -max(500, rect.size.height * 0.10))
            let bottomPad = min(max(24, bottomInset + 12), map.bounds.height - 148)
            map.setVisibleMapRect(
                rect,
                edgePadding: UIEdgeInsets(top: 88, left: 24, bottom: bottomPad, right: 24),
                animated: animated
            )
            lastFitSize = map.bounds.size
            hasFitted = true
            if !map.showsUserLocation {
                map.showsUserLocation = true
            }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let line = overlay as? MKPolyline else {
                return MKOverlayRenderer(overlay: overlay)
            }
            let renderer = MKPolylineRenderer(polyline: line)
            renderer.strokeColor = routeColor
            renderer.lineWidth = 4
            renderer.lineJoin = .round
            renderer.lineCap = .round
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if annotation is MKUserLocation { return nil }
            if let estimated = annotation as? LineScheduleEstimatedVehicleAnnotation {
                let id = LineScheduleEstimatedVehicleView.reuseId
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? LineScheduleEstimatedVehicleView)
                    ?? LineScheduleEstimatedVehicleView(annotation: annotation, reuseIdentifier: id)
                view.annotation = annotation
                view.configure(annotation: estimated, routeType: estimatedRouteType,
                               routeColor: routeColor, mapHeading: mapView.camera.heading)
                return view
            }
            if let vehicleAnn = annotation as? ActiveVehicleAnnotation {
                let id = "line-schedule-vehicle"
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? VehicleAnnotationView)
                    ?? VehicleAnnotationView(annotation: annotation, reuseIdentifier: id)
                view.annotation = annotation
                applyVehicleIconStyle(view, annotation: vehicleAnn, on: mapView)
                view.canShowCallout = false
                return view
            }
            if let reportAnn = annotation as? MapLiveReportAnnotation {
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: MapLiveReportAnnotationView.reuseId) as? MapLiveReportAnnotationView)
                    ?? MapLiveReportAnnotationView(annotation: reportAnn, reuseIdentifier: MapLiveReportAnnotationView.reuseId)
                view.annotation = reportAnn
                view.configure(with: reportAnn.report)
                view.updateMarkerSize(latitudeDelta: mapView.region.span.latitudeDelta)
                return view
            }
            if let depot = annotation as? LineScheduleDepotAnnotation {
                let id = "line-schedule-depot"
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? LineScheduleEndpointAnnotationView)
                    ?? LineScheduleEndpointAnnotationView(annotation: depot, reuseIdentifier: id)
                view.annotation = depot
                view.configure(name: depot.destination.name, city: depot.destination.city, color: routeColor)
                view.canShowCallout = false
                view.isEnabled = false
                view.isUserInteractionEnabled = false
                view.accessibilityLabel = "\(depot.destination.name), \(depot.destination.city)"
                view.accessibilityTraits = .staticText
                view.zPriority = Self.endpointZPriority
                return view
            }
            guard let stopAnn = annotation as? LineScheduleStopAnnotation else { return nil }
            if stopAnn.isEndpoint {
                let id = LineScheduleEndpointAnnotationView.reuseId
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? LineScheduleEndpointAnnotationView)
                    ?? LineScheduleEndpointAnnotationView(annotation: stopAnn, reuseIdentifier: id)
                view.annotation = stopAnn
                view.configure(
                    name: endpointTitles[stopAnn.stop.id] ?? stopAnn.stop.name,
                    city: endpointCities[stopAnn.stop.id],
                    color: routeColor,
                    connections: connectionsByStopId[stopAnn.stop.id] ?? [],
                    passed: passedStopIds.contains(stopAnn.stop.id),
                    disrupted: disruptedStopIds.contains(stopAnn.stop.id),
                    badgeDirection: badgeDirection(for: stopAnn.stop, on: mapView)
                )
                view.canShowCallout = false
                view.displayPriority = .required
                view.collisionMode = .none
                view.zPriority = Self.endpointZPriority
                view.layer.zPosition = 18_500
                return view
            }
            let id = LineScheduleStopDotView.reuseId
            let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? LineScheduleStopDotView)
                ?? LineScheduleStopDotView(annotation: stopAnn, reuseIdentifier: id)
            view.annotation = stopAnn
            view.canShowCallout = true
            view.configure(
                color: routeColor,
                selected: stopAnn.stop.id == (mapView.selectedAnnotations.first as? LineScheduleStopAnnotation)?.stop.id,
                passed: passedStopIds.contains(stopAnn.stop.id),
                disrupted: disruptedStopIds.contains(stopAnn.stop.id)
            )
            view.zPriority = .min
            view.layer.zPosition = 8_000
            return view
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            if view.annotation is LineScheduleEstimatedVehicleAnnotation {
                mapView.deselectAnnotation(view.annotation, animated: false)
                return
            }
            if view.annotation is LineScheduleDepotAnnotation {
                mapView.deselectAnnotation(view.annotation, animated: false)
                return
            }
            if let reportAnn = view.annotation as? MapLiveReportAnnotation {
                mapView.deselectAnnotation(reportAnn, animated: false)
                onSelectReport(reportAnn.report)
                return
            }
            if let vehicleAnn = view.annotation as? ActiveVehicleAnnotation {
                mapView.deselectAnnotation(view.annotation, animated: false)
                mapView.selectedAnnotations
                    .compactMap { $0 as? LineScheduleStopAnnotation }
                    .forEach { mapView.deselectAnnotation($0, animated: false) }
                onSelectVehicle(vehicleAnn.vehicle)
                return
            }
            guard let stopAnn = view.annotation as? LineScheduleStopAnnotation else { return }
            if let nearby = vehicleNear(stopAnn.stop.coordinate, on: mapView) {
                mapView.deselectAnnotation(stopAnn, animated: false)
                onSelectVehicle(nearby)
                return
            }
            if stopAnn.isEndpoint {
                mapView.deselectAnnotation(stopAnn, animated: false)
            }
            if !isSyncingSelection {
                onSelectStop(stopAnn.stop)
            }
        }

        private func vehicleNear(_ coordinate: CLLocationCoordinate2D, on map: MKMapView) -> ActiveVehiclePosition? {
            let stop = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            var best: (ActiveVehiclePosition, CLLocationDistance)?
            for annotation in map.annotations {
                guard let vehicleAnn = annotation as? ActiveVehicleAnnotation,
                      let coord = vehicleAnn.vehicle.coordinate
                else { continue }
                let d = stop.distance(from: CLLocation(latitude: coord.latitude, longitude: coord.longitude))
                if best == nil || d < best!.1 { best = (vehicleAnn.vehicle, d) }
            }
            guard let best, best.1 < 45 else { return nil }
            return best.0
        }

        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
            refreshEndpointBadgeLayout(on: mapView)
            refreshLiveReportMarkerSizes(on: mapView)
            refreshEstimatedVehicleStyle(on: mapView)
        }

        /// Les points de signalement restent légers au dézoom, puis grossissent
        /// au zoom pour rester lisibles et facilement sélectionnables.
        func refreshLiveReportMarkerSizes(on map: MKMapView) {
            let latitudeDelta = map.region.span.latitudeDelta
            guard latitudeDelta.isFinite, latitudeDelta > 0 else { return }
            for annotation in liveReportAnnotations.values {
                (map.view(for: annotation) as? MapLiveReportAnnotationView)?
                    .updateMarkerSize(latitudeDelta: latitudeDelta)
            }
        }

        func mapView(_ mapView: MKMapView, didAdd views: [MKAnnotationView]) {
            var addedVehicle = false
            for view in views {
                if view is LineScheduleEstimatedVehicleView {
                    view.zPriority = .max
                    view.layer.zPosition = 20_500
                    continue
                }
                if view is VehicleAnnotationView {
                    addedVehicle = true
                    continue
                }
                if let endpoint = view as? LineScheduleEndpointAnnotationView {
                    raiseEndpointView(endpoint, on: mapView)
                    continue
                }
                if view is LineScheduleStopDotView {
                    view.zPriority = .min
                    view.layer.zPosition = 8_000
                    continue
                }
                if let pin = view as? MapLiveReportAnnotationView {
                    view.layer.zPosition = 16_000
                    pin.updateMarkerSize(latitudeDelta: mapView.region.span.latitudeDelta)
                    if let reportAnn = pin.annotation as? MapLiveReportAnnotation,
                       arrivalEffectIds.contains(reportAnn.report.id),
                       !defersArrivalEffect {
                        pin.playArrivalEffect()
                        let reportId = reportAnn.report.id
                        DispatchQueue.main.async { [weak self] in
                            self?.onConsumeArrival?(reportId)
                        }
                    }
                }
            }
            if addedVehicle {
                raiseVehicleViews(on: mapView)
            }
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

private final class LineScheduleStopAnnotation: NSObject, MKAnnotation {
    let stop: CitywayScheduleStop
    let isEndpoint: Bool
    var coordinate: CLLocationCoordinate2D { stop.coordinate }
    var title: String? { isEndpoint ? nil : stop.name }
    var subtitle: String? { isEndpoint ? nil : stop.displaySubtitle }

    init(stop: CitywayScheduleStop, isEndpoint: Bool) {
        self.stop = stop
        self.isEndpoint = isEndpoint
    }
}

private final class LineScheduleStopDotView: MKAnnotationView {
    static let reuseId = "line-schedule-stop-dot"
    private static let disruptionRed = UIColor(red: 1, green: 0.18, blue: 0.18, alpha: 1)
    private let circle = UIView()
    private let alertIcon = UIImageView()
    private var routeColor: UIColor = .systemBlue

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = true
        collisionMode = .none
        displayPriority = .defaultHigh
        centerOffset = .zero
        layer.zPosition = 8_000
        circle.isOpaque = true
        circle.backgroundColor = .white
        circle.layer.masksToBounds = true
        addSubview(circle)
        alertIcon.contentMode = .scaleAspectFit
        alertIcon.tintColor = .white
        alertIcon.isHidden = true
        addSubview(alertIcon)
    }

    required init?(coder: NSCoder) { nil }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -14, dy: -14).contains(point)
    }

    private var isPassed = false
    private var isDisrupted = false
    /// `syncSelection` repasse sur tous les points à chaque `updateUIView` :
    /// sans cette empreinte on refaisait frames, bordures et symbole SF alors
    /// que rien n'avait changé.
    private var appliedStateKey: Int?

    override func prepareForReuse() {
        super.prepareForReuse()
        appliedStateKey = nil
    }

    func configure(color: UIColor, selected: Bool, passed: Bool = false, disrupted: Bool = false) {
        routeColor = color
        isPassed = passed
        isDisrupted = disrupted
        apply(selected: selected)
    }

    override func setSelected(_ selected: Bool, animated: Bool) {
        super.setSelected(selected, animated: animated)
        apply(selected: selected)
    }

    private func apply(selected: Bool) {
        var hasher = Hasher()
        hasher.combine(selected)
        hasher.combine(isPassed)
        hasher.combine(isDisrupted)
        hasher.combine(routeColor)
        let stateKey = hasher.finalize()
        guard stateKey != appliedStateKey else { return }
        appliedStateKey = stateKey

        let size: CGFloat = selected || isDisrupted ? 16 : 11
        circle.frame = CGRect(x: 0, y: 0, width: size, height: size)
        circle.layer.cornerRadius = size / 2
        if isDisrupted {
            circle.backgroundColor = Self.disruptionRed
            circle.layer.borderColor = Self.disruptionRed.cgColor
            circle.layer.borderWidth = 0
            let iconSize = max(8, size - 5)
            alertIcon.image = UIImage(
                systemName: "exclamationmark",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: iconSize - 1, weight: .heavy)
            )
            alertIcon.frame = circle.frame.insetBy(dx: 2.5, dy: 2.5)
            alertIcon.isHidden = false
        } else {
            alertIcon.isHidden = true
            if isPassed {
                circle.backgroundColor = .black
                circle.layer.borderColor = (selected ? UIColor.white : routeColor).cgColor
            } else {
                circle.backgroundColor = selected ? routeColor : .white
                circle.layer.borderColor = (selected ? UIColor.white : routeColor).cgColor
            }
            circle.layer.borderWidth = selected ? 2.4 : 2
        }
        bounds = CGRect(x: 0, y: 0, width: size, height: size)
    }
}

/// Point départ / terminus + mini-badge nom, relié par un trait.
private final class LineScheduleEndpointAnnotationView: MKAnnotationView {
    static let reuseId = "line-schedule-endpoint"

    private static let disruptionRed = UIColor(red: 1, green: 0.18, blue: 0.18, alpha: 1)
    private let leaderLine = CAShapeLayer()
    private let circle = UIView()
    private let alertIcon = UIImageView()
    private let card = UIView()
    private let nameLabel = UILabel()
    private let cityLabel = UILabel()
    private let connectionsContainer = UIView()

    /// `configure` mesure du texte et reconstruit les badges de correspondance.
    /// Le relayout des badges terminus le rappelle à chaque frame de zoom : on
    /// ne refait ce travail que si le contenu a réellement changé.
    private var contentKey: String?
    private var badgesSize: CGSize = .zero
    private var nameSize: CGSize = .zero
    private var citySize: CGSize = .zero
    private var lastGeometryKey: String?

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = false
        clipsToBounds = false
        collisionMode = .none
        displayPriority = .required
        layer.zPosition = 18_500

        leaderLine.fillColor = nil
        leaderLine.lineCap = .round
        leaderLine.lineWidth = 1.5
        layer.addSublayer(leaderLine)

        circle.isOpaque = true
        circle.backgroundColor = .white
        circle.layer.shadowColor = UIColor.black.cgColor
        circle.layer.shadowRadius = 1.5
        circle.layer.shadowOpacity = 0.18
        circle.layer.shadowOffset = CGSize(width: 0, height: 1)
        addSubview(circle)
        alertIcon.contentMode = .scaleAspectFit
        alertIcon.tintColor = .white
        alertIcon.isHidden = true
        addSubview(alertIcon)

        card.isOpaque = true
        card.backgroundColor = .systemBackground
        card.layer.cornerRadius = 6
        card.layer.shadowColor = UIColor.black.cgColor
        card.layer.shadowRadius = 3
        card.layer.shadowOpacity = 0.14
        card.layer.shadowOffset = CGSize(width: 0, height: 1)
        addSubview(card)

        nameLabel.font = .systemFont(ofSize: 9, weight: .bold)
        nameLabel.textColor = .label
        nameLabel.numberOfLines = 2
        nameLabel.textAlignment = .left
        card.addSubview(nameLabel)
        cityLabel.font = .systemFont(ofSize: 7.5, weight: .medium)
        cityLabel.textColor = .secondaryLabel
        cityLabel.numberOfLines = 1
        cityLabel.textAlignment = .left
        card.addSubview(cityLabel)
        card.addSubview(connectionsContainer)
    }

    required init?(coder: NSCoder) { nil }

    override func prepareForReuse() {
        super.prepareForReuse()
        contentKey = nil
        lastGeometryKey = nil
    }

    func configure(
        name: String,
        city: String? = nil,
        color: UIColor,
        connections: [StopConnectionLine] = [],
        passed: Bool = false,
        disrupted: Bool = false,
        badgeDirection: CGPoint = CGPoint(x: 0, y: -1)
    ) {
        let circleSize: CGFloat = 16
        let hPad: CGFloat = 6
        let vPad: CGFloat = 4
        let maxNameW: CGFloat = 128
        let badgeGap: CGFloat = 2
        let maxBadges = 5

        let cityText = city?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let key = "\(name)|\(cityText)|\(connections.map(\.displayName).joined(separator: ","))"
        if key != contentKey {
            contentKey = key
            lastGeometryKey = nil

            nameLabel.text = name
            nameSize = nameLabel.sizeThatFits(CGSize(width: maxNameW, height: 48))
            cityLabel.text = cityText
            cityLabel.isHidden = cityText.isEmpty
            citySize = cityText.isEmpty
                ? .zero
                : cityLabel.sizeThatFits(CGSize(width: maxNameW, height: 16))

            connectionsContainer.subviews.forEach { $0.removeFromSuperview() }
            let shown = Array(connections.prefix(maxBadges))
            let extra = max(0, connections.count - shown.count)
            var badgeItems: [(String, UIColor, UIColor)] = shown.map {
                ($0.displayName, UIColor($0.badgeColor), UIColor($0.badgeTextColor))
            }
            if extra > 0 {
                badgeItems.append(("+\(extra)", .tertiarySystemFill, .secondaryLabel))
            }

            var bx: CGFloat = 0
            var by: CGFloat = 0
            var rowH: CGFloat = 0
            var badgesW: CGFloat = 0
            for item in badgeItems {
                let badge = Self.makeBadge(text: item.0, background: item.1, foreground: item.2)
                let size = badge.bounds.size
                if bx > 0, bx + size.width > maxNameW {
                    bx = 0
                    by += rowH + badgeGap
                    rowH = 0
                }
                badge.frame.origin = CGPoint(x: bx, y: by)
                connectionsContainer.addSubview(badge)
                bx += size.width + badgeGap
                rowH = max(rowH, size.height)
                badgesW = max(badgesW, bx - badgeGap)
            }
            badgesSize = CGSize(
                width: badgesW,
                height: badgeItems.isEmpty ? 0 : by + rowH
            )
            connectionsContainer.isHidden = badgeItems.isEmpty
        }

        let geometryKey = "\(Int(badgeDirection.x * 100))|\(Int(badgeDirection.y * 100))"
            + "|\(passed ? 1 : 0)|\(disrupted ? 1 : 0)|\(color.hashValue)"
        if geometryKey == lastGeometryKey { return }
        lastGeometryKey = geometryKey

        let badgesW = badgesSize.width
        let badgesH = badgesSize.height
        let hasBadges = badgesH > 0
        let cityGap: CGFloat = cityText.isEmpty ? 0 : 1
        let contentW = max(nameSize.width, citySize.width, badgesW, 40)
        let innerGap: CGFloat = hasBadges ? 3 : 0
        let cardW = min(maxNameW + hPad * 2, ceil(contentW) + hPad * 2)
        let cardH = ceil(nameSize.height) + cityGap + ceil(citySize.height) + innerGap + badgesH + vPad * 2

        let dirLen = hypot(badgeDirection.x, badgeDirection.y)
        let ndx = dirLen > 0.001 ? badgeDirection.x / dirLen : 0
        let ndy = dirLen > 0.001 ? badgeDirection.y / dirLen : -1
        let radius = circleSize / 2
        let gap: CGFloat = 18
        let clearance: CGFloat = 16
        let halfAlong = (abs(ndx) * cardW + abs(ndy) * cardH) / 2
        let dist = radius + gap + clearance + halfAlong

        let circleRect = CGRect(x: -radius, y: -radius, width: circleSize, height: circleSize)
        let cardRect = CGRect(
            x: ndx * dist - cardW / 2,
            y: ndy * dist - cardH / 2,
            width: cardW,
            height: cardH
        )
        let union = circleRect.union(cardRect).insetBy(dx: -4, dy: -4)
        let ox = -union.minX
        let oy = -union.minY
        bounds = CGRect(origin: .zero, size: union.size)

        circle.frame = circleRect.offsetBy(dx: ox, dy: oy)
        circle.layer.cornerRadius = radius
        if disrupted {
            circle.backgroundColor = Self.disruptionRed
            circle.layer.borderColor = Self.disruptionRed.cgColor
            circle.layer.borderWidth = 0
            alertIcon.image = UIImage(
                systemName: "exclamationmark",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 8, weight: .heavy)
            )
            alertIcon.frame = circle.frame.insetBy(dx: 3, dy: 3)
            alertIcon.isHidden = false
            alertIcon.layer.zPosition = 4
        } else {
            alertIcon.isHidden = true
            if passed {
                circle.backgroundColor = .black
                circle.layer.borderColor = color.cgColor
            } else {
                circle.backgroundColor = .white
                circle.layer.borderColor = color.cgColor
            }
            circle.layer.borderWidth = 2.5
        }
        circle.layer.zPosition = 2

        card.frame = cardRect.offsetBy(dx: ox, dy: oy)
        card.layer.zPosition = 3
        nameLabel.frame = CGRect(
            x: hPad,
            y: vPad,
            width: cardW - hPad * 2,
            height: ceil(nameSize.height)
        )
        cityLabel.frame = CGRect(
            x: hPad,
            y: nameLabel.frame.maxY + cityGap,
            width: cardW - hPad * 2,
            height: ceil(citySize.height)
        )
        connectionsContainer.frame = CGRect(
            x: hPad,
            y: (cityText.isEmpty ? nameLabel.frame.maxY : cityLabel.frame.maxY) + innerGap,
            width: max(badgesW, cardW - hPad * 2),
            height: badgesH
        )

        let cx = circle.frame.midX
        let cy = circle.frame.midY
        let nearX = max(card.frame.minX, min(cx, card.frame.maxX))
        let nearY = max(card.frame.minY, min(cy, card.frame.maxY))
        let path = UIBezierPath()
        path.move(to: CGPoint(x: cx, y: cy))
        path.addLine(to: CGPoint(x: nearX, y: nearY))
        leaderLine.path = path.cgPath
        leaderLine.strokeColor = color.withAlphaComponent(0.55).cgColor
        leaderLine.zPosition = 0

        centerOffset = CGPoint(
            x: bounds.midX - circle.frame.midX,
            y: bounds.midY - circle.frame.midY
        )
    }

    func cardRect(in map: UIView) -> CGRect {
        convert(card.frame, to: map)
    }

    private static func makeBadge(text: String, background: UIColor, foreground: UIColor) -> FillingRouteBadgeLabel {
        let height: CGFloat = 9
        let inset: CGFloat = 0.5
        let probe = UIFont.systemFont(ofSize: 7, weight: .bold)
        let textW = ceil((text as NSString).size(withAttributes: [.font: probe]).width)
        let label = FillingRouteBadgeLabel()
        label.inset = inset
        label.text = text
        label.textColor = foreground
        label.textAlignment = .center
        label.backgroundColor = background
        label.clipsToBounds = true
        label.numberOfLines = 1
        label.lineBreakMode = .byClipping
        label.baselineAdjustment = .alignCenters
        label.bounds = CGRect(x: 0, y: 0, width: max(12, textW + inset * 2 + 2), height: height)
        label.fitFontToBounds()
        return label
    }
}

/// Barre de navigation iOS transparente au-dessus de la carte (chevron système).
private struct TransparentMapNavigationBar: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ uiViewController: Controller, context: Context) {}

    final class Controller: UIViewController {
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            apply()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            apply()
        }

        private func apply() {
            guard let nav = navigationController else { return }
            nav.setNavigationBarHidden(false, animated: false)
            let appearance = UINavigationBarAppearance()
            appearance.configureWithTransparentBackground()
            appearance.shadowColor = .clear
            appearance.backgroundColor = .clear
            nav.navigationBar.standardAppearance = appearance
            nav.navigationBar.scrollEdgeAppearance = appearance
            nav.navigationBar.compactAppearance = appearance
            nav.navigationBar.isTranslucent = true
            nav.navigationBar.tintColor = .systemBlue
            if let previous = nav.viewControllers.dropLast().last {
                previous.navigationItem.backButtonDisplayMode = .minimal
            }
        }
    }
}

private extension BusRoute {
    /// Couleur carte depuis le hex GTFS — `UIColor(Color)` redevient bleu après un pop/push.
    var lineMapUIColor: UIColor {
        guard let hex = routeColor, let color = UIColor.lineScheduleHex(hex) else {
            return .systemBlue
        }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return color }
        let k = 1 - 0.16
        return UIColor(red: r * k, green: g * k, blue: b * k, alpha: a)
    }
}

private extension UIColor {
    static func lineScheduleHex(_ hex: String) -> UIColor? {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else { return nil }
        let r = CGFloat((value >> 16) & 0xFF) / 255
        let g = CGFloat((value >> 8) & 0xFF) / 255
        let b = CGFloat(value & 0xFF) / 255
        return UIColor(red: r, green: g, blue: b, alpha: 1)
    }

    var readableIconColor: UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard getRed(&r, green: &g, blue: &b, alpha: &a) else { return .white }
        let luminance = 0.299 * r + 0.587 * g + 0.114 * b
        return luminance < 0.53 ? .white : .black
    }
}
