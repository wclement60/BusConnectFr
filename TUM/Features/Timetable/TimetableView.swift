import SwiftUI
import CoreLocation
#if canImport(UIKit)
import UIKit
#endif

extension Notification.Name {
    /// Une course a été enregistrée avec succès dans Mes trajets.
    static let favoriteTripDidSave = Notification.Name("com.tum.favoriteTripDidSave")
}

// MARK: - Preference keys

/// Remontée des positions Y (centre du dot) de chaque arrêt depuis chaque
/// `TimetableStopRow` vers le parent. Le parent les utilise pour dessiner un
/// trait continu unique derrière toutes les rangées, et pour positionner
/// l'icône bus exactement à la bonne hauteur. Indexé par index d'arrêt
/// (`stopIndex` = position dans `vm.stopTimes`).
private struct StopDotYKey: PreferenceKey {
    static var defaultValue: [Int: CGFloat] = [:]
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

/// Mesure le centre Y d'un dot et ne pousse la preference qu'une fois le layout stabilisé
/// (évite « Bound preference StopDotYKey tried to update multiple times per frame »).
private struct StopDotYMeasurement: View {
    let stopIndex: Int

    @State private var reportedY: CGFloat?

    var body: some View {
        GeometryReader { geo in
            Color.clear
                .onAppear { publishY(from: geo) }
                .onChange(of: geo.size) { _ in publishY(from: geo) }
                .onChange(of: geo.frame(in: .global).minY) { _ in publishY(from: geo) }
        }
        .background {
            if let reportedY {
                Color.clear.preference(key: StopDotYKey.self, value: [stopIndex: reportedY])
            }
        }
    }

    private func publishY(from geo: GeometryProxy) {
        let y = geo.frame(in: .named("timeline")).midY
        // Le scroll fait relire `minY` à chaque frame alors que `y` (espace
        // contenu) ne bouge pas : comparer AVANT de poster, sinon c’est un
        // dispatch + une passe de preferences par rangée et par frame.
        if let reportedY, abs(reportedY - y) < 0.5 { return }
        DispatchQueue.main.async {
            if let reportedY, abs(reportedY - y) < 0.5 { return }
            reportedY = y
        }
    }
}

private func stopDotYsEqual(_ lhs: [Int: CGFloat], _ rhs: [Int: CGFloat]) -> Bool {
    guard lhs.count == rhs.count else { return false }
    for (key, left) in lhs {
        guard let right = rhs[key], abs(left - right) < 0.25 else { return false }
    }
    return true
}

/// Marges communes pour la timeline (scroll + squelette).
private enum TimetableTimelineLayout {
    static let scrollContentTopInset: CGFloat = 4
    static let scrollContentLeadingInset: CGFloat = 0
    static let scrollContentTrailingInset: CGFloat = 10
    static let dotColumnWidth: CGFloat = 32
    static let timelineStrokeWidth: CGFloat = 7
}

// MARK: - Skeleton timeline (chargement)

/// Barre placeholder avec shimmer `withAnimation` (fiable dans un ScrollView).
private struct SkeletonBar: View {
    var width: CGFloat? = nil
    var height: CGFloat = 14
    var cornerRadius: CGFloat = 4
    var fill: Color = Color(.tertiarySystemFill)
    var expandHorizontally = false

    @State private var shimmerOffset: CGFloat = -120
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(fill)
            .frame(width: width, height: height)
            .frame(maxWidth: expandHorizontally ? .infinity : nil, alignment: .leading)
            .overlay { shimmerOverlay.clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)) }
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var shimmerOverlay: some View {
        if !accessibilityReduceMotion {
            let highlight = colorScheme == .dark ? Color.white.opacity(0.22) : Color.white.opacity(0.92)
            LinearGradient(
                colors: [.clear, highlight, .clear],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: 56, height: height * 1.8)
            .rotationEffect(.degrees(14))
            .offset(x: shimmerOffset)
            .blendMode(colorScheme == .dark ? .plusLighter : .softLight)
            .onAppear {
                shimmerOffset = -80
                withAnimation(.linear(duration: 1.25).repeatForever(autoreverses: false)) {
                    shimmerOffset = 280
                }
            }
        }
    }
}

/// Point d’arrêt skeleton — même rendu que `TimetableStopRow.dot` (non passé).
private struct SkeletonStopDot: View {
    let size: CGFloat
    let strokeWidth: CGFloat

    var body: some View {
        Circle()
            .fill(Color(.systemBackground))
            .frame(width: size, height: size)
            .overlay(
                Circle().stroke(Color(.label).opacity(0.75), lineWidth: strokeWidth)
            )
            .accessibilityHidden(true)
    }
}

/// Pendant le fetch : même HStack que `TimetableStopRow` (heure / dot / carte).
private struct TimelineSkeletonLoader: View {
    let lineColor: Color
    let timeColumnWidth: CGFloat

    private let rowCount = 11
    /// Hauteur d’une rangée : min carte 56 + padding VStack (4+4).
    private let rowStride: CGFloat = 64

    private var timelineLeftReservedWidth: CGFloat { timeColumnWidth + 6 }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<rowCount, id: \.self) { idx in
                skeletonRow(index: idx)
            }
        }
        .overlay { skeletonSpineOverlay }
        .padding(.leading, TimetableTimelineLayout.scrollContentLeadingInset)
        .padding(.trailing, TimetableTimelineLayout.scrollContentTrailingInset)
        .padding(.top, TimetableTimelineLayout.scrollContentTopInset)
        .padding(.bottom, 100)
    }

    private func dotCenterY(row index: Int) -> CGFloat {
        let dotSize = (index == 0 || index == rowCount - 1) ? CGFloat(16) : 12
        return CGFloat(index) * rowStride + 20 + dotSize * 0.5
    }

    /// Trait entre le 1er et le dernier point (comme `timelineLineBackground`).
    private var skeletonSpineOverlay: some View {
        GeometryReader { geo in
            let spineX = timelineLeftReservedWidth + 2 + TimetableTimelineLayout.dotColumnWidth * 0.5
            let firstY = dotCenterY(row: 0)
            let lastY = dotCenterY(row: rowCount - 1)
            let spineH = max(lastY - firstY, 8)

            Capsule(style: .continuous)
                .fill(lineColor.opacity(0.22))
                .frame(width: TimetableTimelineLayout.timelineStrokeWidth, height: spineH)
                .position(x: spineX, y: firstY + spineH * 0.5)
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func skeletonRow(index idx: Int) -> some View {
        let isTerminal = idx == 0 || idx == rowCount - 1
        let dotSize: CGFloat = isTerminal ? 16 : 12
        let strokeWidth: CGFloat = isTerminal ? 4 : 3
        let timeTopPadding: CGFloat = isTerminal ? 21 : 16

        HStack(alignment: .top, spacing: 2) {
            SkeletonBar(width: 52, height: 14)
                .frame(width: timeColumnWidth, alignment: .trailing)
                .padding(.top, timeTopPadding)
                .padding(.trailing, 6)

            VStack(spacing: 0) {
                Color.clear.frame(height: 20)
                SkeletonStopDot(size: dotSize, strokeWidth: strokeWidth)
                Spacer(minLength: 0)
            }
            .frame(width: TimetableTimelineLayout.dotColumnWidth)
            .frame(minHeight: 56)

            VStack(alignment: .leading, spacing: 4) {
                skeletonStopCard(index: idx)
            }
            .padding(.leading, 10)
            .padding(.top, 4)
            .padding(.bottom, idx == rowCount - 1 ? 0 : 4)
        }
    }

    private func skeletonStopCard(index idx: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            SkeletonBar(height: 14, expandHorizontally: true)
            SkeletonBar(width: cityLineMaxWidth(for: idx), height: 11)
                .opacity(0.88)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .topLeading)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
    }

    private func cityLineMaxWidth(for idx: Int) -> CGFloat? {
        switch idx % 4 {
        case 0: return 148
        case 1: return 112
        case 2: return 176
        default: return 96
        }
    }
}

/// Présentation push (iOS 26+) — flèche système inchangée.
private struct RouteMapPresentation {
    let autoSelectVehicle: Bool
    let initialVehicle: ActiveVehiclePosition?
    let initialVehicles: [ActiveVehiclePosition]
    let initialRealtime: TripRealtimeSnapshot?
    let suppressedStopIds: Set<String>
    let disruptionSkippedStops: OiseMobDisruptionSkippedStops
}

/// Snapshot cover lazy (iOS 18–25) — évite freeze MapKit au push.
private struct RouteMapLaunch: Identifiable {
    let id = UUID()
    let autoSelectVehicle: Bool
    let initialVehicle: ActiveVehiclePosition?
    let initialVehicles: [ActiveVehiclePosition]
    let stopTimes: [StopTimeEntry]
    let directionName: String
    let currentTripId: String?
    let selectedDate: Date
    let suppressedStopIds: Set<String>
    let disruptionSkippedStops: OiseMobDisruptionSkippedStops
    let initialRealtime: TripRealtimeSnapshot?
}

/// Snapshot push lazy (iOS 18–25) — évite freeze au push de `StopScheduleView`.
private struct StopScheduleLaunch: Identifiable, Hashable {
    let id = UUID()
    let stopId: String
    let stopName: String
    let city: String?
    let networkId: String
    let stopLat: Double?
    let stopLon: Double?
    let timetableContext: StopScheduleTimetableContext

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct TimetableView: View {
    let route: BusRoute
    let initialDirectionId: Int
    let initialDirectionName: String
    /// Liste de directions pré-chargée par la vue parente (typiquement
    /// `DirectionView` qui vient de la fetch). Si non-nil, on l'utilise
    /// immédiatement au lieu de re-faire un appel RPC `get_route_directions`
    /// — gain perçu = chevron + menu disponibles instantanément à l'ouverture.
    let preloadedDirections: [RouteDirection]?
    /// `true` quand cet horaire a été ouvert depuis `DirectionView` : le tap
    /// sur la direction fait un `dismiss()` au lieu d'une modale.
    let hasDirectionPickerInStack: Bool

    @Environment(\.dismiss) private var dismiss
    @StateObject private var vm: TimetableViewModel
    @State private var showDatePicker = false
    @State private var showTimePicker = false
    /// iOS 26+ : push NavigationStack (flèche retour système).
    @State private var showRouteMap = false
    @State private var activeRouteMapPresentation: RouteMapPresentation?
    /// iOS 18–25 : cover lazy (évite freeze).
    @State private var routeMapLaunch: RouteMapLaunch?
    /// iOS 18–25 : cover lazy StopSchedule (évite freeze au push).
    @State private var stopScheduleLaunch: StopScheduleLaunch?
    @State private var currentDirectionName: String
    @State private var routeDirections: [RouteDirection] = []
    @State private var selectedDirectionId: Int
    @State private var showDirectionSelection = false
    @State private var isDirectionsLoading = false
    @State private var showDirectionHint = false
    @State private var pulseDirectionHint = false
    /// Arrêt sélectionné (iOS 26+ push) pour afficher les prochains départs.
    @State private var selectedStop: StopTimeEntry? = nil
    /// Centre Y (dans l'espace de coordonnées "timeline") de chaque dot
    /// d'arrêt. Renseigné par les rangées via `StopDotYKey`. Sert à dessiner
    /// le trait continu unique en background, et à positionner l'icône bus.
    @State private var stopDotYs: [Int: CGFloat] = [:]
    /// Coupe l’animation de l’icône bus au ◀ ▶ (sinon ça glisse le long de la
    /// timeline = impression de scroll auto vers le véhicule).
    @State private var animateTimelineBusMove = true
    @AppStorage("has_seen_timetable_direction_switch_hint") private var hasSeenDirectionSwitchHint = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var admin = AdminPermissionsStore.shared

    @State private var isLineFavorite = false
    @State private var isLineFavoriteToggling = false
    @State private var favoriteToast: TimetableFavoriteToast?
    @State private var existingFavoriteTrip: FavoriteTrip?
    @State private var showFavoriteTripModal = false
    @State private var favoriteTripSaveError: String?
    @State private var showDeleteFavoriteTripConfirm = false
    @State private var pendingFavoriteRemoval: FavoriteTrip?
    @State private var showFavoriteAuthPrompt = false
    @State private var isFavoriteTripLoading = false
    @State private var showAdminSheet = false
    @State private var adminTripNotification: AdminTripNotificationRecord?
    @State private var showReportSheet = false
    @State private var showReportAuthPrompt = false
    @State private var showAuth = false
    @State private var showRegister = false

    init(
        route: BusRoute,
        directionId: Int,
        directionName: String,
        initialTripId: String? = nil,
        initialDate: Date = Date(),
        preloadedDirections: [RouteDirection]? = nil,
        hasDirectionPickerInStack: Bool = false
    ) {
        self.route = route
        self.initialDirectionId = directionId
        self.initialDirectionName = directionName
        self.preloadedDirections = preloadedDirections
        self.hasDirectionPickerInStack = hasDirectionPickerInStack
        let viewModel = TimetableViewModel(route: route, directionId: directionId, initialDate: initialDate)
        viewModel.initialTripId = initialTripId
        _vm = StateObject(wrappedValue: viewModel)
        _currentDirectionName = State(initialValue: directionName)
        _selectedDirectionId = State(initialValue: directionId)
        // Si la vue parente a passé une liste, on la sème dans le @State
        // d'initialisation pour qu'au premier render le menu soit déjà actif
        // (pas de spinner sur le chevron, pas d'attente).
        if let preloadedDirections, !preloadedDirections.isEmpty {
            _routeDirections = State(initialValue: preloadedDirections)
            TimetableView.cacheDirections(preloadedDirections, networkId: route.networkId, routeId: route.routeId)
        } else if let cached = TimetableView.cachedDirections(networkId: route.networkId, routeId: route.routeId) {
            _routeDirections = State(initialValue: cached)
        }
    }

    // MARK: - Cache directions

    /// Cache mémoire des directions par `(networkId, routeId)` partagé entre
    /// toutes les ouvertures de `TimetableView` dans la session. Évite de
    /// re-faire l'appel RPC `get_route_directions` à chaque retour sur une
    /// ligne déjà vue → menu directions instantané.
    private static var directionsCache: [String: [RouteDirection]] = [:]
    private static var directionsInFlight: [String: Task<[RouteDirection], Error>] = [:]

    private static func cacheKey(networkId: String, routeId: String) -> String {
        "\(networkId)::\(routeId)"
    }

    static func cachedDirections(networkId: String, routeId: String) -> [RouteDirection]? {
        guard !GTFSAppSource.isEnabled(networkId: networkId) else { return nil }
        return directionsCache[cacheKey(networkId: networkId, routeId: routeId)]
    }

    static func cacheDirections(_ dirs: [RouteDirection], networkId: String, routeId: String) {
        guard !dirs.isEmpty, !GTFSAppSource.isEnabled(networkId: networkId) else { return }
        directionsCache[cacheKey(networkId: networkId, routeId: routeId)] = dirs
    }

    static func loadRouteDirections(networkId: String, routeId: String) async throws -> [RouteDirection] {
        if try await GTFSAppSource.resolve(networkId: networkId) {
            return try await GTFSAppDataService.shared.directions(networkId: networkId, routeId: routeId)
        }
        if let cached = cachedDirections(networkId: networkId, routeId: routeId), !cached.isEmpty {
            return cached
        }
        let key = cacheKey(networkId: networkId, routeId: routeId)
        if let existing = directionsInFlight[key] {
            return try await existing.value
        }
        let task = Task<[RouteDirection], Error> {
            let dirs: [RouteDirection]
            if GTFSAppSource.isEnabled(networkId: networkId) {
                dirs = try await GTFSAppDataService.shared.directions(networkId: networkId, routeId: routeId)
            } else {
                dirs = try await SupabaseService.shared.rpc(
                    "get_route_directions",
                    params: ["route_id_param": routeId, "network_id_param": networkId]
                )
            }
            if !dirs.isEmpty {
                cacheDirections(dirs, networkId: networkId, routeId: routeId)
            }
            return dirs
        }
        directionsInFlight[key] = task
        defer { directionsInFlight[key] = nil }
        return try await task.value
    }

    var body: some View {
        timetableSheetsAndDialogs
            .task(id: adminNotificationBadgeKey) {
                await loadAdminTripNotification()
            }
            .task {
                await runTimetableInitialLoad()
            }
            .onAppear {
                vm.startRealtimeUpdates()
            }
            .onDisappear {
                // Push carte / fiche arrêt : ne pas couper Server R (sinon le
                // cache SDH est réécrit, sticky perdu, faux « Trajet terminé »
                // au retour, badge « plan interactif » qui clignote).
                if showRouteMap || routeMapLaunch != nil { return }
                if selectedStop != nil || stopScheduleLaunch != nil { return }
                vm.stopRealtimeUpdates()
            }
            .onChange(of: selectedDirectionId, perform: handleSelectedDirectionChange)
            .onChange(of: auth.currentUser?.id) { _ in
                Task {
                    await syncLineFavoriteFromAccount()
                    await syncFavoriteTripFromAccount()
                }
            }
            .onChange(of: vm.currentTripId) { _ in
                Task { await syncFavoriteTripFromAccount() }
            }
            .onChange(of: scenePhase, perform: handleScenePhaseChange)
            .trackNativeScreen(NativeAppScreen.timetable(networkId: route.networkId, lineId: route.routeId))
            .onReceive(NotificationCenter.default.publisher(for: .gtfsPublishedDataDidChange)) { event in
                guard (event.object as? String) == nil || event.object as? String == route.networkId else { return }
                Task { await vm.load(force: true) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .networkDidBecomeAvailable)) { _ in
                Task {
                    await vm.load(force: true)
                    await vm.forceRealtimeRefresh()
                }
            }
            .onChange(of: showRouteMap) { isShowing in
                if !isShowing {
                    activeRouteMapPresentation = nil
                    Task {
                        await vm.ensureCitywayTrackingAlive()
                        await vm.forceRealtimeRefresh()
                    }
                }
            }
            .onChange(of: routeMapLaunch?.id) { launchId in
                if launchId == nil {
                    Task {
                        await vm.ensureCitywayTrackingAlive()
                        await vm.forceRealtimeRefresh()
                    }
                }
            }
            .onChange(of: selectedStop?.id) { stopId in
                if stopId == nil {
                    Task {
                        await vm.ensureCitywayTrackingAlive()
                        await vm.forceRealtimeRefresh()
                    }
                }
            }
            .onChange(of: stopScheduleLaunch?.id) { launchId in
                if launchId == nil {
                    Task {
                        await vm.ensureCitywayTrackingAlive()
                        await vm.forceRealtimeRefresh()
                    }
                }
            }
            .overlay(alignment: .top) {
                if let favoriteToast {
                    favoriteToastView(favoriteToast)
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
    }

    @ViewBuilder
    private var timetableCoreContent: some View {
        if let err = vm.error {
            ErrorView(message: err) { Task { await vm.load(force: true) } }
        } else if !vm.isLoading && vm.stopTimes.isEmpty {
            timetableEmptyStateContent
        } else {
            mainContent
        }
    }

    private var timetableEmptyStateContent: some View {
        ScrollView {
            VStack(spacing: 0) {
                lineHeroHeader

                headerSection
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 6)

                VStack(spacing: 20) {
                    EmptyStateView(
                        icon: "clock.badge.xmark",
                        title: "Pas de passage",
                        subtitle: "Aucun passage prévu à cette date.\nEssayez une autre direction."
                    )
                    Button {
                        Task { await vm.loadNextAvailableDay(from: vm.selectedDate) }
                    } label: {
                        Label("Voir les prochains départs", systemImage: "clock.arrow.circlepath")
                            .font(.subheadline.bold())
                            .foregroundStyle(Color.primary)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 13)
                            .background(Color(.systemBackground), in: Capsule())
                            .overlay(Capsule().stroke(Color.primary, lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 24)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
            }
        }
        .background(Color(.systemGroupedBackground))
    }

    @ViewBuilder
    private var timetableNavigationConfigured: some View {
        // iOS 26 : push classique + flèche retour système — ne rien changer.
        // iOS 18–25 : plan = cover lazy (MapKit). Arrêt = push lazy (swipe-retour).
        if #available(iOS 26, *) {
            timetableNavigationBase
                .navigationDestination(isPresented: $showRouteMap) {
                    ios26RouteMapDestination
                }
                .navigationDestination(isPresented: stopScheduleNavigationBinding) {
                    stopScheduleDestination
                }
        } else {
            timetableNavigationBase
                .fullScreenCover(item: $routeMapLaunch) { launch in
                    NavigationStack {
                        RouteMapLazyScreen(route: route, launch: launch)
                    }
                }
                .navigationDestination(item: $stopScheduleLaunch) { launch in
                    StopScheduleLazyScreen(launch: launch)
                }
        }
    }

    private var timetableNavigationBase: some View {
        Group { timetableCoreContent }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { timetableToolbar }
            .toolbarBackground(headerColor, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(navBarScheme, for: .navigationBar)
            .refreshable {
                await vm.load(force: true)
                await vm.loadLineDisruptions()
            }
            .navigationDestination(isPresented: $showDirectionSelection) {
                if !routeDirections.isEmpty {
                    DirectionView(
                        route: route,
                        directions: routeDirections,
                        selectedDirectionId: selectedDirectionId
                    )
                }
            }
    }

    @ViewBuilder
    private var ios26RouteMapDestination: some View {
        if let presentation = activeRouteMapPresentation {
            RouteMapView(
                route: route,
                stopTimes: vm.stopTimes,
                directionName: currentDirectionName,
                currentTripId: vm.currentTripId,
                selectedDate: vm.selectedDate,
                suppressedStopIds: presentation.suppressedStopIds,
                initialDisruptionSkippedStops: presentation.disruptionSkippedStops,
                autoSelectVehicle: presentation.autoSelectVehicle,
                initialVehicle: presentation.initialVehicle,
                initialVehicles: presentation.initialVehicles,
                initialRealtime: presentation.initialRealtime
            )
        }
    }

    private var timetableSheetsAndDialogs: some View {
        timetableNavigationConfigured
            .sheet(isPresented: $showDatePicker) {
                DatePickerSheet(
                    selectedDate: $vm.selectedDate,
                    route: route,
                    onApply: { Task { await vm.load(force: true) } },
                    onClose: { showDatePicker = false }
                )
                .presentationDetents([.medium])
            }
            .sheet(isPresented: $showTimePicker) {
                TimePickerSheet(
                    selectedDate: $vm.selectedDate,
                    route: route,
                    onApply: { Task { await vm.load(force: true) } },
                    onClose: { showTimePicker = false }
                )
                .presentationDetents([.height(280)])
            }
            .sheet(isPresented: $showFavoriteTripModal) {
                FavoriteTripModal(
                    route: route,
                    stopTimes: vm.stopTimes,
                    existingFavorite: existingFavoriteTrip,
                    isTripCancelled: vm.currentTripCancelled,
                    isLoading: isFavoriteTripLoading,
                    errorMessage: favoriteTripSaveError,
                    onConfirm: { departure, arrival, preferences in
                        Task { await confirmFavoriteTrip(departure: departure, arrival: arrival, preferences: preferences) }
                    },
                    onClose: { showFavoriteTripModal = false }
                )
                .id("\(vm.currentTripId ?? "")-\(existingFavoriteTrip?.id ?? "new")")
            }
            .sheet(isPresented: $showAdminSheet) {
                timetableAdminSheetContent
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
                isPresented: $showFavoriteAuthPrompt,
                message: "Connectez-vous pour enregistrer ce trajet et choisir vos alertes.",
                onSignIn: { showAuth = true },
                onRegister: { showRegister = true }
            )
            .authRequiredAlert(
                isPresented: $showReportAuthPrompt,
                message: "Connectez-vous ou créez un compte pour utiliser les signalements communauté.",
                icon: "megaphone.fill",
                accentColor: .orange,
                onSignIn: { showAuth = true },
                onRegister: { showRegister = true }
            )
            .navigationDestination(isPresented: $showAuth) { AuthView() }
            .navigationDestination(isPresented: $showRegister) { RegisterView() }
    }

    @ToolbarContentBuilder
    private var timetableToolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            TimetableRouteShortNameBadge(
                label: route.displayName,
                textColor: headerColor,
                showDisruption: !vm.lineDisruptions.isEmpty
            )
            .id(route.id)
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if admin.hasPermission("admin.trips.manage"), vm.currentTripId != nil {
                TimetableAdminToolbarButton(
                    hasActiveStatus: adminHasActiveStatus,
                    foregroundColor: navContentColor,
                    action: { showAdminSheet = true }
                )
            }
            if auth.isAuthenticated {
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
                        .foregroundStyle(navContentColor)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .disabled(isLineFavoriteToggling)
                .accessibilityLabel("Options de la ligne \(route.routeShortName ?? route.displayName)")
                .accessibilityValue(isLineFavorite ? "Ligne en favori" : "Ligne non enregistrée")
                .help("Gérer le favori de ligne")
            }
        }
    }

    private var stopScheduleNavigationBinding: Binding<Bool> {
        Binding(
            get: { selectedStop != nil },
            set: { if !$0 { selectedStop = nil } }
        )
    }

    @ViewBuilder
    private var stopScheduleDestination: some View {
        if let stop = selectedStop, let stopId = stop.stopId {
            StopScheduleView(
                stopId: stopId,
                stopName: stop.displayName,
                city: vm.cityLabel(for: stop),
                networkId: route.networkId,
                stopLat: stop.stops?.stopLat,
                stopLon: stop.stops?.stopLon,
                timetableContext: makeStopScheduleTimetableContext()
            )
        }
    }

    private func makeStopScheduleTimetableContext() -> StopScheduleTimetableContext {
        StopScheduleTimetableContext(
            route: route,
            directionId: selectedDirectionId,
            directionName: currentDirectionName,
            preloadedDirections: routeDirections.isEmpty ? preloadedDirections : routeDirections
        )
    }

    /// iOS 26 : push. iOS 18–25 : push lazy (évite freeze + garde le swipe-retour).
    private func openStopSchedule(for stop: StopTimeEntry) {
        guard let stopId = stop.stopId else { return }

        if #available(iOS 26, *) {
            selectedStop = stop
            return
        }

        let launch = StopScheduleLaunch(
            stopId: stopId,
            stopName: stop.displayName,
            city: vm.cityLabel(for: stop),
            networkId: route.networkId,
            stopLat: stop.stops?.stopLat,
            stopLon: stop.stops?.stopLon,
            timetableContext: makeStopScheduleTimetableContext()
        )
        Task { @MainActor in
            await Task.yield()
            stopScheduleLaunch = launch
        }
    }

    @ViewBuilder
    private var timetableAdminSheetContent: some View {
        if let tripId = vm.currentTripId {
            TimetableAdminSheet(
                networkId: route.networkId,
                tripId: tripId,
                selectedDate: vm.currentServiceDate,
                isCancelled: vm.currentTripCancelled,
                cancellationReason: vm.cancellationReason,
                delayInfo: vm.currentTripId.flatMap { vm.delayedTrips[$0] },
                firstStopName: vm.stopTimes.first?.displayName,
                departureTime: vm.stopTimes.first?.displayTime,
                directionName: currentDirectionName,
                routeId: route.routeId,
                routeShortName: route.routeShortName ?? route.routeId,
                routeColorHex: route.routeColor ?? "",
                routeTextColorHex: route.routeTextColor ?? "",
                directionId: selectedDirectionId,
                citywayTripId: nil,
                lastStopName: vm.stopTimes.last?.displayName,
                onStatusChanged: {
                    await vm.refreshAfterAdminAction()
                    await loadAdminTripNotification()
                }
            )
            .presentationDetents([.medium, .large])
        }
    }

    private func runTimetableInitialLoad() async {
        vm.startRealtimeUpdates()
        // Chemin critique : horaires uniquement. Le reste en arrière-plan pour
        // éviter le freeze (CollocatedStopsIndex = tous les arrêts France, etc.).
        await vm.load()
        Task(priority: .utility) { await loadDirectionsIfNeeded() }
        Task(priority: .utility) { await syncLineFavoriteFromAccount() }
        Task(priority: .utility) { await syncFavoriteTripFromAccount() }
        Task(priority: .utility) { await loadAdminPermissionsIfNeeded() }
        Task(priority: .utility) { await vm.loadLineDisruptions() }
        Task(priority: .utility) { await loadAdminTripNotification() }
        // Priorité un cran au-dessus de `.utility` : les shapes doivent être
        // en cache avant l’ouverture carte (sinon lag sur connexion faible).
        Task(priority: .medium) { await prefetchRouteMapData() }
    }

    /// Préchauffe arrêts + tracés RPC pour ouverture fluide du plan interactif.
    /// Les résultats restent en cache mémoire `SupabaseService` → `RouteMapView` ne refetch pas.
    private func prefetchRouteMapData() async {
        let networkId = route.networkId
        // The prototype map loads its pinned API snapshot; do not prewarm the
        // unrelated PostgreSQL catalogue when entering this timetable.
        guard !GTFSAppSource.isEnabled(networkId: networkId) else { return }
        let routeId = route.routeId
        let routeShortName = route.routeShortName
        async let allStops: Void = {
            _ = try? await SupabaseService.shared.fetchRouteAllStops(
                networkId: networkId,
                routeId: routeId,
                preferAll: true
            )
        }()
        async let longestStops: Void = {
            _ = try? await SupabaseService.shared.fetchRouteAllStops(
                networkId: networkId,
                routeId: routeId,
                preferAll: false
            )
        }()
        async let shapes: Void = {
            // ILE : préchauffer aussi Mapbox (shapes GTFS absents).
            _ = try? await SupabaseService.shared.fetchRouteShapes(
                networkId: networkId,
                routeId: routeId,
                routeShortName: routeShortName,
                allowMapboxGeneration: RouteShapeGenerator.usesGeneratedShapes(networkId: networkId)
            )
        }()
        _ = await (allStops, longestStops, shapes)
    }

    private func handleSelectedDirectionChange(_ newValue: Int) {
        guard newValue != vm.directionId else { return }
        guard let selected = routeDirections.first(where: { $0.directionId == newValue }) else { return }
        currentDirectionName = selected.displayName
        showDirectionHint = false
        hasSeenDirectionSwitchHint = true
        Task { await vm.switchDirection(to: newValue) }
    }

    private func handleScenePhaseChange(_ phase: ScenePhase) {
        if phase == .active {
            // Ne PAS faire stop+start : `stopCitywayVehicleTracking()` vide la
            // flotte locale → flash compteur 0 / « Hors ligne » alors que la
            // carte (hub partagé) a encore les bus. Relancer à chaud suffit.
            // Prolonge d’abord le hold sticky : sinon le 1er tick `now` arme
            // « Connexion… » avant que le reseed SignalR ait fini.
            vm.preserveTimelineLinkAfterForeground()
            vm.startRealtimeUpdates()
            Task {
                await vm.ensureCitywayTrackingAlive()
                await vm.forceRealtimeRefresh()
            }
        }
    }

    @MainActor
    private func loadAdminPermissionsIfNeeded() async {
        guard let userId = auth.currentUser?.id else { return }
        if admin.permissions.isEmpty && !admin.isLoading {
            await admin.load(userId: userId, modtools: auth.profile?.modtools)
        }
    }

    private var adminNotificationBadgeKey: String {
        "\(vm.currentTripId ?? "")-\(DateFormatter.shortDate.string(from: vm.currentServiceDate))"
    }

    private var adminHasActiveStatus: Bool {
        vm.currentTripCancelled
            || vm.isCurrentTripManuallyDelayed
            || adminTripNotification != nil
    }

    @MainActor
    private func loadAdminTripNotification() async {
        guard admin.hasPermission("admin.trips.manage"),
              let tripId = vm.currentTripId else {
            adminTripNotification = nil
            return
        }
        adminTripNotification = await TripAdminAPI.fetchNotification(
            networkId: route.networkId,
            tripId: tripId,
            date: DateFormatter.shortDate.string(from: vm.currentServiceDate)
        )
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
    @discardableResult
    private func syncFavoriteTripFromAccount() async -> Bool {
        guard let userId = auth.currentUser?.id, let tripId = vm.currentTripId else {
            existingFavoriteTrip = nil
            return false
        }
        do {
            let favorite = try await SupabaseService.shared.fetchFavoriteTripForTrip(
                userId: userId, networkId: route.networkId, tripId: tripId
            )
            guard auth.currentUser?.id == userId, vm.currentTripId == tripId else { return false }
            existingFavoriteTrip = favorite
            return true
        } catch {
            if existingFavoriteTrip?.tripId != tripId { existingFavoriteTrip = nil }
            return false
        }
    }

    private func handleReportTap() {
        guard auth.isAuthenticated else {
            showReportAuthPrompt = true
            return
        }
        guard isReportSubmissionAvailable else {
            showFavoriteToast("Les signalements sont disponibles pour les trajets du jour.", success: false)
            return
        }
        showReportSheet = true
    }

    private func handleFavoriteTripButtonTap() {
        guard auth.isAuthenticated else {
            showFavoriteAuthPrompt = true
            return
        }
        guard vm.currentTripId != nil, !vm.stopTimes.isEmpty else {
            showFavoriteToast("Impossible d'ajouter ce trajet aux favoris", success: false)
            return
        }
        Task {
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
        guard !isFavoriteTripLoading else { return }
        guard let userId = auth.currentUser?.id,
              let tripId = vm.currentTripId,
              let departureStopId = departure.stopId,
              let arrivalStopId = arrival.stopId else {
            showFavoriteToast("Impossible d'ajouter ce trajet aux favoris", success: false)
            return
        }

        let wasEditing = existingFavoriteTrip != nil
        isFavoriteTripLoading = true
        defer { isFavoriteTripLoading = false }

        favoriteTripSaveError = nil
        do {
            let currentTrip = vm.trips[safe: vm.currentTripIndex]
            try await SupabaseService.shared.addFavoriteTrip(
                userId: userId,
                networkId: route.networkId,
                tripId: tripId,
                routeId: route.routeId,
                routeShortName: route.routeShortName,
                routeColor: route.routeColor,
                routeTextColor: route.routeTextColor,
                tripHeadsign: currentTrip?.displayHeadsign,
                departureStopId: departureStopId,
                departureStopName: departure.displayName,
                arrivalStopId: arrivalStopId,
                arrivalStopName: arrival.displayName,
                directionId: selectedDirectionId,
                scheduledDepartureTime: departure.departureTime ?? departure.arrivalTime,
                scheduledArrivalTime: arrival.arrivalTime ?? arrival.departureTime,
                alertPreferences: preferences,
                replacing: existingFavoriteTrip
            )

            guard auth.currentUser?.id == userId else { return }
            existingFavoriteTrip = FavoriteTrip(
                networkId: route.networkId, tripId: tripId, routeId: route.routeId,
                routeShortName: route.routeShortName, routeColor: route.routeColor,
                routeTextColor: route.routeTextColor, tripHeadsign: currentTrip?.displayHeadsign,
                departureStopId: departureStopId, departureStopName: departure.displayName,
                arrivalStopId: arrivalStopId, arrivalStopName: arrival.displayName,
                directionId: selectedDirectionId, citywayVjourneyId: existingFavoriteTrip?.citywayVjourneyId,
                scheduledDepartureTime: departure.departureTime ?? departure.arrivalTime,
                scheduledArrivalTime: arrival.arrivalTime ?? arrival.departureTime,
                createdAt: existingFavoriteTrip?.createdAt ?? Date(), alertPreferences: preferences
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
        guard let favorite = existingFavoriteTrip, !isFavoriteTripLoading else { return }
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

        isFavoriteTripLoading = true
        defer { isFavoriteTripLoading = false }

        do {
            try await SupabaseService.shared.removeFavoriteTrip(
                userId: userId,
                networkId: favorite.networkId,
                tripId: favorite.tripId,
                departureStopId: favorite.departureStopId,
                arrivalStopId: favorite.arrivalStopId
            )
            if existingFavoriteTrip?.id == favorite.id { existingFavoriteTrip = nil }
            pendingFavoriteRemoval = nil
            NotificationCenter.default.post(name: .favoriteNetworksDidChange, object: nil)
            showFavoriteToast("Retiré de Mes trajets", success: true)
        } catch {
            showFavoriteToast("Impossible de supprimer le favori", success: false)
        }
    }

    @MainActor
    private func toggleLineFavorite() async {
        guard let userId = auth.currentUser?.id else {
            showFavoriteToast("Connectez-vous pour gérer vos favoris", success: false)
            return
        }
        guard !isLineFavoriteToggling else { return }
        isLineFavoriteToggling = true
        defer { isLineFavoriteToggling = false }

        let routeId = route.routeId
        let displayName = route.routeShortName ?? route.displayName
        let wasFavorite = isLineFavorite

        isLineFavorite.toggle()

        do {
            if wasFavorite {
                try await SupabaseService.shared.removeFavoriteLine(
                    userId: userId,
                    networkId: route.networkId,
                    lineId: routeId
                )
                NotificationCenter.default.post(name: .favoriteNetworksDidChange, object: nil)
                showFavoriteToast("Ligne \(displayName) retirée des favoris", success: true)
            } else {
                try await SupabaseService.shared.addFavoriteNetworkIfNeeded(userId: userId, networkId: route.networkId)
                try await SupabaseService.shared.addFavoriteLine(
                    userId: userId,
                    networkId: route.networkId,
                    lineId: routeId,
                    lineName: route.routeShortName ?? route.displayName,
                    lineColor: route.routeColor
                )
                NotificationCenter.default.post(name: .favoriteNetworksDidChange, object: nil)
                showFavoriteToast("Ligne \(displayName) ajoutée aux favoris", success: true)
            }
        } catch {
            isLineFavorite = wasFavorite
            showFavoriteToast("Impossible de mettre à jour les favoris", success: false)
        }
    }

    private func showFavoriteToast(_ message: String, success: Bool) {
        let newToast = TimetableFavoriteToast(message: message, isSuccess: success)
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

    private func favoriteToastView(_ toast: TimetableFavoriteToast) -> some View {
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

    private var navContentColor: Color {
        headerTextColor
    }

    private var navBarScheme: ColorScheme {
        headerTextColor.isDarkForContrast ? .light : .dark
    }

    private var headerColor: Color {
        route.color.darken(by: 0.16)
    }

    private var headerTextColor: Color {
        headerColor.readableTextColor
    }

    // MARK: - Main content

    /// true si l'utilisateur peut soumettre un signalement (compte connecté)
    private var canReport: Bool {
        auth.isAuthenticated
    }

    /// true si le bouton de signalement doit être visible (trajet avec des arrêts)
    private var shouldShowReportButton: Bool {
        vm.currentTripId != nil && !vm.stopTimes.isEmpty
    }

    /// true si un signalement peut être soumis maintenant (trajet du jour)
    private var isReportSubmissionAvailable: Bool {
        vm.isToday && shouldShowReportButton
    }

    /// Bouton bus vert (bus-connect) : véhicule GPS actif sur le trajet du jour.
    private var shouldShowVehicleMapButton: Bool {
        vm.isToday
            && vm.isCurrentTripVehicleConnected
            && !vm.currentTripCancelled
            && !vm.isCurrentTripManuallyDelayed
    }

    private var showsTripNavBar: Bool {
        vm.trips.count > 1
            || vm.currentTripCancelled
            || vm.isCurrentTripManuallyDelayed
    }

    private var showsFavoriteTripHeaderFooter: Bool {
        !vm.stopTimes.isEmpty && vm.currentTripId != nil
    }

    private var floatingActionBottomPadding: CGFloat {
        showsTripNavBar ? 120 : 80
    }

    private func openInteractiveMap(autoSelectVehicle: Bool) {
        // Seed Cityway déjà en mémoire → pas de flash GTFS-RT à l’ouverture carte.
        let seedVehicles = vm.activeRouteVehicles
        let seedRealtime = autoSelectVehicle ? vm.currentTripRealtimeSnapshot : nil
        let suppressed = vm.suppressedStopIdsForCurrentTrip
        let disruptions = vm.disruptionSkippedStops
        if #available(iOS 26, *) {
            // Comportement d’origine : push + flèche retour système.
            activeRouteMapPresentation = RouteMapPresentation(
                autoSelectVehicle: autoSelectVehicle,
                initialVehicle: autoSelectVehicle ? vm.currentTripVehicle : nil,
                initialVehicles: seedVehicles,
                initialRealtime: seedRealtime,
                suppressedStopIds: suppressed,
                disruptionSkippedStops: disruptions
            )
            showRouteMap = true
            return
        }

        // iOS 18–25 : cover lazy (évite freeze au push).
        let vehicle = autoSelectVehicle ? vm.currentTripVehicle : nil
        let stopTimes = vm.stopTimes
        let directionName = currentDirectionName
        let tripId = vm.currentTripId
        let date = vm.selectedDate
        Task { @MainActor in
            await Task.yield()
            routeMapLaunch = RouteMapLaunch(
                autoSelectVehicle: autoSelectVehicle,
                initialVehicle: vehicle,
                initialVehicles: seedVehicles,
                stopTimes: stopTimes,
                directionName: directionName,
                currentTripId: tripId,
                selectedDate: date,
                suppressedStopIds: suppressed,
                disruptionSkippedStops: disruptions,
                initialRealtime: seedRealtime
            )
        }
    }

    private var interactiveMapVehicleSubtitle: String {
        let n = vm.displayedVehicleCount
        if vm.vehiclesAreApproximate && n > 0 {
            return n == 1
                ? "1 véhicule · position approximative"
                : "\(n) véhicules · position approximative"
        }
        switch n {
        case 0: return "Aucun véhicule sur la ligne"
        case 1: return "1 véhicule sur la ligne"
        default: return "\(n) véhicules sur la ligne"
        }
    }

    private var mainContent: some View {
        // Header (ligne + direction + date/heure + plan) FIXE en haut.
        // Seule la timeline scrolle verticalement ; changement de trajet via les flèches du footer.
        VStack(spacing: 0) {
            lineHeroHeader

            headerSection
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 6)

            ScrollView {
                if vm.isLoading && vm.stopTimes.isEmpty {
                    TimelineSkeletonLoader(
                        lineColor: timelineLineColor,
                        timeColumnWidth: sharedTimeColumnWidth
                    )
                } else {
                    timelineScrollContent
                }
            }
            .background(Color(.systemGroupedBackground))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .onChange(of: vm.currentTripId) { _ in
                // Couper l’anim bus au ◀ ▶ — NE PAS vider `stopDotYs` :
                // les PreferenceKey ne se rejouent pas si le layout est identique
                // → barre timeline invisible sur certains trajets.
                animateTimelineBusMove = false
                Task { @MainActor in
                    await Task.yield()
                    animateTimelineBusMove = true
                }
            }
        }
        .background(Color(.systemGroupedBackground))
        .overlay(alignment: .bottom) {
            if showsTripNavBar {
                tripNavBar
            }
        }
        // Boutons flottants bas-droite : bus GPS (vert) + signalement (orange)
        .overlay(alignment: .bottomTrailing) {
            VStack(spacing: 12) {
                if shouldShowVehicleMapButton {
                    vehicleMapFloatingButton
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
                if shouldShowReportButton {
                    reportFloatingButton
                }
            }
            .padding(.trailing, 16)
            .padding(.bottom, floatingActionBottomPadding)
            .animation(.spring(response: 0.42, dampingFraction: 0.82), value: shouldShowVehicleMapButton)
        }
        .sheet(isPresented: $showReportSheet) {
            if let tripId = vm.currentTripId {
                UserReportView(
                    route: route,
                    tripId: tripId,
                    stopTimes: vm.stopTimes,
                    onReportSubmitted: {
                        Task { await vm.loadTripReports() }
                    }
                )
                .presentationDetents([.large])
            }
        }
    }

    /// Bouton flottant vert : véhicule en circulation → ouvre la carte centrée sur le bus.
    private var vehicleMapFloatingButton: some View {
        Button {
            openInteractiveMap(autoSelectVehicle: true)
        } label: {
            VehicleLiveIconBadge(
                iconType: timelineVehicleIconType,
                circleSize: TimetableFloatingActionMetrics.diameter,
                iconPointSize: TimetableFloatingActionMetrics.iconPointSize,
                realtimeSize: TimetableFloatingActionMetrics.realtimeBadgeSize,
                pulse: false
            )
            .shadow(color: Color.green.opacity(0.4), radius: 4, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Voir le véhicule sur la carte")
        .help("Voir le véhicule sur la carte")
    }

    /// Bouton flottant orange (connecté) ou gris (non connecté).
    private var reportFloatingButton: some View {
        Button(action: handleReportTap) {
            ZStack {
                Circle()
                    .fill(canReport ? Color.orange : Color(.systemGray4))
                    .frame(width: TimetableFloatingActionMetrics.diameter,
                           height: TimetableFloatingActionMetrics.diameter)
                    .shadow(
                        color: canReport ? Color.orange.opacity(0.35) : .clear,
                        radius: 4,
                        y: 2
                    )
                Image(systemName: "megaphone.fill")
                    .font(.system(size: TimetableFloatingActionMetrics.iconPointSize, weight: .semibold))
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(canReport ? .white : Color(.systemGray2))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Signaler un problème")
        .help("Signaler un problème")
    }

    @ViewBuilder
    private var timelineScrollContent: some View {
        VStack(spacing: 0) {
            if !vm.currentTripCancelled {
                ExceptionalTripItineraryBanner(
                    terminus: vm.exceptionalTerminus,
                    departure: vm.exceptionalDeparture
                )
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 2)
            }

            ForEach(Array(vm.stopTimes.enumerated()), id: \.element.id) { idx, stop in
                Button {
                    openStopSchedule(for: stop)
                } label: {
                    TimetableStopRow(
                        stopIndex: idx,
                        stop: stop,
                        cityLabel: vm.cityLabel(at: idx),
                        route: route,
                        isFirst: idx == vm.effectiveFirstStopIndex,
                        isLast: idx == vm.effectiveLastStopIndex,
                        isToday: vm.isToday,
                        isPassed: vm.isToday && vm.isStopPassed(stop),
                        isNext: vm.isToday && vm.isNextStop(stop),
                        isBusAtStop: vm.isToday && vm.isBusAtStop(stop),
                        delayMinutes: vm.currentTripCancelled ? nil : vm.realtimeDelay(for: stop),
                        isVehicleConnected: vm.isCurrentTripVehicleConnected && !vm.isCurrentTripManuallyDelayed,
                        distanceRemainingText: vm.distanceLabel(for: stop),
                        isCancelled: vm.currentTripCancelled,
                        isSkipped: vm.isStopSkipped(stop, at: idx),
                        isExceptionalTerminus: vm.exceptionalFlags(at: idx).isExceptionalTerminus,
                        isExceptionalDeparture: vm.exceptionalFlags(at: idx).isExceptionalDeparture,
                        connections: vm.connectionsByStopId[stop.stopId ?? ""] ?? [],
                        userReportSummary: vm.userReportSummary(for: stop),
                        timeColumnWidth: sharedTimeColumnWidth
                    )
                }
                .buttonStyle(.plain)
                .id(stop.id)
            }
        }
        .background(timelineLineBackground)
        .overlay(timelineBusOverlay)
        .coordinateSpace(name: "timeline")
        .onPreferenceChange(StopDotYKey.self) { newValue in
            guard !stopDotYsEqual(stopDotYs, newValue) else { return }
            stopDotYs = newValue
        }
        .padding(.leading, TimetableTimelineLayout.scrollContentLeadingInset)
        .padding(.trailing, TimetableTimelineLayout.scrollContentTrailingInset)
        .padding(.top, TimetableTimelineLayout.scrollContentTopInset)
        .padding(.bottom, 100)
    }

    /// Largeur FIXE de la colonne d'heure, identique pour tous les arrêts et
    /// pour tous les trajets. Verrouillée à 94 pt (heure + icône temps réel)
    /// pour que le trait timeline ne saute pas latéralement entre les trajets.
    private var sharedTimeColumnWidth: CGFloat { 94 }

    // MARK: - Timeline (trait unique + bus)

    /// Couleur du trait timeline (assombrie pour rester lisible sur fond clair).
    private var timelineLineColor: Color { route.color.darken(by: 0.16) }

    private var timelineVehicleIconType: VehicleIconType {
        // `vehicle_details` prime (bus inclus sur ligne « Navette » / 715).
        if let t = vm.currentTripVehicleDetails?.vehicleType, !t.isEmpty {
            let fromDetails = VehicleIconType(typeString: t)
            let fromRoute = VehicleIconType(routeType: route.iconRouteType)
            if fromDetails != .bus { return fromDetails }
            if fromRoute == .navette || fromRoute == .bus { return .bus }
        }
        return VehicleIconType(routeType: route.iconRouteType)
    }

    /// Largeur réservée à gauche du trait : colonne heure (74) + padding
    /// trailing de la colonne heure (6). Le `HStack` ajoute ensuite
    /// `spacing: 2` avant la colonne timeline, qui fait `32` pt de large.
    /// On reproduit la même structure dans les overlays pour aligner pile
    /// le trait sur les dots des rangées.
    private var timelineLeftReservedWidth: CGFloat { sharedTimeColumnWidth + 6 }
    private var timelineColumnWidth: CGFloat { 32 }
    private var timelineStrokeWidth: CGFloat { 7 }

    /// Y du bus le long de la timeline (espace de coordonnées "timeline").
    /// - Bus à quai : Y = dot de l'arrêt.
    /// - Bus en route : lerp entre les deux dots du segment, à la fraction GPS
    ///   (aucune interpolation temporelle : l'icône ne glisse pas toute seule).
    /// - Position non résolue → `nil`, donc pas d'icône.
    private var busPositionY: CGFloat? {
        guard let progress = vm.displayBusTimelineProgress() else { return nil }
        return yForBusTimelineProgress(progress)
    }

    /// Convertit une progression (index + fraction) en Y timeline.
    private func yForBusTimelineProgress(_ progress: Double) -> CGFloat? {
        let n = vm.stopTimes.count
        guard n > 0 else { return nil }
        let maxP = Double(max(0, n - 1))
        let p = max(0, min(progress, maxP))
        let idx = min(Int(p.rounded(.down)), n - 1)
        let frac = p - Double(Int(p.rounded(.down)))
        if frac < 0.05 || idx >= n - 1 {
            return stopDotYs[idx]
        }
        guard let y0 = stopDotYs[idx], let y1 = stopDotYs[idx + 1] else {
            return stopDotYs[idx]
        }
        return y0 + (y1 - y0) * CGFloat(frac)
    }

    /// Y où s'arrête la portion colorée du trait (= "trajet déjà parcouru").
    /// - Si on connaît la position du bus → s'arrête pile dessous.
    /// - Sinon (pas de RT) → s'arrête au dernier arrêt passé (par l'heure).
    /// - Trajet annulé ou pas aujourd'hui → pas de portion colorée.
    private var progressLineEndY: CGFloat? {
        guard !vm.currentTripCancelled else { return nil }
        if let busY = busPositionY { return busY }
        guard vm.isToday else { return nil }
        var lastPassedIdx: Int? = nil
        for (idx, stop) in vm.stopTimes.enumerated() {
            if vm.isStopPassed(stop) {
                lastPassedIdx = idx
            } else {
                break
            }
        }
        if let idx = lastPassedIdx { return stopDotYs[idx] }
        return nil
    }

    /// Borne la portion « parcourue » pour qu’elle ne dépasse pas le segment déjà tracé.
    private func timelineColoredLineEndY(firstY: CGFloat, grayEnd: CGFloat) -> CGFloat? {
        guard let raw = progressLineEndY, raw > firstY else { return nil }
        return min(raw, grayEnd)
    }

    /// Background : un seul trait continu (clair) du premier au dernier dot,
    /// avec par-dessus la portion colorée jusqu'à la position du bus / du
    /// dernier arrêt passé. Aligné exactement sur la colonne dot des rangées
    /// grâce à la même structure HStack.
    @ViewBuilder private var timelineLineBackground: some View {
        HStack(alignment: .top, spacing: 2) {
            Color.clear.frame(width: timelineLeftReservedWidth)
            ZStack(alignment: .top) {
                if let firstY = stopDotYs[0],
                   let lastY = stopDotYs[vm.stopTimes.count - 1],
                   lastY > firstY {
                    Rectangle()
                        .fill(timelineLineColor.opacity(0.25))
                        .frame(width: timelineStrokeWidth, height: lastY - firstY)
                        .offset(y: firstY)

                    if let coloredEnd = timelineColoredLineEndY(firstY: firstY, grayEnd: lastY), coloredEnd > firstY {
                        Rectangle()
                            .fill(timelineLineColor)
                            .frame(width: timelineStrokeWidth, height: coloredEnd - firstY)
                            .offset(y: firstY)
                            .animation(
                                animateTimelineBusMove ? .easeInOut(duration: 0.42) : nil,
                                value: progressLineEndY
                            )
                    }
                }
            }
            .frame(width: timelineColumnWidth, alignment: .center)
            .frame(maxHeight: .infinity, alignment: .top)
            Color.clear.frame(maxWidth: .infinity)
        }
        .allowsHitTesting(false)
    }

    /// Overlay : icône bus positionnée à `busPositionY` (centre du cercle).
    /// Posée par-dessus le trait + les dots pour rester toujours visible.
    @ViewBuilder private var timelineBusOverlay: some View {
        HStack(alignment: .top, spacing: 2) {
            Color.clear.frame(width: timelineLeftReservedWidth)
            ZStack(alignment: .top) {
                if let busY = busPositionY {
                    TimelineBusIndicator(
                        lineColor: timelineLineColor,
                        iconColor: timelineLineColor.readableTextColor,
                        iconType: timelineVehicleIconType
                    )
                    .id(vm.currentTripId)
                    .offset(y: busY - TimelineBusIndicator.circleSize / 2)
                    .animation(
                        animateTimelineBusMove ? .easeInOut(duration: 0.42) : nil,
                        value: busY
                    )
                }
            }
            .frame(width: timelineColumnWidth, alignment: .center)
            .frame(maxHeight: .infinity, alignment: .top)
            Color.clear.frame(maxWidth: .infinity)
        }
        .allowsHitTesting(false)
    }

    // MARK: - Header

    private var lineHeroHeader: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                directionDropdown

                if showDirectionHint && routeDirections.count > 1 {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .font(.caption)
                        Text("Appuyez sur la direction pour revenir au choix.")
                            .font(.caption.weight(.semibold))
                            .lineLimit(2)
                        Spacer(minLength: 0)
                        Button("OK") {
                            hasSeenDirectionSwitchHint = true
                            showDirectionHint = false
                        }
                        .font(.caption.bold())
                    }
                    .foregroundStyle(headerTextColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(headerTextColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 8)

            interactiveMapHeaderFooter
        }
        .background(headerColor)
        .clipShape(
            UnevenRoundedRectangle(
                topLeadingRadius: 0,
                bottomLeadingRadius: 28,
                bottomTrailingRadius: 28,
                topTrailingRadius: 0,
                style: .continuous
            )
        )
    }

    private var directionDropdown: some View {
        Button {
            openDirectionSelection()
        } label: {
            HStack(alignment: .center, spacing: 10) {
                Text(currentDirectionName)
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.black.opacity(0.88))
                    .multilineTextAlignment(.leading)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // Hauteur minimale = une ligne : évite un léger saut quand
                    // le texte passe de vide à non-vide (cas très rare).
                    .frame(minHeight: 22, alignment: .leading)
                    .contentTransition(.opacity)

                if isDirectionsLoading {
                    ProgressView()
                        .tint(Color.black.opacity(0.78))
                } else if routeDirections.count > 1 {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Color.black.opacity(0.78))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(route.color.darken(by: 0.28).opacity(0.75), lineWidth: 1)
            )
            .scaleEffect(pulseDirectionHint ? 1.045 : 1.0)
            .animation(.easeInOut(duration: 0.8).repeatCount(3, autoreverses: true), value: pulseDirectionHint)
        }
        .buttonStyle(.plain)
        .disabled(!isDirectionsLoading && routeDirections.count == 1)
    }

    private func openDirectionSelection() {
        guard !isDirectionsLoading else { return }
        if routeDirections.count > 1 {
            presentDirectionSelection()
            return
        }
        guard routeDirections.isEmpty else { return }
        Task {
            isDirectionsLoading = true
            await loadDirectionsIfNeeded()
            isDirectionsLoading = false
            if routeDirections.count > 1 {
                presentDirectionSelection()
            }
        }
    }

    private func presentDirectionSelection() {
        showDirectionHint = false
        hasSeenDirectionSwitchHint = true
        if hasDirectionPickerInStack {
            dismiss()
        } else {
            showDirectionSelection = true
        }
    }

    private func loadDirectionsIfNeeded() async {
        // Si on a déjà des directions (préchargées ou en cache), on n'appelle
        // pas le RPC. On synchronise juste le nom/sélection courante.
        if !routeDirections.isEmpty {
            syncSelectedDirectionFromList()
            triggerDirectionHintIfNeeded()
            return
        }

        do {
            let dirs = try await TimetableView.loadRouteDirections(
                networkId: route.networkId, routeId: route.routeId
            )
            let resolved = dirs.isEmpty
                ? [RouteDirection(directionId: 0, terminusNames: ["Direction 0"]), RouteDirection(directionId: 1, terminusNames: ["Direction 1"])]
                : dirs
            routeDirections = resolved
            // Cache uniquement les vraies réponses (pas les fallbacks 0/1
            // génériques) pour ne pas servir du faux ensuite.
            if !dirs.isEmpty {
                TimetableView.cacheDirections(dirs, networkId: route.networkId, routeId: route.routeId)
            }
        } catch {
            routeDirections = [RouteDirection(directionId: initialDirectionId, terminusNames: [initialDirectionName])]
        }

        syncSelectedDirectionFromList()
        // Plan interactif = flotte des 2 sens (pas seulement le sens affiché).
        vm.setLineDirectionLabels(
            routeDirections.flatMap { dir in [dir.displayName] + dir.terminusNames }
        )
        triggerDirectionHintIfNeeded()
    }

    private func syncSelectedDirectionFromList() {
        if routeDirections.contains(where: { $0.directionId == vm.directionId }) {
            selectedDirectionId = vm.directionId
            if let match = routeDirections.first(where: { $0.directionId == vm.directionId }) {
                // Même `directionId` qu’à l’ouverture : garder le libellé de la
                // navigation. Le RPC renvoie souvent une variante du nom → ça
                // créait un "saut" visuel au même moment que l’arrivée des horaires.
                if match.directionId == initialDirectionId {
                    currentDirectionName = initialDirectionName
                } else {
                    currentDirectionName = match.displayName
                }
            }
        } else if let first = routeDirections.first {
            selectedDirectionId = first.directionId
            currentDirectionName = first.displayName
        }
    }

    private func triggerDirectionHintIfNeeded() {
        if routeDirections.count > 1, !hasSeenDirectionSwitchHint {
            showDirectionHint = true
            pulseDirectionHint = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) {
                pulseDirectionHint = false
            }
        }
    }

    private var headerSection: some View {
        VStack(spacing: 8) {
            // Date + heure séparés
            HStack(spacing: 10) {
                Button { showDatePicker = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "calendar").foregroundStyle(.white).font(.subheadline)
                        Text(vm.isToday ? "Aujourd'hui" : DateFormatter.displayDate.string(from: vm.selectedDate))
                            .font(.subheadline.bold())
                            .foregroundStyle(.white)
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.75))
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(Color.black, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)

                Button { showTimePicker = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "clock").foregroundStyle(.white).font(.subheadline)
                        Text(DateFormatter.hhmmShort.string(from: vm.selectedDate))
                            .font(.system(.subheadline, design: .monospaced).weight(.bold))
                            .foregroundStyle(.white)
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.75))
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color.black, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }

            if showsFavoriteTripHeaderFooter {
                favoriteTripCard
            }

            if !vm.lineDisruptions.isEmpty {
                TimetableTrafficAccordion(
                    lineName: route.displayName,
                    disruptions: vm.lineDisruptions,
                    route: route,
                    citywayNetworkId: vm.lineDisruptionNetworkId
                )
            }

        }
    }

    /// Footer collé au bas du header : plan interactif / véhicules.
    private var interactiveMapHeaderFooter: some View {
        Button { openInteractiveMap(autoSelectVehicle: false) } label: {
            HStack(spacing: 10) {
                Image(systemName: "map.fill")
                    .font(.system(size: 15, weight: .semibold))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Plan interactif")
                        .font(.subheadline.weight(.bold))
                    Text(interactiveMapVehicleSubtitle)
                        .font(.caption2.weight(.medium))
                        .opacity(0.82)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .animation(.easeInOut(duration: 0.25), value: vm.displayedVehicleCount)
                }
                Spacer(minLength: 6)
                InteractivePlanLiveBadge(
                    count: vm.displayedVehicleCount,
                    labelColor: headerColor,
                    approximate: vm.vehiclesAreApproximate
                )
                .animation(.easeInOut(duration: 0.25), value: vm.connectedVehicleCount)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .opacity(0.7)
            }
            .foregroundStyle(headerTextColor)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Plan interactif, \(interactiveMapVehicleSubtitle)")
    }

    /// L’enregistrement d’un trajet reste distinct du raccourci de ligne de la barre supérieure.
    private var favoriteTripCard: some View {
        HStack(spacing: 0) {
            Button(action: handleFavoriteTripButtonTap) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(Color.accentColor.opacity(0.10))
                        if isFavoriteTripLoading {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: existingFavoriteTrip != nil ? "bookmark.fill" : (auth.isAuthenticated ? "bookmark" : "lock.fill"))
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .frame(width: 42, height: 42)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(existingFavoriteTrip != nil ? "Modifier le favori" : "Enregistrer ce trajet")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(existingFavoriteTrip.map { "\($0.departureStopName) → \($0.arrivalStopName)" }
                             ?? "Vos arrêts, vos jours et vos alertes")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isFavoriteTripLoading)
            .accessibilityLabel(existingFavoriteTrip != nil ? "Modifier le favori" : "Enregistrer ce trajet")
            .accessibilityHint("Choisir les arrêts, les jours et les notifications dans Mes trajets")

            if existingFavoriteTrip != nil {
                Menu {
                    Button("Retirer de Mes trajets", systemImage: "bookmark.slash", role: .destructive, action: requestFavoriteTripRemoval)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .disabled(isFavoriteTripLoading)
                .padding(.trailing, 4)
                .accessibilityLabel("Autres actions du trajet favori")
            }
        }
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.14), lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: - Trip nav bar (floating, sticky bottom)

    private var tripNavBar: some View {
        let idx = vm.currentTripIndex
        let isCancelled = vm.currentTripCancelled
        let barHeight: CGFloat = 52
        let cornerRadius: CGFloat = 20
        let canGoPrevious = idx > 0
        let canGoNext = idx < vm.trips.count - 1

        return HStack(spacing: 0) {
            Button {
                Task { await vm.selectTrip(at: idx - 1) }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(canGoPrevious ? headerTextColor : Color(.systemGray3))
                    .frame(width: 52, height: barHeight)
                    .background(
                        UnevenRoundedRectangle(
                            topLeadingRadius: cornerRadius,
                            bottomLeadingRadius: cornerRadius,
                            bottomTrailingRadius: 0,
                            topTrailingRadius: 0,
                            style: .continuous
                        )
                        .fill(canGoPrevious ? headerColor : Color(.systemGray5))
                    )
            }
            .buttonStyle(.plain)
            .disabled(!canGoPrevious)

            // Centre : uniquement l'état du véhicule (connecté / hors ligne /
            // trajet supprimé / chargement). L'heure de départ n'est plus
            // affichée — elle est déjà visible dans la timeline.
            Group {
                if vm.isLoading {
                    ProgressView()
                        .scaleEffect(1.1)
                        .frame(height: 32)
                } else if isCancelled {
                    AlternatingTripStatusNavLabel(
                        primaryText: "Trajet supprimé",
                        reason: vm.cancellationReason
                    )
                } else if vm.isCurrentTripManuallyDelayed, let delay = vm.currentTripManualDelayInfo {
                    AlternatingTripStatusNavLabel(
                        primaryText: "Retard +\(delay.delayMinutes) min",
                        reason: delay.reason ?? ""
                    )
                } else if vm.isCurrentTripFinished {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Trajet terminé")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(Color(.tertiaryLabel))
                } else if vm.isCurrentTripVehicleConnected,
                          vm.currentTripVehicle?.isApproximatePosition != true {
                    // Bus encore lié (carte / timeline) → pas « Connexion… »
                    // même si le push a > 60 s (seuil reconnect ≠ hors ligne 2 min).
                    ConnectedVehicleBadge(details: vm.currentTripVehicleDetails)
                } else if vm.hasFreshPublishedIDFMForecast {
                    Label("En ligne", systemImage: "dot.radiowaves.left.and.right")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.green)
                } else if vm.currentTripVehicle?.isApproximatePosition == true {
                    Text("Horaires théoriques")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color(.tertiaryLabel))
                } else if vm.citywayFooterShowsConnecting {
                    HStack(spacing: 5) {
                        ProgressView()
                            .scaleEffect(0.7)
                        Text("Connexion…")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(Color(.tertiaryLabel))
                } else {
                    HStack(spacing: 5) {
                        Image(systemName: "wifi.slash")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Hors ligne")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(Color(.tertiaryLabel))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: barHeight)
            .background(.regularMaterial)

            Button {
                Task { await vm.selectTrip(at: idx + 1) }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(canGoNext ? headerTextColor : Color(.systemGray3))
                    .frame(width: 52, height: barHeight)
                    .background(
                        UnevenRoundedRectangle(
                            topLeadingRadius: 0,
                            bottomLeadingRadius: 0,
                            bottomTrailingRadius: cornerRadius,
                            topTrailingRadius: cornerRadius,
                            style: .continuous
                        )
                        .fill(canGoNext ? headerColor : Color(.systemGray5))
                    )
            }
            .buttonStyle(.plain)
            .disabled(!canGoNext)
        }
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(Color(.separator).opacity(0.5), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.12), radius: 16, y: 4)
        .padding(.horizontal, 16)
        .padding(.bottom, 24)
    }

    /// Petit composant pilule (icône + texte) pour les statuts du footer : hors-ligne, hors-jour, etc.
    private func statusPill(icon: String, text: String, color: Color, pulse: Bool, inverted: Bool = false) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .bold))
            Text(text)
                .font(.system(size: 12, weight: .bold))
                .lineLimit(1)
        }
        .foregroundStyle(inverted ? .white : color)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(inverted ? color : color.opacity(0.12), in: Capsule())
        .overlay(Capsule().stroke(inverted ? color.opacity(0.5) : color.opacity(0.35), lineWidth: 0.5))
    }

}

/// Nom d'arrêt ↔ badge alterné (non desservi, terminus ou départ exceptionnel).
private struct AlternatingStopBadgeLabel: View {
    let stopName: String
    let badgeText: String
    let badgeColor: Color
    @State private var showBadge = false

    var body: some View {
        ZStack(alignment: .leading) {
            Text(stopName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color(.label))
                .lineLimit(1)
                .opacity(showBadge ? 0 : 1)

            Text(badgeText)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(badgeColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(badgeColor.opacity(0.12), in: Rectangle())
                .lineLimit(1)
                .opacity(showBadge ? 1 : 0)
        }
        .animation(.easeInOut(duration: 0.4), value: showBadge)
        .task(id: "\(stopName)|\(badgeText)") {
            showBadge = false
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { break }
                showBadge = true
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { break }
                showBadge = false
            }
        }
    }
}

private struct AlternatingStopNonServedLabel: View {
    let stopName: String

    var body: some View {
        AlternatingStopBadgeLabel(
            stopName: stopName,
            badgeText: "Non desservi",
            badgeColor: .red
        )
    }
}

/// Bandeau compact — terminus / départ exceptionnels (aligné badges timeline).
private struct ExceptionalTripItineraryBanner: View {
    let terminus: ExceptionalTerminusForTrip?
    let departure: ExceptionalDepartureForTrip?

    var body: some View {
        if terminus != nil || departure != nil {
            VStack(alignment: .leading, spacing: 8) {
                if let terminus {
                    adjustmentRow(
                        label: "Terminus exceptionnel",
                        accent: .blue,
                        from: terminus.originalTerminusName,
                        to: terminus.exceptionalTerminusName,
                        reason: terminus.reason
                    )
                }
                if terminus != nil, departure != nil {
                    Divider()
                }
                if let departure {
                    adjustmentRow(
                        label: "Nouveau départ",
                        accent: .green,
                        from: departure.originalDepartureName,
                        to: departure.exceptionalDepartureName,
                        reason: departure.reason
                    )
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private func adjustmentRow(
        label: String,
        accent: Color,
        from: String?,
        to: String?,
        reason: String?
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(accent)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(accent.opacity(0.12), in: Capsule())

            routeChangeLine(from: from, to: to)

            if let reason, !reason.isEmpty {
                Text(reason)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(.secondaryLabel))
                    .lineLimit(2)
            }
        }
    }

    @ViewBuilder
    private func routeChangeLine(from: String?, to: String?) -> some View {
        let fromText = from?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let toText = to?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if fromText.isEmpty, toText.isEmpty {
            EmptyView()
        } else {
            HStack(spacing: 5) {
                if !fromText.isEmpty {
                    Text(fromText)
                        .font(.system(size: 12))
                        .foregroundStyle(Color(.secondaryLabel))
                        .strikethrough(true, color: Color(.tertiaryLabel))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                if !fromText.isEmpty, !toText.isEmpty {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color(.tertiaryLabel))
                }
                if !toText.isEmpty {
                    Text(toText)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(.label))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
        }
    }
}

/// Libellé footer : alterne un texte principal et la raison (fondu in/out).
private struct AlternatingTripStatusNavLabel: View {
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
        .font(.system(size: 13, weight: .semibold))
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

private struct TimetableFavoriteToast: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let isSuccess: Bool
}

/// Tailles communes des boutons flottants (bus GPS + signalement).
private enum TimetableFloatingActionMetrics {
    static let diameter: CGFloat = 44
    static let iconPointSize: CGFloat = 13
    static let realtimeBadgeSize: CGFloat = 10
    /// Or Naolib / bus-connect (#e7a500).
    static let realtimeTint = Color(red: 0.906, green: 0.647, blue: 0)
}

/// Cercle vert : bus en bas à gauche, temps réel Naolib en haut à droite.
private struct VehicleLiveIconBadge: View {
    let iconType: VehicleIconType
    var circleSize: CGFloat = 22
    var iconPointSize: CGFloat = 8
    var realtimeSize: CGFloat = 8
    var pulse: Bool = false

    @State private var isPulsing = false

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.green)
                .scaleEffect(pulse && isPulsing ? 1.0 : (pulse ? 0.94 : 1.0))
                .opacity(pulse && !isPulsing ? 0.82 : 1.0)
                .animation(pulse ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true) : nil,
                           value: isPulsing)
                .onAppear { if pulse { isPulsing = true } }

            VehicleTypeIcon(
                iconType: iconType,
                size: iconPointSize,
                color: .white
            )
            .offset(x: -circleSize * 0.09, y: circleSize * 0.07)

            NaolibRealtimeIcon(
                tint: .white,
                animated: true,
                lineWidth: max(1.1, realtimeSize * 0.24)
            )
            .frame(width: realtimeSize, height: realtimeSize)
            .offset(x: circleSize * 0.16, y: -circleSize * 0.17)
        }
        .frame(width: circleSize, height: circleSize)
        .clipShape(Circle())
    }
}

// MARK: - Interactive plan live badge (header — compteur véhicules connectés)

private struct InteractivePlanLiveBadge: View {
    let count: Int
    let labelColor: Color
    /// Positions approximatives (réseau sans API véhicule) → pastille orange.
    var approximate: Bool = false

    @State private var pulse = false

    var body: some View {
        HStack(spacing: 6) {
            if count > 0 {
                Circle()
                    .fill(approximate ? Color.orange : Color.green)
                    .frame(width: 7, height: 7)
                    .scaleEffect(pulse ? 1.0 : 0.55)
                    .opacity(pulse ? 1.0 : 0.55)
                    .animation(
                        accessibilityReduceMotion ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true),
                        value: pulse
                    )
                    .onAppear { pulse = true }
            } else {
                Circle()
                    .fill(labelColor.opacity(0.35))
                    .frame(width: 7, height: 7)
            }

            Text("\(count)")
                .font(.system(.caption, design: .rounded).weight(.bold).monospacedDigit())
                .foregroundStyle(Color.black)
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.white, in: Capsule(style: .continuous))
    }

    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
}

// MARK: - Connected vehicle badge (footer — texte seul, sans icône bus)

/// Marque / modèle du véhicule connecté dans la barre trajet (alternance avec
/// « Véhicule connecté »). Point vert pulsant uniquement — pas d’icône bus ici
/// (réservée au bouton flottant).
private struct ConnectedVehicleBadge: View {
    let details: VehicleDetails?

    @State private var pulse = false
    @State private var showBrandModel = false

    private var brandModel: String? { details?.brandModelLabel }

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color.green)
                .frame(width: 7, height: 7)
                .scaleEffect(pulse ? 1.0 : 0.55)
                .opacity(pulse ? 1.0 : 0.5)
                .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: pulse)
                .onAppear { pulse = true }

            Group {
                if showBrandModel,
                   let brand = details?.brand?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !brand.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(brand)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Color(.label))
                        if let model = details?.model?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !model.isEmpty {
                            Text(model)
                                .font(.system(size: 11, weight: .regular))
                                .foregroundStyle(Color(.secondaryLabel))
                        }
                    }
                } else {
                    Text("Véhicule connecté")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(.label))
                }
            }
            .lineLimit(1)
            .transition(.opacity)
            .id(showBrandModel)
        }
        .task(id: brandModel) {
            guard brandModel != nil else {
                showBrandModel = false
                return
            }
            showBrandModel = true
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if Task.isCancelled { break }
                withAnimation(.easeInOut(duration: 0.35)) {
                    showBrandModel.toggle()
                }
            }
        }
    }
}

// MARK: - Bus indicator

/// Icône bus posée par-dessus la timeline. Cercle coloré + flèche/pointe
/// indiquant la position exacte du bus. La pointe désigne pile la position
/// précise (lerp entre les dots). Extrait de `TimetableStopRow` pour être
/// rendu une seule fois en overlay du parent au lieu d'être dupliqué dans
/// chaque rangée.
struct TimelineBusIndicator: View {
    let lineColor: Color
    let iconColor: Color
    var iconType: VehicleIconType = .bus

    static let circleSize: CGFloat = 28
    static let arrowSize: CGFloat = 6
    static var totalSize: CGFloat { circleSize + arrowSize }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle()
                    .fill(lineColor)
                    .frame(width: Self.circleSize, height: Self.circleSize)
                    .overlay(
                        Circle().stroke(Color(.systemBackground), lineWidth: 2)
                    )
                VehicleTypeIcon(
                    iconType: iconType,
                    size: 12,
                    color: iconColor
                )
            }
            Triangle()
                .fill(lineColor)
                .frame(width: 9, height: Self.arrowSize)
        }
        .shadow(color: lineColor.opacity(0.35), radius: 3)
    }
}

// MARK: - Flow layout (badges correspondances, centrés par ligne)

/// Empile les badges sur plusieurs lignes si la largeur dépasse, chaque ligne
/// est centrée (effet type bandeau / machines à sous).
private struct CenteredConnectionFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 7
    /// Si `false`, chaque ligne est alignée au **leading** (cartes arrêt) ; sinon centrée (mode hero).
    var centersRows: Bool = true

    struct Cache {
        var rows: [[Int]] = []
        var sizes: [CGSize] = []
        var rowWidths: [CGFloat] = []
        var rowHeights: [CGFloat] = []
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let maxWidth = max(proposal.width ?? 0, 1)
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        var rows: [[Int]] = []
        var row: [Int] = []
        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0

        for i in subviews.indices {
            let sz = sizes[i]
            let w = sz.width
            let extra = row.isEmpty ? w : horizontalSpacing + w
            if !row.isEmpty, rowWidth + extra > maxWidth {
                rows.append(row)
                row = []
                rowWidth = 0
                rowHeight = 0
            }
            row.append(i)
            rowWidth += row.count == 1 ? w : horizontalSpacing + w
            rowHeight = max(rowHeight, sz.height)
        }
        if !row.isEmpty { rows.append(row) }

        let rowWidths: [CGFloat] = rows.map { r in
            r.enumerated().reduce(0) { acc, pair in
                acc + sizes[pair.element].width + (pair.offset > 0 ? horizontalSpacing : 0)
            }
        }
        let rowHeights: [CGFloat] = rows.map { r in
            r.map { sizes[$0].height }.max() ?? 0
        }
        let totalH = rowHeights.reduce(0, +) + CGFloat(max(rows.count - 1, 0)) * verticalSpacing

        cache.rows = rows
        cache.sizes = sizes
        cache.rowWidths = rowWidths
        cache.rowHeights = rowHeights
        return CGSize(width: maxWidth, height: totalH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        var y = bounds.minY
        for r in cache.rows.indices {
            let row = cache.rows[r]
            let rowW = cache.rowWidths[r]
            let rowH = cache.rowHeights[r]
            var x = centersRows ? (bounds.midX - rowW / 2) : bounds.minX
            for (j, idx) in row.enumerated() {
                if j > 0 { x += horizontalSpacing }
                let sz = cache.sizes[idx]
                subviews[idx].place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: sz.width, height: sz.height)
                )
                x += sz.width
            }
            y += rowH + verticalSpacing
        }
    }
}

// MARK: - Stop row (timeline)

struct TimetableStopRow: View {
    /// Index de l'arrêt dans `vm.stopTimes` — sert à reporter la position Y
    /// du dot au parent via `StopDotYKey`.
    let stopIndex: Int
    let stop: StopTimeEntry
    let cityLabel: String?
    let route: BusRoute
    let isFirst: Bool
    let isLast: Bool
    let isToday: Bool
    let isPassed: Bool
    let isNext: Bool
    /// Bus physiquement présent à CET arrêt (selon GPS / GTFS-RT). Sert
    /// uniquement à highlighter la bordure du card. Le placement de l'icône
    /// bus est géré par le parent.
    let isBusAtStop: Bool
    let delayMinutes: Int?   // nil = trip annulé
    let isVehicleConnected: Bool
    let distanceRemainingText: String?
    let isCancelled: Bool
    /// Arrêt non desservi (suppression admin ou terminus/départ exceptionnel).
    let isSkipped: Bool
    let isExceptionalTerminus: Bool
    let isExceptionalDeparture: Bool
    let connections: [StopConnectionLine]
    let userReportSummary: TripStopReportSummary?
    /// Largeur de la colonne d'heure partagée par toutes les rangées du trajet
    /// pour garantir l'alignement vertical du trait timeline. Calculée par le
    /// parent (`TimetableView.sharedTimeColumnWidth`).
    let timeColumnWidth: CGFloat

    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    /// Carte « à l’arrêt » : `false` = nom de l’arrêt, `true` = correspondances (alternance).
    @State private var atStopShowConnections = false
    /// Animation « jackpot » : index du dernier badge « tombé » (-1 = aucun).
    @State private var jackpotLitIndex: Int = -1
    @State private var jackpotWaveID: UInt = 0

    private var lineColor: Color { route.color.darken(by: 0.16) }
    private var darkLineColor: Color { lineColor.darken(by: 0.12) }
    private static let connectionBadgesMaxShown = 6
    private var hasRealtimeDelay: Bool { delayMinutes != nil }
    /// Icône Naolib uniquement si véhicule connecté, arrêt à venir, horaire temps réel.
    private var showsRealtimeIcon: Bool {
        isToday && !isCancelled && !isSkipped && !isPassed && isVehicleConnected && delayMinutes != nil
    }
    private var isNonServed: Bool { isCancelled || isSkipped }
    /// Stop déjà desservi par le bus (= heure dépassée ou séquence < véhicule).
    /// On garde dim même si l'icône bus est sur le segment descendant car
    /// visuellement le bus a "quitté" l'arrêt précédent.
    private var isPastDimmed: Bool { isPassed }
    private var timeTopPadding: CGFloat {
        let base: CGFloat
        if isNonServed {
            base = 12
        } else if let delay = delayMinutes, delay != 0 {
            base = 6
        } else {
            base = 16
        }
        // Les terminus (premier/dernier) ont un point plus grand, on descend l'heure.
        let terminalAdjustment: CGFloat = (isFirst || isLast) ? 5 : 0
        return base + terminalAdjustment
    }

    var body: some View {
        HStack(alignment: .top, spacing: 2) {
            timeColumn
                .frame(width: timeColumnWidth, alignment: .trailing)
                .padding(.top, timeTopPadding)
                .padding(.trailing, 6)

            dotColumn

            VStack(alignment: .leading, spacing: 4) {
                stopCard
                if let userReportSummary, userReportSummary.totalReports > 0 {
                    UserReportTimelineBadge(summary: userReportSummary)
                }
            }
            .padding(.leading, 10)
            .padding(.top, 4)
            .padding(.bottom, isLast ? 0 : 4)
            .opacity(isPastDimmed ? 0.4 : 1)
        }
    }

    // MARK: Time column

    @ViewBuilder private var timeColumn: some View {
        if isNonServed {
            Text(stop.displayTime)
                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                .strikethrough(true, color: Color(red: 1, green: 0.18, blue: 0.18))
                .foregroundStyle(Color(red: 1, green: 0.18, blue: 0.18))
        } else if let delay = delayMinutes {
            VStack(alignment: .trailing, spacing: 2) {
                // Vert « à l'heure » uniquement si le véhicule est connecté.
                // Hors ligne (trajet en cours sans bus) : horaires en noir ;
                // retard/avance restent colorés.
                if delay != 0 {
                    Text(stop.displayTimeWithDelay(delay: delay))
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                        .foregroundStyle(delay > 0 ? Color.red : Color.orange)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .contentTransition(.numericText(countsDown: delay > 0))
                    Text(stop.displayTime)
                        .font(.system(size: 11, design: .monospaced))
                        .strikethrough()
                        .foregroundStyle(Color(.tertiaryLabel))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    statusBadge(for: delay)
                } else if isVehicleConnected {
                    Text(stop.displayTime)
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color.green)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .contentTransition(.numericText(countsDown: false))
                } else {
                    Text(stop.displayTime)
                        .font(.system(size: 14, weight: isNext ? .black : .semibold, design: .monospaced))
                        .foregroundStyle(Color(.label))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .contentTransition(.numericText(countsDown: false))
                }
            }
            .padding(.trailing, showsRealtimeIcon ? 12 : 0)
            .overlay(alignment: .topTrailing) {
                if showsRealtimeIcon {
                    NaolibRealtimeIcon(
                        tint: TimetableFloatingActionMetrics.realtimeTint,
                        animated: true,
                        lineWidth: 1.6
                    )
                    .frame(width: 10, height: 10)
                    .offset(x: 3, y: -1)
                }
            }
            .opacity(isPastDimmed ? 0.45 : 1)
            .animation(.spring(duration: 0.4), value: delay)
        } else {
            Text(stop.displayTime)
                .font(.system(size: 14, weight: isNext ? .black : .semibold, design: .monospaced))
                .foregroundStyle(isPassed ? Color(.tertiaryLabel) : Color(.label))
                .opacity(isPastDimmed ? 0.55 : 1)
        }
    }

    private func statusBadge(for delay: Int) -> some View {
        let label: String
        let bg: Color
        let fg: Color
        if delay > 0 {
            label = "+\(delay) min"
            bg = Color.red.opacity(0.12)
            fg = Color.red
        } else if delay < 0 {
            label = "\(delay) min"
            bg = Color.orange.opacity(0.15)
            fg = Color.orange
        } else {
            label = "À l'heure"
            bg = Color.green.opacity(0.15)
            fg = Color.green
        }
        return Text(label)
            .font(.system(size: 10, weight: .bold))
            .contentTransition(.numericText(countsDown: delay > 0))
            .animation(.spring(duration: 0.4), value: delay)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(bg, in: Rectangle())
            .foregroundStyle(fg)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: Dot column

    /// Colonne de 32 pt de large contenant uniquement le dot, posé à la
    /// même position verticale que dans l'ancienne timeline (y = 20 +
    /// dotSize/2 depuis le haut de la rangée) pour que les heures restent
    /// alignées avec les points. Le dot reporte son centre Y au parent via
    /// `StopDotYKey` (coord. space "timeline") pour que ce dernier puisse
    /// dessiner le trait continu pile entre les points et positionner
    /// l'icône bus à la bonne hauteur.
    private var dotColumn: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 20)
            dot
                .background {
                    StopDotYMeasurement(stopIndex: stopIndex)
                }
            Spacer(minLength: 0)
        }
        .frame(width: 32)
        .frame(minHeight: stopCardContentMinHeight)
    }

    private var dotSize: CGFloat { (isFirst || isLast) ? 16 : 12 }
    private var stopCardMinHeight: CGFloat { 56 }
    private var stopCardContentMinHeight: CGFloat { stopCardMinHeight }
    /// Zone nom ↔ correspondances : hauteur fixe pour que la carte ne change pas au fil de l’alternance.
    private var atStopDetailsSlotHeight: CGFloat { 36 }

    private var dot: some View {
        // Passé : disque plein de la couleur de la ligne (continuité visuelle
        // avec le trait coloré qui passe dessous). Non passé : disque blanc
        // avec contour darken-ligne. Le premier et dernier arrêts gardent un
        // trait plus épais pour rester visuellement marqués.
        let passed = isPassed && isToday
        let fill: Color = passed ? lineColor : Color(.systemBackground)
        let strokeColor: Color = Color(.label).opacity(0.75)
        let strokeWidth: CGFloat = (isFirst || isLast) ? 4 : 3
        return Circle()
            .fill(fill)
            .frame(width: dotSize, height: dotSize)
            .overlay(
                Circle().stroke(strokeColor, lineWidth: strokeWidth)
            )
            .overlay {
                if isNonServed {
                    Image(systemName: "exclamationmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(Color.white, Color(red: 1, green: 0.18, blue: 0.18))
                        .font(.system(size: dotSize + 6))
                        .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
                }
            }
    }

    // MARK: Stop card

    /// Signature stable des correspondances : fait redémarrer la tâche d’alternance
    /// quand `connectionsByStopId` se remplit après le 1er frame (sinon la tâche
    /// sortait sur `connections.isEmpty` et ne se relançait jamais correctement).
    private var connectionsRouteSignature: String {
        connections.map(\.routeId).sorted().joined(separator: "|")
    }

    /// Id de tâche : inclut la signature des lignes pour relancer l’animation quand les correspondances arrivent du réseau.
    private var atStopAlternationTaskId: String {
        if !isBusAtStop { return "idle-\(stop.id)" }
        return "alt-\(stop.id)|\(connectionsRouteSignature)"
    }

    private func runAtStopAlternationLoop() async {
        if !isBusAtStop {
            await MainActor.run { atStopShowConnections = false }
            return
        }
        if accessibilityReduceMotion {
            await MainActor.run { atStopShowConnections = false }
            // Même alternance visuelle, sans animation de transition.
        }
        // Pas encore de correspondances : cette invocation s’arrête ; une nouvelle
        // tâche repartira quand `atStopAlternationTaskId` changera (signature non vide).
        if connections.isEmpty {
            await MainActor.run { atStopShowConnections = false }
            return
        }

        await MainActor.run { atStopShowConnections = false }
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            if Task.isCancelled { break }
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.42)) {
                    atStopShowConnections.toggle()
                }
            }
        }
    }

    private func jackpotBadgeLit(_ index: Int) -> Bool {
        accessibilityReduceMotion || jackpotLitIndex >= index
    }

    private func cancelJackpotWave() {
        jackpotWaveID += 1
        jackpotLitIndex = -1
    }

    /// Badges qui s’affichent un par un avec un ressort (effet bandit manchot).
    private func triggerJackpotWave() {
        if accessibilityReduceMotion {
            jackpotLitIndex = 1_000
            return
        }
        jackpotWaveID += 1
        let wave = jackpotWaveID
        jackpotLitIndex = -1
        let n = connectionBadgesJackpotStepCount
        Task {
            for i in 0..<n {
                try? await Task.sleep(nanoseconds: 40_000_000)
                guard wave == jackpotWaveID else { return }
                await MainActor.run {
                    guard wave == jackpotWaveID else { return }
                    withAnimation(.interpolatingSpring(stiffness: 520, damping: 15)) {
                        jackpotLitIndex = i
                    }
                }
            }
        }
    }

    private func handleStaticConnectionsAppear() {
        if accessibilityReduceMotion {
            jackpotLitIndex = 1_000
        } else {
            triggerJackpotWave()
        }
    }

    private var stopCard: some View {
        Group {
            if isBusAtStop {
                atStopHeroCard
            } else {
                normalStopCardBody
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: stopCardContentMinHeight, alignment: .topLeading)
        .background(cardBackgroundColor, in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            if isNonServed {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color(red: 1, green: 0.18, blue: 0.18).opacity(0.45), lineWidth: 1)
            }
        }
        .animation(.spring(response: 0.5, dampingFraction: 0.82), value: isBusAtStop)
        .task(id: atStopAlternationTaskId) {
            await runAtStopAlternationLoop()
        }
    }

    /// Carte quand le bus est à l’arrêt : alternance nom / lignes dans une zone à hauteur fixe (comme les cartes habituelles).
    @ViewBuilder
    private var atStopHeroCard: some View {
        VStack(alignment: .center, spacing: 4) {
            Text("à l'arrêt")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(lineColor.readableTextColor)
                .tracking(0.3)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .frame(minWidth: 44)
                .background(lineColor, in: Rectangle())

            Group {
                if connections.isEmpty {
                    atStopNameBlock
                } else {
                    ZStack(alignment: .top) {
                        if atStopShowConnections {
                            atStopConnectionsBlock
                                .transition(.opacity.combined(with: .scale(scale: 0.98)))
                        } else {
                            atStopNameBlock
                                .transition(.opacity.combined(with: .scale(scale: 0.98)))
                        }
                    }
                    .animation(accessibilityReduceMotion ? nil : .easeInOut(duration: 0.42), value: atStopShowConnections)
                    .onChange(of: atStopShowConnections) { new in
                        if new {
                            triggerJackpotWave()
                        } else {
                            cancelJackpotWave()
                        }
                    }
                }
            }
            .frame(height: atStopDetailsSlotHeight, alignment: .top)
            .frame(maxWidth: .infinity)
            .clipped()
            .accessibilityElement(children: .combine)
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }

    /// Libellé singulier / pluriel selon `connections.count`.
    private var connectionsHeroHeading: String {
        connections.count == 1 ? "Connexion avec la ligne :" : "Connexion avec les lignes :"
    }

    private var atStopNameBlock: some View {
        VStack(alignment: .center, spacing: 2) {
            Text(stop.displayName)
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundStyle(Color(.label))
                .multilineTextAlignment(.center)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .transition(.opacity.combined(with: .scale(scale: 0.98)))

            if let city = cityLabel, !city.isEmpty, city != stop.displayName {
                Text(city)
                    .font(.system(size: 10.5).italic())
                    .foregroundStyle(Color(.tertiaryLabel))
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// Bloc correspondances (carte **À L’ARRÊT**) — même compacité que `normalStopCardBody` (max 6 badges + « +N »).
    private var atStopConnectionsBlock: some View {
        VStack(alignment: .center, spacing: 2) {
            Text(connectionsHeroHeading)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(Color(.secondaryLabel))
                .multilineTextAlignment(.center)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity)

            connectionBadgesRow(centered: true, animateJackpot: true)
        }
        .frame(maxWidth: .infinity)
        .transition(.opacity.combined(with: .scale(scale: 0.98)))
        .onAppear { handleStaticConnectionsAppear() }
    }

    private var connectionBadgesExtraCount: Int {
        max(0, connections.count - Self.connectionBadgesMaxShown)
    }

    /// Nombre d’étapes jackpot : lignes affichées + pastille « +N » le cas échéant.
    private var connectionBadgesJackpotStepCount: Int {
        min(Self.connectionBadgesMaxShown, connections.count) + (connectionBadgesExtraCount > 0 ? 1 : 0)
    }

    @ViewBuilder
    private func connectionBadgesRow(centered: Bool, animateJackpot: Bool) -> some View {
        let shown = Array(connections.prefix(Self.connectionBadgesMaxShown))
        let extraCount = connectionBadgesExtraCount
        let plusBadgeIndex = shown.count

        CenteredConnectionFlowLayout(horizontalSpacing: 4, verticalSpacing: 5, centersRows: centered) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { pair in
                let idx = pair.offset
                let c = pair.element
                connectionBadgeChip(
                    text: c.displayName,
                    textColor: c.badgeTextColor,
                    background: c.badgeColor,
                    jackpotIndex: idx,
                    animateJackpot: animateJackpot
                )
            }
            if extraCount > 0 {
                connectionBadgeChip(
                    text: "+\(extraCount)",
                    textColor: Color(.secondaryLabel),
                    background: Color(.systemGray5),
                    jackpotIndex: plusBadgeIndex,
                    animateJackpot: animateJackpot,
                    bold: true
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
    }

    private func connectionBadgeChip(
        text: String,
        textColor: Color,
        background: Color,
        jackpotIndex: Int,
        animateJackpot: Bool,
        bold: Bool = false
    ) -> some View {
        Text(text)
            .font(.system(size: 10, weight: bold ? .bold : .semibold, design: .rounded))
            .foregroundStyle(textColor)
            .padding(.horizontal, bold ? 6 : 5)
            .padding(.vertical, 1)
            .background(background, in: Rectangle())
            .fixedSize()
            .scaleEffect(animateJackpot && !jackpotBadgeLit(jackpotIndex) ? 0.2 : 1)
            .opacity(animateJackpot && !jackpotBadgeLit(jackpotIndex) ? 0 : 1)
            .offset(y: animateJackpot && !jackpotBadgeLit(jackpotIndex) ? 5 : 0)
            .animation(animateJackpot ? .interpolatingSpring(stiffness: 520, damping: 15) : nil, value: jackpotLitIndex)
    }

    /// Contenu habituel de la carte (hors mode à l’arrêt), réaffiché avec l’animation du `Group` parent.
    @ViewBuilder
    private var normalStopCardBody: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                if isExceptionalDeparture {
                    AlternatingStopBadgeLabel(
                        stopName: stop.displayName,
                        badgeText: "Nouveau départ",
                        badgeColor: .green
                    )
                } else if isExceptionalTerminus {
                    AlternatingStopBadgeLabel(
                        stopName: stop.displayName,
                        badgeText: "Terminus exceptionnel",
                        badgeColor: .blue
                    )
                } else if isNonServed {
                    AlternatingStopNonServedLabel(stopName: stop.displayName)
                } else {
                    Text(stop.displayName)
                        .font(.system(size: 14, weight: (isFirst || isLast || isNext) ? .bold : .semibold))
                        .foregroundStyle(Color(.label))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .minimumScaleFactor(0.7)
                }

                if let city = cityLabel, !city.isEmpty, city != stop.displayName {
                    Text(city)
                        .font(.system(size: 10.5).italic())
                        .foregroundStyle(Color(.tertiaryLabel))
                        .lineLimit(1)
                }

                if !connections.isEmpty {
                    connectionBadgesRow(centered: false, animateJackpot: false)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if isVehicleConnected, let distanceRemainingText, !isPassed, !isNonServed,
               let (dValue, dUnit) = Self.parseDistance(distanceRemainingText) {
                VStack(alignment: .trailing, spacing: -1) {
                    Text(dValue)
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundStyle(Color(.label))
                        .lineLimit(1)
                        .contentTransition(.numericText(countsDown: true))
                    Text(dUnit)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color(.secondaryLabel))
                        .lineLimit(1)
                        .contentTransition(.interpolate)
                }
                .fixedSize()
                .animation(.spring(duration: 0.4), value: distanceRemainingText)
            }
        }
    }

    // Décompose "103 m" → ("103", "mètres") ou "1.2 km" → ("1.2", "km")
    static func parseDistance(_ text: String) -> (value: String, unit: String)? {
        let parts = text.components(separatedBy: " ")
        guard parts.count == 2 else { return nil }
        let unit = parts[1] == "m" ? "mètres" : parts[1]
        return (parts[0], unit)
    }

    private var cardBackgroundColor: Color {
        if isNonServed { return Color.red.opacity(0.08) }
        if let delay = delayMinutes {
            if isVehicleConnected {
                if delay > 0 { return Color.red.opacity(0.05) }
                if delay < 0 { return Color.orange.opacity(0.06) }
                return Color.green.opacity(0.06)
            }
            // Hors ligne : pas de surbrillance verte « à l'heure », mais retard/avance toujours lisibles.
            if delay > 0 { return Color.red.opacity(0.05) }
            if delay < 0 { return Color.orange.opacity(0.06) }
        }
        if isBusAtStop && isToday { return lineColor.opacity(0.11) }
        if isNext && isToday && !isFirst { return lineColor.opacity(0.06) }
        return Color(.secondarySystemGroupedBackground).opacity(isPassed ? 0 : 1)
    }

}

// MARK: - Triangle shape

struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

struct StopQuickInfoSheet: View {
    let stop: StopTimeEntry
    let cityLabel: String?
    let route: BusRoute
    let selectedDate: Date
    let onOpenMap: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var departures: [StopPopupDeparture] = []
    @State private var isLoading = false
    @State private var departureError: String?
    @State private var departureLoadGeneration = 0

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(stop.displayName)
                        .font(.headline.bold())
                    if let city = cityLabel, !city.isEmpty, city != stop.displayName {
                        Text(city)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Label(stop.displayTime, systemImage: "clock.fill")
                            .font(.subheadline.bold())
                            .foregroundStyle(.primary)
                        Spacer()
                    }

                    if let departureError {
                        Text(departureError).font(.caption).foregroundStyle(.secondary)
                    } else if isLoading {
                        ProgressView()
                            .scaleEffect(0.9)
                    } else if departures.isEmpty {
                        Text("Aucun prochain départ")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 6) {
                            ForEach(departures.prefix(3)) { dep in
                                HStack(spacing: 6) {
                                    Text(dep.lineName)
                                        .font(.caption2.bold())
                                        .foregroundStyle(dep.badgeTextColor)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(dep.badgeColor, in: Rectangle())
                                    Text(dep.time)
                                        .font(.caption.bold())
                                        .foregroundStyle(.primary)
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(route.color.darken(by: 0.16).opacity(0.65), lineWidth: 1)
                                )
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(10)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(route.color.darken(by: 0.16).opacity(0.75), lineWidth: 1)
                )

                HStack(spacing: 10) {
                    Button("Fermer") { dismiss() }
                        .frame(maxWidth: .infinity)
                        .buttonStyle(.bordered)

                    Button {
                        dismiss()
                        onOpenMap()
                    } label: {
                        Label("Voir sur la map", systemImage: "map")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(route.color)
                }
                .padding(.top, 4)
            }
            .padding()
            .navigationTitle("Arrêt")
            .navigationBarTitleDisplayMode(.inline)
        }
        .task { await loadNextDepartures() }
        .onReceive(NotificationCenter.default.publisher(for: .gtfsPublishedDataDidChange)) { event in
            guard (event.object as? String) == nil || event.object as? String == route.networkId else { return }
            Task { await loadNextDepartures() }
        }
    }

    private func loadNextDepartures() async {
        guard let stopId = stop.stopId else { return }
        departureLoadGeneration &+= 1
        let generation = departureLoadGeneration
        isLoading = true
        departureError = nil
        defer { if generation == departureLoadGeneration { isLoading = false } }
        do {
            if try await GTFSAppSource.resolve(networkId: route.networkId) {
                let published = try await loadPublishedNextDepartures(stopId: stopId)
                guard !Task.isCancelled, generation == departureLoadGeneration else { return }
                departures = published
                return
            }
        } catch {
            guard generation == departureLoadGeneration else { return }
            departures = []
            departureError = "Horaires momentanément indisponibles"
            return
        }

        let timeStr = DateFormatter.hhmmss.string(from: selectedDate)

        if await BusScheduleService.shared.supportsStorage(networkId: route.networkId) {
            do {
                let rows = try await BusScheduleService.shared.fetchResolvedDepartures(
                    networkId: route.networkId,
                    stopIds: [stopId],
                    primaryStopId: stopId,
                    date: selectedDate,
                    startTime: timeStr,
                    includeOvernightFromPreviousDay: Calendar.current.isDateInToday(selectedDate),
                    screen: "TimetableView.popup"
                )
                departures = rows.prefix(3).map { row in
                    let d = row.departure
                    let line = (d.routeShortName?.isEmpty == false)
                        ? (d.routeShortName ?? d.routeId)
                        : d.routeId
                    return StopPopupDeparture(
                        lineName: line,
                        time: formatClock(d.departureTime),
                        routeColorHex: d.routeColor
                    )
                }
            } catch {
                departures = []
            }
            return
        }

        struct StopScheduleTripRow: Decodable {
            let departureTime: String?
            let routeShortName: String?
            let routeId: String?
            let routeColor: String?
            let routeType: Int?
        }

        do {
            BusScheduleDiagnostics.record(networkId: route.networkId, source: .postgres, screen: "TimetableView.popup")
            let dateStr = DateFormatter.yyyyMMdd.string(from: selectedDate)
            let dayOfWeek = Calendar.current.component(.weekday, from: selectedDate) - 1

            let rows: [StopScheduleTripRow] = try await SupabaseService.shared.rpc(
                "stop_schedule_get_trips",
                params: [
                    "p_network_id": route.networkId,
                    "p_stop_ids": [stopId],
                    "p_current_time": timeStr,
                    "p_current_date": dateStr,
                    "p_day_of_week": dayOfWeek
                ]
            )

            departures = rows
                .filter { $0.routeType != 715 }
                .compactMap { row in
                    guard let departureTime = row.departureTime else { return nil }
                    let line = (row.routeShortName?.isEmpty == false)
                        ? (row.routeShortName ?? row.routeId ?? "?")
                        : (row.routeId ?? "?")
                    return StopPopupDeparture(
                        lineName: line,
                        time: formatClock(departureTime),
                        routeColorHex: row.routeColor
                    )
                }
                .sorted { $0.time < $1.time }
                .prefix(3)
                .map { $0 }
        } catch {
            departures = []
        }
    }

    /// Small board shares exact service-day identities with the full stop board.
    private func loadPublishedNextDepartures(stopId: String) async throws -> [StopPopupDeparture] {
        let manifest = try await GTFSAppDataService.shared.manifest(networkId: route.networkId)
        var feedCalendar = Calendar(identifier: .gregorian)
        feedCalendar.timeZone = TimeZone(identifier: manifest.timezone) ?? TimeZone(secondsFromGMT: 0)!
        let civil = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: selectedDate)
        guard let threshold = feedCalendar.date(from: civil) else { return [] }
        let clock = DateFormatter()
        clock.timeZone = feedCalendar.timeZone
        clock.dateFormat = "HH:mm"
        var result: [(Date, StopPopupDeparture)] = []
        for offset in [-1, 0, 1] {
            guard let day = Calendar.current.date(byAdding: .day, value: offset, to: selectedDate) else { continue }
            let serviceDate = GTFSAppSource.serviceDateString(on: day)
            let rows = try await GTFSAppDataService.shared.departures(networkId: route.networkId, stopIds: [stopId],
                serviceDate: serviceDate, from: offset == -1 ? "24:00:00" : "00:00:00")
            guard !rows.isEmpty else { continue }
            async let cancelled: [CancelledTrip] = SupabaseService.shared.fetch(from: "cancelled_trips",
                query: ["network_id": "eq.\(route.networkId)", "cancellation_date": "eq.\(serviceDate)"], select: "trip_id,reason")
            async let delayed: [DelayedTrip] = SupabaseService.shared.fetch(from: "delayed_trips",
                query: ["network_id": "eq.\(route.networkId)", "delay_date": "eq.\(serviceDate)"], select: "trip_id,delay_minutes,reason")
            async let suppressed: [ManualStopSuppression] = SupabaseService.shared.fetch(from: "manual_stop_suppressions",
                query: ["network_id": "eq.\(route.networkId)", "date_from": "lte.\(serviceDate)", "date_to": "gte.\(serviceDate)"],
                select: "id,network_id,trip_id,stop_id,stop_sequence,date_from,date_to,reason,description,affected_stops_names")
            let (cancellations, delays, suppressions) = try await (cancelled, delayed, suppressed)
            for row in rows where row.routeType != 715 && row.stopId == stopId {
                guard !cancellations.contains(where: { $0.tripId == row.tripId }),
                      !suppressions.contains(where: { $0.tripId == row.tripId && $0.stopId == row.stopId
                        && ($0.stopSequence == nil || $0.stopSequence == row.stopSequence) }),
                      let scheduled = GTFSAppSource.dateFromGTFS(row.departureTime, on: day, timeZone: manifest.timezone) else { continue }
                let delay = delays.first { $0.tripId == row.tripId }?.delayMinutes ?? 0
                let date = scheduled.addingTimeInterval(Double(delay * 60))
                guard date >= threshold else { continue }
                result.append((date, StopPopupDeparture(lineName: row.routeShortName ?? row.routeId,
                    time: clock.string(from: date), routeColorHex: row.routeColor)))
            }
        }
        return result.sorted { $0.0 < $1.0 }.prefix(3).map(\.1)
    }

    private func formatClock(_ value: String) -> String {
        let parts = value.split(separator: ":")
        guard parts.count >= 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return value }
        return String(format: "%02d:%02d", h % 24, m)
    }
}

struct StopPopupDeparture: Identifiable, Hashable {
    let id = UUID()
    let lineName: String
    let time: String
    let routeColorHex: String?

    var badgeColor: Color {
        guard let routeColorHex, !routeColorHex.isEmpty else { return .blue }
        return (Color(hex: routeColorHex) ?? .blue).darken(by: 0.16).opacity(0.9)
    }

    var badgeTextColor: Color {
        badgeColor.readableTextColor
    }
}

// MARK: - Date picker sheet

struct DatePickerSheet: View {
    @Binding var selectedDate: Date
    let route: BusRoute
    var dismissOnSelect: Bool = false
    var showsTime: Bool = false
    var explicitTime: Binding<Bool>? = nil
    let onApply: () -> Void
    let onClose: () -> Void
    @State private var canDismissOnChange = false
    @State private var timeTouched = false
    @State private var lastObservedDate: Date?

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                DatePicker("", selection: $selectedDate, in: Calendar.current.startOfDay(for: Date())..., displayedComponents: [.date])
                    .datePickerStyle(.graphical)
                    .tint(route.color)
                    .padding(.horizontal)
                if showsTime {
                    Divider().padding(.horizontal)
                    HStack {
                        Label("Heure", systemImage: "clock")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        DatePicker("", selection: $selectedDate, displayedComponents: [.hourAndMinute])
                            .labelsHidden()
                            .tint(route.color)
                    }
                    .padding(.horizontal)
                    Text("Les courses sont affichées à partir de cette heure.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                }
                Button {
                    selectedDate = Date()
                    timeTouched = false
                    explicitTime?.wrappedValue = false
                    onApply()
                    if dismissOnSelect || showsTime { onClose() }
                } label: {
                    Label(showsTime ? "Maintenant" : "Aujourd'hui", systemImage: showsTime ? "clock.arrow.circlepath" : "calendar.badge.clock")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(route.color)
                .padding(.horizontal)
            }
            .navigationTitle(showsTime ? "Date et heure" : "Choisir la date")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { onClose() }
                }
                if showsTime {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Valider") {
                            if timeTouched { explicitTime?.wrappedValue = true }
                            onApply()
                            onClose()
                        }
                        .fontWeight(.semibold)
                    }
                }
            }
        }
        .onAppear {
            canDismissOnChange = false
            timeTouched = false
            lastObservedDate = selectedDate
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                canDismissOnChange = true
            }
        }
        .onChange(of: selectedDate) { new in
            if showsTime {
                if let last = lastObservedDate {
                    let cal = Calendar.current
                    let previous = cal.dateComponents([.hour, .minute], from: last)
                    let next = cal.dateComponents([.hour, .minute], from: new)
                    if previous.hour != next.hour || previous.minute != next.minute {
                        timeTouched = true
                    }
                }
                lastObservedDate = new
                return
            }
            onApply()
            if dismissOnSelect, canDismissOnChange {
                onClose()
            }
        }
    }
}

// MARK: - Time picker sheet

struct TimePickerSheet: View {
    @Binding var selectedDate: Date
    let route: BusRoute
    let onApply: () -> Void
    let onClose: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                DatePicker("", selection: $selectedDate, displayedComponents: [.hourAndMinute])
                    .datePickerStyle(.wheel)
                    .labelsHidden()
                    .tint(route.color)
                    .frame(maxWidth: .infinity)

                Button {
                    // Garder la même date mais mettre l'heure actuelle
                    let now = Date()
                    let calendar = Calendar.current
                    var comps = calendar.dateComponents([.year, .month, .day], from: selectedDate)
                    comps.hour = calendar.component(.hour, from: now)
                    comps.minute = calendar.component(.minute, from: now)
                    selectedDate = calendar.date(from: comps) ?? now
                    onApply()
                } label: {
                    Label("Heure actuelle", systemImage: "clock.arrow.circlepath")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(route.color)
                .padding(.horizontal)
            }
            .padding(.top, 8)
            .navigationTitle("Choisir l'heure")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { onClose() }
                }
            }
        }
        .onChange(of: selectedDate) { _ in
            onApply()
        }
    }
}

// MARK: - StopTimeEntry helpers

extension StopTimeEntry {
    func displayTimeWithDelay(delay: Int) -> String {
        guard delay != 0 else { return displayTime }
        let t = departureTime ?? arrivalTime ?? ""
        let parts = t.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return displayTime }
        let total = parts[0] * 60 + parts[1] + delay
        return String(format: "%02d:%02d", (total / 60) % 24, total % 60)
    }
    func departureDateWithDelay(delay: Int) -> Date? {
        departureDate(referenceDate: Date())?.addingTimeInterval(Double(delay * 60))
    }
}

struct StopConnectionLine: Identifiable, Hashable {
    var id: String {
        if let networkId, !networkId.isEmpty { return "\(networkId)|\(routeId)" }
        return routeId
    }
    let routeId: String
    var networkId: String? = nil
    let displayName: String
    let routeColorHex: String?

    var badgeColor: Color {
        guard let routeColorHex, !routeColorHex.isEmpty else { return .blue }
        return (Color(hex: routeColorHex) ?? .blue).darken(by: 0.16).opacity(0.9)
    }

    var badgeTextColor: Color {
        return badgeColor.readableTextColor
    }
}

// MARK: - ViewModel

@MainActor
final class TimetableViewModel: ObservableObject {
    /// Avance max toleree sur l'horaire (aligne sur `CitywaySDHTimelineAnchor`).
    static let scheduleAheadTolerance: TimeInterval = 180
    /// Heure annoncee deja depassee de plus de 2 min → prevision perimee
    /// (en deca, un simple temps d'arret au poteau ne doit pas repeindre le badge).
    static let announcedTimeStaleTolerance: TimeInterval = 120
    /// Duree pendant laquelle le plancher anti-recul de la timeline resiste a une
    /// position GPS situee en arriere (le temps qu'un demi-tour de ligne passe).
    static let timelineFloorReleaseSeconds: TimeInterval = 120

    let route: BusRoute
    @Published var directionId: Int

    @Published var selectedDate: Date = Date()
    @Published private(set) var now: Date = Date()
    @Published var trips: [AvailableTrip] = [] {
        didSet {
            guard let oldDay = oldValue[safe: currentTripIndex]?.gtfsServiceDate,
                  let newDay = trips[safe: currentTripIndex]?.gtfsServiceDate,
                  GTFSAppSource.serviceDateString(on: oldDay) != GTFSAppSource.serviceDateString(on: newDay) else { return }
            realtimeStatusGeneration += 1
            tripSourceSnapshot = nil
            cancelledTrips = [:]
            delayedTrips = [:]
            manualStopSuppressionLookup = [:]
        }
    }
    @Published var currentTripIndex: Int = 0 {
        didSet {
            guard oldValue != currentTripIndex else { return }
            tripSourceSnapshot = nil
            let oldDay = trips[safe: oldValue]?.gtfsServiceDate ?? selectedDate
            if GTFSAppSource.serviceDateString(on: oldDay) != GTFSAppSource.serviceDateString(on: currentServiceDate) {
                realtimeStatusGeneration += 1
                cancelledTrips = [:]
                delayedTrips = [:]
                manualStopSuppressionLookup = [:]
                exceptionalTerminus = nil
                exceptionalDeparture = nil
                stopExceptionalFlags = []
            }
        }
    }
    /// `true` dès que l'utilisateur navigue manuellement entre trajets : on cesse
    /// alors de réajuster automatiquement la sélection (ex. avancer quand un trajet
    /// se termine), pour ne pas le déplacer pendant qu'il consulte un autre trajet.
    private var userDidSelectTrip = false
    @Published var stopTimes: [StopTimeEntry] = [] {
        didSet {
            stopsGeneration &+= 1
            invalidateTimelineTickCaches()
        }
    }
    @Published var connectionsByStopId: [String: [StopConnectionLine]] = [:]
    @Published var cancelledTrips: [String: String] = [:]
    @Published var delayedTrips: [String: DelayedTrip] = [:]
    /// Suppressions manuelles d'arrêts (`manual_stop_suppressions`) — clés `trip-stop` / `trip-stop-seq`.
    @Published private(set) var manualStopSuppressionLookup: [String: ManualStopSuppressionInfo] = [:]
    @Published private(set) var exceptionalTerminus: ExceptionalTerminusForTrip?
    @Published private(set) var exceptionalDeparture: ExceptionalDepartureForTrip?
    @Published private(set) var stopExceptionalFlags: [TimetableStopExceptionalFlags] = []
    @Published var activeVehiclesByTripId: [String: ActiveVehiclePosition] = [:]
    /// Tous les véhicules actifs sur la ligne (toutes directions) — pour le compteur du plan interactif.
    @Published private(set) var activeRouteVehicles: [ActiveVehiclePosition] = []
    /// `true` quand le réseau n'a PAS d'API véhicule : les positions affichées
    /// sont APPROXIMATIVES (calculées depuis les horaires temps réel).
    @Published private(set) var vehiclesAreApproximate: Bool = false
    /// Mémorise la détection d'API véhicule (évite un appel réseau à chaque tick).
    private var cachedHasVehicleApi: Bool?
    /// Détails (marque/modèle) du véhicule actuellement assigné au trajet
    /// affiché. Mis à jour à chaque rafraîchissement temps réel.
    @Published var currentTripVehicleDetails: VehicleDetails? = nil
    /// Cache local des détails véhicule par `vehicleId` pour éviter de
    /// requéter Supabase à chaque rafraîchissement.
    private var vehicleDetailsCache: [String: VehicleDetails] = [:]
    private var vehicleDetailsMisses: Set<String> = []
    @Published var realtimeTripDelays: [String: Int] = [:]
    @Published var realtimeStopDelaysByStopId: [String: Int] = [:]
    @Published var realtimeStopDelaysBySequence: [Int: Int] = [:]
    private var tripSourceSnapshot: (tripId: String, day: String, value: TripRealtimeSnapshot)?
    /// Arrêts SKIPPED / CANCELED du feed TripUpdates (non desservis).
    @Published var realtimeSkippedStopIds: Set<String> = []
    @Published var realtimeSkippedStopSequences: Set<Int> = []
    @Published var tripReportsByStopKey: [String: TripStopReportSummary] = [:]
    /// `true` au démarrage : le premier frame affiche déjà `mainContent` + overlay
    /// de chargement au lieu de l’état vide « Pas de passage », et la toolbar
    /// (badge ligne) apparaît sans délai perceptible.
    @Published var isLoading = true
    @Published var error: String? = nil
    private var timetableLoadGeneration = 0
    private var stopTimesLoadGeneration = 0
    @Published private var loadedLineDisruptions: [OiseMobDisruption] = []
    var lineDisruptions: [OiseMobDisruption] {
        loadedLineDisruptions.filter { OiseMobDisruptionFormatting.isRelevant($0) }
    }
    /// Toutes les perturbations publiées de la ligne (sans filtre date) — pour `affectedStops`.
    private var lineDisruptionsForStopMatching: [OiseMobDisruption] = []
    @Published private(set) var lineDisruptionNetworkId: Int? = nil
    /// Arrêts non desservis issus de l'API Oise Mobilité (`affectedStops`), aligné bus-connect.
    @Published private(set) var disruptionSkippedStops: OiseMobDisruptionSkippedStops = .empty
    /// Invalide les `refreshRealtimeStatus` encore en vol (changement de trajet /
    /// direction, ou refresh plus récent) pour éviter d’écraser de bons retards
    /// avec un résultat vide ou d’un autre trip.
    private var realtimeStatusGeneration = 0
    /// Boucle de refresh des données temps réel (positions, retards, annulations)
    /// — cadencée à 15 s, indépendante du tick `now` pour garantir la cadence
    /// même si un fetch API met 2-3 s.
    private var realtimeTask: Task<Void, Never>? = nil
    /// Tick `now` à 1 s — sert uniquement à faire glisser le bus sur la
    /// timeline. Séparé de la boucle de refresh pour ne pas être bloqué par
    /// les fetchs réseau.
    private var nowTickTask: Task<Void, Never>? = nil
    private var disruptionRefreshTask: Task<Void, Never>? = nil
    /// Hub SignalR Cityway `/sdh/vehicles` (Oise Mob) — push positions ~12–25 s.
    private var citywayVehicleTask: Task<Void, Never>? = nil
    private var citywayVehicleService: CitywaySDHVehicleService?
    /// Dernières positions poussées par Cityway SDH, indexées par vehicle/trip id.
    private var citywayLiveVehicles: [String: ActiveVehiclePosition] = [:]
    /// Retards dérivés du `StopTimeList` SDH (Expected − Aimed), par VJourneyId.
    private var citywayLiveDelays: [String: Int] = [:]
    /// `StopTimeList` brut par véhicule (horaires Expected/Aimed Server R).
    private var citywayStopTimesByVehicleId: [String: [CitywaySDHStopTime]] = [:]
    /// Même liste indexée par `VJourneyId` — retards liés à LA course, pas au bus.
    private var citywayStopTimesByJourneyId: [Int: [CitywaySDHStopTime]] = [:]
    /// `LineNumber` Server R par véhicule (filtre compteur Plan interactif).
    private var citywayLineNumberByVehicleId: [String: String] = [:]
    /// Destination Server R par véhicule (filtre hors ligne, ex. Zola sur C1).
    private var citywayDestinationByVehicleId: [String: String] = [:]
    /// `vehicle.id` → VJourneyId Cityway (pour panneau / résolution GTFS).
    private var citywayJourneyByVehicleId: [String: Int] = [:]
    private var citywayResolvedLineId: Int?
    private var citywayResolvedBaseURL: String?
    // Horaires/retards = SIRI / GTFS-RT, complétés par Server R (StopTimeList) si besoin.
    /// Dernier véhicule rattaché au trajet affiché — évite que l’icône timeline
    /// disparaisse entre deux pushes SDH si le matching GTFS rate un tick.
    /// Couplé à `stickyTimelineTripId` pour ne jamais coller le RT d’un trajet
    /// sur un autre quand on navigue ◀ ▶.
    private var stickyTimelineVehicleId: String?
    private var stickyTimelineTripId: String?
    /// `VJourneyId` Server R collé au sticky — si le push change de course, on lâche.
    private var stickyTimelineJourneyId: Int?
    /// Server R a signalé la fin de la course affichée (nouveau VJourney / obsolete).
    private var citywayReleasedCurrentTrip = false
    /// Index d’arrêt timeline déjà atteint (anti-recul Juilly Gare ← Juilly Mét).
    private var stickyTimelineStopIndex: Int?
    /// VJourneyId résolu → trip_id GTFS (source de vérité pour le binding).
    private var citywayResolvedTripByVehicleId: [String: String] = [:]
    /// Début de l’attente « Connexion… » (reconnexion après silence).
    private var citywayConnectingSince: Date?
    /// Instant où le binding a sauté — grâce anti-clignotement Connexion↔Connecté.
    private var citywayLostBindingAt: Date?
    /// Ce trajet a déjà eu un véhicule frais au moins une fois.
    private var citywayHadConnectedForCurrentTrip = false
    /// Évite de relancer plusieurs retries pendant la même coupure.
    private var citywayDidKickReconnect = false
    /// Dernier `retryCitywayConnection` (kick périodique pendant Connexion).
    private var citywayLastRetryAt: Date?
    /// Silence GPS → passer en « Connexion… » et retenter.
    private static let citywaySilenceReconnectSeconds: TimeInterval = 60
    /// 1er retry pendant Connexion (burst Join / bind raté).
    private static let citywayInitialRetrySeconds: TimeInterval = 1.5
    /// Espacement des retries suivants tant que le trajet n’est pas collé.
    private static let citywayRetryIntervalSeconds: TimeInterval = 4
    /// Au-delà → « Hors ligne » (aligné `isVeryStale`).
    private static let citywayReconnectGiveUpSeconds: TimeInterval = 120
    /// 1er Join Server R : « Connexion… » au lieu de « Hors ligne » (site Oise Mob).
    private static let citywayInitialConnectSeconds: TimeInterval = 20
    /// Après une déco, attendre avant d’afficher « Connexion… » (évite le spam).
    private static let citywayReconnectGraceSeconds: TimeInterval = 3.5
    /// Garde l’icône / footer collés si un tick de bind rate (anti boucle
    /// icône↔Connexion↔Hors ligne).
    private static let timelineVehicleHoldSeconds: TimeInterval = 5.0
    private var heldTimelineVehicle: ActiveVehiclePosition?
    private var heldTimelineTripId: String?
    private var heldTimelineVehicleUntil: Date?

    // MARK: Lissage affichage Server R (badge + footer)

    /// Le badge « X véhicules » garde sa dernière valeur non nulle pendant ce
    /// délai quand la flotte est vidée par un trou de flux (reconnexion SignalR,
    /// burst Join incomplet) plutôt que par une vraie fin de service. Très en
    /// dessous des 2 min de `shouldDropFromMap` : un bus réellement parti finit
    /// toujours par disparaître.
    private static let citywayLiveCountHoldSeconds: TimeInterval = 40
    /// Avant le départ, un bus peut déjà être affecté à la course : « Connexion… »
    /// est légitime dans cette fenêtre. Au-delà (trajet de 18 h consulté à 14 h),
    /// « Hors ligne » reste la bonne réponse même si la ligne roule.
    private static let citywayPreDepartureWindowSeconds: TimeInterval = 600
    /// Durée minimale sans aucune preuve de flux avant de basculer « Hors ligne ».
    private static let citywayOfflineDwellSeconds: TimeInterval = 8
    /// Course qui n’a jamais été connectée : au-delà, plus aucun véhicule Server R
    /// ne lui sera rattaché (bus non équipé, course sous-traitée) et
    /// « Hors ligne » redevient l’info exacte.
    private static let citywayUnboundSearchSeconds: TimeInterval = 300
    private var lastNonZeroVehicleCount = 0
    private var lastNonZeroVehicleCountAt: Date?
    /// Depuis quand plus aucune preuve de flux (ni bus frais sur la ligne, ni
    /// fenêtre de connexion en cours).
    private var citywayNoEvidenceSince: Date?
    /// Depuis quand on cherche un bus pour le trajet affiché (remis à zéro au
    /// changement de trajet, armé quand la course entre dans sa fenêtre).
    private var citywaySearchStartedAt: Date?

    /// Cache ancre GPS (1× / seconde) — sinon N cards × resolve = lag / freeze.
    private var cachedGpsAnchorTripId: String?
    private var cachedGpsAnchorSecond: Int = -1
    private var cachedGpsAnchorIndex: Int?
    /// Évite `isStopPassed` → `timelineGpsAnchorIndex` → … → `isStopPassed` (freeze).
    private var gpsAnchorReentrancy = false
    /// Pendant ◀ ▶ : pas de resolve GPS lourd (sinon écran figé).
    private var isSwitchingTrip = false
    private var isPublishingCityway = false
    /// Regroupe les upserts Server R (~1 refresh UI / 300 ms) pour ne pas
    /// saturer le MainActor quand plusieurs bus pushent en rafale au Join.
    private var citywayPublishDebounceTask: Task<Void, Never>? = nil
    private var citywayPendingPublish = false
    /// Cache coords arrêts (évite de reconstruire l’index à chaque push).
    private var citywayStopCoordsCache: (signature: String, coords: [String: CLLocationCoordinate2D])?

    // MARK: Caches timeline (1 calcul par tick, pas par rangée)

    /// Chaque rangée demandait `isNextStop` / `isBusAtStop` / `cityLabel`, qui
    /// rescannaient `stopTimes` (et rappelaient `isStopPassed`) : coût cubique à
    /// chaque évaluation du body, donc scroll qui accroche. Ces caches sont
    /// invalidés par l’empreinte ci-dessous (tick 1 s, arrêts, véhicule, RT) et
    /// par `invalidateTimelineTickCaches()` sur un nouveau push GPS.
    private struct TimelineTickKey: Equatable {
        let generation: Int
        let stopsGeneration: Int
        let tripHash: Int
        let second: Int
        let vehicleHash: Int
        let vehicleSequence: Int
        let latitudeE5: Int
        let longitudeE5: Int
        let dataStamp: Int
    }
    private var timelineCacheGeneration = 0
    /// Incrémenté à chaque nouvelle liste d’arrêts (`stopTimes.didSet`).
    private var stopsGeneration = 0
    private var cachedNextStopKey: TimelineTickKey?
    private var cachedNextStopIndexValue: Int?
    private var cachedBusAtStopKey: TimelineTickKey?
    private var cachedBusAtStopIndexValue: Int?
    private var cachedVehicleStopKey: TimelineTickKey?
    private var cachedVehicleStopIndexValue: Int?
    private var cachedShapeMatch: (key: TimelineTickKey, value: TripShapeFix?)?
    /// Décision « course terminée → lâcher le bus », mémorisée par tranche de
    /// 30 s : `currentTripVehicle` est sur le chemin chaud (chaque clé de cache
    /// timeline le lit) et le calcul coûte deux horaires GTFS et deux distances.
    /// Ne peut pas s'appuyer sur `TimelineTickKey`, qui lit ce véhicule.
    private var cachedFinishedRelease: (key: String, value: Bool)?
    /// Plancher anti-recul de l'icône (index d'arrêt + fraction de segment),
    /// remis à zéro à chaque changement de course. Voir `ratchetTimelineFloor()`.
    private var timelineFloorProgress: Double?
    private var timelineFloorTripId: String?
    /// Depuis quand le GPS place le bus en arrière du plancher.
    private var timelineFloorBehindSince: Date?
    private var cachedGpsDelayFloorKey: TimelineTickKey?
    private var cachedGpsDelayFloorValue = 0
    private var cachedStopIndexGeneration = -1
    private var cachedStopIndexById: [String: Int] = [:]
    private var nextStopReentrancy = false
    private var cachedCityLabelsGeneration = -1
    private var cachedCityLabels: [Int: String] = [:]

    private var timelineTickKey: TimelineTickKey {
        let vehicle = currentTripVehicle
        return TimelineTickKey(
            generation: timelineCacheGeneration,
            stopsGeneration: stopsGeneration,
            tripHash: currentTripId?.hashValue ?? 0,
            second: Int(now.timeIntervalSince1970),
            vehicleHash: (vehicle?.id.hashValue ?? 0)
                ^ (vehicle?.currentStatus?.hashValue ?? 0),
            vehicleSequence: vehicle?.stopSequence ?? -1,
            latitudeE5: Int(((vehicle?.latitude ?? vehicle?.lat ?? 0) * 100_000).rounded()),
            longitudeE5: Int(((vehicle?.longitude ?? vehicle?.lon ?? 0) * 100_000).rounded()),
            dataStamp: realtimeStopDelaysByStopId.count
                + realtimeStopDelaysBySequence.count * 31
                + realtimeTripDelays.count * 131
                + realtimeSkippedStopIds.count * 331
                + realtimeSkippedStopSequences.count * 701
                + delayedTrips.count * 1_301
                + cancelledTrips.count * 2_801
                + stopExceptionalFlags.count * 5_101
                + manualStopSuppressionLookup.count * 10_301
        )
    }

    /// Nouveau GPS / nouveau trajet : les ancrages du tick ne valent plus rien.
    private func invalidateTimelineTickCaches() {
        cachedGpsAnchorSecond = -1
        timelineCacheGeneration &+= 1
    }

    // MARK: - Tracé GTFS de la course (map-matching)

    /// Tracé réel de la course, avec l'abscisse curviligne de chaque arrêt.
    /// `nil` tant qu'il n'est pas chargé, ou quand le réseau n'a pas de tracé
    /// exploitable : toute la géométrie retombe alors sur les droites entre
    /// arrêts, moins fiables mais toujours disponibles.
    @Published private(set) var tripShapeMatcher: TripShapeMatcher?
    private var tripShapeMatcherKey: String?
    private var tripShapeTask: Task<Void, Never>?
    /// Points bruts par `trip_id` : revenir sur une course déjà vue ne refait
    /// pas le fetch (et le matcher se reconstruit instantanément).
    private var tripShapePointsCache: [String: [[CLLocationCoordinate2D]]] = [:]

    /// Empreinte course + liste d'arrêts : les abscisses sont indexées sur
    /// `stopTimes`, un tracé résolu pour une autre course ne vaut rien.
    private var currentTripShapeKey: String? {
        guard let tripId = currentTripId, !stopTimes.isEmpty else { return nil }
        return "\(tripId)|\(stopTimes.count)"
    }

    /// Charge le tracé de la course affichée, une fois par course.
    private func refreshTripShapeMatcher() {
        guard let tripId = currentTripId, let key = currentTripShapeKey else {
            tripShapeTask?.cancel()
            tripShapeMatcher = nil
            tripShapeMatcherKey = nil
            return
        }
        guard tripShapeMatcherKey != key else { return }
        tripShapeMatcherKey = key
        tripShapeMatcher = nil
        let stops: [CLLocationCoordinate2D?] = stopTimes.map { entry in
            guard let lat = entry.stops?.stopLat, let lon = entry.stops?.stopLon else { return nil }
            return CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
        tripShapeTask?.cancel()
        tripShapeTask = Task { [weak self] in
            guard let self else { return }
            let shapes: [[CLLocationCoordinate2D]]
            if let cached = self.tripShapePointsCache[tripId] {
                shapes = cached
            } else if GTFSAppSource.isEnabled(networkId: self.route.networkId) {
                do {
                    shapes = try await GTFSAppDataService.shared.tripShapes(
                        networkId: self.route.networkId, tripId: tripId
                    )
                } catch {
                    // A missing local snapshot must not switch this trip's
                    // geometry to another GTFS source.
                    return
                }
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
            self.tripShapePointsCache[tripId] = shapes
            self.tripShapeMatcher = TripShapeMatcher.best(shapes: shapes, stops: stops)
            self.invalidateTimelineTickCaches()
        }
    }

    /// Tracé exploitable pour la course actuellement affichée.
    private var activeTripShapeMatcher: TripShapeMatcher? {
        guard tripShapeMatcherKey == currentTripShapeKey else { return nil }
        return tripShapeMatcher
    }

    /// Position du bus sur le tracé, résolue une fois par tick.
    private var shapeFix: TripShapeFix? {
        let key = timelineTickKey
        if let cachedShapeMatch, cachedShapeMatch.key == key { return cachedShapeMatch.value }
        let value = resolveShapeFix()
        cachedShapeMatch = (key, value)
        return value
    }

    private func resolveShapeFix() -> TripShapeFix? {
        guard let matcher = activeTripShapeMatcher,
              let vehicle = currentTripVehicle,
              !vehicle.isApproximatePosition,
              !VehicleLastMovedStore.shouldDropFromMap(vehicle),
              let coord = vehicle.coordinate else { return nil }
        return matcher.fix(for: coord, expected: expectedShapeOffset(matcher: matcher, vehicle: vehicle))
    }

    /// Progression du bus en « index d'arrêt + fraction », d'après le tracé.
    private var shapeStopProgress: Double? { shapeFix?.stopProgress }

    /// Où l'on s'attend à trouver le bus sur le tracé, pour départager deux
    /// projections possibles : sa dernière position connue (mémorisée hors du
    /// view model, donc conservée si l'utilisateur quitte puis revient sur la
    /// ligne), sinon l'arrêt annoncé par l'opérateur.
    private func expectedShapeOffset(
        matcher: TripShapeMatcher,
        vehicle: ActiveVehiclePosition
    ) -> TripShapeMatcher.Expectation? {
        let schedule = scheduleShapeExpectation(matcher: matcher)
        let candidate: TripShapeMatcher.Expectation? = {
            if let tripId = currentTripId,
               let expectation = matcher.expectation(
                   vehicleKey: vehicle.globalMapKey,
                   tripId: tripId,
                   now: now
               ) {
                return expectation
            }
            if let announced = bestStopByTime(announcedStopIndexes(vehicle)),
               let offset = matcher.stopOffsets[safe: announced] ?? nil {
                // Sans historique store : l'arret annonce borne le match. Un
                // backwardSlack de 1 km autorisait le 2e passage geographique a
                // retomber sur le 1er (Juillet / Gare "devant" a tort).
                return TripShapeMatcher.Expectation(
                    offset: offset,
                    forwardSlack: 1_500,
                    backwardSlack: 80,
                    backwardFloor: offset - 30
                )
            }
            return nil
        }()
        guard let candidate else { return schedule?.expectation }
        guard let schedule else { return candidate }
        // Avance fausse (A1 Seuris→Marie Bray sur le retour du cul-de-sac) :
        // l'horaire désavoue le store et relâche le plancher pour permettre
        // la correction. Marge large (~2 min à 20 km/h) pour un vrai bus en avance.
        let maxAheadOfSchedule: CLLocationDistance = 700
        if candidate.offset > schedule.expectation.offset + maxAheadOfSchedule {
            return TripShapeMatcher.Expectation(
                offset: schedule.expectation.offset,
                forwardSlack: max(schedule.expectation.forwardSlack, 1_500),
                backwardSlack: schedule.expectation.backwardSlack,
                backwardFloor: nil
            )
        }
        guard schedule.revisitsSameStop,
              candidate.offset < schedule.expectation.offset - schedule.expectation.backwardSlack
        else { return candidate }
        return schedule.expectation
    }

    /// Position que l'horaire assigne au bus sur le tracé.
    ///
    /// Sert deux fois. D'abord comme dernier filet quand ni le store ni l'arrêt
    /// annoncé ne cadrent le match : sans attente, `match` retient le meilleur
    /// écart latéral sur **tout** le tracé, et une course qui repasse dans la
    /// même rue s'y joue à pile ou face — sur C1, les deux « La Cavée » sont à
    /// 42 m l'un de l'autre pour 2,5 km de tracé entre eux, et 25 m de bruit GPS
    /// suffisent à replacer le bus au 1ᵉʳ passage. Ensuite comme garde-fou : une
    /// abscisse posée au mauvais passage est mémorisée par le store, puis relue
    /// avec un `backwardSlack` de 30 m et un plancher anti-recul qui interdisent
    /// d'en sortir. L'horaire, lui, est monotone : il désavoue ce verrouillage.
    ///
    /// - Returns: `revisitsSameStop` signale que la tolérance vers l'arrière est
    ///   bornée par un passage antérieur au même endroit. Le garde-fou ne vaut
    ///   que dans ce cas : ailleurs, un bus réellement très en retard garde le
    ///   droit d'être loin derrière son horaire.
    private func scheduleShapeExpectation(
        matcher: TripShapeMatcher
    ) -> (expectation: TripShapeMatcher.Expectation, revisitsSameStop: Bool)? {
        guard let position = scheduleShapePosition(matcher: matcher) else { return nil }
        let revisit = previousVisitOffset(matcher: matcher, index: position.index)
            .flatMap { $0 < position.offset ? $0 : nil }
        // Bornée avant le passage précédent au même endroit : au-delà, le tracé
        // rebasculerait justement sur le passage qu'on cherche à écarter.
        let slack = revisit
            .map { min(3_000, max(400, (position.offset - $0) * 0.8)) } ?? 1_200
        return (
            TripShapeMatcher.Expectation(
                offset: position.offset,
                forwardSlack: 1_500,
                backwardSlack: slack
            ),
            revisit != nil
        )
    }

    /// Abscisse du passage précédent au même endroit que `index`, s'il existe.
    private func previousVisitOffset(
        matcher: TripShapeMatcher,
        index: Int
    ) -> CLLocationDistance? {
        guard let visit = stride(from: index - 1, through: 0, by: -1).first(where: {
            isSameStopLocation($0, index)
        }) else { return nil }
        return matcher.stopOffsets[safe: visit] ?? nil
    }

    /// Abscisse où l'horaire situe le bus, interpolée entre les deux arrêts qui
    /// encadrent l'heure courante (retards arrêt par arrêt compris).
    private func scheduleShapePosition(
        matcher: TripShapeMatcher
    ) -> (index: Int, offset: CLLocationDistance)? {
        var previous: (index: Int, offset: CLLocationDistance, date: Date)?
        for idx in stopTimes.indices {
            guard let offset = matcher.stopOffsets[safe: idx] ?? nil,
                  let date = effectiveDepartureDate(at: idx) else { continue }
            guard date > now else {
                previous = (idx, offset, date)
                continue
            }
            guard let previous, date > previous.date else { return (idx, offset) }
            let ratio = now.timeIntervalSince(previous.date) / date.timeIntervalSince(previous.date)
            let blended = previous.offset
                + (offset - previous.offset) * max(0, min(1, ratio))
            return (idx, blended)
        }
        guard let previous else { return nil }
        return (previous.index, previous.offset)
    }

    /// Mémorise l'abscisse du bus pour le prochain map-matching. Appelé au tick,
    /// pas depuis un getter de vue.
    private func rememberShapeProgress() {
        guard let tripId = currentTripId, isCurrentTripStarted,
              let vehicle = currentTripVehicle,
              !VehicleLastMovedStore.shouldDropFromMap(vehicle),
              let fix = shapeFix else { return }
        // Abscisse qui redescend (correction cul-de-sac / horaire) : le plancher
        // « arrêt longé » doit pouvoir suivre, sinon Seuris reste franchi après
        // un saut fantôme vers Marie Bray.
        let previous = TripShapeProgressStore.entry(
            vehicleKey: vehicle.globalMapKey, tripId: tripId
        )?.offset
        let allowFloorRetreat = previous.map { fix.offset + 80 < $0 } ?? false
        TripShapeProgressStore.remember(
            offset: fix.offset,
            servedStopFloor: fix.servedStopFloor,
            vehicleKey: vehicle.globalMapKey,
            tripId: tripId,
            allowFloorRetreat: allowFloorRetreat
        )
    }

    // MARK: - Position du bus sur la timeline
    //
    // Portage direct de bus-connect `Horaires/Timetable.js`
    // (`calculateVehicleStopIndex` + `calculateProgress`) : un seul index
    // « arrêt cible » alimente l'icône, le trait de progression et l'opacité
    // des arrêts passés. Pas de plancher monotone ni d'interpolation
    // temporelle — l'icône ne bouge que quand la position GPS bouge.

    /// Heure de départ effective de l'arrêt (théorique + retard propre à
    /// l'arrêt) — équivalent `realtime_departure_time || departure_time`.
    private func effectiveDepartureDate(at idx: Int) -> Date? {
        guard let stop = stopTimes[safe: idx],
              let dep = stop.departureDate(referenceDate: currentServiceDate) else { return nil }
        return dep.addingTimeInterval(Double(stopOnlyDelayMinutes(stop) * 60))
    }

    /// React `isStopValidByTime` : un arrêt n'est plausible que s'il est prévu
    /// entre 15 min dans le passé et 30 min dans le futur.
    private func isStopValidByTime(at idx: Int) -> Bool {
        guard stopTimes.indices.contains(idx) else { return false }
        // Pas d'horaire exploitable → on accepte (comme React sur `??:??`).
        guard let dep = effectiveDepartureDate(at: idx) else { return true }
        let minutes = dep.timeIntervalSince(now) / 60
        return minutes >= -15 && minutes <= 30
    }

    /// React `findBestStopByTime` : départage plusieurs arrêts portant le même
    /// `stop_id` (lignes en boucle) — futur proche, puis premier futur, puis
    /// arrêt passé le plus récent.
    private func bestStopByTime(_ candidates: [Int]) -> Int? {
        guard candidates.count > 1 else { return candidates.first }
        struct Ranked {
            let idx: Int
            let isPast: Bool
            let gap: TimeInterval
            let isNearFuture: Bool
        }
        let ranked: [Ranked] = candidates.map { idx in
            guard let dep = effectiveDepartureDate(at: idx) else {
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

    /// Arrêts du trajet portant le `stop_id` annoncé par le véhicule.
    /// Comparaison souple comme React (casse + sous-chaîne dans les deux sens)
    /// car les flux préfixent souvent l'identifiant (`NETWORK:StopArea:1234`),
    /// mais une égalité exacte l'emporte toujours sur une sous-chaîne.
    private func stopsMatchingVehicleStopId(_ vehicleStopId: String) -> [Int] {
        let needle = vehicleStopId.lowercased()
        guard !needle.isEmpty else { return [] }
        var exact: [Int] = []
        var loose: [Int] = []
        for idx in stopTimes.indices {
            guard let raw = stopTimes[idx].stopId, !raw.isEmpty else { continue }
            let candidate = raw.lowercased()
            if candidate == needle {
                exact.append(idx)
            } else if candidate.contains(needle) || needle.contains(candidate) {
                loose.append(idx)
            }
        }
        return exact.isEmpty ? loose : exact
    }

    /// Arrêts du trajet désignés par l'opérateur : `stop_id` GTFS-RT, ou
    /// `stop_sequence` (`Order` Server R) pour les réseaux Cityway qui n'envoient
    /// pas d'arrêt.
    private func announcedStopIndexes(_ vehicle: ActiveVehiclePosition) -> [Int] {
        if let stopId = vehicle.stopId, !stopId.isEmpty {
            let matches = stopsMatchingVehicleStopId(stopId)
            // Ligne en boucle : le `stop_id` désigne les deux passages à la
            // fois. La séquence annoncée, elle, n'en désigne qu'un — c'est la
            // clé composée `(stop_id, stop_sequence)` qui tranche, comme dans
            // bus-connect. Sans elle on retombe sur le départage horaire.
            if matches.count > 1, let seq = vehicle.stopSequence {
                let pinned = matches.filter { stopTimes[$0].stopSequence == seq }
                if pinned.count == 1 { return pinned }
            }
            if !matches.isEmpty { return matches }
        }
        guard let seq = vehicle.stopSequence else { return [] }
        return stopTimes.indices.filter { stopTimes[$0].stopSequence == seq }
    }

    /// Statut opérateur « à quai » (GTFS-RT `STOPPED_AT` et ses variantes).
    private func vehicleIsStoppedAtStop(_ vehicle: ActiveVehiclePosition) -> Bool {
        let status = vehicle.currentStatus?.uppercased() ?? ""
        return status.contains("STOPPED_AT") || status == "STOPPED" || status == "1"
    }

    /// Statut opérateur « en route » (React `IN_TRANSIT_TO` / `INCOMING_AT`).
    /// Sans statut du tout, React considère le bus en route dès que l'arrêt
    /// cible n'est pas le premier du trajet.
    private func vehicleIsInTransit(_ vehicle: ActiveVehiclePosition, target: Int) -> Bool {
        let status = vehicle.currentStatus?.uppercased() ?? ""
        if status.isEmpty { return target > 0 }
        if status.contains("IN_TRANSIT") || status.contains("INCOMING") { return true }
        // Statuts numériques GTFS-RT : 0 = INCOMING_AT, 2 = IN_TRANSIT_TO.
        return status == "0" || status == "2"
    }

    /// Bus franchement en aval de cet arrêt : sert à rattraper un flux resté
    /// collé à l'arrêt qu'on vient de quitter.
    ///
    /// Deux conditions, car la projection seule ne suffit pas : un bus qui
    /// arrive par une rue latérale se projette déjà après l'arrêt alors qu'il
    /// ne l'a pas atteint. Il doit donc aussi être sorti de la zone d'arrêt
    /// (120 m, le même seuil que le badge « à l'arrêt »).
    private func vehicleHasLeftStop(_ vehicle: ActiveVehiclePosition, index: Int) -> Bool {
        guard let coord = vehicle.coordinate, let stop = stopTimes[safe: index] else { return false }
        guard vehicleDistanceToStop(vehicle, stop: stop) > 120 else { return false }
        return vehicleHasLeftStopAlongRoute(
            vehicleLoc: CLLocation(latitude: coord.latitude, longitude: coord.longitude),
            stopIndex: index
        )
    }

    /// Icône à poser sur le dot de `target` plutôt que sur le segment.
    /// Mêmes signaux que le badge « à l'arrêt » (`resolveBusAtStopIndex`) pour
    /// que les deux ne se contredisent jamais : GPS collé à l'arrêt, ou statut
    /// « à quai » que le GPS ne démente pas.
    private func vehicleIsParked(at target: Int, vehicle: ActiveVehiclePosition) -> Bool {
        // Sans GPS, le statut opérateur est le seul signal disponible.
        guard let stop = stopTimes[safe: target], let coord = vehicle.coordinate else {
            return vehicleIsStoppedAtStop(vehicle)
        }
        let distance = vehicleDistanceToStop(vehicle, stop: stop)
        let vehicleLoc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        // Déjà repartí le long du tracé → plus à quai (même encore < 40 m
        // à vol d'oiseau juste après le départ).
        if vehicleHasLeftStopAlongRoute(vehicleLoc: vehicleLoc, stopIndex: target) {
            return false
        }
        // 40 m = même seuil que StopSchedule / fenêtre poteau du tracé
        // (Server R place souvent le GPS sur la chaussée, pas sur le quai).
        if distance < 40 { return true }
        return vehicleIsStoppedAtStop(vehicle) && distance <= 120
    }

    /// Arrêt cible brut : celui où le véhicule est à quai, ou l'arrêt de
    /// destination du segment qu'il parcourt, tel que le GPS et le flux le
    /// donnent — sans plancher anti-recul.
    /// Résolu une fois par tick (chaque rangée de la timeline l'interroge).
    private var rawVehicleStopIndex: Int? {
        let key = timelineTickKey
        if cachedVehicleStopKey == key { return cachedVehicleStopIndexValue }
        let idx = resolveTimelineVehicleStopIndex()
        cachedVehicleStopKey = key
        cachedVehicleStopIndexValue = idx
        return idx
    }

    /// Arrêt cible affiché : la cible brute, jamais en arrière du plancher
    /// atteint sur cette course. Alimente l'icône, le trait de progression,
    /// l'opacité des arrêts passés et les distances — un seul index pour tout.
    var timelineVehicleStopIndex: Int? {
        guard let raw = rawVehicleStopIndex else { return nil }
        guard let floor = timelineFloorTargetIndex else { return raw }
        return max(raw, floor)
    }

    /// Arrêt cible impliqué par le plancher : l'arrêt lui-même si l'icône est
    /// pile sur le dot, l'arrêt suivant dès qu'on a entamé le segment.
    private var timelineFloorTargetIndex: Int? {
        guard timelineFloorTripId == currentTripId, let floor = timelineFloorProgress else { return nil }
        let index = floor.rounded(.down)
        return floor - index < 0.001 ? Int(index) : Int(index) + 1
    }

    /// Anti-recul de l'icône, **uniquement sans tracé GTFS**. Les droites entre
    /// arrêts ne distinguent pas deux passages au même endroit : sur un
    /// demi-tour, le bus colle géométriquement à un segment déjà parcouru et
    /// l'icône y retombe. Faute de mieux, on retient alors la progression
    /// maximale atteinte sur la course, relâchée après
    /// `timelineFloorReleaseSeconds` en arrière pour qu'un plancher posé à tort
    /// se corrige au lieu de bloquer l'icône jusqu'au terminus.
    ///
    /// Avec un tracé, la continuité des abscisses (+ garde-fou horaire) fait
    /// le même travail. Garder ce plancher en plus figeait les fausses avances
    /// sur cul-de-sac (A1 Seuris / Marie Bray).
    private func ratchetTimelineFloor() {
        guard activeTripShapeMatcher == nil else {
            resetTimelineFloor()
            return
        }
        guard let tripId = currentTripId else { return }
        if timelineFloorTripId != tripId {
            timelineFloorTripId = tripId
            timelineFloorProgress = nil
            timelineFloorBehindSince = nil
        }
        guard let target = rawVehicleStopIndex,
              let raw = busProgress(forTarget: target) else { return }
        guard let floor = timelineFloorProgress else {
            timelineFloorProgress = raw
            return
        }
        if raw >= floor {
            timelineFloorProgress = raw
            timelineFloorBehindSince = nil
            return
        }
        let since = timelineFloorBehindSince ?? now
        timelineFloorBehindSince = since
        if now.timeIntervalSince(since) >= Self.timelineFloorReleaseSeconds {
            timelineFloorProgress = raw
            timelineFloorBehindSince = nil
        }
    }

    private func resetTimelineFloor() {
        timelineFloorProgress = nil
        timelineFloorTripId = nil
        timelineFloorBehindSince = nil
    }

    private func resolveTimelineVehicleStopIndex() -> Int? {
        guard isToday, !currentTripCancelled, !stopTimes.isEmpty else { return nil }
        guard let vehicle = currentTripVehicle,
              !VehicleLastMovedStore.shouldDropFromMap(vehicle) else { return nil }

        // Course pas encore partie : rien n'est parcouru, donc l'icône reste au
        // terminus de départ — jamais interpolée sur le premier segment même si
        // le bus approche par la route qui le longe. Et au-delà de 200 m, il
        // termine encore sa course précédente : pas d'icône du tout.
        if !isCurrentTripStarted {
            let first = effectiveFirstStopIndex
            guard let stop = stopTimes[safe: first] else { return nil }
            if vehicle.coordinate != nil,
               vehicleDistanceToStop(vehicle, stop: stop) > 200 {
                return nil
            }
            return first
        }

        // Position interpolée (pas de GPS réel) : le tracé / les droites entre
        // arrêts rabattent l’icône au terminus sur une boucle (SANKEO L2).
        // On s’en tient à l’arrêt annoncé (`stop_sequence` / `stop_id`).
        let approximate = vehicle.isApproximatePosition

        // Tracé GTFS connu → l'abscisse curviligne tranche seule : elle sait
        // distinguer deux passages au même endroit (demi-tour, boucle) et ne
        // déclare un arrêt franchi que si le bus l'a vraiment dépassé sur la
        // route, ce que les droites entre arrêts ne savent pas faire.
        // Filet : chaussée Server R souvent quelques mètres après le poteau →
        // le tracé « passe » l'arrêt alors que VehicleAtStop / GPS disent
        // encore à quai. On reste alors sur cet arrêt.
        if !approximate, let fix = shapeFix {
            let shapeIdx = fix.nextStopIndex ?? (stopTimes.count - 1)
            if shapeIdx > 0, vehicleIsParked(at: shapeIdx - 1, vehicle: vehicle) {
                return shapeIdx - 1
            }
            if vehicleIsParked(at: shapeIdx, vehicle: vehicle) {
                return shapeIdx
            }
            return shapeIdx
        }

        // Tracé chargé mais projection absente ce tick : ne jamais retomber sur
        // les segments droits. Sur l'A2, Grégoire→Mairie repasse près de
        // Bateliers ; le score GPS y est parfait et renvoyait l'icône en arrière.
        if !approximate, activeTripShapeMatcher != nil {
            return nil
        }

        let announced = announcedStopIndexes(vehicle)

        // PRIORITÉ 1 : bus à quai → l'arrêt annoncé fait foi, validé par
        // l'horaire, sauf si le GPS montre le bus déjà reparti de cet arrêt.
        if vehicleIsStoppedAtStop(vehicle), !announced.isEmpty {
            let candidate = announced.count == 1
                ? (isStopValidByTime(at: announced[0]) ? announced[0] : nil)
                : bestStopByTime(announced)
            if let candidate, !vehicleHasLeftStop(vehicle, index: candidate) {
                return candidate
            }
        }

        let anchor = bestStopByTime(announced)

        // PRIORITÉ 2 : GPS. La recherche reste bornée autour de l'arrêt annoncé —
        // c'est ce qui empêche l'icône de sauter des arrêts. La fenêtre descend
        // deux arrêts en arrière (React n'en prend qu'un) parce que l'`Order`
        // Cityway s'incrémente parfois dès l'approche : sans ça, le vrai segment
        // du bus est hors fenêtre et l'icône part un arrêt trop loin.
        // Bus `approx_` : pas de recherche GPS globale (boucle → terminus).
        if !approximate, vehicle.coordinate != nil, stopTimes.count > 1 {
            if let anchor,
               let found = bestGpsSegmentEnd(
                   vehicle: vehicle,
                   stopRange: max(0, anchor - 2)...min(stopTimes.count - 1, anchor + 1)
               ) {
                return found
            }
            // Arrêt annoncé absent ou périmé (bus loin de cet arrêt, ou déjà
            // passé devant) : on rouvre la recherche à tout le trajet, comme
            // React quand il n'a pas de `stop_id`. Les fenêtres horaires
            // évitent les faux positifs.
            let anchorIsPlausible: Bool = {
                guard let anchor, let stop = stopTimes[safe: anchor] else { return false }
                guard vehicleDistanceToStop(vehicle, stop: stop) <= 200 else { return false }
                return !vehicleHasLeftStop(vehicle, index: anchor)
            }()
            if !anchorIsPlausible,
               let found = bestGpsSegmentEnd(
                   vehicle: vehicle,
                   stopRange: 0...(stopTimes.count - 1)
               ) {
                return found
            }
        }

        // PRIORITÉ 3 : dernier recours, l'arrêt annoncé — recalé sur le GPS s'il
        // désigne un arrêt que le bus a déjà dépassé (`Order` en retard).
        guard var target = anchor else { return nil }
        if !approximate {
            while target < stopTimes.count - 1, vehicleHasLeftStop(vehicle, index: target) {
                target += 1
            }
        }
        return target
    }

    /// Segment GPS le plus plausible dans `stopRange` (React : score
    /// `|d(bus,départ) + d(bus,arrivée) − longueur|`, toléré à 30 % de la
    /// longueur). Renvoie l'index de l'arrêt de **destination** du segment.
    private func bestGpsSegmentEnd(
        vehicle: ActiveVehiclePosition,
        stopRange: ClosedRange<Int>
    ) -> Int? {
        guard let coord = vehicle.coordinate else { return nil }
        let vehicleLoc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        var candidates: [(end: Int, score: CLLocationDistance)] = []

        for i in stopRange.lowerBound..<stopRange.upperBound {
            guard let start = stopTimes[safe: i], let end = stopTimes[safe: i + 1],
                  let sLat = start.stops?.stopLat, let sLon = start.stops?.stopLon,
                  let eLat = end.stops?.stopLat, let eLon = end.stops?.stopLon
            else { continue }

            // Le bus ne peut pas être sur un segment dont l'arrivée est prévue
            // dans plus de 20 min, ni passée depuis plus de 10 min.
            if let dep = effectiveDepartureDate(at: i + 1) {
                let minutes = dep.timeIntervalSince(now) / 60
                if minutes > 20 || minutes < -10 { continue }
            }

            let startLoc = CLLocation(latitude: sLat, longitude: sLon)
            let endLoc = CLLocation(latitude: eLat, longitude: eLon)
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
        // Meilleur score GPS parmi les arrêts plausibles par l'horaire ; à
        // défaut, meilleur score GPS tout court.
        let validByTime = candidates.filter { isStopValidByTime(at: $0.end) }
        let pool = validByTime.isEmpty ? candidates : validByTime
        guard let best = pool.min(by: { $0.score < $1.score }) else { return nil }
        // Ligne en boucle : les deux passages au même endroit produisent des
        // segments de géométrie identique, donc de score identique. Le score
        // GPS ne peut pas les départager, et `min` rend alors toujours le
        // premier — l'icône remonte en haut de la timeline au 2e passage.
        // Ces doublons se départagent à l'horaire, jamais à leur rang.
        let sameSpot = pool.filter { isSameStopLocation($0.end, best.end) }
        guard sameSpot.count > 1 else { return best.end }
        return bestStopByTime(sameSpot.map(\.end)) ?? best.end
    }

    /// Deux index qui désignent le même point du réseau : arrêt desservi deux
    /// fois sur une boucle, ou ses deux poteaux face à face (ids distincts).
    private func isSameStopLocation(_ lhs: Int, _ rhs: Int) -> Bool {
        if lhs == rhs { return true }
        guard let a = stopTimes[safe: lhs], let b = stopTimes[safe: rhs] else { return false }
        if let aId = a.stopId, let bId = b.stopId, aId == bId { return true }
        guard let aLat = a.stops?.stopLat, let aLon = a.stops?.stopLon,
              let bLat = b.stops?.stopLat, let bLon = b.stops?.stopLon else { return false }
        return CLLocation(latitude: aLat, longitude: aLon)
            .distance(from: CLLocation(latitude: bLat, longitude: bLon)) < 120
    }

    /// React `calculateProgress` : position du bus sur le segment `from → to`,
    /// en fraction 0…1. Le GPS n'est retenu que s'il tombe vraiment sur le
    /// segment (somme des distances ≈ longueur, 10 % de marge) ; sinon on reste
    /// au milieu du segment plutôt que de téléporter l'icône.
    func timelineSegmentProgress(from: Int, to: Int) -> Double {
        guard let vehicle = currentTripVehicle,
              let coord = vehicle.coordinate,
              let start = stopTimes[safe: from], let end = stopTimes[safe: to],
              let sLat = start.stops?.stopLat, let sLon = start.stops?.stopLon,
              let eLat = end.stops?.stopLat, let eLon = end.stops?.stopLon
        else { return 0.5 }
        let vehicleLoc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        let startLoc = CLLocation(latitude: sLat, longitude: sLon)
        let endLoc = CLLocation(latitude: eLat, longitude: eLon)
        let segment = startLoc.distance(from: endLoc)
        guard segment > 0 else { return 0.5 }
        let fromStart = vehicleLoc.distance(from: startLoc)
        let toEnd = vehicleLoc.distance(from: endLoc)
        if abs(fromStart + toEnd - segment) <= segment * 0.1 {
            return max(0, min(1, fromStart / segment))
        }
        // Hors de la droite (route sinueuse, bus déjà plus loin) : la somme des
        // distances déborde. On regarde alors de quel côté du segment tombe la
        // projection : au-delà de l'arrêt visé, l'icône se pose sur son dot —
        // sinon un bus qui vient de le quitter était renvoyé au milieu du
        // segment précédent, donc en arrière de sa propre position.
        let past = (segment * segment + fromStart * fromStart - toEnd * toEnd) / (2 * segment)
        if past >= segment { return 1 }
        if past <= 0 { return 0 }
        return 0.5
    }

    /// Progression de l'icône bus (index d'arrêt + fraction de segment) pour un
    /// arrêt cible donné.
    /// - Bus à quai → pile sur le dot de l'arrêt cible.
    /// - Bus en route → sur le segment `cible-1 → cible`, à la fraction GPS.
    /// - Sinon `nil` → pas d'icône, comme React qui ne rend rien.
    private func busProgress(forTarget target: Int) -> Double? {
        guard isToday, !currentTripCancelled else { return nil }
        guard let vehicle = currentTripVehicle,
              !VehicleLastMovedStore.shouldDropFromMap(vehicle) else { return nil }

        // Course pas encore partie : icône posée sur le dot de départ, sans
        // fraction de segment ni condition de statut (le bus peut être en train
        // de se garer au quai, l'opérateur l'annonce alors « en route »).
        if !isCurrentTripStarted { return Double(target) }

        // À quai → icône sur le dot. Si le statut dit « à quai » mais que le GPS
        // place le bus ailleurs, on le dessine sur le segment (flux en retard
        // d'un arrêt) — sauf au tout premier arrêt, faute de segment avant.
        let stopped = vehicleIsStoppedAtStop(vehicle)
        if vehicleIsParked(at: target, vehicle: vehicle) { return Double(target) }
        if stopped, target == 0 { return 0 }
        guard vehicleIsInTransit(vehicle, target: target) || stopped, target > 0 else { return nil }

        // Le segment doit progresser vers l'avant (`stop_sequence` croissante) :
        // protège les lignes en boucle qui repassent par les mêmes arrêts.
        let from = target - 1
        if let fromSeq = stopTimes[safe: from]?.stopSequence,
           let toSeq = stopTimes[safe: target]?.stopSequence,
           fromSeq >= toSeq {
            return nil
        }
        // Fraction mesurée sur la route quand le tracé est connu : à vol
        // d'oiseau, un segment sinueux fait sauter l'icône (ou la bloque au
        // milieu du segment quand le GPS ne tombe pas sur la droite). Bornée au
        // segment visé, que la marge de franchissement peut dépasser de quelques
        // mètres. Pas pour les bus `approx_` (reprojection → terminus en boucle).
        if !vehicle.isApproximatePosition, let progress = shapeStopProgress {
            return min(max(progress, Double(from)), Double(target))
        }
        return Double(from) + timelineSegmentProgress(from: from, to: target)
    }

    /// Progression de l'icône sur l'arrêt cible affiché (plancher compris).
    func rawBusTimelineProgress() -> Double? {
        guard let target = timelineVehicleStopIndex else { return nil }
        return busProgress(forTarget: target)
    }

    /// Progression affichée : la position courante, sans jamais redescendre sous
    /// le plancher atteint sur la course (`ratchetTimelineFloor()`). Le plancher
    /// s'applique aussi à la fraction, pour qu'un passage à côté d'un segment
    /// déjà parcouru ne fasse pas glisser l'icône en arrière dans son segment.
    func displayBusTimelineProgress() -> Double? {
        guard let raw = rawBusTimelineProgress() else { return nil }
        guard timelineFloorTripId == currentTripId, let floor = timelineFloorProgress else { return raw }
        return max(raw, floor)
    }

    /// Index d’un arrêt dans `stopTimes` en O(1) (au lieu d’un scan par appel).
    func stopIndex(of stop: StopTimeEntry) -> Int? {
        if cachedStopIndexGeneration != stopsGeneration {
            var map: [String: Int] = [:]
            map.reserveCapacity(stopTimes.count)
            for (idx, entry) in stopTimes.enumerated() where map[entry.id] == nil {
                map[entry.id] = idx
            }
            cachedStopIndexById = map
            cachedStopIndexGeneration = stopsGeneration
        }
        return cachedStopIndexById[stop.id]
    }

    var isToday: Bool { Calendar.current.isDateInToday(selectedDate) }

    /// Le trajet a commencé (heure du 1er arrêt atteinte) — aligné React `tripHasStarted`.
    /// Utilisé pour l'icône bus **en transit** sur un segment ; l'icône sur un dot
    /// « à l'arrêt » (`isBusAtStop`) s'affiche même avant cette heure.
    var isCurrentTripStarted: Bool {
        guard isToday else { return false }
        guard !stopTimes.isEmpty else { return false }
        let firstStop = stopTimes[effectiveFirstStopIndex]
        guard let dep = firstStop.departureDate(referenceDate: currentServiceDate) else { return false }
        // Retard trip / manuel uniquement — pas `realtimeDelay(for:)` :
        // sinon `realtimeDelay` → `isStopPassed` → `isCurrentTripStarted` → freeze.
        let delayMin: Int = {
            if isCurrentTripManuallyDelayed { return currentTripDelay }
            return currentUnscopedRealtimeTripDelay ?? 0
        }()
        var effective = dep.addingTimeInterval(Double(delayMin * 60))
        // Le départ décalé ne peut pas dépasser l'arrivée prévue au terminus.
        // `realtimeTripDelays` peut porter une estimation GPS : sur un bus qui a
        // fini sa course et roule déjà sur la suivante, elle vaut à peu près la
        // durée du trajet (+29 min sur 29 min) et repoussait le départ à
        // maintenant. La course repassait « pas commencée » : plus rien de
        // desservi, chaque arrêt annoncé à l'heure courante, et l'icône renvoyée
        // au premier arrêt alors que le flux la place encore au terminus.
        if let end = stopTimes[safe: effectiveLastStopIndex]?.departureDate(referenceDate: currentServiceDate),
           end > dep, effective > end {
            effective = end
        }
        return now >= effective
    }

    /// Course terminée : **Server R** (nouveau VJourneyId / obsolete) en priorité,
    /// sinon arrivée effective au terminus + 60 s (filet si le push tarde).
    var isCurrentTripFinished: Bool {
        if citywayReleasedCurrentTrip { return true }
        return isCurrentTripPastScheduledEnd
    }

    /// Terminus (+ retard) dépassé de plus de 60 s — filet horaire sans le flag Server R.
    private var isCurrentTripPastScheduledEnd: Bool {
        guard isToday, !stopTimes.isEmpty else { return false }
        let last = stopTimes[effectiveLastStopIndex]
        // `departureDate` bascule sur `arrivalTime` si pas de départ (terminus).
        guard let base = last.departureDate(referenceDate: currentServiceDate) else { return false }
        let delayMin: Int = {
            if isCurrentTripManuallyDelayed { return currentTripDelay }
            let stopDelay = stopOnlyDelayMinutes(last)
            if stopDelay != 0 { return stopDelay }
            return currentUnscopedRealtimeTripDelay ?? 0
        }()
        let effectiveEnd = base.addingTimeInterval(Double(delayMin * 60))
        return now.timeIntervalSince(effectiveEnd) > 60
    }

    /// Marque « Trajet terminé » seulement si la course a vraiment démarré
    /// et quitté le quai. Au retournement (Zola 16:43 → Hôpital), Server R
    /// change de VJourneyId pile à l’heure de départ : `isCurrentTripStarted`
    /// est déjà true → sans ce filet le footer bascule « Trajet terminé »
    /// alors que le MAN est encore connecté au 1er arrêt.
    private func markCitywayReleasedCurrentTrip() {
        guard isCurrentTripStarted || isCurrentTripPastScheduledEnd else { return }
        if !isCurrentTripPastScheduledEnd, isNearCurrentTripDepartureQuay() {
            return
        }
        citywayReleasedCurrentTrip = true
    }

    /// Bus encore au terminus de **départ** de la course affichée (retournement).
    private func isNearCurrentTripDepartureQuay() -> Bool {
        guard !stopTimes.isEmpty else { return false }
        let first = stopTimes[effectiveFirstStopIndex]
        guard let dep = first.departureDate(referenceDate: currentServiceDate) else { return false }
        let dt = now.timeIntervalSince(dep)
        // Fenêtre : 2 min avant → 6 min après le départ théorique.
        guard dt >= -120, dt <= 6 * 60 else { return false }

        let live: ActiveVehiclePosition? = {
            if let v = boundTimelineVehicle,
               !VehicleLastMovedStore.shouldDropFromMap(v) { return v }
            if let id = stickyTimelineVehicleId {
                let candidate = citywayLiveVehicles[id]
                    ?? citywayLiveVehicles.values.first(where: { $0.id == id })
                if let candidate, !VehicleLastMovedStore.shouldDropFromMap(candidate) {
                    return candidate
                }
            }
            return nil
        }()
        if let live, vehicleDistanceToStop(live, stop: first) < 800 {
            return true
        }
        // Sticky encore indexé sur le 1er arrêt.
        if stickyTimelineTripId == currentTripId,
           let idx = stickyTimelineStopIndex, idx <= 1 {
            return true
        }
        // Sans GPS fiable : les 3 premières minutes restent un retournement probable.
        return dt <= 180
    }

    /// Départ théorique du 1er arrêt déjà passé — sans retard RT.
    /// Sert de seuil pour *accepter* un snapshot RT : utiliser le départ retardé
    /// créait un cycle (retard → « pas commencé » → purge retard → recommence).
    private var hasCurrentTripPassedScheduledStart: Bool {
        guard isToday, !stopTimes.isEmpty else { return false }
        let firstStop = stopTimes[effectiveFirstStopIndex]
        guard let dep = firstStop.departureDate(referenceDate: currentServiceDate) else { return false }
        return now >= dep
    }

    func userReportSummary(for stop: StopTimeEntry) -> TripStopReportSummary? {
        guard let stopId = stop.stopId, let seq = stop.stopSequence else { return nil }
        return tripReportsByStopKey[TripStopReportSummary.stopKey(stopId: stopId, stopSequence: seq)]
    }

    func loadTripReports() async {
        guard isToday, let tripId = currentTripId else {
            tripReportsByStopKey = [:]
            return
        }
        // Même date que submit() → report_date cohérent avec l'insertion.
        let dateStr = DateFormatter.shortDate.string(from: Date())
        let summaries = await UserReportService.fetchTripReportsSummary(
            networkId: route.networkId,
            tripId: tripId,
            reportDate: dateStr
        )
        tripReportsByStopKey = Dictionary(
            uniqueKeysWithValues: summaries.map {
                (TripStopReportSummary.stopKey(stopId: $0.stopId, stopSequence: $0.stopSequence), $0)
            }
        )
    }

    var currentTripId: String? { trips[safe: currentTripIndex]?.tripId }
    var currentServiceDate: Date { trips[safe: currentTripIndex]?.gtfsServiceDate ?? selectedDate }
    private var currentScheduleIdentity: String? { trips[safe: currentTripIndex]?.scheduleIdentity }

    private func vehicleServiceDayMatches(_ vehicle: ActiveVehiclePosition, trip: AvailableTrip) -> Bool {
        guard let serviceDate = trip.gtfsServiceDate else { return true }
        guard let vehicleDay = vehicle.gtfsServiceDay else {
            return trips.filter { $0.tripId == trip.tripId }.count == 1
        }
        return vehicleDay == GTFSAppSource.serviceDateString(on: serviceDate)
    }

    private var usesPublishedIDFMRealtime: Bool {
        IDFMTransportSource.matches(route.networkId) && GTFSAppSource.isEnabled(networkId: route.networkId)
    }

    /// Exact course and service day; the one-second clock also expires displayed forecasts.
    private var currentPublishedIDFMRealtimeSnapshot: TripRealtimeSnapshot? {
        guard usesPublishedIDFMRealtime, let bound = tripSourceSnapshot,
              bound.tripId == currentTripId,
              bound.day == GTFSAppSource.serviceDateString(on: currentServiceDate),
              bound.value.sourceName == IDFMPublishedGTFSRealtime.sourceName,
              bound.value.isFresh(at: now) else { return nil }
        return bound.value
    }

    /// A fresh forecast bound to this trip and service day can be online without GPS.
    var hasFreshPublishedIDFMForecast: Bool {
        isToday && LineSchedulePublishedForecast.isFresh(currentPublishedIDFMRealtimeSnapshot, at: now)
    }

    private func publishedIDFMDelay(for stop: StopTimeEntry) -> Int? {
        guard let snapshot = currentPublishedIDFMRealtimeSnapshot else { return nil }
        if let sequence = stop.stopSequence, let delay = snapshot.delayByStopSequence[sequence] { return delay }
        return stop.stopId.flatMap { snapshot.delayByStopId[$0] }
    }

    /// A partial IDFM board replaces its predecessor. Missing calls are not predictions.
    private func applyPublishedIDFMRealtime(_ snapshot: TripRealtimeSnapshot?, tripId: String, serviceDate: Date) {
        let fresh = snapshot.flatMap {
            $0.sourceName == IDFMPublishedGTFSRealtime.sourceName && $0.isFresh(at: now) ? $0 : nil
        }
        tripSourceSnapshot = fresh.map { (tripId, GTFSAppSource.serviceDateString(on: serviceDate), $0) }
        realtimeTripDelays = [:]
        realtimeStopDelaysByStopId = fresh?.delayByStopId ?? [:]
        realtimeStopDelaysBySequence = fresh?.delayByStopSequence ?? [:]
        realtimeSkippedStopIds = Set(fresh?.skippedByStopId.compactMap { $0.value ? $0.key : nil } ?? [])
        realtimeSkippedStopSequences = Set(fresh?.skippedByStopSequence.compactMap { $0.value ? $0.key : nil } ?? [])
        invalidateTimelineTickCaches()
    }

    private var currentUnscopedRealtimeTripDelay: Int? {
        guard !usesPublishedIDFMRealtime else { return nil }
        return currentTripId.flatMap { realtimeTripDelays[$0] }
    }

    /// Snapshot GTFS-RT du trajet affiché — seed panneau véhicule / carte.
    var currentTripRealtimeSnapshot: TripRealtimeSnapshot? {
        guard currentTripId != nil else { return nil }
        if usesPublishedIDFMRealtime { return currentPublishedIDFMRealtimeSnapshot }
        let original: TripRealtimeSnapshot? = tripSourceSnapshot.flatMap {
            $0.tripId == currentTripId && $0.day == GTFSAppSource.serviceDateString(on: currentServiceDate) ? $0.value : nil
        }
        if tripSourceSnapshot?.value.expiresAt != nil {
            guard let original, original.isFresh(at: now) else { return nil }
            return original
        }
        let hasDelay = !realtimeStopDelaysBySequence.isEmpty
            || !realtimeStopDelaysByStopId.isEmpty
            || (currentUnscopedRealtimeTripDelay != nil)
        guard hasDelay || !realtimeSkippedStopSequences.isEmpty || !realtimeSkippedStopIds.isEmpty else {
            return nil
        }
        var skippedById: [String: Bool] = [:]
        for sid in realtimeSkippedStopIds { skippedById[sid] = true }
        var skippedBySeq: [Int: Bool] = [:]
        for seq in realtimeSkippedStopSequences { skippedBySeq[seq] = true }
        return TripRealtimeSnapshot(
            tripDelayMinutes: currentUnscopedRealtimeTripDelay,
            delayByStopId: realtimeStopDelaysByStopId,
            delayByStopSequence: realtimeStopDelaysBySequence,
            skippedByStopId: skippedById,
            skippedByStopSequence: skippedBySeq,
            tripCanceled: original?.tripCanceled ?? false,
            observedAt: original?.observedAt, sourceName: original?.sourceName, expiresAt: original?.expiresAt,
            arrivalDelayByStopId: original?.arrivalDelayByStopId ?? [:],
            arrivalDelayByStopSequence: original?.arrivalDelayByStopSequence ?? [:]
        )
    }

    var currentTripCancelled: Bool {
        currentTripId.flatMap { cancelledTrips[$0] } != nil
            || (hasFreshPublishedIDFMForecast && currentPublishedIDFMRealtimeSnapshot?.tripCanceled == true)
    }
    var cancellationReason: String {
        if let reason = currentTripId.flatMap({ cancelledTrips[$0] }) { return reason }
        return currentTripCancelled ? "Suppression signalée par le réseau" : ""
    }
    func isStopManuallySkipped(_ stop: StopTimeEntry) -> Bool {
        guard !currentTripCancelled,
              let tripId = currentTripId,
              let stopId = stop.stopId else { return false }
        return ManualStopSuppressionLookup.info(
            in: manualStopSuppressionLookup,
            tripId: tripId,
            stopId: stopId,
            stopSequence: stop.stopSequence
        ) != nil
    }

    func exceptionalFlags(at index: Int) -> TimetableStopExceptionalFlags {
        guard index >= 0, index < stopExceptionalFlags.count else {
            return TimetableStopExceptionalFlags()
        }
        return stopExceptionalFlags[index]
    }

    func isStopSkipped(_ stop: StopTimeEntry, at index: Int) -> Bool {
        if isStopManuallySkipped(stop) { return true }
        if exceptionalFlags(at: index).isSkippedByExceptional { return true }
        if usesPublishedIDFMRealtime {
            // A traffic alert describes a line; it does not prove that this
            // exact trip omits a particular visit. IDFM provides that in RT.
            guard hasFreshPublishedIDFMForecast else { return false }
            return LineSchedulePublishedForecast.isStopSkipped(
                in: currentPublishedIDFMRealtimeSnapshot,
                stopId: stop.stopId,
                stopSequence: stop.stopSequence
            )
        }
        if let seq = stop.stopSequence, realtimeSkippedStopSequences.contains(seq) { return true }
        if let stopId = stop.stopId, !stopId.isEmpty {
            if realtimeSkippedStopIds.contains(stopId) { return true }
            for skippedId in realtimeSkippedStopIds where stopId.hasSuffix(skippedId) || skippedId.hasSuffix(stopId) {
                return true
            }
        }
        return disruptionSkippedStops.isStopSkipped(stop)
    }

    var effectiveFirstStopIndex: Int {
        clampedStopIndex(
            stopExceptionalFlags.firstIndex(where: { !$0.isSkippedByExceptional }) ?? 0
        )
    }

    var effectiveLastStopIndex: Int {
        clampedStopIndex(
            stopExceptionalFlags.lastIndex(where: { !$0.isSkippedByExceptional })
                ?? max(0, stopTimes.count - 1)
        )
    }

    /// `stopExceptionalFlags` arrive en asynchrone : au ◀ ▶ rapide il peut encore
    /// décrire la course précédente (plus longue) quand les nouveaux arrêts sont
    /// déjà posés — un index brut sortirait alors de `stopTimes`.
    private func clampedStopIndex(_ index: Int) -> Int {
        guard !stopTimes.isEmpty else { return 0 }
        return min(max(0, index), stopTimes.count - 1)
    }

    /// Arrêts non desservis sur la course affichée (carte ligne).
    var suppressedStopIdsForCurrentTrip: Set<String> {
        guard let tripId = currentTripId else { return [] }
        return ManualStopSuppressionLookup.stopIds(for: tripId, in: manualStopSuppressionLookup)
    }
    var currentTripDelay: Int { currentTripId.flatMap { delayedTrips[$0]?.delayMinutes } ?? 0 }
    /// Retard admin (`delayed_trips`) — prime sur le GTFS-RT, comme React `Horaires.js`.
    var isCurrentTripManuallyDelayed: Bool {
        guard !currentTripCancelled, let currentTripId else { return false }
        return delayedTrips[currentTripId] != nil
    }
    var currentTripManualDelayInfo: DelayedTrip? {
        guard let currentTripId else { return nil }
        return delayedTrips[currentTripId]
    }
    var currentTripLiveDelay: Int? {
        if let next = nextStop, let delay = realtimeDelay(for: next) { return delay }
        return currentUnscopedRealtimeTripDelay
    }
    var hasCurrentTripRealtimeDelay: Bool { currentTripLiveDelay != nil }
    var currentTripEffectiveDelay: Int {
        return currentTripLiveDelay ?? currentTripDelay
    }
    var currentTripVehicle: ActiveVehiclePosition? {
        guard let bound = boundTimelineVehicle else { return nil }
        if let trip = trips[safe: currentTripIndex], !vehicleServiceDayMatches(bound, trip: trip) { return nil }
        return vehicleLeftFinishedTrip(bound) ? nil : bound
    }

    /// Bus rattaché au trajet affiché, avant le filet « course terminée » :
    /// celui-ci a besoin de la position brute, et `isNearCurrentTripDepartureQuay`
    /// aussi — passer par `currentTripVehicle` bouclerait.
    private var boundTimelineVehicle: ActiveVehiclePosition? {
        if let tripId = currentTripId,
           let live = activeVehiclesByTripId[tripId],
           !VehicleLastMovedStore.shouldDropFromMap(live) {
            return live
        }
        // Anti-clignotement : garder le dernier bus collé quelques secondes
        // si un publish rate (Destination / horaire flaky).
        if let held = heldTimelineVehicle,
           let until = heldTimelineVehicleUntil,
           heldTimelineTripId == currentTripId,
           now < until,
           !VehicleLastMovedStore.shouldDropFromMap(held) {
            return held
        }
        // Sticky encore visible dans la flotte (carte / hub) alors que le bind
        // du tick a raté : sans ça le footer passe « Connexion… », la timeline
        // perd l’icône et le RT GPS, alors que le bus est toujours sur le plan.
        return stickyLiveVehicleForCurrentTrip()
    }

    /// Véhicule sticky encore présent dans la flotte live / carte pour le trajet
    /// affiché — lecture seule, sans re-valider le plafond horaire (souvent
    /// faux pendant un trou de retards après veille / refresh API).
    private func stickyLiveVehicleForCurrentTrip() -> ActiveVehiclePosition? {
        guard let tripId = currentTripId,
              stickyTimelineTripId == tripId,
              let stickyId = stickyTimelineVehicleId,
              !isCurrentTripFinished
        else { return nil }

        let candidate = citywayLiveVehicles[stickyId]
            ?? citywayLiveVehicles.values.first(where: {
                $0.id == stickyId || $0.vehicleId == stickyId
            })
            ?? activeRouteVehicles.first(where: {
                $0.id == stickyId || $0.vehicleId == stickyId
            })
        guard let candidate,
              !VehicleLastMovedStore.shouldDropFromMap(candidate),
              !vehicleDestinationPointsToOtherTrip(candidate)
        else { return nil }
        if !stopTimes.isEmpty,
           vehicleDistanceToTrip(candidate, stops: stopTimes) >= 2_500 {
            return nil
        }
        let tripDir = trips.first(where: { $0.tripId == tripId })?.directionId
        return CitywaySDHVehicleMatching.withTripId(
            candidate,
            tripId,
            directionId: tripDir ?? candidate.directionId
        )
    }

    /// Course finie dont le bus roule déjà sur autre chose.
    ///
    /// Le flux garde un moment le `trip_id` de la course qui vient de s'achever
    /// (et notre matching Server R peut le recoller, faute d'une autre course qui
    /// lui ressemble). Le bus, lui, est reparti vers le début de la ligne : son
    /// GPS se lit alors comme « au 1er arrêt avec tout le trajet de retard », ce
    /// qui remettait la timeline à zéro — aucun arrêt desservi et tous annoncés à
    /// l'heure courante. `publishCitywayVehicles` défait déjà ce lien sur le
    /// canal Server R ; ce filet couvre aussi le binding GTFS-RT et le sticky.
    ///
    /// On ne lâche que si le bus est nettement revenu côté départ : côté terminus
    /// il est simplement en retard sur cette course et doit rester suivi. Sur une
    /// ligne en boucle (départ ≈ arrivée) l'écart reste petit, donc on garde.
    private func vehicleLeftFinishedTrip(_ vehicle: ActiveVehiclePosition) -> Bool {
        let coord = vehicle.coordinate
        let key = [
            currentTripId ?? "-",
            vehicle.id,
            String(Int(now.timeIntervalSince1970 / 30)),
            String(Int(((coord?.latitude ?? 0) * 10_000).rounded())),
            String(Int(((coord?.longitude ?? 0) * 10_000).rounded()))
        ].joined(separator: "|")
        if let cachedFinishedRelease, cachedFinishedRelease.key == key {
            return cachedFinishedRelease.value
        }
        let value = resolveVehicleLeftFinishedTrip(vehicle)
        cachedFinishedRelease = (key, value)
        return value
    }

    private func resolveVehicleLeftFinishedTrip(_ vehicle: ActiveVehiclePosition) -> Bool {
        guard isCurrentTripFinished else { return false }
        // Retournement : la course suivante démarre au quai, le bus reste lié.
        if isNearCurrentTripDepartureQuay() { return false }
        guard let first = stopTimes[safe: effectiveFirstStopIndex],
              let last = stopTimes[safe: effectiveLastStopIndex] else { return false }
        let toFirst = vehicleDistanceToStop(vehicle, stop: first)
        let toLast = vehicleDistanceToStop(vehicle, stop: last)
        guard toFirst < .greatestFiniteMagnitude,
              toLast < .greatestFiniteMagnitude else { return false }
        return toLast - toFirst > 250
    }
    /// `true` uniquement si le véhicule est encore suivi (même critères que la
    /// carte) — sinon on garde les horaires API mais sans indicateur de position.
    var isCurrentTripVehicleConnected: Bool {
        isToday
            && currentTripVehicle.map { !VehicleLastMovedStore.shouldDropFromMap($0) } == true
    }
    /// Push Server R récent (< 60 s). `timestamp` absent → traité comme frais
    /// tant que le véhicule n’est pas à droper (sinon « Connexion… » alors
    /// que la carte affiche encore le bus).
    var isCurrentTripVehicleFresh: Bool {
        guard isToday, let vehicle = currentTripVehicle else { return false }
        if VehicleLastMovedStore.shouldDropFromMap(vehicle) { return false }
        if let elapsed = vehicle.elapsedSeconds {
            return TimeInterval(elapsed) < Self.citywaySilenceReconnectSeconds
        }
        return true
    }
    /// « Connexion… » pendant le 1er Join Server R **et** après une coupure.
    /// Sans ça le footer affiche « Hors ligne » 3–8 s alors que le plan a déjà
    /// les bus (site oise-mobilite.fr = immédiat / spinner).
    var isCitywayConnecting: Bool {
        guard isToday,
              citywayVehicleTask != nil,
              !isCurrentTripFinished,
              !isCurrentTripVehicleConnected
        else { return false }
        _ = now
        // Grâce après une déco : ne pas afficher Connexion immédiatement
        // (sinon Connexion↔Véhicule connecté à chaque push).
        if citywayHadConnectedForCurrentTrip,
           let lost = citywayLostBindingAt,
           now.timeIntervalSince(lost) < Self.citywayReconnectGraceSeconds {
            return false
        }
        guard citywayResolvedLineId != nil || citywayConnectingSince != nil
                || !citywayLiveVehicles.isEmpty || connectedVehicleCount > 0
        else { return false }
        guard let since = citywayConnectingSince else { return true }
        let limit = citywayHadConnectedForCurrentTrip
            ? Self.citywayReconnectGiveUpSeconds
            : Self.citywayInitialConnectSeconds
        return now.timeIntervalSince(since) < limit
    }
    /// Véhicules GPS frais (< 2 min) sur toute la ligne (les 2 directions).
    /// Indépendant du jour affiché : le compteur du plan interactif reste live.
    var connectedVehicleCount: Int {
        _ = now
        return activeRouteVehicles.filter { !VehicleLastMovedStore.shouldDropFromMap($0) }.count
    }

    /// Compteur affiché (badge + sous-titre « Plan interactif »).
    ///
    /// `connectedVehicleCount` retombe à 0 dès que `citywayLiveVehicles` est
    /// vidé, ce qui arrive sur un simple trou Server R (reconnexion SignalR,
    /// burst Join incomplet) alors que les bus roulent toujours : on garde alors
    /// la dernière valeur connue quelques secondes. Si la flotte est encore là
    /// mais périmée (fix > 2 min), c’est une vraie fin de service → 0 tout de suite.
    var displayedVehicleCount: Int {
        let live = connectedVehicleCount
        if live > 0 { return live }
        guard isToday,
              activeRouteVehicles.isEmpty,
              lastNonZeroVehicleCount > 0,
              let seenAt = lastNonZeroVehicleCountAt,
              now.timeIntervalSince(seenAt) < Self.citywayLiveCountHoldSeconds
        else { return 0 }
        return lastNonZeroVehicleCount
    }

    /// Server R pousse encore des positions fraîches sur la ligne (les bus sont
    /// visibles sur le plan interactif) — « Hors ligne » serait donc faux.
    private var citywayFeedIsLive: Bool { displayedVehicleCount > 0 }

    /// Un bus est censé être rattaché à CE trajet maintenant : course en cours,
    /// ou départ imminent.
    private var isCurrentTripInLiveWindow: Bool {
        guard isToday, !isCurrentTripFinished, !stopTimes.isEmpty else { return false }
        if isCurrentTripStarted { return true }
        guard let departure = stopTimes[safe: effectiveFirstStopIndex]?
            .departureDate(referenceDate: currentServiceDate) else { return false }
        return departure.timeIntervalSince(now) <= Self.citywayPreDepartureWindowSeconds
    }

    /// Ça vaut encore le coup d’attendre un bus pour ce trajet : illimité si la
    /// course a déjà été connectée (c’est un trou de binding, le bus existe),
    /// borné sinon — une course sans véhicule Server R doit finir « Hors ligne ».
    private var citywayStillWorthSearching: Bool {
        guard isCurrentTripInLiveWindow else { return false }
        if citywayHadConnectedForCurrentTrip { return true }
        guard let started = citywaySearchStartedAt else { return true }
        return now.timeIntervalSince(started) < Self.citywayUnboundSearchSeconds
    }

    /// `true` tant qu’on cherche encore le bus du trajet affiché.
    ///
    /// Le binding trajet↔véhicule peut sauter quelques secondes (match GTFS raté
    /// sur un push tronqué, rebind après changement de VJourneyId, hoquet du
    /// hub) alors que le bus reste géolocalisé sur la carte. `isCitywayConnecting`
    /// laisse alors passer « Hors ligne » — pendant sa grâce anti-clignotement,
    /// puis dès que sa fenêtre expire. Tant que le flux est vivant et que la
    /// course tourne, on reste sur le spinner : la carte et le footer disent
    /// enfin la même chose.
    var citywayFooterShowsConnecting: Bool {
        _ = now
        guard !isCurrentTripVehicleConnected else { return false }
        // Sticky encore sur la carte pour CE trajet → pas de spinner (le bind
        // full publish peut rater un tick sans que le bus ait disparu).
        if stickyLiveVehicleForCurrentTrip() != nil { return false }
        if isCitywayConnecting { return true }
        if citywayFeedIsLive, citywayStillWorthSearching { return true }
        // Anti-flash : un seul tick sans preuve ne bascule pas « Hors ligne ».
        guard let since = citywayNoEvidenceSince else { return true }
        return now.timeIntervalSince(since) < Self.citywayOfflineDwellSeconds
    }

    /// Mémorise les preuves de flux (dernier compteur non nul, début du silence).
    /// Appelé depuis `syncCitywayConnectingClock` — donc au tick 1 s et à chaque
    /// publish, jamais pendant le rendu SwiftUI.
    private func updateLiveDisplaySmoothing(reset: Bool) {
        // `reset` = changement de trajet. La flotte de la ligne, elle, ne change
        // pas : garder le compteur mémorisé (sinon le badge flashe à 0).
        if reset {
            citywayNoEvidenceSince = nil
            citywaySearchStartedAt = nil
            return
        }
        let live = connectedVehicleCount
        if live > 0 {
            lastNonZeroVehicleCount = live
            lastNonZeroVehicleCountAt = Date()
        }
        // Le budget de recherche ne court qu'une fois la course pertinente.
        if citywaySearchStartedAt == nil, isCurrentTripInLiveWindow {
            citywaySearchStartedAt = Date()
        }
        let hasEvidence = isCurrentTripVehicleConnected
            || isCitywayConnecting
            || (citywayFeedIsLive && citywayStillWorthSearching)
        if hasEvidence {
            citywayNoEvidenceSince = nil
        } else if citywayNoEvidenceSince == nil {
            citywayNoEvidenceSince = Date()
        }
    }

    /// Horloge « Connexion… » + kick de retry après silence (jamais si aucun bus vu).
    private func syncCitywayConnectingClock(reset: Bool = false) {
        defer { updateLiveDisplaySmoothing(reset: reset) }
        if reset {
            citywayHadConnectedForCurrentTrip = false
            citywayDidKickReconnect = false
            citywayLastRetryAt = nil
            citywayConnectingSince = nil
            citywayLostBindingAt = nil
            return
        }

        // Uniquement si tracking arrêté / jour ≠ aujourd’hui.
        // Pendant le resolve (`resolvedLineId` encore nil) on DOIT garder
        // `citywayConnectingSince` — sinon le tick 1 s affiche « Hors ligne »
        // 1–5 s alors que SignalR négocie (la carte a déjà les icônes).
        if !isToday || citywayVehicleTask == nil {
            citywayConnectingSince = nil
            citywayDidKickReconnect = false
            citywayLastRetryAt = nil
            return
        }

        // Bus encore lié (carte / timeline) → connecté, pas « Connexion… ».
        if isCurrentTripVehicleConnected {
            citywayHadConnectedForCurrentTrip = true
            citywayConnectingSince = nil
            citywayLostBindingAt = nil
            // Prolonge le hold tant que le sticky est vivant : un bind flaky
            // ne doit pas faire expirer les 5 s → flash Connexion.
            if let tripId = currentTripId, let vehicle = currentTripVehicle {
                heldTimelineVehicle = vehicle
                heldTimelineTripId = tripId
                heldTimelineVehicleUntil = now.addingTimeInterval(Self.timelineVehicleHoldSeconds)
            }
            if isCurrentTripVehicleFresh {
                citywayDidKickReconnect = false
                citywayLastRetryAt = nil
            } else if !citywayDidKickReconnect {
                // Silence push mais binding encore là : retente sans spinner.
                citywayDidKickReconnect = true
                citywayLastRetryAt = now
                Task { [weak self] in
                    await self?.retryCitywayConnection()
                }
            }
            return
        }

        // Binding perdu : noter l’instant (grâce anti-clignotement).
        if citywayHadConnectedForCurrentTrip, citywayLostBindingAt == nil {
            citywayLostBindingAt = Date()
        }

        // 1er Join ou binding perdu : fenêtre « Connexion… ».
        if citywayConnectingSince == nil {
            citywayConnectingSince = Date()
        }
        // Retry aussi au 1er Join (pas seulement après une déco) : un burst
        // raté / bind trop strict laissait « Connexion… » jusqu’à l’ouverture
        // du plan (2ᵉ listener → cache → merge au close).
        guard let since = citywayConnectingSince else { return }
        let elapsed = now.timeIntervalSince(since)
        guard elapsed >= Self.citywayInitialRetrySeconds else { return }
        if let last = citywayLastRetryAt,
           now.timeIntervalSince(last) < Self.citywayRetryIntervalSeconds {
            return
        }
        citywayDidKickReconnect = true
        citywayLastRetryAt = now
        Task { [weak self] in
            await self?.retryCitywayConnection()
        }
    }

    /// Retente Server R après une coupure (cache + flotte broker + relance Task).
    private func retryCitywayConnection() async {
        guard isToday else { return }
        // `citywayVehicleTask` peut être vivante et le flux mort : `for await`
        // reste suspendue à vie sur une socket demi-ouverte. Sans ce réveil, le
        // kick unique de `syncCitywayConnectingClock` ne rattrape rien.
        await CitywaySDHLineBroker.shared.reviveStaleSessions()
        // Même effet que l’ouverture du plan : rejouer la flotte déjà sur le hub.
        await reseedCitywayFleetFromBroker()
        await mergeCitywayCacheIntoLiveIfFresher()
        if citywayVehicleTask == nil {
            startCitywayVehicleTracking()
        }
        if !citywayLiveVehicles.isEmpty {
            publishCitywayVehicles()
        }
    }

    /// Réinjecte la flotte `fleetByKey` du hub partagé (replay « nouveau listener »).
    private func reseedCitywayFleetFromBroker() async {
        guard let lineId = citywayResolvedLineId,
              let base = citywayResolvedBaseURL else { return }
        let events = await CitywaySDHLineBroker.shared.fleetSnapshot(
            lineId: lineId, baseURL: base
        )
        guard !events.isEmpty else { return }
        for event in events {
            await handleCitywayVehicleEvent(event)
        }
    }

    /// Libellés des 2 sens (termini) — le VM ne charge les trips que pour un sens.
    private var lineDirectionLabels: [String] = []

    /// Headsigns / termini des 2 sens pour le filtre ligne Cityway.
    private var citywayTripHeadsigns: [String] {
        let fromTrips = trips.compactMap { $0.tripHeadsign?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return Array(Set(fromTrips + lineDirectionLabels))
    }

    /// À appeler quand les directions de la ligne sont connues (Plan interactif = 2 sens).
    func setLineDirectionLabels(_ labels: [String]) {
        let cleaned = labels
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard cleaned != lineDirectionLabels else { return }
        lineDirectionLabels = cleaned
        if !citywayLiveVehicles.isEmpty {
            publishCitywayVehicles()
        }
    }

    /// Un bus Server R déjà en mémoire appartient-il à la ligne affichée ?
    private func citywayStoredVehicleBelongsToRoute(_ vehicle: ActiveVehiclePosition) -> Bool {
        // Cache carte déjà tagué pour CETTE ligne → accepter même sans LineNumber
        // local (sinon compteur « 0 / Aucun véhicule » pendant que la carte les a).
        if let rid = vehicle.routeId, !rid.isEmpty,
           SupabaseService.routeIdsMatch(rid, route.routeId) {
            return true
        }
        let short = route.routeShortName ?? route.routeId
        let list = citywayStopTimesByVehicleId[vehicle.id]
            ?? vehicle.vehicleId.flatMap { citywayStopTimesByVehicleId[$0] }
            ?? []
        let lineNumber = citywayLineNumberByVehicleId[vehicle.id]
            ?? vehicle.vehicleId.flatMap { citywayLineNumberByVehicleId[$0] }
        let destination = citywayDestinationByVehicleId[vehicle.id]
            ?? vehicle.vehicleId.flatMap { citywayDestinationByVehicleId[$0] }
            ?? list.last?.stopPointName
        let hasMeta = (lineNumber?.isEmpty == false)
            || (destination?.isEmpty == false)
            || !list.isEmpty
        if hasMeta {
            return CitywaySDHVehicleMatching.vehicleMetaBelongsToRoute(
                lineNumber: lineNumber,
                destination: destination,
                stopTimeList: list,
                routeShortName: short,
                stopTimes: stopTimes,
                tripHeadsigns: citywayTripHeadsigns
            )
        }
        // Sans métadonnées Cityway : ne pas importer depuis le cache multi-lignes.
        // Garder un bus déjà suivi sur cette fiche, ou un trip GTFS de la ligne.
        if citywayLiveVehicles[vehicle.id] != nil { return true }
        if let tid = vehicle.tripId,
           !CitywaySDHVehicleMatching.isUnresolvedCitywayTripId(tid, trips: trips),
           trips.contains(where: { SupabaseService.tripIdsMatch($0.tripId, tid) }) {
            return true
        }
        return false
    }

    /// Purge les bus d’une autre ligne (cache multi-lignes / pushes sans LineNumber).
    private func purgeCitywayVehiclesNotOnRoute() {
        let dropKeys = citywayLiveVehicles.keys.filter { key in
            guard let vehicle = citywayLiveVehicles[key] else { return false }
            // Hors ligne Cityway (plus de push / fix trop vieux) ou mauvaise ligne.
            if VehicleLastMovedStore.shouldDropFromMap(vehicle) { return true }
            return !citywayStoredVehicleBelongsToRoute(vehicle)
        }
        for key in dropKeys {
            citywayLiveVehicles.removeValue(forKey: key)
            citywayJourneyByVehicleId.removeValue(forKey: key)
            citywayResolvedTripByVehicleId.removeValue(forKey: key)
            citywayStopTimesByVehicleId.removeValue(forKey: key)
            citywayLineNumberByVehicleId.removeValue(forKey: key)
            citywayDestinationByVehicleId.removeValue(forKey: key)
        }
        // VJourneyId d’un bus purgé : jeter sa StopTimeList pour ne pas coller
        // ses retards sur une autre course affichée.
        let liveVjs = Set(citywayJourneyByVehicleId.values)
        citywayStopTimesByJourneyId = citywayStopTimesByJourneyId.filter { liveVjs.contains($0.key) }
        if !dropKeys.isEmpty {
            let keys = Array(dropKeys)
            VehicleLastMovedStore.forget(keys: keys)
            Task {
                await CitywaySDHPositionCache.shared.remove(
                    vehicleKeys: keys,
                    networkId: route.networkId,
                    routeId: route.routeId
                )
            }
        }
    }

    /// Index du 1er arrêt non passé — 1 seul calcul par tick (chaque rangée le
    /// demande via `isNextStop` / `isBusAtStop`).
    var nextStopIndex: Int? {
        let key = timelineTickKey
        if cachedNextStopKey == key { return cachedNextStopIndexValue }
        // Cycle éventuel via `isStopPassed` → valeur du tick précédent.
        if nextStopReentrancy { return cachedNextStopIndexValue }
        nextStopReentrancy = true
        defer { nextStopReentrancy = false }
        let idx = stopTimes.firstIndex(where: { !isStopPassed($0) })
        cachedNextStopKey = key
        cachedNextStopIndexValue = idx
        return idx
    }
    var nextStop: StopTimeEntry? { nextStopIndex.flatMap { stopTimes[safe: $0] } }
    func isNextStop(_ s: StopTimeEntry) -> Bool {
        guard let idx = stopIndex(of: s) else { return false }
        return idx == nextStopIndex
    }

    /// Villes propagées pour la timeline (enrichies PostGIS + fallbacks stop_desc / « Ville - Arrêt »).
    private var propagatedCityLabels: [Int: String] {
        if cachedCityLabelsGeneration != stopsGeneration {
            cachedCityLabels = TimetableStopCity.propagated(for: stopTimes)
            cachedCityLabelsGeneration = stopsGeneration
        }
        return cachedCityLabels
    }

    func cityLabel(at index: Int) -> String? {
        propagatedCityLabels[index]
    }

    func cityLabel(for stop: StopTimeEntry) -> String? {
        guard let index = stopIndex(of: stop) else {
            return TimetableStopCity.directCity(for: stop)
        }
        return cityLabel(at: index)
    }

    /// Retard propre à CET arrêt, sans repli sur le retard trip : un retard trip
    /// global (souvent hérité d'un seul arrêt en anomalie) décalerait tout
    /// l'horaire et recalerait en arrière un bus déjà plus loin.
    /// Ne lit **pas** `realtimeDelay(for:)` → pas de récursion via `isStopPassed`.
    func stopOnlyDelayMinutes(_ stop: StopTimeEntry) -> Int {
        if isCurrentTripManuallyDelayed { return currentTripDelay }
        if usesPublishedIDFMRealtime { return publishedIDFMDelay(for: stop) ?? 0 }
        if let seq = stop.stopSequence, let d = realtimeStopDelaysBySequence[seq] { return d }
        guard let stopId = stop.stopId, !stopId.isEmpty else { return 0 }
        if let d = realtimeStopDelaysByStopId[stopId] { return d }
        return realtimeStopDelaysByStopId.first { key, _ in
            key == stopId || key.hasSuffix(stopId) || stopId.hasSuffix(key)
                || key.hasSuffix(":\(stopId)") || stopId.hasSuffix(":\(key)")
        }?.value ?? 0
    }

    /// L'horaire attendu de l'arret est atteint (a `scheduleAheadTolerance` pres).
    /// Sert de plafond a la progression basee sur la sequence vehicule.
    /// Un pic de retard API isole (ex. +31 sur un seul arret) ne doit pas
    /// figer le bus : si un arret suivant est deja "due", on traite celui-ci
    /// comme atteint aussi.
    func isStopDue(_ stop: StopTimeEntry) -> Bool {
        guard let dep = stop.departureDate(referenceDate: currentServiceDate) else { return true }
        let effective = dep.addingTimeInterval(Double(stopOnlyDelayMinutes(stop) * 60))
        if effective.timeIntervalSince(now) <= Self.scheduleAheadTolerance {
            return true
        }
        // Anomalie : theorique deja passe mais Effective fantome → regarder la suite.
        guard dep.timeIntervalSince(now) <= Self.scheduleAheadTolerance,
              let idx = stopIndex(of: stop)
        else { return false }
        let end = min(idx + 4, stopTimes.count - 1)
        guard end > idx else { return false }
        for k in (idx + 1)...end {
            guard let depK = stopTimes[k].departureDate(referenceDate: currentServiceDate) else { continue }
            let effK = depK.addingTimeInterval(Double(stopOnlyDelayMinutes(stopTimes[k]) * 60))
            if effK.timeIntervalSince(now) <= Self.scheduleAheadTolerance { return true }
            if depK.timeIntervalSince(now) > Self.scheduleAheadTolerance { return false }
        }
        return false
    }

    func isStopPassed(_ stop: StopTimeEntry) -> Bool {
        if let idx = stopIndex(of: stop),
           exceptionalFlags(at: idx).isSkippedByExceptional {
            return true
        }
        // Retard manuel : progression basée sur l'horaire décalé (comme React
        // `realtime_departure_time`), pas sur la séquence véhicule.
        if isCurrentTripManuallyDelayed {
            guard isToday else { return false }
            guard let dep = stop.departureDate(referenceDate: currentServiceDate) else { return true }
            let effective = dep.addingTimeInterval(Double(currentTripDelay * 60))
            return effective.timeIntervalSince(now) < -30
        }

        guard isToday else { return false }

        // Pendant ◀ ▶ / load arrêts : repli horaire uniquement (pas de resolve GPS).
        if isSwitchingTrip {
            guard let dep = stop.departureDate(referenceDate: currentServiceDate) else { return true }
            let stopDelay = stopOnlyDelayMinutes(stop)
            let tripDelay = currentUnscopedRealtimeTripDelay ?? 0
            let delayMin = stopDelay != 0 ? stopDelay : tripDelay
            let effective = dep.addingTimeInterval(Double(delayMin * 60))
            return effective.timeIntervalSince(now) < -30
        }

        // Véhicule connecté : même index cible que l'icône bus (React
        // `isBusPastThisStop`, qui réutilise le `vehicleStopIndex` du trait).
        // Le trait, l'icône et l'opacité des cards restent donc cohérents.
        if let stopIdx = stopIndex(of: stop),
           let vehicle = currentTripVehicle,
           !VehicleLastMovedStore.shouldDropFromMap(vehicle),
           let target = timelineVehicleStopIndex {
            // Bus encore au tout premier arrêt : rien n'est passé.
            if target == 0 { return false }
            let stopped = vehicleIsParked(at: target, vehicle: vehicle)
            // Comparaison sur `stop_sequence` (et non les index) pour les lignes
            // qui repassent par le même arrêt ; repli index si absente.
            guard let stopSeq = stop.stopSequence,
                  let targetSeq = stopTimes[safe: target]?.stopSequence
            else {
                return stopped ? stopIdx < target : stopIdx <= target - 1
            }
            if stopped { return stopSeq < targetSeq }
            guard let previousSeq = stopTimes[safe: target - 1]?.stopSequence else {
                return stopIdx <= target - 1
            }
            return stopSeq <= previousSeq
        }

        // Véhicule frais avec séquence (sans GPS résolu) :
        // stopSequence = arrêt courant ou prochain (IN_TRANSIT_TO) → pas encore passé.
        if isCurrentTripStarted,
           isStopDue(stop),
           let vehicle = currentTripVehicle,
           !VehicleLastMovedStore.shouldDropFromMap(vehicle),
           let vehicleSeq = vehicle.stopSequence,
           let stopSeq = stop.stopSequence {
            if let vIdx = stopTimes.firstIndex(where: { $0.stopSequence == vehicleSeq }),
               vehicleDistanceToStop(vehicle, stop: stopTimes[vIdx]) > 200 {
                // Repli horaire ci-dessous.
            } else {
                return stopSeq < vehicleSeq
            }
        }

        // Horaire effectif (théorique + retard) — seulement sans GPS fiable.
        guard let dep = stop.departureDate(referenceDate: currentServiceDate) else { return true }
        let stopDelay = stopOnlyDelayMinutes(stop)
        let tripDelay = currentUnscopedRealtimeTripDelay ?? 0
        let delayMin = stopDelay != 0 ? stopDelay : tripDelay
        let effective = dep.addingTimeInterval(Double(delayMin * 60))
        return effective.timeIntervalSince(now) < -30
    }

    /// Indique si le bus est PHYSIQUEMENT à `stop`. Hiérarchie de signaux :
    ///   1) Le stop doit être le PROCHAIN arrêt non passé (pas un futur lointain).
    ///   2) Proximité GPS < 30 m du stop → vrai (signal le plus fiable).
    ///   3) Sinon, si flux GTFS-RT déclare `STOPPED_AT` ET match stop_id/sequence,
    ///      on accepte.
    /// Pas de fallback temporel (la progression peut atteindre 95 % à 100 m
    /// du stop sur les long segments → faux positifs).
    func isBusAtStop(_ stop: StopTimeEntry) -> Bool {
        guard let idx = stopIndex(of: stop) else { return false }
        return idx == busAtStopIndex
    }

    /// Seul le prochain arrêt non passé peut porter le bus (cf. `isBusAtStop`) :
    /// on le résout une fois par tick au lieu de rejouer tout le test — et les
    /// distances GPS — pour chacune des rangées de la timeline.
    private var busAtStopIndex: Int? {
        let key = timelineTickKey
        if cachedBusAtStopKey == key { return cachedBusAtStopIndexValue }
        let idx = resolveBusAtStopIndex()
        cachedBusAtStopKey = key
        cachedBusAtStopIndexValue = idx
        return idx
    }

    private func resolveBusAtStopIndex() -> Int? {
        guard isToday, !currentTripCancelled else { return nil }
        guard let vehicle = currentTripVehicle,
              !VehicleLastMovedStore.shouldDropFromMap(vehicle) else { return nil }
        guard let stopIdx = nextStopIndex, let stop = stopTimes[safe: stopIdx] else { return nil }
        if isStopSkipped(stop, at: stopIdx) { return nil }

        // Signal STOPPED_AT + correspondance stop_id ou séquence.
        // Aligné sur la petite timeline (VehicleInfoPanel.isVehicleStoppedAtCurrentStop)
        // qui fait confiance au statut opérateur sans vérification GPS.
        let rawStatus = vehicle.currentStatus?.uppercased() ?? ""
        let isStoppedStatus = rawStatus.contains("STOPPED_AT") || rawStatus == "STOPPED" || rawStatus == "1"

        let stopIdMatches: Bool = {
            guard let stopId = stop.stopId, let vehicleStopId = vehicle.stopId,
                  !stopId.isEmpty else { return false }
            return stopId == vehicleStopId
        }()
        let seqMatches: Bool = {
            guard let stopSeq = stop.stopSequence, let vehicleSeq = vehicle.stopSequence
            else { return false }
            return stopSeq == vehicleSeq
        }()

        // GPS < 40 m → confirmation forte, sauf si un arrêt précédent est plus proche
        // (Pont Royal encore devant alors que Gambetta est à < 40 m à vol d’oiseau)
        // ou si le bus a déjà repartí le long du trajet.
        if let coord = vehicle.coordinate,
           let lat = stop.stops?.stopLat, let lon = stop.stops?.stopLon {
            let vehicleLoc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
            let dist = vehicleLoc.distance(from: CLLocation(latitude: lat, longitude: lon))
            if dist < 40,
               !vehicleHasLeftStopAlongRoute(vehicleLoc: vehicleLoc, stopIndex: stopIdx) {
                var earlierCloser = false
                if stopIdx > 0 {
                    for i in 0..<stopIdx {
                        guard let la = stopTimes[i].stops?.stopLat,
                              let lo = stopTimes[i].stops?.stopLon else { continue }
                        let d = vehicleLoc.distance(from: CLLocation(latitude: la, longitude: lo))
                        if d + 25 < dist { earlierCloser = true; break }
                    }
                }
                if !earlierCloser { return stopIdx }
            }
        }

        // Statut STOPPED_AT + correspondance identifiant : signal opérateur fiable
        // si le GPS ne contredit pas. Sinon Order/sticky en avance → « à l'arrêt »
        // à 8 Mai alors que la carte (GPS) est encore à Gare SNCF.
        // Et inversement : STOPPED_AT collé à Gare alors que le bus roule déjà
        // vers Chemin Vert → ne pas recoller l'icône.
        if isStoppedStatus && (stopIdMatches || seqMatches) {
            if let coord = vehicle.coordinate,
               let lat = stop.stops?.stopLat, let lon = stop.stops?.stopLon {
                let vehicleLoc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                let dist = vehicleLoc.distance(from: CLLocation(latitude: lat, longitude: lon))
                if dist > 120 { return nil }
                if vehicleHasLeftStopAlongRoute(vehicleLoc: vehicleLoc, stopIndex: stopIdx) {
                    return nil
                }
            }
            return stopIdx
        }
        return nil
    }

    /// Bus déjà en aval de l'arrêt le long du trajet (réf. RN `vehicleHasLeftStop`).
    private func vehicleHasLeftStopAlongRoute(
        vehicleLoc: CLLocation,
        stopIndex: Int
    ) -> Bool {
        // Tracé réel disponible → comparer les abscisses curvilignes. Le repli
        // ci-dessous projette sur la droite `arrêt → arrêt suivant`, qui dans une
        // côte en lacet pointe vers l'arrière : un bus qui approche encore s'y
        // projetait « après » l'arrêt, et la timeline le grisait à tort.
        if let passed = shapeFix?.hasPassed(stopIndex: stopIndex) {
            return passed
        }
        guard stopIndex >= 0, stopIndex < stopTimes.count - 1,
              let fromLat = stopTimes[stopIndex].stops?.stopLat,
              let fromLon = stopTimes[stopIndex].stops?.stopLon,
              let toLat = stopTimes[stopIndex + 1].stops?.stopLat,
              let toLon = stopTimes[stopIndex + 1].stops?.stopLon
        else { return false }
        let from = CLLocation(latitude: fromLat, longitude: fromLon)
        let to = CLLocation(latitude: toLat, longitude: toLon)
        let segment = from.distance(from: to)
        guard segment > 1 else { return false }
        let dFrom = vehicleLoc.distance(from: from)
        let dTo = vehicleLoc.distance(from: to)
        let past = (segment * segment + dFrom * dFrom - dTo * dTo) / (2 * segment)
        return past >= 15
    }

    /// Le bus peut-il être physiquement sur le segment `idx-1 → idx` du trajet
    /// affiché ? La marge suit la longueur du segment : en interurbain un bus
    /// bien en ligne est parfois à plusieurs centaines de mètres des deux arrêts.
    private func vehicleIsPlausiblyOnSegment(
        endingAt idx: Int,
        vehicle: ActiveVehiclePosition
    ) -> Bool {
        guard let target = stopTimes[safe: idx] else { return false }
        let dTarget = vehicleDistanceToStop(vehicle, stop: target)
        // Coordonnées d'arrêt inconnues → ne pas juger.
        guard dTarget != .greatestFiniteMagnitude else { return true }
        let previous = idx > 0 ? stopTimes[safe: idx - 1] : nil
        let dPrevious = previous.map { vehicleDistanceToStop(vehicle, stop: $0) }
            ?? .greatestFiniteMagnitude
        let segment: CLLocationDistance = {
            guard let previous,
                  let aLat = previous.stops?.stopLat, let aLon = previous.stops?.stopLon,
                  let bLat = target.stops?.stopLat, let bLon = target.stops?.stopLon
            else { return 0 }
            return CLLocation(latitude: aLat, longitude: aLon)
                .distance(from: CLLocation(latitude: bLat, longitude: bLon))
        }()
        return min(dTarget, dPrevious) <= max(700, segment * 0.75)
    }

    /// Ancrage timeline comme la carte : GPS + StopTimeList, sans sticky périmé.
    /// `nil` si pas de GPS / pas de résolution.
    func timelineGpsAnchorIndex() -> Int? {
        let tripKey = currentTripId ?? ""
        let second = Int(now.timeIntervalSince1970)
        if cachedGpsAnchorTripId == tripKey, cachedGpsAnchorSecond == second {
            return cachedGpsAnchorIndex
        }
        // Réentrance (ex. isStopPassed pendant resolve) → ne pas recalculer.
        if gpsAnchorReentrancy {
            return cachedGpsAnchorIndex
        }
        gpsAnchorReentrancy = true
        defer { gpsAnchorReentrancy = false }

        guard let vehicle = currentTripVehicle,
              !VehicleLastMovedStore.shouldDropFromMap(vehicle),
              let coord = vehicle.coordinate,
              !stopTimes.isEmpty
        else {
            cachedGpsAnchorTripId = tripKey
            cachedGpsAnchorSecond = second
            cachedGpsAnchorIndex = nil
            return nil
        }

        let list = citywayStopTimesByVehicleId[vehicle.id]
            ?? vehicle.vehicleId.flatMap { citywayStopTimesByVehicleId[$0] }

        // Garder l’Order Server R seulement s’il est cohérent avec le GPS.
        let rawOrder: Int? = {
            guard let seq = vehicle.stopSequence,
                  let idx = stopTimes.firstIndex(where: { $0.stopSequence == seq }),
                  vehicleDistanceToStop(vehicle, stop: stopTimes[idx]) <= 200
            else { return nil }
            return seq
        }()

        // Ancre GPS pure (minIndex 0) : le plancher sticky sert uniquement
        // à l'icône timeline, pas à marquer les arrêts passés / carte.
        guard let resolved = CitywaySDHTimelineAnchor.resolve(
            coordinate: coord,
            vehicleStatus: vehicle.currentStatus,
            rawCitywayOrder: rawOrder,
            stopTimeList: list,
            stops: stopTimes,
            minIndex: 0,
            delayMinutesForStop: { self.stopOnlyDelayMinutes($0) },
            now: now,
            networkId: route.networkId
        ) else {
            cachedGpsAnchorTripId = tripKey
            cachedGpsAnchorSecond = second
            cachedGpsAnchorIndex = nil
            return nil
        }

        // `resolve` a déjà tranché l'occurrence (boucle, homonymes) : on reprend
        // son index. Le retrouver par `stopId` ramènerait au 1er passage.
        let idx: Int? = {
            if stopTimes.indices.contains(resolved.stopIndex) {
                return resolved.stopIndex
            }
            if let seq = resolved.stopSequence,
               let i = stopTimes.firstIndex(where: { $0.stopSequence == seq }) {
                return i
            }
            return nil
        }()
        // Plafond horaire sans rappeler isStopPassed (anti freeze).
        var capped = idx.map { scheduleCappedStopIndex($0, vehicle: vehicle) }
        // Bus hors du couloir de CE trajet : l'arrêt « le plus proche » n'a alors
        // aucun sens (icône posée sur un arrêt au hasard). Mieux vaut pas d'ancre.
        if let target = capped, !vehicleIsPlausiblyOnSegment(endingAt: target, vehicle: vehicle) {
            capped = nil
        }
        cachedGpsAnchorTripId = tripKey
        cachedGpsAnchorSecond = second
        cachedGpsAnchorIndex = capped
        return capped
    }

    /// Ramène un index d’ancrage au dernier arrêt plausible (horaire + GPS).
    /// Aligné RouteMapView.scheduleCappedIndex — évite 8 Mai à 16:10 si Gare.
    /// Pas d’échappatoire GPS sur le terminus tant que l’horaire est encore tôt
    /// (bus en pause à Arrivée collé sur une course future).
    private func scheduleCappedStopIndex(_ idx: Int, vehicle: ActiveVehiclePosition) -> Int {
        let target = min(max(0, idx), stopTimes.count - 1)
        guard let stop = stopTimes[safe: target], !isStopDue(stop) else { return target }
        let atLast = target == stopTimes.count - 1
        let dueCount = stopTimes.filter { isStopDue($0) }.count
        let earlyCeiling = dueCount < max(2, stopTimes.count / 2)
        if atLast, earlyCeiling {
            guard let capped = stopTimes.lastIndex(where: { isStopDue($0) }) else { return 0 }
            return min(capped + 1, target)
        }
        if let coord = vehicle.coordinate,
           let lat = stop.stops?.stopLat, let lon = stop.stops?.stopLon {
            let d = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                .distance(from: CLLocation(latitude: lat, longitude: lon))
            if d < 40,
               !isScheduleCapTerminusFalsePositive(candidateIndex: target, vehicleCoord: coord) {
                return target
            }
        }
        guard let capped = stopTimes.lastIndex(where: { isStopDue($0) }) else { return 0 }
        return min(capped + 1, target)
    }

    /// Terminus d’arrivée GPS alors que la course n’y est pas encore due.
    private func isScheduleCapTerminusFalsePositive(
        candidateIndex: Int,
        vehicleCoord: CLLocationCoordinate2D
    ) -> Bool {
        guard stopTimes.count >= 3, candidateIndex == stopTimes.count - 1 else { return false }
        let dueCount = stopTimes.filter { isStopDue($0) }.count
        guard dueCount < max(2, stopTimes.count / 2) else { return false }
        // Boucle Départ≈Arrivée : GPS près des deux.
        if let first = stopTimes.first, let last = stopTimes.last,
           let flat = first.stops?.stopLat, let flon = first.stops?.stopLon,
           let llat = last.stops?.stopLat, let llon = last.stops?.stopLon {
            let firstLoc = CLLocation(latitude: flat, longitude: flon)
            let lastLoc = CLLocation(latitude: llat, longitude: llon)
            let vLoc = CLLocation(latitude: vehicleCoord.latitude, longitude: vehicleCoord.longitude)
            if firstLoc.distance(from: lastLoc) < 150, vLoc.distance(from: firstLoc) < 120 {
                return true
            }
        }
        // Sens unique : déjà au poteau d’arrivée alors que presque aucun arrêt n’est due.
        return dueCount <= 1
    }

    func delayMinutes(for tripId: String) -> Int? {
        if let manual = delayedTrips[tripId]?.delayMinutes { return manual }
        guard !usesPublishedIDFMRealtime else { return nil }
        if let live = realtimeTripDelays[tripId] { return live }
        return nil
    }

    func realtimeDelay(for stop: StopTimeEntry) -> Int? {
        if currentTripCancelled { return nil }
        if let idx = stopIndex(of: stop), isStopSkipped(stop, at: idx) {
            return nil
        }

        // Priorité 1 : délai manuel admin — prime sur le temps réel (React Horaires.js).
        if isCurrentTripManuallyDelayed {
            return currentTripDelay
        }

        // IDFM already corroborates the exact service day, including 25h services.
        // Do not invent a floor, a trip-wide delay or a forecast at a missing call.
        if usesPublishedIDFMRealtime { return publishedIDFMDelay(for: stop) }

        // Les données GTFS-RT / SIRI / Cityway live ne s'appliquent qu'à aujourd'hui.
        if isToday {
            let tripDelay = currentUnscopedRealtimeTripDelay
            // `isStopPassed` ne lit plus les delays par arrêt → plus de récursion
            // quand Server R / SIRI laisse 0 (Expected≈Aimed).
            let passed = isStopPassed(stop)
            // Arrêt encore à desservir : une heure annoncée déjà dépassée est
            // forcément périmée → plancher sur la progression réelle du bus.
            func floored(_ delay: Int) -> Int {
                passed ? delay : announcedDelayFloor(delay, for: stop)
            }

            // Priorité 1 : délai spécifique à cet arrêt (séquence)
            if let stopSequence = stop.stopSequence, let delay = realtimeStopDelaysBySequence[stopSequence] {
                // Toujours faire confiance à la mesure propre (y compris 0 = à l'heure).
                // Ne pas repeindre un RecordedCall / Expected KO2 à l'heure avec le
                // retard trip global (sinon arrêts intermédiaires « +N min » à tort).
                return floored(delay)
            }
            // Priorité 2 : délai spécifique à cet arrêt (stop_id, match flou SIRI/GTFS)
            if let stopId = stop.stopId {
                let delay: Int? = {
                    if let d = realtimeStopDelaysByStopId[stopId] { return d }
                    return realtimeStopDelaysByStopId.first(where: { key, _ in
                        SupabaseService.tripIdsMatch(key, stopId)
                    })?.value
                }()
                if let delay { return floored(delay) }
            }
            // Priorité 3 : délai global du trip — seulement si pas de mesure d'arrêt.
            // Palm Bus / feeds « arrêts restants » : les arrêts déjà passés n'ont
            // souvent aucune mesure propre. Forcer 0 les laissait tous verts alors
            // que React propageait le retard course (`interpolateMissingDelays`).
            // Les arrêts avec mesure explicite (y compris 0) restent en prio 1/2.
            if let tripDelay {
                return floored(tripDelay)
            }
        }
        return nil
    }

    /// Estime le retard (en minutes) à partir de la position GPS du véhicule
    /// et des horaires théoriques. On cherche le segment d'arrêts le plus proche
    /// du bus, on interpole l'heure théorique à cette position, puis on compare
    /// avec l'heure actuelle.
    ///
    /// Aligné RN `estimateDelayFromGPS` : refuse l'estimation au terminus
    /// partagé d'une boucle, pénalise les segments loin de l'horaire attendu,
    /// et ne traite pas le battement au quai comme une avance (−N min fantôme).
    private func estimateDelayFromGPS(
        vehicleCoord: CLLocationCoordinate2D,
        stops: [StopTimeEntry],
        now: Date
    ) -> Int? {
        guard stops.count >= 2 else { return nil }
        if isLoopTerminusDelayAmbiguous(vehicleCoord: vehicleCoord) {
            return nil
        }

        let vehicleLoc = CLLocation(latitude: vehicleCoord.latitude, longitude: vehicleCoord.longitude)

        // Index horaire attendu (sans retard) — désambiguïse les boucles.
        var preferIndex = 0
        for (i, stop) in stops.enumerated() {
            guard let dep = stop.departureDate(referenceDate: currentServiceDate) else { continue }
            if dep <= now {
                preferIndex = i
            } else {
                break
            }
        }
        let indexPenaltyM: Double = 15

        struct Candidate {
            let segmentIndex: Int
            let fraction: Double
            let distance: Double
            let cost: Double
        }

        var best: Candidate?

        for i in 0..<(stops.count - 1) {
            guard let aLat = stops[i].stops?.stopLat,
                  let aLon = stops[i].stops?.stopLon,
                  let bLat = stops[i + 1].stops?.stopLat,
                  let bLon = stops[i + 1].stops?.stopLon else { continue }

            let aLoc = CLLocation(latitude: aLat, longitude: aLon)
            let bLoc = CLLocation(latitude: bLat, longitude: bLon)
            let segLen = aLoc.distance(from: bLoc)
            guard segLen > 1 else { continue }

            let dA = vehicleLoc.distance(from: aLoc)
            let dB = vehicleLoc.distance(from: bLoc)
            let fraction = max(0, min(1, (dA * dA + segLen * segLen - dB * dB) / (2 * segLen * segLen)))

            let projLat = aLat + fraction * (bLat - aLat)
            let projLon = aLon + fraction * (bLon - aLon)
            let projLoc = CLLocation(latitude: projLat, longitude: projLon)
            let dist = vehicleLoc.distance(from: projLoc)
            let cost = dist + Double(abs(i - preferIndex)) * indexPenaltyM

            if best == nil || cost < best!.cost {
                best = Candidate(segmentIndex: i, fraction: fraction, distance: dist, cost: cost)
            }
        }

        guard let match = best, match.distance < 2000 else { return nil }

        let stopA = stops[match.segmentIndex]
        let stopB = stops[match.segmentIndex + 1]

        guard let dateA = stopA.departureDate(referenceDate: currentServiceDate),
              let dateB = stopB.departureDate(referenceDate: currentServiceDate) else { return nil }

        let scheduledInterval = dateB.timeIntervalSince(dateA)
        guard scheduledInterval > 0 else { return nil }

        let interpolatedDate = dateA.addingTimeInterval(scheduledInterval * match.fraction)
        let delaySeconds = now.timeIntervalSince(interpolatedDate)
        var delayMinutes = Int(round(delaySeconds / 60.0))

        if abs(delayMinutes) > 60 { return nil }

        // Avance GPS au poteau avant l'heure théorique = battement, pas une avance.
        // (Astrobus : −7 min fantôme alors que le GTFS-RT dit ~à l'heure.)
        if delayMinutes < 0 {
            if !isCurrentTripStarted { return 0 }
            // Snap près d'un arrêt dont l'heure n'est pas encore due / juste due.
            var nearestIdx = -1
            var nearestDist = Double.greatestFiniteMagnitude
            for (i, stop) in stops.enumerated() {
                guard let lat = stop.stops?.stopLat, let lon = stop.stops?.stopLon else { continue }
                let d = vehicleLoc.distance(from: CLLocation(latitude: lat, longitude: lon))
                let preferBias = preferIndex >= 0 ? Double(abs(i - preferIndex)) * 0.01 : 0
                let score = d + preferBias
                if score < nearestDist {
                    nearestDist = d
                    nearestIdx = i
                }
            }
            if nearestIdx >= 0, nearestDist < 80,
               let dep = stops[nearestIdx].departureDate(referenceDate: currentServiceDate) {
                // À quai / approche : une avance GPS < 10 min = battement, pas « −7 min ».
                if dep > now.addingTimeInterval(-60), delayMinutes > -10 {
                    return 0
                }
            }
        }

        return delayMinutes
    }

    /// Ligne boucle : GPS près du 1er ET du dernier arrêt → une estimation
    /// de retard placerait le bus en fin de course précédente (+N min fantôme).
    private func isLoopTerminusDelayAmbiguous(vehicleCoord: CLLocationCoordinate2D) -> Bool {
        guard stopTimes.count >= 3,
              let first = stopTimes.first,
              let last = stopTimes.last,
              let flat = first.stops?.stopLat, let flon = first.stops?.stopLon,
              let llat = last.stops?.stopLat, let llon = last.stops?.stopLon
        else { return false }
        let firstLoc = CLLocation(latitude: flat, longitude: flon)
        let lastLoc = CLLocation(latitude: llat, longitude: llon)
        guard firstLoc.distance(from: lastLoc) < 150 else { return false }
        let vLoc = CLLocation(latitude: vehicleCoord.latitude, longitude: vehicleCoord.longitude)
        return vLoc.distance(from: firstLoc) < 120 && vLoc.distance(from: lastLoc) < 120
    }

    /// Retard mesuré sur la position réelle du bus (1 résolution / tick).
    private var gpsDelayFloorMinutes: Int {
        let key = timelineTickKey
        if cachedGpsDelayFloorKey == key { return cachedGpsDelayFloorValue }
        let value = resolveGpsDelayFloorMinutes()
        cachedGpsDelayFloorKey = key
        cachedGpsDelayFloorValue = value
        return value
    }

    private func resolveGpsDelayFloorMinutes() -> Int {
        guard isToday, !currentTripCancelled, !isCurrentTripManuallyDelayed,
              isCurrentTripStarted, isCurrentTripVehicleConnected,
              let vehicle = currentTripVehicle,
              let coord = vehicle.coordinate,
              !isLoopTerminusDelayAmbiguous(vehicleCoord: coord),
              let estimated = estimateDelayFromGPS(
                vehicleCoord: coord,
                stops: stopTimes,
                now: now
              )
        else { return 0 }
        return max(0, estimated)
    }

    /// Un arrêt pas encore desservi ne peut pas être annoncé dans le passé.
    /// Server R laisse souvent `Expected == Aimed` en aval du bus (retard pas
    /// encore propagé) : l'arrêt s'affichait « à l'heure » 15 min trop tôt, donc
    /// avant l'arrêt où se trouve le bus. On remonte alors au retard mesuré par
    /// GPS, au minimum jusqu'à l'heure courante. Une mesure opérateur plus forte
    /// et une prévision encore à venir restent intactes.
    private func announcedDelayFloor(_ delay: Int, for stop: StopTimeEntry) -> Int {
        guard let dep = stop.departureDate(referenceDate: currentServiceDate) else { return delay }
        let announced = dep.addingTimeInterval(Double(delay * 60))
        guard now.timeIntervalSince(announced) > Self.announcedTimeStaleTolerance else {
            return delay
        }
        let sinceScheduled = now.timeIntervalSince(dep) / 60
        guard sinceScheduled > 0, sinceScheduled <= 120 else { return delay }
        return max(delay, max(Int(sinceScheduled.rounded(.down)), gpsDelayFloorMinutes))
    }

    /// Distances affichées lissées (anti-jitter GPS : 5 m → 18 m → 2 m).
    /// Clé = stop id / sequence du trajet courant.
    private var smoothedDistanceByStopKey: [String: CLLocationDistance] = [:]
    private var smoothedDistanceTripId: String?

    func distanceLabel(for stop: StopTimeEntry) -> String? {
        guard isCurrentTripVehicleConnected else { return nil }
        guard !isStopPassed(stop) else { return nil }
        guard let meters = oneWayDistanceMeters(to: stop) else { return nil }
        if meters < 1000 {
            return "\(Int(meters.rounded())) m"
        }
        return String(format: "%.1f km", meters / 1000)
    }

    /// Distance **le long du trajet** (sens unique), pas à vol d’oiseau.
    /// - Uniquement les arrêts encore devant le bus
    /// - Monotone : arrêt suivant ≥ arrêt précédent
    /// - Lissé : le GPS ne peut pas remonter de 5→18 m sans vrai écart
    private func oneWayDistanceMeters(to targetStop: StopTimeEntry) -> CLLocationDistance? {
        guard let tripId = currentTripId,
              let vehicle = currentTripVehicle,
              let vehicleCoordinate = vehicle.coordinate,
              !stopTimes.isEmpty
        else { return nil }

        if smoothedDistanceTripId != tripId {
            smoothedDistanceByStopKey = [:]
            smoothedDistanceTripId = tripId
        }

        guard let targetIndex = stopIndex(of: targetStop) else { return nil }

        // Avant le départ théorique : afficher toutes les distances depuis le
        // quai (aligné RN). Sinon une séquence Cityway trop tôt masquait les
        // premiers arrêts une fraction de seconde.
        let anchorIdx: Int
        if !isCurrentTripStarted {
            anchorIdx = 0
        } else {
            // Même arrêt cible que l'icône bus, pour ne pas masquer la distance
            // d'un arrêt que le bus n'a pas encore atteint.
            anchorIdx = timelineVehicleStopIndex
                ?? timelineGpsAnchorIndex()
                ?? stickyTimelineStopIndex
                ?? vehicle.stopSequence.flatMap { seq in
                    stopTimes.firstIndex(where: { ($0.stopSequence ?? -1) >= seq })
                }
                ?? 0
        }

        // Arrêt déjà dépassé sur le parcours → pas de distance (évite 54 m
        // sur Noailles alors que le bus est déjà vers Franc Marché à 41 m).
        guard targetIndex >= anchorIdx else { return nil }

        func coord(_ entry: StopTimeEntry) -> CLLocationCoordinate2D? {
            guard let lat = entry.stops?.stopLat, let lon = entry.stops?.stopLon else { return nil }
            return CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }

        let vehicleLoc = CLLocation(
            latitude: vehicleCoordinate.latitude,
            longitude: vehicleCoordinate.longitude
        )

        // Segment courant : bus → prochain arrêt (ou arrêt ancré si on y est).
        guard let anchorStop = stopTimes[safe: anchorIdx],
              let anchorCoord = coord(anchorStop)
        else { return nil }

        var raw: CLLocationDistance = vehicleLoc.distance(
            from: CLLocation(latitude: anchorCoord.latitude, longitude: anchorCoord.longitude)
        )

        if targetIndex > anchorIdx {
            for idx in anchorIdx..<targetIndex {
                guard let a = coord(stopTimes[idx]),
                      let b = coord(stopTimes[idx + 1]) else { continue }
                raw += CLLocation(
                    latitude: a.latitude, longitude: a.longitude
                ).distance(
                    from: CLLocation(latitude: b.latitude, longitude: b.longitude)
                )
            }
        }

        guard raw.isFinite, raw >= 0 else { return nil }

        // Monotonicité sens unique : chaque arrêt plus loin ≥ le précédent affiché.
        var floorFromPrevious: CLLocationDistance = 0
        if targetIndex > anchorIdx,
           let prev = stopTimes[safe: targetIndex - 1] {
            if let prevShown = smoothedDistanceByStopKey[distanceStopKey(prev)] {
                floorFromPrevious = prevShown
            } else if let prevRaw = oneWayDistanceMetersUncached(
                to: prev, anchorIdx: anchorIdx, vehicleLoc: vehicleLoc
            ) {
                floorFromPrevious = prevRaw
            }
        }
        raw = max(raw, floorFromPrevious)

        let key = distanceStopKey(targetStop)
        let smoothed: CLLocationDistance
        if let last = smoothedDistanceByStopKey[key] {
            if raw + 2 < last {
                // Approche réelle → on descend.
                smoothed = raw
            } else if raw > last + 35 {
                // Écart net (déviation / mauvais ancrage) → on accepte.
                smoothed = raw
            } else {
                // Jitter GPS (5→18 m) : garder la valeur basse.
                smoothed = last
            }
        } else {
            smoothed = raw
        }
        smoothedDistanceByStopKey[key] = smoothed
        return smoothed
    }

    private func distanceStopKey(_ stop: StopTimeEntry) -> String {
        if let sid = stop.stopId, !sid.isEmpty, let seq = stop.stopSequence {
            return "\(sid)#\(seq)"
        }
        return stop.id
    }

    /// Distance parcours brute (sans lissage) pour le plancher monotone.
    private func oneWayDistanceMetersUncached(
        to targetStop: StopTimeEntry,
        anchorIdx: Int,
        vehicleLoc: CLLocation
    ) -> CLLocationDistance? {
        guard let targetIndex = stopIndex(of: targetStop),
              targetIndex >= anchorIdx
        else { return nil }

        func coord(_ entry: StopTimeEntry) -> CLLocationCoordinate2D? {
            guard let lat = entry.stops?.stopLat, let lon = entry.stops?.stopLon else { return nil }
            return CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
        guard let anchorStop = stopTimes[safe: anchorIdx],
              let anchorCoord = coord(anchorStop)
        else { return nil }

        var total = vehicleLoc.distance(
            from: CLLocation(latitude: anchorCoord.latitude, longitude: anchorCoord.longitude)
        )
        if targetIndex > anchorIdx {
            for idx in anchorIdx..<targetIndex {
                guard let a = coord(stopTimes[idx]),
                      let b = coord(stopTimes[idx + 1]) else { continue }
                total += CLLocation(
                    latitude: a.latitude, longitude: a.longitude
                ).distance(
                    from: CLLocation(latitude: b.latitude, longitude: b.longitude)
                )
            }
        }
        return total
    }

    /// Si non-nil, `load()` positionnera le curseur sur ce trip au lieu du plus
    /// proche de l'heure actuelle. Utile quand on arrive depuis un favori.
    var initialTripId: String? = nil

    init(route: BusRoute, directionId: Int, initialDate: Date = Date()) {
        self.route = route
        self.directionId = directionId
        self.selectedDate = initialDate
    }

    deinit {
        realtimeTask?.cancel()
        nowTickTask?.cancel()
        disruptionRefreshTask?.cancel()
    }

    func startRealtimeUpdates() {
        // Tick `now` → re-render chaque seconde pour animer le bus sur la
        // timeline. Tâche dédiée : un fetch API lent ne décale pas l'animation.
        if nowTickTask == nil {
            nowTickTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { break }
                    self.now = Date()
                    self.rememberShapeProgress()
                    self.ratchetTimelineFloor()
                    self.syncCitywayConnectingClock()
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
        }
        // Cityway d’abord : marque « preferred » avant le 1er poll GTFS-RT
        // (sinon flash positions API puis saut vers SDH).
        startCitywayVehicleTracking()
        // Si la carte a déjà des positions Server R en cache, les coller tout
        // de suite (sans attendre resolve + SignalR) → plus de « Hors ligne » 5 s.
        Task { [weak self] in
            guard let self else { return }
            await self.mergeCitywayCacheIntoLiveIfFresher()
            if !self.citywayLiveVehicles.isEmpty {
                self.publishCitywayVehicles()
            }
        }
        // Refresh temps réel (positions véhicule, retards, annulations) toutes
        // les 15 s. Premier refresh immédiat pour ne pas attendre 15 s avant
        // d'avoir des données. Tâche séparée du tick `now` pour que le sleep
        // de 15 s soit garanti même si un fetch met 2-3 s.
        if realtimeTask == nil {
            realtimeTask = Task { [weak self] in
                // Laisse 400 ms au resolve Cityway pour poser le flag preferred.
                try? await Task.sleep(nanoseconds: 400_000_000)
                while !Task.isCancelled {
                    guard let self else { break }
                    if self.isToday {
                        if !self.stopTimes.isEmpty {
                            await self.refreshRealtimeStatus()
                            try? await Task.sleep(nanoseconds: 15_000_000_000)
                        } else {
                            // load() pas fini → ne pas brûler 15 s : réessayer vite.
                            try? await Task.sleep(nanoseconds: 500_000_000)
                        }
                    } else {
                        await self.refreshActiveRouteVehiclesOnly()
                        try? await Task.sleep(nanoseconds: 15_000_000_000)
                    }
                }
            }
        }
        startLineDisruptionUpdates()
    }

    func startLineDisruptionUpdates() {
        if disruptionRefreshTask == nil {
            disruptionRefreshTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                while !Task.isCancelled {
                    guard let self else { break }
                    await self.loadLineDisruptions()
                    let delay = IDFMTransportSource.matches(self.route.networkId)
                        ? await IDFMTrafficService.shared.refreshDelay() : 300
                    do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                    catch { break }
                    self.loadedLineDisruptions.removeAll { !OiseMobDisruptionFormatting.isRelevant($0) }
                }
            }
        }
    }

    func loadLineDisruptions() async {
        let lineNumber = route.routeShortName ?? route.routeId
        // Bannière info trafic : en cours + à venir (pas seulement activeOnlyAt).
        // Matching arrêts barrés : toutes les publiées ; le filtre "en cours"
        // reste dans `OiseMobDisruptionSkippedStops.compute`.
        async let allTask = OiseMobDisruptionService.shared.disruptionsForLine(
            networkId: route.networkId,
            routeShortName: lineNumber,
            routeId: route.routeId,
            activeOnlyAt: nil
        )
        let all = await allTask
        let now = Date()
        loadedLineDisruptions = all.disruptions.filter { OiseMobDisruptionFormatting.isRelevant($0, at: now) }
        lineDisruptionNetworkId = all.citywayNetworkId
        lineDisruptionsForStopMatching = all.disruptions
        refreshDisruptionSkippedStops()
    }

    /// Recalcule les arrêts barrés via `affectedStops` (perturbations Oise Mobilité).
    func refreshDisruptionSkippedStops() {
        guard let citywayId = lineDisruptionNetworkId,
              !stopTimes.isEmpty else {
            disruptionSkippedStops = .empty
            return
        }
        let lineNumber = route.routeShortName ?? route.routeId
        let currentTrip = trips[safe: currentTripIndex]
        let refDate = disruptionReferenceDateForSkippedStops()
        disruptionSkippedStops = OiseMobDisruptionSkippedStops.compute(
            disruptions: lineDisruptionsForStopMatching,
            citywayNetworkId: citywayId,
            routeShortName: lineNumber,
            routeId: route.routeId,
            directionId: directionId,
            tripHeadsign: currentTrip?.displayHeadsign,
            stopTimes: stopTimes,
            referenceDate: refDate
        )
    }

    /// Date/heure de référence pour savoir si une perturbation est active sur ce trajet
    /// (jour sélectionné + heure de départ du 1er arrêt), comme React `buildReferenceDate`.
    private func disruptionReferenceDateForSkippedStops() -> Date {
        stopTimes.first?.departureDate(referenceDate: currentServiceDate) ?? selectedDate
    }

    func stopRealtimeUpdates() {
        realtimeTask?.cancel()
        realtimeTask = nil
        nowTickTask?.cancel()
        nowTickTask = nil
        disruptionRefreshTask?.cancel()
        disruptionRefreshTask = nil
        stopCitywayVehicleTracking()
    }

    /// Souscription SignalR Cityway SDH (même source que oise-mobilite.fr).
    /// No-op si le réseau n'a pas de hub `/sdh/vehicles` (Amétis, Ilévia, etc.).
    private func startCitywayVehicleTracking() {
        guard citywayVehicleTask == nil else { return }
        // Spinner dès le resolve/Join — pas « Hors ligne » pendant 5 s.
        if citywayConnectingSince == nil {
            citywayConnectingSince = Date()
        }
        citywayVehicleTask = Task { [weak self] in
            guard let self else { return }
            let shortName = self.route.routeShortName ?? self.route.routeId
            guard let resolved = await CitywaySDHLineResolver.resolve(
                networkId: self.route.networkId,
                routeShortName: shortName,
                routeId: self.route.routeId
            ) else {
                // Pas Cityway → libérer le flag pour ne pas bloquer le GTFS-RT (Amétis…).
                await MainActor.run {
                    if self.citywayVehicleService == nil {
                        self.citywayVehicleTask = nil
                    }
                    self.citywayConnectingSince = nil
                }
                return
            }

            // Bloque le GTFS-RT pendant la connexion SDH (évite bus qui saute).
            await CitywaySDHPositionCache.shared.markPreferred(
                networkId: self.route.networkId,
                routeId: self.route.routeId
            )

            await MainActor.run {
                self.citywayResolvedLineId = resolved.lineId
                self.citywayResolvedBaseURL = resolved.baseURL
                // Marqueur tracking (WebSocket = broker partagé).
                self.citywayVehicleService = CitywaySDHVehicleService(baseURL: resolved.baseURL)
                self.syncCitywayConnectingClock()
            }

            // Join tout de suite : ne pas attendre merge/warmup (sinon
            // « Connexion… » 1–5 s alors que Server R a déjà la flotte ; ouvrir
            // le plan créait la socket plus tôt et « réparait » au close).
            Task {
                await CitywayScheduleMapStore.preloadStopMap(networkId: self.route.networkId)
            }
            Task {
                await CitywaySDHTripIdResolver.shared.warmup(
                    lineId: resolved.lineId,
                    baseURL: resolved.baseURL
                )
            }
            Task {
                await self.mergeCitywayCacheIntoLiveIfFresher()
                if !self.citywayLiveVehicles.isEmpty {
                    await MainActor.run { self.publishCitywayVehicles() }
                }
            }

            // Hub partagé timeline + carte : un seul WebSocket, pas 2× ~15 s d’attente.
            let stream = await CitywaySDHLineBroker.shared.subscribe(
                lineId: resolved.lineId,
                baseURL: resolved.baseURL,
                directions: [1, 2]
            )
            for await event in stream {
                guard !Task.isCancelled else { break }
                await self.handleCitywayVehicleEvent(event)
            }
        }
    }

    private func stopCitywayVehicleTracking() {
        citywayVehicleTask?.cancel()
        citywayVehicleTask = nil
        citywayPublishDebounceTask?.cancel()
        citywayPublishDebounceTask = nil
        citywayPendingPublish = false
        // Ne pas disconnect le service local : le hub partagé gère le WebSocket
        // (la carte peut encore écouter la même ligne).
        citywayVehicleService = nil
        citywayLiveVehicles = [:]
        citywayLiveDelays = [:]
        citywayStopTimesByVehicleId = [:]
        citywayStopTimesByJourneyId = [:]
        citywayLineNumberByVehicleId = [:]
        citywayDestinationByVehicleId = [:]
        citywayJourneyByVehicleId = [:]
        citywayResolvedTripByVehicleId = [:]
        citywayResolvedLineId = nil
        citywayResolvedBaseURL = nil
        citywayConnectingSince = nil
        citywayLostBindingAt = nil
        citywayHadConnectedForCurrentTrip = false
        citywayDidKickReconnect = false
        citywayLastRetryAt = nil
        citywayStopCoordsCache = nil
        citywayReleasedCurrentTrip = false
        stickyTimelineVehicleId = nil
        stickyTimelineTripId = nil
        stickyTimelineJourneyId = nil
        stickyTimelineStopIndex = nil
    }

    private func handleCitywayVehicleEvent(_ event: CitywaySDHVehicleEvent) async {
        switch event {
        case .upsert(let payload, let channelLineId):
            // Ignorer les bus d’une autre ligne (channel Join ≠ ligne résolue / dest Zola sur C1).
            if let channelLineId, let expected = citywayResolvedLineId, channelLineId != expected {
                return
            }
            let shortName = route.routeShortName ?? route.routeId
            let dest = payload.destination?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? payload.stopTimeList?.last?.stopPointName?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard var vehicle = payload.toActiveVehiclePosition(
                networkId: route.networkId,
                routeId: route.routeId
            ) else { return }
            // AVANT le filtre ligne/sens : « le hub vient de parler de ce bus »
            // est un fait de liaison Server R, pas un jugement sur le sens
            // affiché. `lastHeardAt` est partagé avec la carte et pilote
            // `shouldDropFromMap` ; le noter après le filtre laissait les pushes
            // rejetés (sens opposé, `stopTimeList` vide, headsigns pas encore
            // chargés) sans effet — le bus roulait mais passait « muet » au bout
            // de 2 min, d’où badge 2 sens à 0 et footer « Connexion… » jusqu’à
            // ce qu’un autre écran rafraîchisse l’horloge à notre place.
            VehicleLastMovedStore.noteHeard(for: vehicle)
            guard CitywaySDHVehicleMatching.vehicleMetaBelongsToRoute(
                lineNumber: payload.lineNumber,
                destination: dest,
                stopTimeList: payload.stopTimeList ?? [],
                routeShortName: shortName,
                stopTimes: stopTimes,
                tripHeadsigns: citywayTripHeadsigns
            ) else { return }
            let previousVj = citywayJourneyByVehicleId[vehicle.id]
            let newVj = payload.vJourneyId
            let journeyChanged = previousVj != nil && newVj != nil && previousVj != newVj
            if journeyChanged {
                // Server R : nouveau VJourneyId = nouvelle course (souvent sens inverse).
                // Lâcher sticky + ancienne résolution GTFS tout de suite.
                citywayResolvedTripByVehicleId.removeValue(forKey: vehicle.id)
                if stickyTimelineVehicleId == vehicle.id,
                   stickyTimelineTripId != nil,
                   stickyTimelineTripId == currentTripId {
                    // Nouveau VJourney peut être LE démarrage de la course affichée
                    // (retournement Zola) — ne marquer terminé que si la nouvelle
                    // liste / destination ne colle plus à ce trajet.
                    let newList = payload.stopTimeList ?? []
                    let stillThisTrip: Bool = {
                        if !newList.isEmpty,
                           matchCitywayTripIdViaStopTimes(
                            vehicle: vehicle, stopTimeList: newList
                           ) == currentTripId {
                            return true
                        }
                        if vehicleDestinationStrictlyMatchesCurrentTrip(vehicle) {
                            return true
                        }
                        return isNearCurrentTripDepartureQuay()
                    }()
                    if !stillThisTrip {
                        markCitywayReleasedCurrentTrip()
                    }
                }
                clearTimelineStickyIfVehicle(vehicle.id)
            }
            let incomingList = payload.stopTimeList ?? []
            if !incomingList.isEmpty {
                citywayStopTimesByVehicleId[vehicle.id] = incomingList
                if let vid = vehicle.vehicleId, !vid.isEmpty {
                    citywayStopTimesByVehicleId[vid] = incomingList
                }
                citywayStopTimesByVehicleId[vehicle.globalMapKey] = incomingList
                if let vj = payload.vJourneyId ?? previousVj {
                    citywayStopTimesByJourneyId[vj] = incomingList
                }
            } else if journeyChanged {
                // Nouvelle course sans liste → oublier l’ancienne.
                citywayStopTimesByVehicleId.removeValue(forKey: vehicle.id)
                if let vid = vehicle.vehicleId { citywayStopTimesByVehicleId.removeValue(forKey: vid) }
                citywayStopTimesByVehicleId.removeValue(forKey: vehicle.globalMapKey)
                if let old = previousVj {
                    citywayStopTimesByJourneyId.removeValue(forKey: old)
                }
            }
            // Sinon push GPS vide : garder la StopTimeList déjà en cache.
            if let number = payload.lineNumber?.trimmingCharacters(in: .whitespacesAndNewlines),
               !number.isEmpty {
                citywayLineNumberByVehicleId[vehicle.id] = number
            }
            if let dest, !dest.isEmpty {
                citywayDestinationByVehicleId[vehicle.id] = dest
            }
            if let vj = payload.vJourneyId {
                citywayJourneyByVehicleId[vehicle.id] = vj
                if let delay = payload.delayMinutes {
                    citywayLiveDelays[String(vj)] = delay
                }
                // Liste déjà en cache véhicule → la rattacher aussi au VJourneyId.
                if citywayStopTimesByJourneyId[vj] == nil,
                   let cached = citywayStopTimesByVehicleId[vehicle.id], !cached.isEmpty {
                    citywayStopTimesByJourneyId[vj] = cached
                }
                // Server R = GPS. trip_id = courses GTFS de la BDD (`trips`).
                let list = !incomingList.isEmpty
                    ? incomingList
                    : (citywayStopTimesByVehicleId[vehicle.id] ?? [])
                let claimedByOthers = Set(
                    citywayResolvedTripByVehicleId
                        .filter { $0.key != vehicle.id }
                        .map(\.value)
                )
                // Match synchrone d’abord (Aimed / sticky) → icône bus sans
                // attendre GTFS-RT ni l’index Schedules (~3–8 s = « Hors ligne »).
                var gtfsTripId: String? = CitywaySDHVehicleMatching.matchGtfsTripId(
                    stopTimeList: list,
                    trips: trips,
                    vehicleDirectionId: vehicle.directionId,
                    destination: citywayDestinationByVehicleId[vehicle.id] ?? dest,
                    now: now,
                    excludingTripIds: claimedByOthers,
                    vehicleCoordinate: vehicle.coordinate,
                    stopCoordinatesByNormalizedName: citywayStopCoordinateIndex
                )
                // Trajet affiché : Aimed StopTimeList ↔ arrêts GTFS chargés.
                if gtfsTripId == nil {
                    gtfsTripId = matchCitywayTripIdViaStopTimes(
                        vehicle: vehicle,
                        stopTimeList: list
                    )
                }
                // Sticky uniquement si le push n’a pas de StopTimeList (évite de
                // conserver un mauvais trip_id après un match GTFS manqué).
                // Jamais après un changement de VJourneyId (nouvelle course Server R).
                if gtfsTripId == nil, list.isEmpty, !journeyChanged {
                    gtfsTripId = citywayResolvedTripByVehicleId[vehicle.id]
                }
                if gtfsTripId == nil, list.isEmpty, !journeyChanged,
                   let prev = citywayLiveVehicles[vehicle.id]?.tripId,
                   !CitywaySDHVehicleMatching.isUnresolvedCitywayTripId(prev, trips: trips) {
                    gtfsTripId = prev
                }
                if let gtfsTripId {
                    citywayResolvedTripByVehicleId[vehicle.id] = gtfsTripId
                    let tripDir = trips.first(where: { $0.tripId == gtfsTripId })?.directionId
                    vehicle = CitywaySDHVehicleMatching.withTripId(
                        vehicle, gtfsTripId, directionId: tripDir ?? vehicle.directionId
                    )
                } else if !list.isEmpty {
                    // Match raté ce tick : garder un rattachement GTFS encore valide
                    // (évite flash « Hors ligne » 1 push sur 2) — sauf veto GPS
                    // terminus opposé, ou nouvelle course Server R.
                    let implausible = CitywaySDHVehicleMatching.isImplausibleOppositeTerminusTrip(
                        stopTimeList: list,
                        vehicleCoordinate: vehicle.coordinate,
                        stopCoordinatesByNormalizedName: citywayStopCoordinateIndex,
                        now: now
                    )
                    if journeyChanged || implausible {
                        citywayResolvedTripByVehicleId.removeValue(forKey: vehicle.id)
                    } else if let prev = citywayResolvedTripByVehicleId[vehicle.id],
                       trips.contains(where: { SupabaseService.tripIdsMatch($0.tripId, prev) }) {
                        let tripDir = trips.first(where: { $0.tripId == prev })?.directionId
                        vehicle = CitywaySDHVehicleMatching.withTripId(
                            vehicle, prev, directionId: tripDir ?? vehicle.directionId
                        )
                    } else {
                        citywayResolvedTripByVehicleId.removeValue(forKey: vehicle.id)
                    }
                } else if journeyChanged {
                    citywayResolvedTripByVehicleId.removeValue(forKey: vehicle.id)
                }
                // Raffinage async (GTFS-RT officiel + index VJourney) — hors chemin
                // critique pour coller l’icône comme le site Oise Mob.
                let vehicleKey = vehicle.id
                let vehicleLabel = vehicle.vehicleLabel
                let vehicleRef = vehicle.vehicleId
                let vehicleDir = vehicle.directionId
                let lineId = citywayResolvedLineId
                let base = citywayResolvedBaseURL
                let tripsSnapshot = trips
                Task { [weak self] in
                    guard let self else { return }
                    var refined: String?
                    if let official = await GtfsRtVehicleTripIndex.shared.tripId(
                        networkId: self.route.networkId,
                        vehicleLabel: vehicleLabel,
                        vehicleId: vehicleRef
                    ), tripsSnapshot.contains(where: {
                        SupabaseService.tripIdsMatch($0.tripId, official)
                    }) {
                        refined = official
                    }
                    if refined == nil, let lineId, let base {
                        refined = await CitywaySDHTripIdResolver.shared.resolveGtfsTripId(
                            vJourneyId: vj,
                            lineId: lineId,
                            baseURL: base,
                            networkId: self.route.networkId,
                            trips: tripsSnapshot,
                            vehicleDirectionId: vehicleDir
                        )
                    }
                    guard let refined else { return }
                    await MainActor.run {
                        guard self.citywayLiveVehicles[vehicleKey] != nil else { return }
                        // VJourney a encore changé pendant l’await → ignorer.
                        if self.citywayJourneyByVehicleId[vehicleKey] != vj { return }
                        let prev = self.citywayResolvedTripByVehicleId[vehicleKey]
                        let alreadySame = prev.map {
                            SupabaseService.tripIdsMatch($0, refined)
                        } ?? false
                        if !alreadySame {
                            self.citywayResolvedTripByVehicleId[vehicleKey] = refined
                            if var live = self.citywayLiveVehicles[vehicleKey] {
                                let tripDir = self.trips.first(where: {
                                    SupabaseService.tripIdsMatch($0.tripId, refined)
                                })?.directionId
                                live = CitywaySDHVehicleMatching.withTripId(
                                    live, refined, directionId: tripDir ?? live.directionId
                                )
                                self.citywayLiveVehicles[vehicleKey] = live
                            }
                        }
                        // Resolver = source de vérité (comme la carte). Publish
                        // immédiat si c’est LE trajet affiché — ne pas exiger
                        // `citywayVehicleSafeForImmediateBind` (sinon Connexion
                        // jusqu’à l’ouverture du plan qui écrit le cache GTFS).
                        if let current = self.currentTripId,
                           SupabaseService.tripIdsMatch(refined, current),
                           !self.isCurrentTripVehicleConnected {
                            self.publishCitywayVehicles()
                        } else if !alreadySame {
                            self.schedulePublishCitywayVehicles()
                        }
                    }
                }
            }
            citywayLiveVehicles[vehicle.id] = vehicle
            // GPS du bus déjà collé → UI tout de suite (comme oise-mobilite /
            // Server R), sans attendre le debounce de rebind flotte.
            applyInstantCitywayGpsIfBound(vehicle)
            // Pas de publish immédiat ici pendant le burst Join : flotte
            // incomplète → exclusive assign colle le mauvais bus (C2 MAN)
            // puis le drop au prochain upsert = icône qui clignote.
        case .obsolete(let payload, let channelLineId):
            if let channelLineId, let expected = citywayResolvedLineId, channelLineId != expected {
                return
            }
            var removedKeys: [String] = []
            if let vehicle = payload.toActiveVehiclePosition(
                networkId: route.networkId,
                routeId: route.routeId
            ) {
                if stickyTimelineVehicleId == vehicle.id,
                   stickyTimelineTripId == currentTripId {
                    // Obsolete de l’ancienne course (autre VJourney) au retournement
                    // ≠ fin de la course affichée.
                    let obsoleteIsStickyJourney: Bool = {
                        guard let obsoleteVj = payload.vJourneyId,
                              let stickyVj = stickyTimelineJourneyId else {
                            return true
                        }
                        return obsoleteVj == stickyVj
                    }()
                    if obsoleteIsStickyJourney {
                        markCitywayReleasedCurrentTrip()
                    }
                }
                clearTimelineStickyIfVehicle(vehicle.id)
                citywayLiveVehicles.removeValue(forKey: vehicle.id)
                citywayJourneyByVehicleId.removeValue(forKey: vehicle.id)
                citywayResolvedTripByVehicleId.removeValue(forKey: vehicle.id)
                citywayStopTimesByVehicleId.removeValue(forKey: vehicle.id)
                citywayLineNumberByVehicleId.removeValue(forKey: vehicle.id)
                citywayDestinationByVehicleId.removeValue(forKey: vehicle.id)
                removedKeys = [vehicle.id, vehicle.globalMapKey]
                if let vj = payload.vJourneyId {
                    citywayLiveDelays.removeValue(forKey: String(vj))
                    citywayStopTimesByJourneyId.removeValue(forKey: vj)
                }
            } else if let ref = payload.vehicleRef, !ref.isEmpty {
                if stickyTimelineVehicleId == ref, stickyTimelineTripId == currentTripId {
                    let obsoleteIsStickyJourney: Bool = {
                        guard let obsoleteVj = payload.vJourneyId,
                              let stickyVj = stickyTimelineJourneyId else {
                            return true
                        }
                        return obsoleteVj == stickyVj
                    }()
                    if obsoleteIsStickyJourney {
                        markCitywayReleasedCurrentTrip()
                    }
                }
                clearTimelineStickyIfVehicle(ref)
                citywayLiveVehicles.removeValue(forKey: ref)
                citywayJourneyByVehicleId.removeValue(forKey: ref)
                citywayResolvedTripByVehicleId.removeValue(forKey: ref)
                citywayStopTimesByVehicleId.removeValue(forKey: ref)
                citywayLineNumberByVehicleId.removeValue(forKey: ref)
                citywayDestinationByVehicleId.removeValue(forKey: ref)
                removedKeys = [ref]
            } else if let vj = payload.vJourneyId {
                citywayLiveDelays.removeValue(forKey: String(vj))
                citywayStopTimesByJourneyId.removeValue(forKey: vj)
                if let key = citywayJourneyByVehicleId.first(where: { $0.value == vj })?.key {
                    if stickyTimelineVehicleId == key, stickyTimelineTripId == currentTripId {
                        let obsoleteIsStickyJourney =
                            stickyTimelineJourneyId == nil || stickyTimelineJourneyId == vj
                        if obsoleteIsStickyJourney {
                            markCitywayReleasedCurrentTrip()
                        }
                    }
                    clearTimelineStickyIfVehicle(key)
                    citywayLiveVehicles.removeValue(forKey: key)
                    citywayJourneyByVehicleId.removeValue(forKey: key)
                    citywayResolvedTripByVehicleId.removeValue(forKey: key)
                    citywayStopTimesByVehicleId.removeValue(forKey: key)
                    citywayLineNumberByVehicleId.removeValue(forKey: key)
                    citywayDestinationByVehicleId.removeValue(forKey: key)
                    removedKeys = [key]
                }
            }
            if !removedKeys.isEmpty {
                Task {
                    await CitywaySDHPositionCache.shared.remove(
                        vehicleKeys: removedKeys,
                        networkId: route.networkId,
                        routeId: route.routeId
                    )
                }
            }
        }
        if vehiclesAreApproximate { vehiclesAreApproximate = false }
        cachedHasVehicleApi = true
        // Debounce : N bus au Join = 1 bind + 1 invalidation SwiftUI, pas N.
        schedulePublishCitywayVehicles()
    }

    /// Bus assez sûr pour un bind immédiat (hors burst Join partiel).
    private func citywayVehicleSafeForImmediateBind(_ vehicle: ActiveVehiclePosition) -> Bool {
        guard let tripId = currentTripId, !stopTimes.isEmpty else { return false }
        if vehicleDestinationPointsToOtherTrip(vehicle) { return false }
        if vehicleImplausibleForUnstartedCurrentTrip(vehicle) { return false }
        let list = citywayStopTimesByVehicleId[vehicle.id]
            ?? vehicle.vehicleId.flatMap { citywayStopTimesByVehicleId[$0] }
        // Aimed fort OU destination stricte + GPS sur le corridor.
        let aimedOK = list.map {
            matchCitywayTripIdViaStopTimes(vehicle: vehicle, stopTimeList: $0) == tripId
        } ?? false
        let destOK = vehicleDestinationStrictlyMatchesCurrentTrip(vehicle)
            && vehicleDistanceToTrip(vehicle, stops: stopTimes) < 1_200
        guard aimedOK || destOK else { return false }
        return vehicleFitsTripSchedule(vehicle, stopTimeList: list)
    }

    /// Regroupe les upserts Server R (~1 refresh UI). Toujours debounce :
    /// publish immédiat à chaque bus du Join = bind/unbind + lag SwiftUI
    /// (icône qui clignote Connexion↔MAN↔Hors ligne).
    /// Le GPS du bus *déjà* collé est appliqué à part (`applyInstantCitywayGpsIfBound`).
    private func schedulePublishCitywayVehicles() {
        citywayPendingPublish = true
        guard citywayPublishDebounceTask == nil else { return }
        let delayNs: UInt64 = isCurrentTripVehicleConnected ? 280_000_000 : 80_000_000
        citywayPublishDebounceTask = Task { @MainActor in
            defer { citywayPublishDebounceTask = nil }
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled, citywayPendingPublish else { return }
            citywayPendingPublish = false
            publishCitywayVehicles()
        }
    }

    /// Mise à jour **instantanée** de la position du véhicule déjà lié au trajet
    /// affiché (chaque push Server R), sans recalculer toute la flotte.
    private func applyInstantCitywayGpsIfBound(_ vehicle: ActiveVehiclePosition) {
        guard let tripId = currentTripId else { return }
        let isBound =
            activeVehiclesByTripId[tripId]?.id == vehicle.id
            || (stickyTimelineVehicleId == vehicle.id && stickyTimelineTripId == tripId)
            || (heldTimelineVehicle?.id == vehicle.id && heldTimelineTripId == tripId)
        guard isBound else { return }
        if vehicleDestinationPointsToOtherTrip(vehicle) { return }
        if vehicleImplausibleForUnstartedCurrentTrip(vehicle) { return }

        let tripDir = trips.first(where: { $0.tripId == tripId })?.directionId
        var updated = CitywaySDHVehicleMatching.withTripId(
            vehicle, tripId, directionId: tripDir ?? vehicle.directionId
        )
        if !stopTimes.isEmpty {
            let list = citywayStopTimesByVehicleId[vehicle.id]
                ?? vehicle.vehicleId.flatMap { citywayStopTimesByVehicleId[$0] }
            let minIdx: Int = {
                guard stickyTimelineVehicleId == vehicle.id,
                      stickyTimelineTripId == tripId,
                      let stickyIdx = stickyTimelineStopIndex,
                      stickyIdx > 0,
                      stickyIdx < stopTimes.count
                else { return 0 }
                let d = vehicleDistanceToStop(vehicle, stop: stopTimes[stickyIdx])
                if d <= 250 { return stickyIdx }
                // Loin du sticky : garder le plancher si le bus est déjà en aval,
                // sinon sticky fantôme (téléport boucle) → relâcher.
                if let coord = vehicle.coordinate {
                    let loc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                    if vehicleHasLeftStopAlongRoute(vehicleLoc: loc, stopIndex: stickyIdx) {
                        return stickyIdx
                    }
                    let end = min(stickyIdx + 3, stopTimes.count)
                    for i in stickyIdx..<end {
                        if vehicleDistanceToStop(vehicle, stop: stopTimes[i]) < 200 {
                            return stickyIdx
                        }
                    }
                }
                return 0
            }()
            updated = CitywaySDHVehicleMatching.enrichWithNearestStop(
                updated,
                stops: stopTimes,
                stopTimeList: list,
                minStopIndex: minIdx,
                delayMinutesForStop: { self.stopOnlyDelayMinutes($0) },
                networkId: route.networkId
            )
            if let seq = updated.stopSequence,
               let idx = stopTimes.firstIndex(where: { $0.stopSequence == seq }) {
                // GPS doit coller à l’arrêt — jamais `minIdx == 0` sinon le
                // 1er resolve téléporte le sticky (Hôpital alors qu’on est à Seuris).
                let nearEnough = vehicleDistanceToStop(updated, stop: stopTimes[idx]) < 250
                if nearEnough {
                    stickyTimelineStopIndex = max(stickyTimelineStopIndex ?? 0, idx)
                }
            }
        }

        activeVehiclesByTripId[tripId] = updated
        heldTimelineVehicle = updated
        heldTimelineTripId = tripId
        heldTimelineVehicleUntil = now.addingTimeInterval(Self.timelineVehicleHoldSeconds)
        stickyTimelineVehicleId = updated.id
        stickyTimelineTripId = tripId
        if let i = activeRouteVehicles.firstIndex(where: { $0.id == updated.id }) {
            activeRouteVehicles[i] = updated
        }
        invalidateTimelineTickCaches()
        citywayHadConnectedForCurrentTrip = true
        citywayConnectingSince = nil
        citywayLostBindingAt = nil
    }

    /// 1 course GTFS = 1 bus — évite que le bus de devant raFle le trajet
    /// de celui de derrière au terminus.
    private func reassignExclusiveCitywayTripIds() {
        guard !citywayLiveVehicles.isEmpty, !trips.isEmpty else { return }
        let stopCoords = citywayStopCoordinateIndex
        let inputs: [(
            id: String,
            stopTimeList: [CitywaySDHStopTime],
            directionId: Int?,
            destination: String?,
            coordinate: CLLocationCoordinate2D?
        )] =
            citywayLiveVehicles.map { key, vehicle in
                let list = citywayStopTimesByVehicleId[key]
                    ?? citywayStopTimesByVehicleId[vehicle.id]
                    ?? vehicle.vehicleId.flatMap { citywayStopTimesByVehicleId[$0] }
                    ?? []
                let dest = citywayDestinationByVehicleId[vehicle.id]
                    ?? list.last?.stopPointName
                return (vehicle.id, list, vehicle.directionId, dest, vehicle.coordinate)
            }
        let exclusive = CitywaySDHVehicleMatching.assignExclusiveGtfsTripIds(
            vehicles: inputs,
            trips: trips,
            now: now,
            stopCoordinatesByNormalizedName: stopCoords
        )
        guard !exclusive.isEmpty else {
            // Veto GPS (terminus opposé) : lâcher un sticky qui n'est plus tenable.
            for (vid, vehicle) in citywayLiveVehicles {
                let list = citywayStopTimesByVehicleId[vid]
                    ?? citywayStopTimesByVehicleId[vehicle.id]
                    ?? []
                guard CitywaySDHVehicleMatching.isImplausibleOppositeTerminusTrip(
                    stopTimeList: list,
                    vehicleCoordinate: vehicle.coordinate,
                    stopCoordinatesByNormalizedName: stopCoords,
                    now: now
                ) else { continue }
                citywayResolvedTripByVehicleId.removeValue(forKey: vehicle.id)
                citywayResolvedTripByVehicleId.removeValue(forKey: vid)
            }
            return
        }
        let claimed = Set(exclusive.values)
        for (vid, vehicle) in citywayLiveVehicles {
            if let gtfs = exclusive[vehicle.id] ?? exclusive[vid] {
                citywayResolvedTripByVehicleId[vehicle.id] = gtfs
                citywayResolvedTripByVehicleId[vid] = gtfs
                let tripDir = trips.first(where: { SupabaseService.tripIdsMatch($0.tripId, gtfs) })?.directionId
                citywayLiveVehicles[vid] = CitywaySDHVehicleMatching.withTripId(
                    vehicle, gtfs, directionId: tripDir ?? vehicle.directionId
                )
            } else if let sticky = citywayResolvedTripByVehicleId[vehicle.id]
                        ?? citywayResolvedTripByVehicleId[vid],
                      claimed.contains(where: { SupabaseService.tripIdsMatch($0, sticky) }) {
                citywayResolvedTripByVehicleId.removeValue(forKey: vehicle.id)
                citywayResolvedTripByVehicleId.removeValue(forKey: vid)
            } else {
                let list = citywayStopTimesByVehicleId[vid]
                    ?? citywayStopTimesByVehicleId[vehicle.id]
                    ?? []
                if CitywaySDHVehicleMatching.isImplausibleOppositeTerminusTrip(
                    stopTimeList: list,
                    vehicleCoordinate: vehicle.coordinate,
                    stopCoordinatesByNormalizedName: stopCoords,
                    now: now
                ) {
                    citywayResolvedTripByVehicleId.removeValue(forKey: vehicle.id)
                    citywayResolvedTripByVehicleId.removeValue(forKey: vid)
                }
            }
        }
    }

    /// Coords d'arrêts du trajet affiché — veto GPS terminus opposé.
    private var citywayStopCoordinateIndex: [String: CLLocationCoordinate2D] {
        let signature = "\(stopTimes.count)|\(stopTimes.first?.id ?? "")|\(stopTimes.last?.id ?? "")"
        if let cache = citywayStopCoordsCache, cache.signature == signature {
            return cache.coords
        }
        let coords = CitywaySDHVehicleMatching.stopCoordinatesByNormalizedName(from: stopTimes)
        citywayStopCoordsCache = (signature, coords)
        return coords
    }

    /// Applique immédiatement les positions SDH (sans attendre le tick 15 s).
    private func publishCitywayVehicles() {
        // Pas de publish imbriqué (merge/rebind pendant un publish = freeze MainActor).
        guard !isPublishingCityway else {
            citywayPendingPublish = true
            return
        }
        isPublishingCityway = true
        defer {
            isPublishingCityway = false
            if citywayPendingPublish, citywayPublishDebounceTask == nil {
                schedulePublishCitywayVehicles()
            }
        }

        // Flush debounce : un appel direct (load / force refresh) prend la main.
        citywayPendingPublish = false
        citywayPublishDebounceTask?.cancel()
        citywayPublishDebounceTask = nil

        purgeCitywayVehiclesNotOnRoute()
        // 2 bus collés : ré-arbitrer toute la flotte une fois par publish
        // (pas à chaque upsert SignalR).
        reassignExclusiveCitywayTripIds()
        let raw = Array(citywayLiveVehicles.values)
        if raw.isEmpty {
            // Trou SignalR / reconnect : ne PAS flasher compteur → 0 ni vider
            // le cache partagé (`replace([])` cassait la carte + le badge).
            // Reseed depuis le snapshot ; clear UI seulement si rien de frais.
            syncCitywayConnectingClock()
            Task { [weak self] in
                guard let self else { return }
                await self.mergeCitywayCacheIntoLiveIfFresher()
                let hasFresh = self.citywayLiveVehicles.values.contains {
                    !VehicleLastMovedStore.shouldDropFromMap($0)
                        && self.citywayStoredVehicleBelongsToRoute($0)
                }
                await MainActor.run {
                    if hasFresh {
                        self.publishCitywayVehicles()
                        return
                    }
                    // Rien d’affichable : clear UI locale, sans toucher au cache
                    // carte (évite boucle purge↔snapshot + flash compteur).
                    // Garder le sticky du trajet affiché si encore frais — un
                    // trou SignalR ne doit pas armer « Connexion… » ni vider
                    // la timeline alors que le hub / la carte ont encore le bus.
                    self.purgeCitywayVehiclesNotOnRoute()
                    let sticky = self.stickyLiveVehicleForCurrentTrip()
                        ?? {
                            guard let tripId = self.currentTripId,
                                  self.stickyTimelineTripId == tripId,
                                  let held = self.heldTimelineVehicle,
                                  self.heldTimelineTripId == tripId,
                                  !VehicleLastMovedStore.shouldDropFromMap(held)
                            else { return nil }
                            return held
                        }()
                    if let tripId = self.currentTripId, let sticky {
                        self.activeRouteVehicles = [sticky]
                        self.activeVehiclesByTripId = [tripId: sticky]
                        self.heldTimelineVehicle = sticky
                        self.heldTimelineTripId = tripId
                        self.heldTimelineVehicleUntil = self.now.addingTimeInterval(
                            max(Self.timelineVehicleHoldSeconds, 20)
                        )
                    } else {
                        if !self.activeRouteVehicles.isEmpty { self.activeRouteVehicles = [] }
                        if !self.activeVehiclesByTripId.isEmpty { self.activeVehiclesByTripId = [:] }
                    }
                    self.syncCitywayConnectingClock()
                }
            }
            return
        }

        let unique = Self.uniqueVehicles(raw)
        let previousBoundId = currentTripId.flatMap { activeVehiclesByTripId[$0]?.id }
        let byTrip = bindCitywayVehiclesToTrips(raw)
        // Changement de bus sur le trajet affiché → reset distances lissées
        // (sinon km du mauvais bus restent en plafond monotone).
        if let tripId = currentTripId {
            let newBoundId = byTrip[tripId]?.id
            if previousBoundId != newBoundId {
                smoothedDistanceByStopKey = [:]
                smoothedDistanceTripId = tripId
            }
        }
        // Évite une invalidation SwiftUI (lag scroll) si rien d’utile n’a changé.
        if !Self.citywayVehiclesEqualForUI(activeRouteVehicles, unique) {
            activeRouteVehicles = unique
        }
        if !Self.citywayTripMapsEqualForUI(activeVehiclesByTripId, byTrip) {
            activeVehiclesByTripId = byTrip
        }
        // Hold anti-clignotement icône / footer.
        if let tripId = currentTripId, let bound = byTrip[tripId] {
            heldTimelineVehicle = bound
            heldTimelineTripId = tripId
            heldTimelineVehicleUntil = now.addingTimeInterval(Self.timelineVehicleHoldSeconds)
        } else if let held = heldTimelineVehicle,
                  let tripId = currentTripId,
                  heldTimelineTripId == tripId,
                  raw.contains(where: { $0.id == held.id }),
                  !vehicleDestinationPointsToOtherTrip(held),
                  !vehicleImplausibleForUnstartedCurrentTrip(held) {
            let live = raw.first(where: { $0.id == held.id }) ?? held
            let list = citywayStopTimesByVehicleId[live.id]
                ?? live.vehicleId.flatMap { citywayStopTimesByVehicleId[$0] }
            let stillPlausible = vehicleFitsTripSchedule(live, stopTimeList: list)
                && vehicleDestinationMatchesCurrentTrip(live, stopTimeList: list)
            if stillPlausible {
                // Bind raté ce tick mais le bus est encore le bon → prolonger.
                heldTimelineVehicleUntil = now.addingTimeInterval(Self.timelineVehicleHoldSeconds)
                heldTimelineVehicle = CitywaySDHVehicleMatching.withTripId(
                    live, tripId,
                    directionId: held.directionId ?? live.directionId
                )
            } else {
                // Mauvais bus (voisin C2) → lâcher tout de suite (pas 5 s de faux km).
                heldTimelineVehicle = nil
                heldTimelineTripId = nil
                heldTimelineVehicleUntil = nil
                smoothedDistanceByStopKey = [:]
            }
        }
        // Invalider le cache ancre GPS (nouvelle position).
        invalidateTimelineTickCaches()
        syncCitywayConnectingClock()
        // Chrono badge carte : observer tout de suite (pas seulement via Task cache).
        VehicleLastMovedStore.observe(vehicles: raw)
        Task {
            // `store` (merge) : ne pas écraser la flotte carte si la timeline
            // n’a encore reçu qu’une partie du burst Join.
            await CitywaySDHPositionCache.shared.store(
                raw,
                networkId: route.networkId,
                routeId: route.routeId
            )
        }

        Task { await refreshCurrentTripVehicleDetails() }
    }

    /// Empreinte UI : id + trip + arrêt + GPS arrondi (~11 m) + timestamp.
    private static func citywayVehicleUIKey(_ v: ActiveVehiclePosition) -> String {
        let lat = ((v.latitude ?? v.lat ?? 0) * 10_000).rounded() / 10_000
        let lon = ((v.longitude ?? v.lon ?? 0) * 10_000).rounded() / 10_000
        return "\(v.id)|\(v.tripId ?? "")|\(v.stopSequence ?? -1)|\(v.currentStatus ?? "")|\(lat)|\(lon)|\(v.timestamp ?? "")"
    }

    private static func citywayVehiclesEqualForUI(
        _ a: [ActiveVehiclePosition],
        _ b: [ActiveVehiclePosition]
    ) -> Bool {
        guard a.count == b.count else { return false }
        let ka = Set(a.map(citywayVehicleUIKey))
        let kb = Set(b.map(citywayVehicleUIKey))
        return ka == kb
    }

    private static func citywayTripMapsEqualForUI(
        _ a: [String: ActiveVehiclePosition],
        _ b: [String: ActiveVehiclePosition]
    ) -> Bool {
        guard a.count == b.count else { return false }
        for (key, va) in a {
            guard let vb = b[key], citywayVehicleUIKey(va) == citywayVehicleUIKey(vb) else {
                return false
            }
        }
        return true
    }

    /// Si la carte a des positions Server R plus récentes que la timeline
    /// (connexion SDH doublée), les réinjecte pour éviter « Hors ligne ».
    private func mergeCitywayCacheIntoLiveIfFresher() async {
        let snap = await CitywaySDHPositionCache.shared.snapshot(
            networkId: route.networkId, routeId: route.routeId
        )
        guard !snap.isEmpty else { return }
        var changed = false
        for cached in snap {
            // Ne pas réinjecter des bus d’une autre ligne (ex. snapshot réseau).
            if let rid = cached.routeId, !rid.isEmpty,
               !SupabaseService.routeIdsMatch(rid, route.routeId) {
                continue
            }
            guard citywayStoredVehicleBelongsToRoute(cached) else { continue }
            let existing = citywayLiveVehicles[cached.id]
            let cachedAge = cached.elapsedSeconds ?? Int.max
            let liveAge = existing?.elapsedSeconds ?? Int.max
            let cacheGtfs = cached.tripId.flatMap { tid -> String? in
                CitywaySDHVehicleMatching.isUnresolvedCitywayTripId(tid, trips: trips) ? nil : tid
            }
            let liveUnresolved = existing?.tripId.map {
                CitywaySDHVehicleMatching.isUnresolvedCitywayTripId($0, trips: trips)
            } ?? true

            if existing == nil || cachedAge < liveAge {
                // Position cache plus fraîche ; conserver un trip GTFS déjà résolu si besoin.
                if let existing, cacheGtfs == nil,
                   let liveTrip = existing.tripId,
                   !CitywaySDHVehicleMatching.isUnresolvedCitywayTripId(liveTrip, trips: trips) {
                    citywayLiveVehicles[cached.id] = CitywaySDHVehicleMatching.withTripId(
                        cached, liveTrip, directionId: existing.directionId ?? cached.directionId
                    )
                } else {
                    citywayLiveVehicles[cached.id] = cached
                }
                changed = true
            } else if let existing, liveUnresolved, let cacheGtfs {
                // Live GPS OK mais toujours en VJourneyId → adopter le trip GTFS
                // que la carte a déjà forcé (sinon timeline « Hors ligne »).
                citywayLiveVehicles[cached.id] = CitywaySDHVehicleMatching.withTripId(
                    existing, cacheGtfs, directionId: cached.directionId ?? existing.directionId
                )
                citywayResolvedTripByVehicleId[cached.id] = cacheGtfs
                changed = true
            }

            if let tid = citywayLiveVehicles[cached.id]?.tripId,
               !CitywaySDHVehicleMatching.isUnresolvedCitywayTripId(tid, trips: trips) {
                citywayResolvedTripByVehicleId[cached.id] = tid
            }
        }
        // Peindre flotte + tenter bind tout de suite (compteur header déjà OK ;
        // sans ça la timeline reste en Connexion jusqu’au prochain SignalR).
        if changed || (!citywayLiveVehicles.isEmpty && activeVehiclesByTripId[currentTripId ?? ""] == nil) {
            await MainActor.run { publishCitywayVehicles() }
        }
    }

    /// Associe un véhicule Cityway au trajet affiché via AimedTime ≈ horaires GTFS.
    private func matchCitywayTripIdViaStopTimes(
        vehicle: ActiveVehiclePosition,
        stopTimeList: [CitywaySDHStopTime]
    ) -> String? {
        guard let tripId = currentTripId,
              let trip = trips.first(where: { $0.tripId == tripId }),
              !stopTimes.isEmpty,
              !stopTimeList.isEmpty else { return nil }
        if let vDir = vehicle.directionId, let tDir = trip.directionId, vDir != tDir {
            return nil
        }
        // Destination « Hôpital » sur une fiche « vers Zola » (et inverse) :
        // le corridor est partagé, 2 Aimed ±3 min ne suffisent pas.
        // Dest inconnue OK ; seule une Dest vers une *autre* course bloque.
        if vehicleDestinationPointsToOtherTrip(vehicle) { return nil }
        guard vehicleDestinationMatchesCurrentTrip(vehicle, stopTimeList: stopTimeList) else {
            return nil
        }
        // Aimed = course précédente (mêmes arrêts, autre départ) → pas CE trajet.
        if CitywaySDHVehicleMatching.vehicleAimedMatchesEarlierTrip(
            tripId: tripId,
            trips: trips,
            stopTimes: stopTimes,
            stopTimeList: stopTimeList
        ) {
            return nil
        }
        // Bus au terminus d'arrivée d'une course qui part de l'autre bout → pas ce trajet.
        if CitywaySDHVehicleMatching.isImplausibleOppositeTerminusTrip(
            stopTimeList: stopTimeList,
            vehicleCoordinate: vehicle.coordinate,
            stopCoordinatesByNormalizedName: citywayStopCoordinateIndex,
            now: now
        ) {
            return nil
        }
        // Preuve forte : noms + Aimed ±3 min sur les arrêts GTFS du trajet affiché.
        // (Ne pas exiger en plus 1er Aimed = départ : en cours de route le
        // StopTimeList commence au prochain arrêt → faux « Pas sur ce trajet »
        // alors que la carte a déjà le bon bus.)
        let aimedOK = CitywaySDHVehicleMatching.stopTimeListMatchesStops(stopTimeList, stops: stopTimes)
            || (
                vehicleDestinationStrictlyMatchesCurrentTrip(vehicle)
                    && weaklyMatchesAimedStopTimes(stopTimeList)
            )
        guard aimedOK else { return nil }
        // Trajet pas commencé : exiger proximité du 1er arrêt (pas du terminus
        // d'arrivée) — sauf Aimed fort + GPS sur le corridor. Sinon un bus déjà
        // en approche (plusieurs km) reste « Connexion… / Hors ligne » alors que
        // la carte l’affiche connecté. Le veto terminus opposé + Dest couvrent
        // le cas « course d’avant » ; `vehicleImplausible…` lâchera au bind si
        // une autre course du même sens explique mieux la position (>15 min).
        if let first = stopTimes.first,
           let dep = first.departureDate(referenceDate: currentServiceDate),
           dep > now.addingTimeInterval(-60) {
            let dFirst = vehicleDistanceToStop(vehicle, stop: first)
            if dFirst > 700 {
                let strongAimed = CitywaySDHVehicleMatching.stopTimeListMatchesStops(
                    stopTimeList, stops: stopTimes
                )
                let onCorridor = vehicleDistanceToTrip(vehicle, stops: stopTimes) <= 2_500
                if !strongAimed || !onCorridor { return nil }
            }
        } else if vehicleDistanceToTrip(vehicle, stops: stopTimes) > 2_500 {
            return nil
        }
        // Aimed alignés ne suffisent pas : un bus déjà à Carnot d’une course
        // précédente peut encore matcher des noms d’arrêts — vérifier l’horaire.
        // Si Aimed prouve CE trajet (hits ±3 min), assouplir le plafond / retard
        // (sinon Connexion… au quai / en avance alors que RN est connecté).
        let listMatches = CitywaySDHVehicleMatching.stopTimeListMatchesStops(stopTimeList, stops: stopTimes)
        guard vehicleFitsTripSchedule(
            vehicle,
            stopTimeList: stopTimeList,
            rejectFarBehindWithoutProof: !listMatches,
            allowAheadOfCeiling: listMatches
        ) else { return nil }
        return tripId
    }

    /// Aimed trop court (fin de course / liste tronquée) : 1 hit ±5 min suffit
    /// si Destination prouve déjà le sens (évite Connexion alors que le bus
    /// est sur la carte près du terminus).
    private func weaklyMatchesAimedStopTimes(
        _ list: [CitywaySDHStopTime]
    ) -> Bool {
        guard !list.isEmpty, !stopTimes.isEmpty else { return false }
        let cal = Calendar.current
        func mins(_ date: Date) -> Int {
            cal.component(.hour, from: date) * 60 + cal.component(.minute, from: date)
        }
        func stopMins(_ stop: StopTimeEntry) -> Int? {
            let raw = stop.departureTime ?? stop.arrivalTime
            guard let raw, !raw.isEmpty else { return nil }
            let parts = raw.split(separator: ":").compactMap { Int($0) }
            guard parts.count >= 2 else { return nil }
            return (parts[0] % 24) * 60 + parts[1]
        }
        for st in list {
            guard let aimed = st.aimedDate else { continue }
            let aimedM = mins(aimed)
            let stName = CitywaySDHTimelineAnchor.normalizeStopName(st.stopPointName ?? "")
            for stop in stopTimes {
                guard let sm = stopMins(stop), abs(sm - aimedM) <= 5 else { continue }
                let gName = CitywaySDHTimelineAnchor.normalizeStopName(stop.stops?.stopName ?? "")
                let nameOK = stName.isEmpty || gName.isEmpty
                    || stName == gName
                    || stName.contains(gName)
                    || gName.contains(stName)
                if nameOK { return true }
            }
        }
        return false
    }

    /// Destination Server R vs sens du trajet affiché.
    /// Uniquement le champ `Destination` (pas le dernier Aimed restant — sinon
    /// Carnot/Valois était pris pour destination → bind/unbind en boucle).
    private func vehicleDestinationMatchesCurrentTrip(
        _ vehicle: ActiveVehiclePosition,
        stopTimeList: [CitywaySDHStopTime]?
    ) -> Bool {
        _ = stopTimeList
        let rawDest = citywayDestinationByVehicleId[vehicle.id]
            ?? vehicle.vehicleId.flatMap { citywayDestinationByVehicleId[$0] }
            ?? ""
        let dest = CitywaySDHTimelineAnchor.normalizeStopName(rawDest)
        guard !dest.isEmpty else { return true }

        let headsign = CitywaySDHTimelineAnchor.normalizeStopName(
            trips[safe: currentTripIndex]?.tripHeadsign ?? ""
        )
        let tripEnd = CitywaySDHTimelineAnchor.normalizeStopName(
            stopTimes.last?.stops?.stopName ?? ""
        )
        let tripStart = CitywaySDHTimelineAnchor.normalizeStopName(
            stopTimes.first?.stops?.stopName ?? ""
        )

        func overlaps(_ a: String, _ b: String) -> Bool {
            guard !a.isEmpty, !b.isEmpty else { return false }
            return a == b || a.contains(b) || b.contains(a)
        }

        let matchesThisEnd = overlaps(dest, headsign) || overlaps(dest, tripEnd)
        if matchesThisEnd { return true }

        // Destination = terminus opposé (départ de CE trajet) → autre sens.
        if overlaps(dest, tripStart), !matchesThisEnd {
            return false
        }

        // Destination = autre libellé de direction de la ligne (ex. Hôpital vs Zola).
        for label in lineDirectionLabels + citywayTripHeadsigns {
            let n = CitywaySDHTimelineAnchor.normalizeStopName(label)
            guard overlaps(dest, n) else { continue }
            if overlaps(n, headsign) || overlaps(n, tripEnd) { return true }
            return false
        }

        // Dest explicite qui colle au headsign d’une *autre* course (MAN
        // « Hôpital - Quai A » sur fiche « Délie ») → rejeter.
        if let currentId = currentTripId {
            for trip in trips {
                guard !SupabaseService.tripIdsMatch(trip.tripId, currentId) else { continue }
                let h = CitywaySDHTimelineAnchor.normalizeStopName(trip.tripHeadsign ?? "")
                if overlaps(dest, h) { return false }
            }
        }
        // Dest inconnue (libellé SAE / variante) : laisser Aimed / GPS décider
        // — sinon « Connexion… » alors que la carte a déjà le bus (C1 Argentine).
        return true
    }

    /// Destination non vide qui colle clairement au terminus / headsign du trajet.
    /// Pour soft-bind carte→timeline (jamais si Destination absente).
    private func vehicleDestinationStrictlyMatchesCurrentTrip(
        _ vehicle: ActiveVehiclePosition
    ) -> Bool {
        let rawDest = citywayDestinationByVehicleId[vehicle.id]
            ?? vehicle.vehicleId.flatMap { citywayDestinationByVehicleId[$0] }
            ?? ""
        let dest = CitywaySDHTimelineAnchor.normalizeStopName(rawDest)
        guard !dest.isEmpty else { return false }

        let headsign = CitywaySDHTimelineAnchor.normalizeStopName(
            trips[safe: currentTripIndex]?.tripHeadsign ?? ""
        )
        let tripEnd = CitywaySDHTimelineAnchor.normalizeStopName(
            stopTimes.last?.stops?.stopName ?? ""
        )

        func overlaps(_ a: String, _ b: String) -> Bool {
            guard !a.isEmpty, !b.isEmpty else { return false }
            return a == b || a.contains(b) || b.contains(a)
        }

        if overlaps(dest, headsign) || overlaps(dest, tripEnd) { return true }
        for label in lineDirectionLabels + citywayTripHeadsigns {
            let n = CitywaySDHTimelineAnchor.normalizeStopName(label)
            guard overlaps(dest, n) else { continue }
            return overlaps(n, headsign) || overlaps(n, tripEnd)
        }
        return false
    }

    /// Destination Server R pointe clairement vers une autre course de la grille
    /// (ex. « Hôpital - Quai A » alors que la fiche est « Délie »).
    private func vehicleDestinationPointsToOtherTrip(
        _ vehicle: ActiveVehiclePosition
    ) -> Bool {
        let rawDest = citywayDestinationByVehicleId[vehicle.id]
            ?? vehicle.vehicleId.flatMap { citywayDestinationByVehicleId[$0] }
            ?? ""
        let dest = CitywaySDHTimelineAnchor.normalizeStopName(rawDest)
        guard !dest.isEmpty, let currentId = currentTripId else { return false }

        func overlaps(_ a: String, _ b: String) -> Bool {
            guard !a.isEmpty, !b.isEmpty else { return false }
            return a == b || a.contains(b) || b.contains(a)
        }

        let headsign = CitywaySDHTimelineAnchor.normalizeStopName(
            trips[safe: currentTripIndex]?.tripHeadsign ?? ""
        )
        let tripEnd = CitywaySDHTimelineAnchor.normalizeStopName(
            stopTimes.last?.stops?.stopName ?? ""
        )
        if overlaps(dest, headsign) || overlaps(dest, tripEnd) { return false }

        for trip in trips {
            guard !SupabaseService.tripIdsMatch(trip.tripId, currentId) else { continue }
            let h = CitywaySDHTimelineAnchor.normalizeStopName(trip.tripHeadsign ?? "")
            if overlaps(dest, h) { return true }
        }
        for label in lineDirectionLabels + citywayTripHeadsigns {
            let n = CitywaySDHTimelineAnchor.normalizeStopName(label)
            guard overlaps(dest, n) else { continue }
            if overlaps(n, headsign) || overlaps(n, tripEnd) { return false }
            return true
        }
        return false
    }

    private func vehicleDistanceToStop(
        _ vehicle: ActiveVehiclePosition,
        stop: StopTimeEntry
    ) -> CLLocationDistance {
        guard let coord = vehicle.coordinate,
              let lat = stop.stops?.stopLat,
              let lon = stop.stops?.stopLon else { return .greatestFiniteMagnitude }
        return CLLocation(latitude: coord.latitude, longitude: coord.longitude)
            .distance(from: CLLocation(latitude: lat, longitude: lon))
    }

    /// Le véhicule Cityway correspond au `tripId` GTFS affiché (résolution VJourney
    /// ou sticky du même trajet — jamais un bus « emprunté » d’une autre course).
    private func citywayVehicleBelongs(to tripId: String, vehicle: ActiveVehiclePosition) -> Bool {
        let vTripGTFS: String? = {
            guard let vTrip = vehicle.tripId, !vTrip.isEmpty,
                  !CitywaySDHVehicleMatching.isUnresolvedCitywayTripId(vTrip, trips: trips)
            else { return nil }
            return vTrip
        }()

        // 1) Résolution VJourney → GTFS.
        if let resolved = citywayResolvedTripByVehicleId[vehicle.id] {
            if SupabaseService.tripIdsMatch(resolved, tripId) { return true }
            // Resolved périmé (◀ ▶ / autre course) : ne pas veto si le tripId
            // GTFS du véhicule colle déjà au trajet affiché.
            if let vTripGTFS, SupabaseService.tripIdsMatch(vTripGTFS, tripId) {
                return true
            }
            return false
        }
        // 2) Sticky existant sur le même trajet — jamais si course finie / mauvais sens.
        if stickyTimelineVehicleId == vehicle.id, stickyTimelineTripId == tripId {
            if isCurrentTripFinished { return false }
            if let vDir = vehicle.directionId,
               let tDir = trips.first(where: { $0.tripId == tripId })?.directionId,
               vDir != tDir {
                return false
            }
            return true
        }
        // 3) tripId GTFS déjà posé (pas un VJourneyId brut).
        if let vTripGTFS {
            if SupabaseService.tripIdsMatch(vTripGTFS, tripId) {
                return true
            }
            return false
        }
        // 4) Sticky sur *ce* trajet : uniquement le véhicule sticky.
        if stickyTimelineTripId == tripId {
            return stickyTimelineVehicleId == vehicle.id
        }
        // 5) Plus de soft-match « trajet commencé ⇒ n’importe quel bus ».
        //    Sinon le bus d’une course précédente (déjà à Carnot) se colle sur
        //    le trajet 14:35. Exiger résolution / sticky / tripId GTFS ci-dessus.
        return false
    }

    /// GPS compatible avec l’avancement **horaire** du trajet affiché ?
    /// Rejette le bus d’une autre course déjà plus loin (ex. à Carnot alors
    /// que ce trajet n’y passe que dans 6 min), ou encore au terminus pour
    /// la *prochaine* course (sinon faux +15 min sur la course précédente).
    ///
    /// Gros retard réel : si le bus est **prouvé** pour CE trajet (sticky,
    /// résolution VJourney, StopTimeList Aimed), on ne le lâche pas — seul un
    /// candidat soft-match sans preuve est filtré « trop en retard ».
    private func vehicleFitsTripSchedule(
        _ vehicle: ActiveVehiclePosition,
        stopTimeList: [CitywaySDHStopTime]?,
        rejectFarBehindWithoutProof: Bool = true,
        allowAheadOfCeiling: Bool = false
    ) -> Bool {
        guard !stopTimes.isEmpty, let coord = vehicle.coordinate else { return true }
        guard let tripId = currentTripId else { return true }

        // Aimed Server R = course précédente (ex. 15:05) sur fiche 15:20.
        if CitywaySDHVehicleMatching.vehicleAimedMatchesEarlierTrip(
            tripId: tripId,
            trips: trips,
            stopTimes: stopTimes,
            stopTimeList: stopTimeList
        ) {
            return false
        }

        // Bus encore au quai de départ alors que CE trajet est parti depuis
        // longtemps → véhicule de la course suivante (ex. 15:54 collé sur 15:24).
        if isVehicleWaitingAtStartForLaterTrip(vehicle, stopTimeList: stopTimeList) {
            return false
        }

        guard let resolved = CitywaySDHTimelineAnchor.resolve(
            coordinate: coord,
            vehicleStatus: vehicle.currentStatus,
            rawCitywayOrder: vehicle.stopSequence,
            stopTimeList: stopTimeList,
            stops: stopTimes,
            minIndex: 0,
            delayMinutesForStop: { self.stopOnlyDelayMinutes($0) },
            now: now,
            networkId: route.networkId
        ) else { return true }

        let ceiling = CitywaySDHTimelineAnchor.scheduleCeilingIndex(
            stops: stopTimes,
            delayMinutesForStop: { self.stopOnlyDelayMinutes($0) },
            now: now
        )

        let aimedProof = stopTimeList.map {
            !$0.isEmpty && CitywaySDHVehicleMatching.stopTimeListMatchesStops($0, stops: stopTimes)
        } ?? false

        // GPS **brut** trop en avance sur le plafond — `resolve` plafonne
        // déjà `resolved.stopIndex`, donc un bus de la course d'avant
        // (encore à ~6 arrêts de la gare) passe tous les tests « trop en
        // avance » basés sur l'ancre. Seul Aimed de CE trajet autorise
        // une vraie avance. Aligné RN (Puvis vs Stephenson).
        // Sticky / VJourney / trip GTFS : ne pas lâcher quand les retards RT
        // viennent d’être vidés (veille, refresh) — plafond trop bas → faux
        // « Connexion… » alors que la carte a encore le bon bus.
        let strongProof = vehicleHasStrongTripProof(vehicle, stopTimeList: stopTimeList)
        if !aimedProof,
           !strongProof,
           let ceiling,
           let rawIdx = vehicleRawGpsStopIndex(vehicle),
           rawIdx > ceiling + 2 {
            return false
        }

        // Trop en avance sur le plafond (ancre résolue) → autre course.
        // Exception : preuve forte / Destination claire, ou petite avance
        // réelle collée à un arrêt intermédiaire.
        if let ceiling, resolved.stopIndex > ceiling + 2 {
            let atLast = resolved.stopIndex >= stopTimes.count - 1
            if atLast, ceiling < max(2, stopTimes.count / 2) {
                return false
            }
            if !allowAheadOfCeiling {
                let proven = vehicleHasStrongTripProof(vehicle, stopTimeList: stopTimeList)
                    || vehicleDestinationStrictlyMatchesCurrentTrip(vehicle)
                // Avance > 4 arrêts sans Aimed : autre véhicule (RN).
                if !proven, resolved.stopIndex > ceiling + 4 {
                    return false
                }
                let earlyOnThisTrip = !atLast
                    && resolved.stopIndex >= 2
                    && vehicleDistanceToStop(vehicle, stop: stopTimes[resolved.stopIndex]) < 120
                if !proven && !earlyOnThisTrip { return false }
            }
        }

        // GPS près d'un arrêt encore > 6 min dans le futur → course d'avant
        // (filet quand l'index brut est ambigu / hors 280 m d'un poteau).
        // Même exception sticky / preuve forte : un bus en avance réelle ou
        // un trou de retards ne doit pas casser le lien timeline.
        if !aimedProof,
           !strongProof,
           vehicleIsNearFutureStopOfDisplayedTrip(vehicle) {
            return false
        }

        // Soft-match sans preuve uniquement : un bus « en retard » sur l’horaire
        // théorique alors que le plafond (avec retards RT) est déjà loin devant
        // = presque toujours la course *suivante*. Le vrai bus en gros retard
        // a sticky / VJourney / Aimed → on ne filtre pas.
        if rejectFarBehindWithoutProof,
           !vehicleHasStrongTripProof(vehicle, stopTimeList: stopTimeList),
           let ceiling,
           ceiling >= 2,
           resolved.stopIndex + 2 < ceiling {
            let idx = min(max(0, resolved.stopIndex), stopTimes.count - 1)
            let stop = stopTimes[idx]
            if let dep = stop.departureDate(referenceDate: currentServiceDate) {
                let delay = stopOnlyDelayMinutes(stop)
                let effective = dep.addingTimeInterval(Double(delay * 60))
                if now.timeIntervalSince(effective) > 8 * 60 {
                    return false
                }
            }
        }

        // Physiquement à un arrêt encore > 6 min dans le futur sur ce trajet.
        // Uniquement au *départ* (quai / trajet pas commencé) : battement avant
        // l’heure ou bus de la course suivante. En pleine ligne, un bus en
        // avance qui attend au poteau (ex. Hôtel de Ville −7 min) est légitime
        // — le rejeter → « Connexion… » alors que RN affiche déjà le véhicule.
        let idx = min(max(0, resolved.stopIndex), stopTimes.count - 1)
        let stop = stopTimes[idx]
        if let dep = stop.departureDate(referenceDate: currentServiceDate),
           let lat = stop.stops?.stopLat, let lon = stop.stops?.stopLon {
            let delay = stopOnlyDelayMinutes(stop)
            let effective = dep.addingTimeInterval(Double(delay * 60))
            let dist = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                .distance(from: CLLocation(latitude: lat, longitude: lon))
            let proven = vehicleHasStrongTripProof(vehicle, stopTimeList: stopTimeList)
                || vehicleDestinationStrictlyMatchesCurrentTrip(vehicle)
            let nearDepartureQuay = vehicleDistanceToStop(vehicle, stop: stopTimes[0]) < 250
            let atTripStartZone = idx <= 1 || (!isCurrentTripStarted && nearDepartureQuay)
            if dist < 100,
               effective.timeIntervalSince(now) > 360,
               atTripStartZone,
               !proven {
                return false
            }
        }
        return true
    }

    /// GPS < 150 m d'un arrêt dont l'heure effective est encore > 6 min —
    /// signal brut (hors ancre plafonnée) d'une course déjà plus loin.
    private func vehicleIsNearFutureStopOfDisplayedTrip(
        _ vehicle: ActiveVehiclePosition
    ) -> Bool {
        for stop in stopTimes {
            guard vehicleDistanceToStop(vehicle, stop: stop) < 150 else { continue }
            guard let dep = stop.departureDate(referenceDate: currentServiceDate) else { continue }
            let delay = stopOnlyDelayMinutes(stop)
            let effective = dep.addingTimeInterval(Double(delay * 60))
            if effective.timeIntervalSince(now) > 6 * 60 {
                return true
            }
        }
        return false
    }

    /// Arrêt le plus plausible sous le GPS, **sans** plafond horaire.
    /// `CitywaySDHTimelineAnchor.resolve` reclasse souvent vers le plafond :
    /// un bus 6 arrêts trop loin redescend artificiellement et vole le trajet.
    private func vehicleRawGpsStopIndex(
        _ vehicle: ActiveVehiclePosition
    ) -> Int? {
        guard vehicle.coordinate != nil, !stopTimes.isEmpty else { return nil }
        var bestIdx: Int?
        var bestDist = CLLocationDistance.greatestFiniteMagnitude
        for (i, stop) in stopTimes.enumerated() {
            let d = vehicleDistanceToStop(vehicle, stop: stop)
            guard d < 280 else { continue }
            // Distance franchement meilleure, ou comparable → index le plus
            // avancé (arrêt amont parallèle / homonyme).
            let better = bestIdx == nil
                || d < bestDist - 50
                || (abs(d - bestDist) <= 40 && i > (bestIdx ?? -1))
            if better {
                bestDist = d
                bestIdx = i
            }
        }
        return bestIdx
    }

    /// Parmi plusieurs bus candidats, préfère celui dont l'avancement GPS
    /// colle au plafond horaire — pas le plus proche du tracé (la course
    /// d'avant, déjà plus loin, gagnait sinon). Aligné RN.
    private func bestVehicleForDisplayedTripSchedule(
        _ vehicles: [ActiveVehiclePosition],
        maxDistance: CLLocationDistance = 2_500
    ) -> ActiveVehiclePosition? {
        if vehicles.count <= 1 { return vehicles.first }
        let ceiling = CitywaySDHTimelineAnchor.scheduleCeilingIndex(
            stops: stopTimes,
            delayMinutesForStop: { self.stopOnlyDelayMinutes($0) },
            now: now
        )
        var best: ActiveVehiclePosition?
        var bestScore = Double.greatestFiniteMagnitude
        var bestDist = Double.greatestFiniteMagnitude
        for vehicle in vehicles {
            let list = citywayStopTimesByVehicleId[vehicle.id]
                ?? vehicle.vehicleId.flatMap { citywayStopTimesByVehicleId[$0] }
            if CitywaySDHVehicleMatching.vehicleAimedMatchesEarlierTrip(
                tripId: currentTripId ?? "",
                trips: trips,
                stopTimes: stopTimes,
                stopTimeList: list
            ) {
                continue
            }
            let dist = vehicleDistanceToTrip(vehicle, stops: stopTimes)
            guard dist < maxDistance else { continue }
            let rawIdx = vehicleRawGpsStopIndex(vehicle)
            let progressDelta: Double = {
                guard let rawIdx, let ceiling else { return 50 }
                return Double(abs(rawIdx - ceiling))
            }()
            let listMatches = list.map {
                CitywaySDHVehicleMatching.stopTimeListMatchesStops($0, stops: stopTimes)
            } ?? false
            let strongPenalty: Double = listMatches ? 0 : 10
            let score = strongPenalty + progressDelta * 1000 + dist
            if score < bestScore || (score == bestScore && dist < bestDist) {
                bestScore = score
                bestDist = dist
                best = vehicle
            }
        }
        return best ?? closestVehicle(vehicles, to: stopTimes)
    }

    /// Preuve forte que le bus est bien CE trajet (gros retard OK).
    private func vehicleHasStrongTripProof(
        _ vehicle: ActiveVehiclePosition,
        stopTimeList: [CitywaySDHStopTime]?
    ) -> Bool {
        guard let tripId = currentTripId else { return false }
        // Aimed clairement sur une course plus tôt → jamais « preuve forte ».
        if CitywaySDHVehicleMatching.vehicleAimedMatchesEarlierTrip(
            tripId: tripId,
            trips: trips,
            stopTimes: stopTimes,
            stopTimeList: stopTimeList
        ) {
            return false
        }
        if stickyTimelineVehicleId == vehicle.id, stickyTimelineTripId == tripId {
            return true
        }
        if let resolved = citywayResolvedTripByVehicleId[vehicle.id],
           SupabaseService.tripIdsMatch(resolved, tripId) {
            return true
        }
        if let vTrip = vehicle.tripId, !vTrip.isEmpty,
           !CitywaySDHVehicleMatching.isUnresolvedCitywayTripId(vTrip, trips: trips),
           SupabaseService.tripIdsMatch(vTrip, tripId) {
            return true
        }
        if let list = stopTimeList, !list.isEmpty {
            if CitywaySDHVehicleMatching.stopTimeListMatchesStops(list, stops: stopTimes) {
                return true
            }
            // Aimed tronqué + Destination claire (même preuve que soft-match).
            if vehicleDestinationStrictlyMatchesCurrentTrip(vehicle),
               weaklyMatchesAimedStopTimes(list) {
                return true
            }
        }
        return false
    }

    /// `true` si le bus est au terminus de départ pour une course *ultérieure*,
    /// pas en retard sur le trajet affiché (évite +15 min fantômes).
    private func isVehicleWaitingAtStartForLaterTrip(
        _ vehicle: ActiveVehiclePosition,
        stopTimeList: [CitywaySDHStopTime]?
    ) -> Bool {
        // Aimed / noms collent déjà à CE trajet → ce n’est pas la course d’après
        // (sinon Connexion… au quai alors que RN a déjà le véhicule).
        if let list = stopTimeList, !list.isEmpty,
           CitywaySDHVehicleMatching.stopTimeListMatchesStops(list, stops: stopTimes) {
            return false
        }

        guard let first = stopTimes.first,
              let dep = first.departureDate(referenceDate: currentServiceDate),
              vehicleDistanceToStop(vehicle, stop: first) < 250
        else { return false }

        let minutesPastDeparture = now.timeIntervalSince(dep) / 60.0
        // Marge : un vrai retard court au quai reste possible (< ~8 min).
        guard minutesPastDeparture > 8 else { return false }

        let cal = Calendar.current
        let tripDepMins = cal.component(.hour, from: dep) * 60
            + cal.component(.minute, from: dep)

        if let list = stopTimeList, !list.isEmpty,
           let aimedDep = CitywaySDHVehicleMatching.stopTimeListDepartureMinutes(
            list, routeStopTimes: stopTimes
           ) {
            // Aimed = départ de CE trajet → vrai retard, on garde.
            if abs(aimedDep - tripDepMins) <= 3 { return false }
            // Aimed colle à une autre course de la grille → prochaine.
            if trips.contains(where: {
                !SupabaseService.tripIdsMatch($0.tripId, currentTripId ?? "")
                    && abs($0.departureMinutes - aimedDep) <= 5
            }) {
                return true
            }
            if aimedDep > tripDepMins + 5 { return true }
        }

        // Sans Aimed : bus toujours à quai + course partie > 8 min → prochaine.
        return true
    }

    /// Course affichée pas encore partie alors que le bus est déjà loin de son
    /// terminus de départ, et qu'une course du même sens roule (ou part) à cette
    /// heure : ce bus assure cette autre course, pas celle affichée. Server R
    /// pousse parfois la course de 17:xx à un bus encore en service sur la
    /// précédente. Même garde-fou que le panneau véhicule de `RouteMapView`.
    private func vehicleImplausibleForUnstartedCurrentTrip(
        _ vehicle: ActiveVehiclePosition
    ) -> Bool {
        guard let tripId = currentTripId,
              let trip = trips.first(where: { SupabaseService.tripIdsMatch($0.tripId, tripId) }),
              let first = stopTimes.first
        else { return false }

        let dep = departureMinutes(for: trip)
        guard dep != Int.max else { return false }
        let cal = Calendar.current
        let wallNow = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        // Course en cours ou imminente : Server R peut légitimement la pousser.
        guard dep > wallNow + 15 else { return false }

        // Un bus qui attend (ou rejoint) son service est à son terminus de départ.
        let metersFromStart = vehicleDistanceToStop(vehicle, stop: first)
        guard metersFromStart != .greatestFiniteMagnitude, metersFromStart > 900 else {
            return false
        }

        // Encore faut-il qu'une autre course libre explique où il est.
        let claimedByOthers = Set(
            citywayResolvedTripByVehicleId
                .filter { $0.key != vehicle.id && $0.key != (vehicle.vehicleId ?? "") }
                .map(\.value)
        )
        return trips.contains { other in
            guard !SupabaseService.tripIdsMatch(other.tripId, tripId) else { return false }
            guard !claimedByOthers.contains(where: {
                SupabaseService.tripIdsMatch($0, other.tripId)
            }) else { return false }
            if let vDir = vehicle.directionId, let tDir = other.directionId, vDir != tDir {
                return false
            }
            let otherDep = departureMinutes(for: other)
            guard otherDep != Int.max else { return false }
            return otherDep >= wallNow - 120 && otherDep <= wallNow + 30
        }
    }

    private func releaseHeldTimelineVehicle(_ vehicleId: String) {
        guard heldTimelineVehicle?.id == vehicleId else { return }
        heldTimelineVehicle = nil
        heldTimelineTripId = nil
        heldTimelineVehicleUntil = nil
    }

    private func clearAllTimelineSticky() {
        stickyTimelineVehicleId = nil
        stickyTimelineTripId = nil
        stickyTimelineJourneyId = nil
        stickyTimelineStopIndex = nil
        resetTimelineFloor()
    }

    private func clearTimelineStickyIfVehicle(_ vehicleId: String) {
        guard stickyTimelineVehicleId == vehicleId else { return }
        clearAllTimelineSticky()
    }

    /// Sticky encore valide ? **Server R d’abord** (VJourneyId / sens / StopTimeList),
    /// horaire en filet. Lâche dès que le bus a basculé sur une autre course.
    private func stickyVehicleStillOnTrip(
        _ vehicle: ActiveVehiclePosition,
        tripId: String,
        stopTimeList: [CitywaySDHStopTime]?
    ) -> Bool {
        // 1) Server R : nouveau VJourneyId ≠ course sticky → trajet terminé pour nous.
        if let stickyVj = stickyTimelineJourneyId,
           let liveVj = citywayJourneyByVehicleId[vehicle.id] ?? vehicle.vehicleId.flatMap({ citywayJourneyByVehicleId[$0] }),
           stickyVj != liveVj {
            return false
        }

        if let vDir = vehicle.directionId,
           let tDir = trips.first(where: { $0.tripId == tripId })?.directionId,
           vDir != tDir {
            return false
        }

        if let resolved = citywayResolvedTripByVehicleId[vehicle.id],
           !SupabaseService.tripIdsMatch(resolved, tripId) {
            return false
        }

        // StopTimeList du nouveau VJourney (sens inverse) ne colle plus aux Aimed GTFS.
        if let list = stopTimeList, !list.isEmpty,
           !CitywaySDHVehicleMatching.stopTimeListMatchesStops(list, stops: stopTimes) {
            return false
        }

        if vehicleDistanceToTrip(vehicle, stops: stopTimes) >= 2_500 {
            return false
        }

        // 2) Filet horaire (si Server R tarde à pousser le nouveau VJourneyId).
        if isCurrentTripFinished { return false }

        if vehicleDestinationPointsToOtherTrip(vehicle) { return false }
        // Sticky = preuve déjà acquise : assouplir le plafond (retards absents
        // après veille / poll RT → sinon clear sticky → Connexion infini).
        return vehicleFitsTripSchedule(
            vehicle,
            stopTimeList: stopTimeList,
            rejectFarBehindWithoutProof: false,
            allowAheadOfCeiling: true
        )
    }

    /// Re-rattache les bus Server R aux trip_id GTFS de la BDD (après load des trips).
    private func reresolveCitywayTripIds() async {
        guard !trips.isEmpty else {
            publishCitywayVehicles()
            return
        }
        var updated: [String: ActiveVehiclePosition] = [:]
        for (key, vehicle) in citywayLiveVehicles {
            let list = citywayStopTimesByVehicleId[key]
                ?? citywayStopTimesByVehicleId[vehicle.id]
                ?? []
            var gtfs = CitywaySDHVehicleMatching.matchGtfsTripId(
                stopTimeList: list,
                trips: trips,
                vehicleDirectionId: vehicle.directionId,
                destination: citywayDestinationByVehicleId[key]
                    ?? citywayDestinationByVehicleId[vehicle.id],
                now: now,
                excludingTripIds: Set(
                    citywayResolvedTripByVehicleId
                        .filter { $0.key != key && $0.key != vehicle.id }
                        .map(\.value)
                ),
                vehicleCoordinate: vehicle.coordinate,
                stopCoordinatesByNormalizedName: citywayStopCoordinateIndex
            )
            if gtfs == nil {
                gtfs = matchCitywayTripIdViaStopTimes(vehicle: vehicle, stopTimeList: list)
            }
            if gtfs == nil,
               let vj = citywayJourneyByVehicleId[key] ?? citywayJourneyByVehicleId[vehicle.id],
               let lineId = citywayResolvedLineId,
               let base = citywayResolvedBaseURL {
                gtfs = await CitywaySDHTripIdResolver.shared.resolveGtfsTripId(
                    vJourneyId: vj,
                    lineId: lineId,
                    baseURL: base,
                    networkId: route.networkId,
                    trips: trips,
                    vehicleDirectionId: vehicle.directionId
                )
            }
            if gtfs == nil, list.isEmpty {
                gtfs = citywayResolvedTripByVehicleId[key]
            }
            guard let gtfs else {
                if !list.isEmpty {
                    citywayResolvedTripByVehicleId.removeValue(forKey: key)
                }
                updated[key] = vehicle
                continue
            }
            citywayResolvedTripByVehicleId[key] = gtfs
            let tripDir = trips.first(where: { $0.tripId == gtfs })?.directionId
            updated[key] = CitywaySDHVehicleMatching.withTripId(
                vehicle, gtfs, directionId: tripDir ?? vehicle.directionId
            )
        }
        citywayLiveVehicles = updated
        publishCitywayVehicles()
    }
    private func bindCitywayVehiclesToTrips(
        _ raw: [ActiveVehiclePosition]
    ) -> [String: ActiveVehiclePosition] {
        var byTrip = CitywaySDHVehicleMatching.mapToTripIds(
            vehicles: raw,
            trips: trips,
            currentTripId: currentTripId,
            now: now
        )

        guard let tripId = currentTripId else { return byTrip }
        let currentTrip = trips.first(where: { $0.tripId == tripId })

        // Course terminée (filet horaire) → lâcher sticky / binding.
        // Le signal principal reste Server R (changement de VJourneyId).
        if isCurrentTripFinished {
            // Faux « Trajet terminé » au quai de départ (retournement) : lever
            // le flag et continuer le bind — sinon plus aucun véhicule ne colle.
            if citywayReleasedCurrentTrip, isNearCurrentTripDepartureQuay() {
                citywayReleasedCurrentTrip = false
            } else {
                byTrip.removeValue(forKey: tripId)
                if stickyTimelineTripId == tripId {
                    clearAllTimelineSticky()
                }
                // Ne plus coller une résolution périmée de ce trajet fini.
                for (vid, resolved) in citywayResolvedTripByVehicleId
                where SupabaseService.tripIdsMatch(resolved, tripId) {
                    citywayResolvedTripByVehicleId.removeValue(forKey: vid)
                }
                return byTrip
            }
        }

        // Déjà résolu GTFS / trip stampé (carte ou exclusive) → CE trajet.
        if byTrip[tripId] == nil {
            let resolvedLive = raw.filter { vehicle in
                guard !VehicleLastMovedStore.shouldDropFromMap(vehicle) else { return false }
                if vehicleDestinationPointsToOtherTrip(vehicle) { return false }
                if vehicleImplausibleForUnstartedCurrentTrip(vehicle) { return false }
                let list = citywayStopTimesByVehicleId[vehicle.id]
                    ?? vehicle.vehicleId.flatMap { citywayStopTimesByVehicleId[$0] }
                if CitywaySDHVehicleMatching.vehicleAimedMatchesEarlierTrip(
                    tripId: tripId,
                    trips: trips,
                    stopTimes: stopTimes,
                    stopTimeList: list
                ) {
                    return false
                }
                // TripId stampé à tort sur la course d'avant (encore plus loin
                // sur le corridor) : le GPS brut tranche avant le bind.
                if !stopTimes.isEmpty,
                   !(list.map {
                       CitywaySDHVehicleMatching.stopTimeListMatchesStops($0, stops: stopTimes)
                   } ?? false),
                   !vehicleFitsTripSchedule(vehicle, stopTimeList: list) {
                    return false
                }
                if let resolved = citywayResolvedTripByVehicleId[vehicle.id]
                    ?? vehicle.vehicleId.flatMap({ citywayResolvedTripByVehicleId[$0] }),
                   SupabaseService.tripIdsMatch(resolved, tripId) {
                    return true
                }
                if let vTrip = vehicle.tripId, !vTrip.isEmpty,
                   !CitywaySDHVehicleMatching.isUnresolvedCitywayTripId(vTrip, trips: trips),
                   SupabaseService.tripIdsMatch(vTrip, tripId) {
                    return true
                }
                return false
            }
            // 2,5 km : bus en approche déjà résolu GTFS (sinon Hors ligne vs carte).
            // Plusieurs résolus : préférer l'avancement horaire, pas la proximité
            // (sinon le bus au terminus de la course d'avant gagne).
            if let best = bestVehicleForDisplayedTripSchedule(resolvedLive),
               stopTimes.isEmpty || vehicleDistanceToTrip(best, stops: stopTimes) < 2_500 {
                byTrip[tripId] = CitywaySDHVehicleMatching.withTripId(
                    best, tripId, directionId: currentTrip?.directionId ?? best.directionId
                )
            }
        }

        // Sticky UNIQUEMENT pour le même trip_id (sinon le bus du trajet d’arrivée
        // se recolle sur le trajet 15h18 avec ses +1 min / icônes RT).
        if byTrip[tripId] == nil,
           stickyTimelineTripId == tripId,
           let stickyId = stickyTimelineVehicleId,
           let live = raw.first(where: { $0.id == stickyId }),
           !stopTimes.isEmpty {
            let list = citywayStopTimesByVehicleId[live.id]
                ?? live.vehicleId.flatMap { citywayStopTimesByVehicleId[$0] }
            if stickyVehicleStillOnTrip(live, tripId: tripId, stopTimeList: list) {
                // Sticky sur un trajet pas commencé : près du 1er arrêt, ou
                // Aimed fort + corridor (bus en approche — aligné matchAimed).
                let nearStartOK: Bool = {
                    guard let first = stopTimes.first,
                          let dep = first.departureDate(referenceDate: currentServiceDate),
                          dep > now.addingTimeInterval(-60) else { return true }
                    if vehicleDistanceToStop(live, stop: first) < 700 { return true }
                    if let list, !list.isEmpty,
                       CitywaySDHVehicleMatching.stopTimeListMatchesStops(list, stops: stopTimes),
                       vehicleDistanceToTrip(live, stops: stopTimes) <= 2_500 {
                        return true
                    }
                    return false
                }()
                if nearStartOK {
                    byTrip[tripId] = live
                } else {
                    clearTimelineStickyIfVehicle(live.id)
                }
            } else {
                // Server R a basculé (VJourney / sens / StopTimeList) → trajet terminé
                // — sauf retournement encore au quai de départ (Zola → Hôpital).
                if isNearCurrentTripDepartureQuay() {
                    clearTimelineStickyIfVehicle(live.id)
                } else if let stickyVj = stickyTimelineJourneyId,
                          let liveVj = citywayJourneyByVehicleId[live.id]
                            ?? live.vehicleId.flatMap({ citywayJourneyByVehicleId[$0] }),
                          stickyVj != liveVj {
                    markCitywayReleasedCurrentTrip()
                    clearTimelineStickyIfVehicle(live.id)
                } else if let vDir = live.directionId,
                          let tDir = currentTrip?.directionId,
                          vDir != tDir {
                    markCitywayReleasedCurrentTrip()
                    clearTimelineStickyIfVehicle(live.id)
                } else {
                    clearTimelineStickyIfVehicle(live.id)
                }
            }
        }

        // StopTimeList Aimed ≈ arrêts du trajet affiché (preuve forte).
        // Peut reprendre un bus déjà soft-matché / exclusive-assigné sur un autre
        // trip_id (matchGtfs global parfois à côté) — sinon « 3 véhicules » +
        // Connexion infini alors que la carte a le bon bus.
        if byTrip[tripId] == nil, !stopTimes.isEmpty {
            let matches = raw.filter { vehicle in
                // Déjà collé à une autre course dans ce publish → voler seulement
                // si Aimed prouve CE trajet (ci-dessous via match).
                let list = citywayStopTimesByVehicleId[vehicle.id]
                    ?? vehicle.vehicleId.flatMap { citywayStopTimesByVehicleId[$0] }
                    ?? []
                return matchCitywayTripIdViaStopTimes(vehicle: vehicle, stopTimeList: list) == tripId
            }
            let best = bestVehicleForDisplayedTripSchedule(matches, maxDistance: 800)
            if let best {
                for (otherId, bound) in byTrip where bound.id == best.id {
                    byTrip.removeValue(forKey: otherId)
                }
                byTrip[tripId] = CitywaySDHVehicleMatching.withTripId(
                    best, tripId, directionId: currentTrip?.directionId ?? best.directionId
                )
                citywayResolvedTripByVehicleId[best.id] = tripId
                if let vid = best.vehicleId, !vid.isEmpty {
                    citywayResolvedTripByVehicleId[vid] = tripId
                }
            }
        }

        // Dernier recours au quai (±3 min) : uniquement avec preuve Aimed /
        // trip_id GTFS. Proximité seule collait le MAN de la course d’avant
        // (encore à Zola) avant que le Heuliez de CE trajet arrive en StopTimeList.
        let nearDepartureWindow: Bool = {
            guard let first = stopTimes.first,
                  let dep = first.departureDate(referenceDate: currentServiceDate) else { return false }
            return abs(now.timeIntervalSince(dep)) <= 180
        }()
        if byTrip[tripId] == nil, !stopTimes.isEmpty, nearDepartureWindow,
           let tDir = currentTrip?.directionId {
            let orphans = raw.filter { vehicle in
                guard !VehicleLastMovedStore.shouldDropFromMap(vehicle) else { return false }
                guard byTrip.values.contains(where: { $0.id == vehicle.id }) == false else {
                    return false
                }
                // Déjà résolu vers une *autre* course → ne pas voler.
                if let resolved = citywayResolvedTripByVehicleId[vehicle.id],
                   !SupabaseService.tripIdsMatch(resolved, tripId) {
                    return false
                }
                if let resolved = citywayResolvedTripByVehicleId[vehicle.id],
                   SupabaseService.tripIdsMatch(resolved, tripId) {
                    return true
                }
                if let vTrip = vehicle.tripId, !vTrip.isEmpty,
                   !CitywaySDHVehicleMatching.isUnresolvedCitywayTripId(vTrip, trips: trips),
                   SupabaseService.tripIdsMatch(vTrip, tripId) {
                    return true
                }
                guard vehicle.directionId == nil || vehicle.directionId == tDir else { return false }
                guard let first = stopTimes.first,
                      vehicleDistanceToStop(vehicle, stop: first) < 700 else { return false }
                let list = citywayStopTimesByVehicleId[vehicle.id]
                    ?? vehicle.vehicleId.flatMap { citywayStopTimesByVehicleId[$0] }
                    ?? []
                // Sans Aimed : attendre le push Server R — pas de bind « le plus proche ».
                guard !list.isEmpty,
                      matchCitywayTripIdViaStopTimes(vehicle: vehicle, stopTimeList: list) == tripId
                else { return false }
                return vehicleFitsTripSchedule(vehicle, stopTimeList: list)
            }
            if orphans.count == 1, let best = orphans.first {
                byTrip[tripId] = CitywaySDHVehicleMatching.withTripId(
                    best, tripId, directionId: tDir
                )
                citywayResolvedTripByVehicleId[best.id] = tripId
            } else if orphans.count > 1,
                      let nearest = closestVehicle(orphans, to: stopTimes),
                      let first = stopTimes.first,
                      vehicleDistanceToStop(nearest, stop: first) < 400 {
                byTrip[tripId] = CitywaySDHVehicleMatching.withTripId(
                    nearest, tripId, directionId: tDir
                )
                citywayResolvedTripByVehicleId[nearest.id] = tripId
            }
        }

        // Carte a le bus, StopTimeList absente / trop courte pour Aimed :
        // Destination Server R (obligatoire) + sens + GPS + horaire.
        // Un seul candidat → coller (évite Connexion infini alors que le plan
        // montre déjà le véhicule). Jamais sans Destination (anti MAN/Heuliez).
        if byTrip[tripId] == nil, !stopTimes.isEmpty {
            let destCandidates = raw.filter { vehicle in
                guard !VehicleLastMovedStore.shouldDropFromMap(vehicle) else { return false }
                if byTrip.values.contains(where: { $0.id == vehicle.id }) { return false }
                // Autre résolution : on peut reprendre si Destination prouve
                // CE sens (exclusive assign colle souvent la mauvaise course).
                if let resolved = citywayResolvedTripByVehicleId[vehicle.id],
                   !SupabaseService.tripIdsMatch(resolved, tripId),
                   trips.contains(where: { SupabaseService.tripIdsMatch($0.tripId, resolved) }),
                   !vehicleDestinationStrictlyMatchesCurrentTrip(vehicle) {
                    return false
                }
                if let tDir = currentTrip?.directionId,
                   let vDir = vehicle.directionId,
                   vDir != tDir {
                    return false
                }
                guard vehicleDestinationStrictlyMatchesCurrentTrip(vehicle) else { return false }
                guard vehicleDistanceToTrip(vehicle, stops: stopTimes) < 1_200 else { return false }
                let list = citywayStopTimesByVehicleId[vehicle.id]
                    ?? vehicle.vehicleId.flatMap { citywayStopTimesByVehicleId[$0] }
                    ?? []
                if CitywaySDHVehicleMatching.vehicleAimedMatchesEarlierTrip(
                    tripId: tripId,
                    trips: trips,
                    stopTimes: stopTimes,
                    stopTimeList: list
                ) {
                    return false
                }
                // 2+ bus même sens : Dest seule colle la course d'avant
                // (encore à N arrêts de la gare). Exiger Aimed de CE trajet.
                let sameDirFleet = raw.filter { other in
                    guard !VehicleLastMovedStore.shouldDropFromMap(other) else { return false }
                    if let tDir = currentTrip?.directionId,
                       let oDir = other.directionId,
                       oDir != tDir {
                        return false
                    }
                    return true
                }.count
                let aimedOK = !list.isEmpty
                    && CitywaySDHVehicleMatching.stopTimeListMatchesStops(list, stops: stopTimes)
                if sameDirFleet > 1, !aimedOK { return false }
                // Trajet pas commencé + loin du 1er arrêt : uniquement Aimed.
                if let first = stopTimes.first,
                   let dep = first.departureDate(referenceDate: currentServiceDate),
                   dep > now.addingTimeInterval(-60),
                   vehicleDistanceToStop(vehicle, stop: first) > 700,
                   !aimedOK {
                    return false
                }
                return vehicleFitsTripSchedule(
                    vehicle,
                    stopTimeList: list.isEmpty ? nil : list
                )
            }
            if let best = bestVehicleForDisplayedTripSchedule(destCandidates, maxDistance: 1_200),
               destCandidates.count == 1
                || vehicleDistanceToTrip(best, stops: stopTimes) < 500 {
                byTrip[tripId] = CitywaySDHVehicleMatching.withTripId(
                    best, tripId, directionId: currentTrip?.directionId ?? best.directionId
                )
                citywayResolvedTripByVehicleId[best.id] = tripId
            }
        }

        // Bus physiquement près d’un arrêt du trajet (ex. Hôtel de Ville en avance)
        // alors que Aimed / Destination SAE n’ont pas encore collé → comme la
        // carte (pas attendre le prochain StopTimeList = latence « Connexion… »).
        // Couvre aussi l’avance réelle : plafond horaire encore derrière le GPS.
        if byTrip[tripId] == nil, !stopTimes.isEmpty {
            let dueIdx = CitywaySDHTimelineAnchor.scheduleCeilingIndex(
                stops: stopTimes,
                delayMinutesForStop: { self.stopOnlyDelayMinutes($0) },
                now: now
            ) ?? 0
            let windowIdxs: [Int] = {
                var s = Set<Int>()
                // Fenêtre autour du plafond + arrêts dus.
                for d in -1...3 {
                    let i = dueIdx + d
                    if i >= 0, i < stopTimes.count { s.insert(i) }
                }
                for (i, stop) in stopTimes.enumerated() where isStopDue(stop) {
                    s.insert(i)
                }
                // Avance GPS : tout arrêt du trajet à < 280 m du bus.
                for (i, stop) in stopTimes.enumerated() {
                    if raw.contains(where: {
                        !VehicleLastMovedStore.shouldDropFromMap($0)
                            && vehicleDistanceToStop($0, stop: stop) < 280
                    }) {
                        s.insert(i)
                    }
                }
                return Array(s).sorted()
            }()
            let atDue = raw.filter { vehicle in
                guard !VehicleLastMovedStore.shouldDropFromMap(vehicle) else { return false }
                if byTrip.values.contains(where: { $0.id == vehicle.id }) { return false }
                if vehicleDestinationPointsToOtherTrip(vehicle) { return false }
                if vehicleImplausibleForUnstartedCurrentTrip(vehicle) { return false }
                if let resolved = citywayResolvedTripByVehicleId[vehicle.id],
                   !SupabaseService.tripIdsMatch(resolved, tripId),
                   trips.contains(where: { SupabaseService.tripIdsMatch($0.tripId, resolved) }) {
                    return false
                }
                if let tDir = currentTrip?.directionId,
                   let vDir = vehicle.directionId,
                   vDir != tDir {
                    return false
                }
                guard vehicleDestinationMatchesCurrentTrip(vehicle, stopTimeList: nil) else {
                    return false
                }
                let nearWindow = windowIdxs.contains { idx in
                    vehicleDistanceToStop(vehicle, stop: stopTimes[idx]) < 280
                }
                guard nearWindow else { return false }
                let list = citywayStopTimesByVehicleId[vehicle.id]
                    ?? vehicle.vehicleId.flatMap { citywayStopTimesByVehicleId[$0] }
                    ?? []
                if CitywaySDHVehicleMatching.vehicleAimedMatchesEarlierTrip(
                    tripId: tripId,
                    trips: trips,
                    stopTimes: stopTimes,
                    stopTimeList: list
                ) {
                    return false
                }
                // 2+ bus même sens sans Aimed → course d'avant sur le corridor.
                let sameDirFleet = raw.filter { other in
                    guard !VehicleLastMovedStore.shouldDropFromMap(other) else { return false }
                    if let tDir = currentTrip?.directionId,
                       let oDir = other.directionId,
                       oDir != tDir {
                        return false
                    }
                    return true
                }.count
                let aimedOK = !list.isEmpty
                    && CitywaySDHVehicleMatching.stopTimeListMatchesStops(list, stops: stopTimes)
                if sameDirFleet > 1, !aimedOK { return false }
                return vehicleFitsTripSchedule(
                    vehicle,
                    stopTimeList: list.isEmpty ? nil : list,
                    rejectFarBehindWithoutProof: true
                )
            }
            if let best = bestVehicleForDisplayedTripSchedule(atDue, maxDistance: 400) {
                byTrip[tripId] = CitywaySDHVehicleMatching.withTripId(
                    best, tripId, directionId: currentTrip?.directionId ?? best.directionId
                )
                citywayResolvedTripByVehicleId[best.id] = tripId
            }
        }

        // Pas de fallback « 1 seul bus dans ce sens » : sur C2 le MAN vers
        // « Hôpital - Quai A » se collait sur la fiche « Délie » (même directionId
        // / corridor) alors que la carte l’avait au bon endroit.

        // Écarter un soft-match mapToTripIds qui aurait collé un autre bus
        // sur le trajet affiché — sauf preuve StopTimeList / tripId GTFS.
        // Plus de « softProximityOK » au quai : c’était le MAN avant le Heuliez.
        if let candidate = byTrip[tripId], !citywayVehicleBelongs(to: tripId, vehicle: candidate) {
            let list = citywayStopTimesByVehicleId[candidate.id]
                ?? candidate.vehicleId.flatMap { citywayStopTimesByVehicleId[$0] }
                ?? []
            let tripIdOK = candidate.tripId.map {
                !CitywaySDHVehicleMatching.isUnresolvedCitywayTripId($0, trips: trips)
                    && SupabaseService.tripIdsMatch($0, tripId)
            } ?? false
            let stopTimesOK = matchCitywayTripIdViaStopTimes(vehicle: candidate, stopTimeList: list) == tripId
            if tripIdOK || stopTimesOK {
                citywayResolvedTripByVehicleId[candidate.id] = tripId
                byTrip[tripId] = CitywaySDHVehicleMatching.withTripId(
                    candidate, tripId, directionId: currentTrip?.directionId ?? candidate.directionId
                )
            } else {
                byTrip.removeValue(forKey: tripId)
            }
        } else if let candidate = byTrip[tripId], citywayVehicleBelongs(to: tripId, vehicle: candidate) {
            // Binding OK — s’assurer que la résolution est posée pour les prochains pushes.
            if citywayResolvedTripByVehicleId[candidate.id] == nil {
                citywayResolvedTripByVehicleId[candidate.id] = tripId
            }
        }

        let vehicleToBind: ActiveVehiclePosition?
        if let candidate = byTrip[tripId], citywayVehicleBelongs(to: tripId, vehicle: candidate) {
            vehicleToBind = candidate
        } else if let stickyId = stickyTimelineVehicleId,
                  stickyTimelineTripId == tripId,
                  let live = raw.first(where: { $0.id == stickyId }),
                  !VehicleLastMovedStore.shouldDropFromMap(live),
                  !vehicleDestinationPointsToOtherTrip(live),
                  vehicleDistanceToTrip(live, stops: stopTimes) < 2_500 {
            // Tick flaky : garder le sticky (anti clignotement icône).
            vehicleToBind = CitywaySDHVehicleMatching.withTripId(
                live, tripId,
                directionId: currentTrip?.directionId ?? live.directionId
            )
        } else {
            byTrip.removeValue(forKey: tripId)
            if let stickyId = stickyTimelineVehicleId,
               !raw.contains(where: { $0.id == stickyId }) {
                clearAllTimelineSticky()
            }
            return byTrip
        }
        guard var vehicle = vehicleToBind else { return byTrip }
        byTrip[tripId] = vehicle
        // Ne jamais ancrer un bus du mauvais sens sur les arrêts du trajet affiché.
        if let vDir = vehicle.directionId, let tDir = currentTrip?.directionId, vDir != tDir {
            byTrip.removeValue(forKey: tripId)
            clearTimelineStickyIfVehicle(vehicle.id)
            return byTrip
        }
        // Course pas encore partie + bus déjà en pleine ligne sur une autre
        // course : lâcher, même « prouvé » par une résolution Server R périmée.
        if vehicleImplausibleForUnstartedCurrentTrip(vehicle) {
            byTrip.removeValue(forKey: tripId)
            clearTimelineStickyIfVehicle(vehicle.id)
            releaseHeldTimelineVehicle(vehicle.id)
            if let resolved = citywayResolvedTripByVehicleId[vehicle.id],
               SupabaseService.tripIdsMatch(resolved, tripId) {
                citywayResolvedTripByVehicleId.removeValue(forKey: vehicle.id)
                if let vid = vehicle.vehicleId, !vid.isEmpty {
                    citywayResolvedTripByVehicleId.removeValue(forKey: vid)
                }
            }
            return byTrip
        }
        let fitList = citywayStopTimesByVehicleId[vehicle.id]
            ?? vehicle.vehicleId.flatMap { citywayStopTimesByVehicleId[$0] }
        let stickyHere = stickyTimelineVehicleId == vehicle.id && stickyTimelineTripId == tripId
        // Destination ≠ sens : refuse un *nouveau* bind, mais ne lâche pas un
        // sticky déjà OK (Destination absente un push sur deux → clignotement).
        // Exception : Destination claire vers une *autre* course (MAN Quai A sur
        // fiche Délie) → lâcher même le sticky.
        let destOK = vehicleDestinationMatchesCurrentTrip(vehicle, stopTimeList: fitList)
        let destClearlyOther = !destOK && vehicleDestinationPointsToOtherTrip(vehicle)
        if !destOK, !stickyHere || destClearlyOther {
            byTrip.removeValue(forKey: tripId)
            clearTimelineStickyIfVehicle(vehicle.id)
            if let resolved = citywayResolvedTripByVehicleId[vehicle.id],
               SupabaseService.tripIdsMatch(resolved, tripId) {
                citywayResolvedTripByVehicleId.removeValue(forKey: vehicle.id)
            }
            return byTrip
        }
        // Soft-match / sticky / mapToTripIds : refuser un bus déjà trop loin
        // pour l’horaire de CE trajet (bus à Carnot ≠ course 14:35).
        // Sticky déjà collé : un faux négatif horaire un tick ne doit pas
        // faire clignoter Connexion↔Connecté.
        // Aimed collé à CE trajet + GPS sur le corridor : ne pas lâcher
        // (aligné RN `findCitywayVehicleForDisplayedTrip` + hasStrongProof).
        let aimedEarlier = CitywaySDHVehicleMatching.vehicleAimedMatchesEarlierTrip(
            tripId: tripId,
            trips: trips,
            stopTimes: stopTimes,
            stopTimeList: fitList
        )
        let scheduleOK = vehicleFitsTripSchedule(vehicle, stopTimeList: fitList)
        if aimedEarlier || !scheduleOK {
            let listMatches = fitList.map {
                CitywaySDHVehicleMatching.stopTimeListMatchesStops($0, stops: stopTimes)
            } ?? false
            // Corridor élargi si Aimed fort (bus en approche).
            let nearTrip = vehicleDistanceToTrip(vehicle, stops: stopTimes)
                < (listMatches ? 2_500 : 800)
            // Aimed course d'avant : jamais garder (même sticky / « preuve »).
            let keepProven = !aimedEarlier && listMatches && nearTrip && destOK
            // Sticky ne sauve pas un bus déjà trop loin sur le corridor
            // (course d'avant à N arrêts devant le plafond).
            let hardAhead: Bool = {
                guard !listMatches else { return false }
                if vehicleIsNearFutureStopOfDisplayedTrip(vehicle) { return true }
                guard let ceiling = CitywaySDHTimelineAnchor.scheduleCeilingIndex(
                    stops: stopTimes,
                    delayMinutesForStop: { self.stopOnlyDelayMinutes($0) },
                    now: now
                ),
                let rawIdx = vehicleRawGpsStopIndex(vehicle)
                else { return false }
                return rawIdx > ceiling + 2
            }()
            let keepSticky = stickyHere
                && !aimedEarlier
                && !hardAhead
                && vehicleDistanceToTrip(vehicle, stops: stopTimes) < 2_500
            if !keepSticky && !keepProven {
                byTrip.removeValue(forKey: tripId)
                clearTimelineStickyIfVehicle(vehicle.id)
                if let resolved = citywayResolvedTripByVehicleId[vehicle.id],
                   SupabaseService.tripIdsMatch(resolved, tripId) {
                    citywayResolvedTripByVehicleId.removeValue(forKey: vehicle.id)
                }
                return byTrip
            }
        }
        if !stopTimes.isEmpty {
            let list = fitList
            // Plancher sticky soft : anti-recul si GPS encore près / en aval,
            // relâche un sticky fantôme (téléport sur boucle / arrêt parallèle).
            let minIdx: Int = {
                guard stickyTimelineVehicleId == vehicle.id,
                      stickyTimelineTripId == tripId,
                      let stickyIdx = stickyTimelineStopIndex,
                      stickyIdx > 0,
                      stickyIdx < stopTimes.count
                else { return 0 }
                let d = vehicleDistanceToStop(vehicle, stop: stopTimes[stickyIdx])
                if d <= 250 { return stickyIdx }
                if let coord = vehicle.coordinate {
                    let loc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                    if vehicleHasLeftStopAlongRoute(vehicleLoc: loc, stopIndex: stickyIdx) {
                        return stickyIdx
                    }
                    let end = min(stickyIdx + 3, stopTimes.count)
                    for i in stickyIdx..<end {
                        if vehicleDistanceToStop(vehicle, stop: stopTimes[i]) < 200 {
                            return stickyIdx
                        }
                    }
                }
                return 0
            }()
            vehicle = CitywaySDHVehicleMatching.enrichWithNearestStop(
                vehicle,
                stops: stopTimes,
                stopTimeList: list,
                minStopIndex: minIdx,
                delayMinutesForStop: { self.stopOnlyDelayMinutes($0) },
                networkId: route.networkId
            )
            if let seq = vehicle.stopSequence,
               let idx = stopTimes.firstIndex(where: { $0.stopSequence == seq }) {
                // Ne ratcheter le sticky que si le GPS colle à cet arrêt.
                // Jamais `minIdx == 0` (téléport) ni diminuer sur Order en retard.
                let nearEnough = vehicleDistanceToStop(vehicle, stop: stopTimes[idx]) < 250
                if nearEnough {
                    stickyTimelineStopIndex = max(stickyTimelineStopIndex ?? 0, idx)
                }
            }
        }
        stickyTimelineVehicleId = vehicle.id
        stickyTimelineTripId = tripId
        stickyTimelineJourneyId = citywayJourneyByVehicleId[vehicle.id]
            ?? vehicle.vehicleId.flatMap { citywayJourneyByVehicleId[$0] }
        // Bus bien relié à la course affichée → lever un faux « Trajet terminé »
        // (ex. après aller-retour fiche arrêt / flicker VJourney avant l’heure).
        citywayReleasedCurrentTrip = false
        // Forcer le trip_id GTFS pour que `currentTripVehicle` reste résolu.
        byTrip[tripId] = ActiveVehiclePosition(
            vehicleId: vehicle.vehicleId,
            vehicleLabel: vehicle.vehicleLabel,
            networkId: vehicle.networkId ?? route.networkId,
            routeId: vehicle.routeId ?? route.routeId,
            tripId: tripId,
            directionId: currentTrip?.directionId ?? vehicle.directionId,
            stopId: vehicle.stopId,
            stopSequence: vehicle.stopSequence,
            currentStatus: vehicle.currentStatus,
            latitude: vehicle.latitude,
            longitude: vehicle.longitude,
            lat: vehicle.lat,
            lon: vehicle.lon,
            bearing: vehicle.bearing,
            speed: vehicle.speed,
            timestamp: vehicle.timestamp,
            isApproximate: false
        )
        return byTrip
    }

    private func vehicleDistanceToTrip(
        _ vehicle: ActiveVehiclePosition,
        stops: [StopTimeEntry]
    ) -> CLLocationDistance {
        guard let coord = vehicle.coordinate else { return .greatestFiniteMagnitude }
        let loc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        var minDist = CLLocationDistance.greatestFiniteMagnitude
        for stop in stops {
            guard let lat = stop.stops?.stopLat, let lon = stop.stops?.stopLon else { continue }
            minDist = min(minDist, loc.distance(from: CLLocation(latitude: lat, longitude: lon)))
        }
        return minDist
    }

    private func closestVehicle(
        _ vehicles: [ActiveVehiclePosition],
        to stops: [StopTimeEntry]
    ) -> ActiveVehiclePosition? {
        var best: (ActiveVehiclePosition, CLLocationDistance)?
        for vehicle in vehicles {
            guard let coord = vehicle.coordinate else { continue }
            let loc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
            var minDist = CLLocationDistance.greatestFiniteMagnitude
            for stop in stops {
                guard let lat = stop.stops?.stopLat, let lon = stop.stops?.stopLon else { continue }
                minDist = min(minDist, loc.distance(from: CLLocation(latitude: lat, longitude: lon)))
            }
            if best == nil || minDist < best!.1 {
                best = (vehicle, minDist)
            }
        }
        return best?.0
    }

    /// Force un refresh temps réel immédiat (hors cadence des 15 s). Utilisé
    /// après chaque `load()` / pull-to-refresh / changement de direction pour
    /// que les retards et la position du véhicule apparaissent en même temps
    /// que la grille d'horaires, et pas 10-15 s plus tard quand le prochain
    /// tick de la boucle se déclenche.
    func forceRealtimeRefresh() async {
        guard isToday else { return }
        await mergeCitywayCacheIntoLiveIfFresher()
        if !citywayLiveVehicles.isEmpty {
            publishCitywayVehicles()
        }
        await refreshRealtimeStatus()
    }

    /// Relance Server R si la Task est morte (ex. après ouverture carte).
    func ensureCitywayTrackingAlive() async {
        guard isToday else { return }
        // Retour au premier plan : c'est le moment où la socket a le plus de
        // chances d'avoir été coupée en silence (veille Wi-Fi, timeout NAT).
        preserveTimelineLinkAfterForeground()
        await CitywaySDHLineBroker.shared.reviveStaleSessions()
        await reseedCitywayFleetFromBroker()
        await mergeCitywayCacheIntoLiveIfFresher()
        if citywayVehicleTask == nil {
            startCitywayVehicleTracking()
        }
        if !citywayLiveVehicles.isEmpty {
            publishCitywayVehicles()
        } else if let sticky = stickyLiveVehicleForCurrentTrip() {
            // Flotte vide un instant : garder le sticky dans le bind pour que
            // footer / timeline / RT ne basculent pas sur « Connexion… ».
            if let tripId = currentTripId {
                activeVehiclesByTripId[tripId] = sticky
            }
            syncCitywayConnectingClock()
        }
    }

    /// Au retour veille / 1er plan : ne pas laisser expirer le hold sticky
    /// pendant le trou SignalR (sinon spinner Connexion + timeline sans bus).
    func preserveTimelineLinkAfterForeground() {
        guard isToday, let tripId = currentTripId else { return }
        let vehicle = activeVehiclesByTripId[tripId]
            ?? heldTimelineVehicle
            ?? stickyLiveVehicleForCurrentTrip()
        guard let vehicle, !VehicleLastMovedStore.shouldDropFromMap(vehicle) else { return }
        heldTimelineVehicle = vehicle
        heldTimelineTripId = tripId
        heldTimelineVehicleUntil = Date().addingTimeInterval(max(Self.timelineVehicleHoldSeconds, 20))
        citywayHadConnectedForCurrentTrip = true
        citywayConnectingSince = nil
        citywayLostBindingAt = nil
        if activeVehiclesByTripId[tripId] == nil {
            activeVehiclesByTripId[tripId] = CitywaySDHVehicleMatching.withTripId(
                vehicle,
                tripId,
                directionId: trips.first(where: { $0.tripId == tripId })?.directionId
                    ?? vehicle.directionId
            )
        }
    }

    /// Récupère les véhicules de la ligne : positions GPS réelles si le réseau a
    /// une API véhicule, sinon positions APPROXIMATIVES calculées depuis les
    /// horaires temps réel. Met à jour `vehiclesAreApproximate`.
    /// Priorité : hub Cityway SDH (push) > snapshot SDH > GTFS-RT (seulement
    /// si pas Cityway / après grâce) > approximation.
    private func fetchLineVehicles() async -> [ActiveVehiclePosition] {
        // Fusionner le snapshot carte (souvent plus frais) dans le live timeline.
        await mergeCitywayCacheIntoLiveIfFresher()

        if !citywayLiveVehicles.isEmpty {
            let live = Array(citywayLiveVehicles.values)
            let fresh = live.filter { !VehicleLastMovedStore.shouldDropFromMap($0) }
            // Si tous périmés (SDH timeline mort pendant la carte) → ne pas
            // forcer « Hors ligne » : basculer sur le cache / GTFS-RT.
            if !fresh.isEmpty {
                vehiclesAreApproximate = false
                cachedHasVehicleApi = true
                await CitywaySDHPositionCache.shared.store(
                    fresh, networkId: route.networkId, routeId: route.routeId
                )
                return fresh
            }
        }

        let cachePreferred = await CitywaySDHPositionCache.shared.isPreferred(
            networkId: route.networkId, routeId: route.routeId
        )
        // Uniquement si la ligne est vraiment Cityway (pas juste une Task de resolve Amétis).
        let citywayPreferred = cachePreferred || citywayResolvedLineId != nil

        if citywayPreferred {
            vehiclesAreApproximate = false
            cachedHasVehicleApi = true
            let snap = await CitywaySDHPositionCache.shared.snapshot(
                networkId: route.networkId, routeId: route.routeId
            )
            let freshSnap = snap.filter { vehicle in
                guard !VehicleLastMovedStore.shouldDropFromMap(vehicle) else { return false }
                if let rid = vehicle.routeId, !rid.isEmpty,
                   !SupabaseService.routeIdsMatch(rid, route.routeId) {
                    return false
                }
                return citywayStoredVehicleBelongsToRoute(vehicle)
            }
            if !freshSnap.isEmpty {
                // Réinjecter dans le live pour le bind timeline.
                for v in freshSnap { citywayLiveVehicles[v.id] = v }
                return freshSnap
            }
            // Connexion SDH en cours → ne pas peindre le GTFS-RT (flash / saut).
            let waiting = await CitywaySDHPositionCache.shared.shouldWaitForSDH(
                networkId: route.networkId, routeId: route.routeId
            )
            if waiting || (citywayResolvedLineId != nil && citywayVehicleTask != nil) {
                return []
            }
        }

        if cachedHasVehicleApi == nil {
            cachedHasVehicleApi = await VehicleRealtimeService.hasVehicleApi(networkId: route.networkId)
        }
        if cachedHasVehicleApi == false {
            vehiclesAreApproximate = true
            return await VehicleRealtimeService.fetchApproximateVehiclePositions(
                networkId: route.networkId, routeId: route.routeId)
        }
        vehiclesAreApproximate = false
        var live = await VehicleRealtimeService.fetchVehiclePositions(networkId: route.networkId)
        if live.isEmpty {
            live = (try? await SupabaseService.shared.fetchActiveVehicles(
                networkId: route.networkId, minutesAgo: 5)) ?? []
        }
        return live
    }

    /// Positions sur la ligne uniquement — pour le badge « X véhicules » sans attendre la timeline.
    /// Toujours actif (même si l’horaire affiché n’est pas aujourd’hui).
    private func refreshActiveRouteVehiclesOnly() async {
        let activeVehicles = await fetchLineVehicles()
        guard !activeVehicles.isEmpty else { return }
        activeRouteVehicles = Self.uniqueVehicles(
            activeVehicles.filter { vehicle in
                // Astrobus : route_id feed shorté ≠ GTFS complet.
                SupabaseService.routeIdsMatch(vehicle.routeId, route.routeId)
            }
        )
    }

    /// Recharge retards/suppressions manuels + timeline après action admin inline.
    func refreshAfterAdminAction() async {
        await refreshRealtimeStatus()
        guard let tripId = currentTripId else { return }
        await loadStopTimes(tripId: tripId)
    }

    private func refreshRealtimeStatus() async {
        realtimeStatusGeneration += 1
        let generation = realtimeStatusGeneration
        let tripIdAtStart = currentTripId
        let serviceDateAtStart = currentServiceDate
        let identityAtStart = currentScheduleIdentity

        let isoDate = DateFormatter.shortDate.string(from: serviceDateAtStart)
        async let cancelledTask: [CancelledTrip] = (try? await SupabaseService.shared.fetchPublicTransitDisruptions(
            from: "cancelled_trips",
            query: ["network_id": "eq.\(route.networkId)", "cancellation_date": "eq.\(isoDate)"],
            select: "trip_id,reason"
        )) ?? []
        async let delayedTask: [DelayedTrip] = (try? await SupabaseService.shared.fetchPublicTransitDisruptions(
            from: "delayed_trips",
            query: ["network_id": "eq.\(route.networkId)", "delay_date": "eq.\(isoDate)"],
            select: "trip_id,delay_minutes,reason"
        )) ?? []
        async let suppressionsTask = ManualStopSuppressionLookup.load(
            networkId: route.networkId,
            date: serviceDateAtStart
        )

        let (cancelled, delayed, suppressions) = await (cancelledTask, delayedTask, suppressionsTask)
        guard generation == realtimeStatusGeneration, currentScheduleIdentity == identityAtStart, currentServiceDate == serviceDateAtStart else { return }

        let nextCancelled = cancelled.dictionaryByTripId()
        let nextDelayed = delayed.dictionaryByTripId()

        if nextCancelled != cancelledTrips {
            cancelledTrips = nextCancelled
        }
        delayedTrips = nextDelayed
        manualStopSuppressionLookup = suppressions.lookup
        if !suppressions.lookup.isEmpty {
            SharedSuppressionCache.save(
                networkId: route.networkId,
                date: serviceDateAtStart,
                lookup: suppressions.lookup
            )
        }

        let activeVehicles = await fetchLineVehicles()
        guard generation == realtimeStatusGeneration, currentScheduleIdentity == identityAtStart, currentServiceDate == serviceDateAtStart else { return }

        // Si le fetch a retourné des données, mettre à jour. Sinon garder
        // les positions précédentes pour éviter un flash "véhicule déconnecté"
        // quand le proxy est lent ou rate-limité.
        if !activeVehicles.isEmpty {
            // Source Cityway SDH : matching VJourneyId ↔ GTFS (ne pas écraser
            // avec un byTrip vide quand les ids ne correspondent pas).
            if !citywayLiveVehicles.isEmpty {
                publishCitywayVehicles()
            } else if await CitywaySDHPositionCache.shared.isPreferred(
                networkId: route.networkId, routeId: route.routeId
            ), activeVehicles.count < activeRouteVehicles.count {
                // Snapshot cache incomplet juste après fermeture carte → garder le compteur.
                activeVehiclesByTripId = bindCitywayVehiclesToTrips(
                    activeRouteVehicles.isEmpty ? activeVehicles : activeRouteVehicles
                )
            } else {
                let currentTripIds = Set(trips.map(\.tripId))
                activeRouteVehicles = Self.uniqueVehicles(
                    activeVehicles.filter { vehicle in
                        SupabaseService.routeIdsMatch(vehicle.routeId, route.routeId)
                    }
                )
                let routeVehicles = activeVehicles.filter { vehicle in
                    let routeMatch = SupabaseService.routeIdsMatch(vehicle.routeId, route.routeId)
                    let tripMatch: Bool = {
                        guard let tripId = vehicle.tripId, !tripId.isEmpty else { return false }
                        return currentTripIds.contains(tripId)
                            || trips.contains { SupabaseService.tripIdsMatch(tripId, $0.tripId) }
                    }()
                    return routeMatch || tripMatch
                }
                // GTFS-RT / SIRI : le trip_id du flux est l’affectation officielle.
                // En cas d’ambiguïté fuzzy (`100` ↔ `100_0` / IDs Lignes d'Azur
                // tronqués sur `18:04`), ne pas coller le 1er match — sinon la
                // timeline affiche le mauvais départ.
                var byTrip: [String: ActiveVehiclePosition] = [:]
                let tripIdList = trips.map(\.tripId)
                for vehicle in routeVehicles {
                    guard let feedTrip = vehicle.tripId?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !feedTrip.isEmpty
                    else { continue }
                    if currentTripIds.contains(feedTrip) {
                        byTrip[feedTrip] = vehicle
                        continue
                    }
                    if let canonical = SupabaseService.canonicalTripId(
                        for: feedTrip,
                        among: tripIdList
                    ) {
                        byTrip[canonical] = vehicle
                    }
                }
                activeVehiclesByTripId = byTrip
            }
        }
        await refreshCurrentTripVehicleDetails()
        guard generation == realtimeStatusGeneration,
              currentTripId == tripIdAtStart else { return }

        if usesPublishedIDFMRealtime {
            guard let tripId = tripIdAtStart else { return }
            let snapshot = await VehicleRealtimeService.fetchTripRealtime(
                networkId: route.networkId, routeId: route.routeId, tripId: tripId,
                scheduledStopTimes: stopTimes, serviceDate: serviceDateAtStart,
                serviceTimeZone: "Europe/Paris"
            )
            guard generation == realtimeStatusGeneration, currentTripId == tripId,
                  GTFSAppSource.serviceDateString(on: currentServiceDate) == GTFSAppSource.serviceDateString(on: serviceDateAtStart)
            else { return }
            applyPublishedIDFMRealtime(snapshot, tripId: tripId, serviceDate: serviceDateAtStart)
            await autoAdvanceIfTripFinished()
            return
        }

        // Retards = SIRI / GTFS-RT, complétés par Cityway Server R (StopTimeList)
        // si besoin. (`schedule_source = cityway` désactivé — plus de priorité AXO.)

        var liveDelays: [String: Int] = [:]
        var stopDelaysById: [String: Int] = [:]
        var stopDelaysBySeq: [Int: Int] = [:]
        var skippedIds: Set<String> = []
        var skippedSeqs: Set<Int> = []
        /// `true` si on a une lecture RT fiable à publier (sinon on conserve
        /// les maps déjà affichées — évite le clignotement retard → théorique).
        var didResolveRealtime = false
        let preferCitywaySchedule = await CitywayScheduleMapStore.usesCitywaySchedule(
            networkId: route.networkId
        )

        if let currentTripId {
            let boundVehicle = activeVehiclesByTripId[currentTripId]
                ?? currentTripVehicle
                ?? stickyLiveVehicleForCurrentTrip()
            let vehicleOK = boundVehicle.map { citywayVehicleBelongs(to: currentTripId, vehicle: $0) } ?? false
            // Déjà des retards pour CE trajet : ne pas les jeter si le binding
            // véhicule clignote ou si le départ « effectif » (avec retard) n’est
            // pas encore atteint — sinon cycle wipe ↔ re-fetch.
            let alreadyHaveRT = realtimeTripDelays.keys.contains {
                SupabaseService.tripIdsMatch($0, currentTripId)
            } || !realtimeStopDelaysByStopId.isEmpty || !realtimeStopDelaysBySequence.isEmpty
            /// Cityway / GPS : seulement si trajet commencé, véhicule lié, ou RT déjà affiché.
            let acceptVehicleDerivedRT = hasCurrentTripPassedScheduledStart || vehicleOK || alreadyHaveRT
                || stickyTimelineTripId == currentTripId

            // 1) Mode cityway (désactivé) : StopTimeList du VJourneyId mappé.
            let mappedVjForTrip = preferCitywaySchedule
                ? await CitywayScheduleMapStore.vJourneyId(
                    networkId: route.networkId,
                    tripId: currentTripId
                )
                : nil
            if preferCitywaySchedule {
                mergeCitywayDelaysIntoRealtime(
                    tripId: currentTripId,
                    liveDelays: &liveDelays,
                    stopDelaysById: &stopDelaysById,
                    stopDelaysBySeq: &stopDelaysBySeq,
                    citywayWins: true,
                    preferredJourneyId: mappedVjForTrip
                )
                if !stopDelaysById.isEmpty || !stopDelaysBySeq.isEmpty || liveDelays[currentTripId] != nil {
                    didResolveRealtime = true
                }
            }

            // 2) SIRI / GTFS-RT (source principale hors mode cityway).
            if let snapshot = await VehicleRealtimeService.fetchTripRealtime(
                networkId: route.networkId,
                routeId: route.routeId,
                tripId: currentTripId,
                scheduledStopTimes: stopTimes,
                serviceDate: serviceDateAtStart
            ) {
                guard generation == realtimeStatusGeneration,
                      self.currentTripId == tripIdAtStart,
                      GTFSAppSource.serviceDateString(on: currentServiceDate) == GTFSAppSource.serviceDateString(on: serviceDateAtStart) else { return }
                tripSourceSnapshot = (currentTripId, GTFSAppSource.serviceDateString(on: serviceDateAtStart), snapshot)
                didResolveRealtime = true
                if preferCitywaySchedule {
                    if let tripDelay = snapshot.tripDelayMinutes, liveDelays[currentTripId] == nil {
                        liveDelays[currentTripId] = tripDelay
                    }
                    for (sid, delay) in snapshot.delayByStopId where stopDelaysById[sid] == nil {
                        stopDelaysById[sid] = delay
                    }
                    for (seq, delay) in snapshot.delayByStopSequence where stopDelaysBySeq[seq] == nil {
                        stopDelaysBySeq[seq] = delay
                    }
                } else {
                    if let tripDelay = snapshot.tripDelayMinutes {
                        liveDelays[currentTripId] = tripDelay
                    }
                    stopDelaysById = snapshot.delayByStopId
                    stopDelaysBySeq = snapshot.delayByStopSequence
                }
                skippedIds = Set(snapshot.skippedByStopId.compactMap { $0.value ? $0.key : nil })
                skippedSeqs = Set(snapshot.skippedByStopSequence.compactMap { $0.value ? $0.key : nil })
                print("✅ Realtime trip \(currentTripId): tripDelay=\(snapshot.tripDelayMinutes ?? 0)min, stopDelaysById=\(stopDelaysById.count), stopDelaysBySeq=\(stopDelaysBySeq.count), skipped=\(skippedIds.count)+\(skippedSeqs.count), vehicleConnected=\(vehicleOK), citywayFirst=\(preferCitywaySchedule)")
            } else if !preferCitywaySchedule,
                      acceptVehicleDerivedRT,
                      let vehicle = boundVehicle
                        ?? activeVehiclesByTripId[currentTripId]
                        ?? currentTripVehicle,
                      citywayVehicleBelongs(to: currentTripId, vehicle: vehicle),
                      let coord = vehicle.coordinate,
                      !isLoopTerminusDelayAmbiguous(vehicleCoord: coord) {
                let estimated = estimateDelayFromGPS(
                    vehicleCoord: coord,
                    stops: stopTimes,
                    now: Date()
                )
                if let delay = estimated {
                    didResolveRealtime = true
                    liveDelays[currentTripId] = delay
                    print("📍 GPS-estimated delay for trip \(currentTripId): \(delay) min")
                } else {
                    print("⚠️ Realtime trip \(currentTripId): no snapshot & GPS estimation failed")
                }
            } else if !preferCitywaySchedule {
                print("⚠️ Realtime trip \(currentTripId): aucun snapshot (vérifier gtfs_rt_url/siri_api_url dans Supabase pour network=\(route.networkId))")
            }

            // 3) Cityway complète les trous SIRI / GTFS-RT (comportement historique).
            if !preferCitywaySchedule, acceptVehicleDerivedRT {
                let beforeTrip = liveDelays[currentTripId]
                let beforeIdCount = stopDelaysById.count
                let beforeSeqCount = stopDelaysBySeq.count
                mergeCitywayDelaysIntoRealtime(
                    tripId: currentTripId,
                    liveDelays: &liveDelays,
                    stopDelaysById: &stopDelaysById,
                    stopDelaysBySeq: &stopDelaysBySeq,
                    citywayWins: false,
                    preferredJourneyId: nil
                )
                if liveDelays[currentTripId] != beforeTrip
                    || stopDelaysById.count != beforeIdCount
                    || stopDelaysBySeq.count != beforeSeqCount {
                    didResolveRealtime = true
                }
            }
        }

        guard generation == realtimeStatusGeneration,
              currentTripId == tripIdAtStart else { return }

        // Pics API aberrants (ex. un seul arrêt à +31 alors que la suite est à +1)
        // → inversion horaire + plafond qui bloque l'icône bus avant cet arrêt.
        if let tripId = currentTripId {
            let sanitizedTrip = TripRealtimeDelaySanitizer.sanitize(
                delayByStopSequence: &stopDelaysBySeq,
                delayByStopId: &stopDelaysById,
                scheduledStopTimes: stopTimes,
                tripDelayMinutes: liveDelays[tripId],
                skippedStopSequences: skippedSeqs,
                skippedStopIds: skippedIds
            )
            if let sanitizedTrip {
                liveDelays[tripId] = sanitizedTrip
            }
        }

        if didResolveRealtime {
            // GTFS-RT protobuf / SIRI / Cityway : les updates ne portent souvent
            // que les arrêts *restants*. Fusionner pour ne pas effacer retards /
            // avances déjà affichés sur les arrêts passés (Corolis, AXO, …).
            // Valeurs fraîches (y compris 0 = à l'heure) écrasent ; clés absentes
            // du snapshot (arrêts passés) restent.
            var mergedId = realtimeStopDelaysByStopId
            var mergedSeq = realtimeStopDelaysBySequence
            for (sid, delay) in stopDelaysById { mergedId[sid] = delay }
            for (seq, delay) in stopDelaysBySeq { mergedSeq[seq] = delay }
            realtimeStopDelaysByStopId = mergedId
            realtimeStopDelaysBySequence = mergedSeq
            var mergedTrip = realtimeTripDelays
            for (tid, delay) in liveDelays { mergedTrip[tid] = delay }
            realtimeTripDelays = mergedTrip
            realtimeSkippedStopIds = skippedIds
            realtimeSkippedStopSequences = skippedSeqs
        }
        // Sinon : garder les retards déjà affichés (fetch nil / gate / course
        // concurrente). Ils sont purgés explicitement au changement de trajet.

        // Retards SIRI/Cityway maintenant connus → re-bind : un bus en +5 min
        // était rejeté par le plafond horaire avant ce merge → « Hors ligne »
        // alors que la carte / « 4 véhicules » étaient déjà OK.
        if !citywayLiveVehicles.isEmpty, !isCurrentTripVehicleConnected {
            publishCitywayVehicles()
        }

        // Retards désormais connus → réévalue la sélection : si le trajet affiché
        // est réellement terminé (arrivée + retard dépassée), on avance au suivant.
        await autoAdvanceIfTripFinished()
    }

    /// - `citywayWins == true` : Expected−Aimed écrase SIRI (mode schedule cityway)
    /// - `citywayWins == false` : remplit les trous SIRI (nil) uniquement
    private func mergeCitywayDelaysIntoRealtime(
        tripId: String,
        liveDelays: inout [String: Int],
        stopDelaysById: inout [String: Int],
        stopDelaysBySeq: inout [Int: Int],
        citywayWins: Bool,
        preferredJourneyId: Int?
    ) {
        // 1) StopTimeList de la course : VJourneyId mappé > véhicule lié > résolution.
        let list = citywayStopTimeList(forTripId: tripId, preferredJourneyId: preferredJourneyId)
        let rows = stopTimes.map { VehicleStopRow(stopTime: $0) }
        if let list, !list.isEmpty,
           let snap = CitywaySDHTripIdResolver.shared.realtimeSnapshot(from: list, stops: rows) {
            for (seq, delay) in snap.delayByStopSequence {
                if citywayWins || stopDelaysBySeq[seq] == nil {
                    stopDelaysBySeq[seq] = delay
                }
            }
            for (sid, delay) in snap.delayByStopId {
                if citywayWins || stopDelaysById[sid] == nil {
                    stopDelaysById[sid] = delay
                }
            }
            if let cwTrip = snap.tripDelayMinutes {
                if citywayWins || liveDelays[tripId] == nil || (liveDelays[tripId] == 0 && cwTrip != 0) {
                    liveDelays[tripId] = cwTrip
                }
            }
        }

        // 2) Retard course global (payload.delayMinutes) si StopTimeList absente.
        if liveDelays[tripId] == nil || (citywayWins && liveDelays[tripId] == 0) {
            let vj = preferredJourneyId
                ?? citywayJourneyId(forTripId: tripId)
            if let vj, let cw = citywayLiveDelays[String(vj)], cw != 0 {
                liveDelays[tripId] = cw
            }
        }
    }

    /// VJourneyId Server R connu pour ce trip_id (binding live).
    private func citywayJourneyId(forTripId tripId: String) -> Int? {
        if let key = citywayResolvedTripByVehicleId.first(where: {
            SupabaseService.tripIdsMatch($0.value, tripId)
        })?.key {
            return citywayJourneyByVehicleId[key]
        }
        if let vehicle = activeVehiclesByTripId[tripId] {
            return citywayJourneyByVehicleId[vehicle.id]
                ?? vehicle.vehicleId.flatMap { citywayJourneyByVehicleId[$0] }
        }
        return nil
    }

    /// StopTimeList Server R de LA course affichée (jamais celle d’un voisin).
    private func citywayStopTimeList(
        forTripId tripId: String,
        preferredJourneyId: Int?
    ) -> [CitywaySDHStopTime]? {
        if let vj = preferredJourneyId, let list = citywayStopTimesByJourneyId[vj], !list.isEmpty {
            return list
        }
        // Véhicule explicitement résolu sur ce trip_id.
        if let key = citywayResolvedTripByVehicleId.first(where: {
            SupabaseService.tripIdsMatch($0.value, tripId)
        })?.key {
            if let list = citywayStopTimesByVehicleId[key], !list.isEmpty { return list }
            if let vj = citywayJourneyByVehicleId[key],
               let list = citywayStopTimesByJourneyId[vj], !list.isEmpty {
                return list
            }
        }
        if let vehicle = activeVehiclesByTripId[tripId],
           citywayVehicleBelongs(to: tripId, vehicle: vehicle) {
            let list = citywayStopTimesByVehicleId[vehicle.id]
                ?? vehicle.vehicleId.flatMap { citywayStopTimesByVehicleId[$0] }
            if let list, !list.isEmpty { return list }
            let vj = citywayJourneyByVehicleId[vehicle.id]
                ?? vehicle.vehicleId.flatMap { citywayJourneyByVehicleId[$0] }
            if let vj, let list = citywayStopTimesByJourneyId[vj], !list.isEmpty {
                return list
            }
        }
        // VJ mappé connu mais pas encore de bus → chercher dans le cache VJ.
        if let vj = preferredJourneyId ?? citywayJourneyId(forTripId: tripId),
           let list = citywayStopTimesByJourneyId[vj], !list.isEmpty {
            return list
        }
        return nil
    }

    /// Avance automatiquement vers le trajet courant attendu si l'utilisateur n'a
    /// pas navigué manuellement. Évite de rester bloqué sur un trajet terminé une
    /// fois les retards temps réel chargés (ou au fil du temps qui passe).
    private func autoAdvanceIfTripFinished() async {
        guard isToday, !userDidSelectTrip, initialTripId == nil, !trips.isEmpty else { return }
        // N'avance QUE si le trajet actuellement affiché est réellement terminé
        // (arrivée + retard dépassée) — on ne déplace pas l'utilisateur tant que
        // le trajet est encore en cours.
        let nowMin = Calendar.current.component(.hour, from: now) * 60
                   + Calendar.current.component(.minute, from: now)
        guard let current = trips[safe: currentTripIndex],
              isTripFinished(at: nowMin, trip: current) else { return }
        let previousIndex = currentTripIndex
        selectCurrentTripIndex()
        guard currentTripIndex != previousIndex else { return }
        stickyTimelineVehicleId = nil
        stickyTimelineTripId = nil
        stickyTimelineJourneyId = nil
        stickyTimelineStopIndex = nil
        citywayReleasedCurrentTrip = false
        realtimeStatusGeneration += 1
        tripSourceSnapshot = nil
        realtimeTripDelays = [:]
        realtimeStopDelaysByStopId = [:]
        realtimeStopDelaysBySequence = [:]
        realtimeSkippedStopIds = []
        realtimeSkippedStopSequences = []
        if !citywayLiveVehicles.isEmpty {
            activeVehiclesByTripId = bindCitywayVehiclesToTrips(Array(citywayLiveVehicles.values))
        } else {
            activeVehiclesByTripId = [:]
        }
        let tripId = trips[currentTripIndex].tripId
        await loadStopTimesCore(tripId: tripId)
        Task(priority: .utility) { await enrichStopTimesInBackground(tripId: tripId) }
    }

    /// Annulations, retards et suppressions — hors chemin critique (comme Horaires.js).
    private func loadManualTripStatusInBackground(isoDate: String) async {
        let requestedIdentity = currentScheduleIdentity
        let requestedServiceDate = currentServiceDate
        guard DateFormatter.shortDate.string(from: requestedServiceDate) == isoDate else { return }
        async let cancelledTask: [CancelledTrip] = (try? await SupabaseService.shared.fetchPublicTransitDisruptions(
            from: "cancelled_trips",
            query: ["network_id": "eq.\(route.networkId)", "cancellation_date": "eq.\(isoDate)"],
            select: "trip_id,reason"
        )) ?? []
        async let delayedTask: [DelayedTrip] = (try? await SupabaseService.shared.fetchPublicTransitDisruptions(
            from: "delayed_trips",
            query: ["network_id": "eq.\(route.networkId)", "delay_date": "eq.\(isoDate)"],
            select: "trip_id,delay_minutes,reason"
        )) ?? []
        async let suppressionsTask = ManualStopSuppressionLookup.load(
            networkId: route.networkId,
            date: requestedServiceDate
        )

        let (cancelled, delayed, suppressions) = await (cancelledTask, delayedTask, suppressionsTask)
        guard !Task.isCancelled, currentScheduleIdentity == requestedIdentity,
              currentServiceDate == requestedServiceDate else { return }
        cancelledTrips = cancelled.dictionaryByTripId()
        delayedTrips = delayed.dictionaryByTripId()
        manualStopSuppressionLookup = suppressions.lookup
        if !suppressions.lookup.isEmpty {
            SharedSuppressionCache.save(
                networkId: route.networkId,
                date: requestedServiceDate,
                lookup: suppressions.lookup
            )
        }
    }

    /// Déduplique par `globalMapKey` (même logique que les cartes interactives).
    private static func uniqueVehicles(_ vehicles: [ActiveVehiclePosition]) -> [ActiveVehiclePosition] {
        var seen = Set<String>()
        var result: [ActiveVehiclePosition] = []
        result.reserveCapacity(vehicles.count)
        for vehicle in vehicles {
            guard seen.insert(vehicle.globalMapKey).inserted else { continue }
            result.append(vehicle)
        }
        return result
    }

    func load(force: Bool = false) async {
        guard force || trips.isEmpty else {
            // Données déjà présentes et pas de rechargement forcé : éviter de
            // laisser `isLoading` à `true` (init = true jusqu’au premier load).
            isLoading = false
            return
        }
        isLoading = true
        error = nil
        userDidSelectTrip = false

        if isToday, trips.isEmpty {
            syncSelectedTimeToNow()
        }
        timetableLoadGeneration += 1
        let loadGeneration = timetableLoadGeneration
        let requestedDate = selectedDate
        let requestedDirection = directionId
        let usesPrototype: Bool
        do { usesPrototype = try await GTFSAppSource.resolve(networkId: route.networkId) }
        catch { self.error = error.localizedDescription; isLoading = false; return }
        func isCurrentLoad() -> Bool {
            !Task.isCancelled && timetableLoadGeneration == loadGeneration
                && selectedDate == requestedDate && directionId == requestedDirection
        }
        // Compteur plan interactif — en parallèle, quel que soit le jour affiché.
        Task { await refreshActiveRouteVehiclesOnly() }

        let dateStr = DateFormatter.yyyyMMdd.string(from: requestedDate)
        let dow = dayOfWeek(from: requestedDate)

        do {
            let allTrips: [AvailableTrip]
            if usesPrototype {
                allTrips = try await GTFSAppDataService.shared.civilTrips(
                    networkId: route.networkId, routeId: route.routeId,
                    directionId: requestedDirection, date: requestedDate
                )
            } else {
                allTrips = try await SupabaseService.shared.rpc(
                    "get_available_trips",
                    params: ["p_network_id": route.networkId, "p_route_id": route.routeId,
                             "p_direction_id": String(requestedDirection), "p_current_date": dateStr,
                             "p_day_of_week": String(dow)],
                    order: nil
                )
            }
            guard isCurrentLoad() else { return }

            // Pas aujourd'hui → purger les données GTFS-RT liées au trajet affiché
            // pour éviter que des trip_ids identiques héritent des retards/positions.
            // On conserve `activeRouteVehicles` : le compteur du plan interactif
            // reste live indépendamment du jour consulté.
            if !isToday {
                tripSourceSnapshot = nil
                realtimeTripDelays = [:]
                realtimeStopDelaysByStopId = [:]
                realtimeStopDelaysBySequence = [:]
                realtimeSkippedStopIds = []
                realtimeSkippedStopSequences = []
                activeVehiclesByTripId = [:]
                currentTripVehicleDetails = nil
                tripReportsByStopKey = [:]
            }

            let filtered = allTrips.filter { trip in
                let networkOK = trip.networkId == nil || trip.networkId == route.networkId
                let routeOK = trip.routeId == nil || trip.routeId == route.routeId
                let directionOK = trip.directionId == nil || trip.directionId == directionId
                return networkOK && routeOK && directionOK
            }
            guard !filtered.isEmpty else {
                trips = []
                stopTimes = []
                connectionsByStopId = [:]
                isLoading = false
                return
            }

            // Poser `trips` immédiatement (avant le refine 1er arrêt) pour que
            // Server R puisse matcher les trip_id GTFS sans attendre 1–N fetch.
            trips = filtered.sorted { $0.civilDepartureMinutes < $1.civilDepartureMinutes }
            selectCurrentTripIndex()
            // Pas de publish avant stopTimes : Aimed / GPS corridor absents
            // → soft-match qui colle un voisin (C2 Hôpital sur fiche Délie).
            if isToday, !citywayLiveVehicles.isEmpty {
                Task { await reresolveCitywayTripIds() }
            }

            // Comme bus-connect Horaires.js : 1er arrêt réel de chaque trip AVANT affichage.
            // Reseaux Storage : get_available_trips fournit deja firstDepartureTime — pas de N fetch trips/*.json.
            let refined: [AvailableTrip]
            if usesPrototype {
                // The local API already returns the actual first stop time.
                refined = trips
            } else if await BusScheduleService.shared.supportsStorage(networkId: route.networkId) {
                refined = trips
            } else {
                refined = await Self.sortTripsByRealFirstStopOffMain(
                    filtered,
                    networkId: route.networkId
                )
            }
            guard isCurrentLoad() else { return }
            if !refined.isEmpty {
                trips = refined
                // Toujours re-sélectionner : l’ordre des `trip_id` peut être
                // identique avant/après refine (ex. MOBI : first_departure RPC
                // faussé par collision inter-réseaux, mais encore monotone) alors
                // que `realFirstMinutes` a changé — sinon on reste sur 18h.
                selectCurrentTripIndex()
            }

            let tripId = trips[currentTripIndex].tripId
            await loadStopTimesCore(tripId: tripId)
            guard isCurrentLoad() else { return }
            guard currentTripId == tripId else {
                isLoading = false
                return
            }
            // Arrêts connus + flotte déjà là → Aimed sync tout de suite
            // (évite « Connexion… » en attendant Schedules / prochain push).
            if isToday, !citywayLiveVehicles.isEmpty {
                rebindCitywayVehiclesAfterTripChange(tripId: tripId)
                // Schedules / VJourney en fond — ne pas bloquer isLoading.
                Task { await reresolveCitywayTripIds() }
            }
            isLoading = false

            if let cachedSuppressions = SharedSuppressionCache.load(
                networkId: route.networkId, date: currentServiceDate
            ) {
                manualStopSuppressionLookup = cachedSuppressions
            }
            let isoDate = DateFormatter.shortDate.string(from: currentServiceDate)
            Task(priority: .utility) { await loadManualTripStatusInBackground(isoDate: isoDate) }
            Task(priority: .utility) { await enrichStopTimesInBackground(tripId: tripId) }
            if isToday {
                Task { await forceRealtimeRefresh() }
            }
        } catch {
            guard isCurrentLoad() else { return }
            if usesPrototype {
                trips = []
                stopTimes = []
                connectionsByStopId = [:]
            }
            if !(error is CancellationError), (error as? URLError)?.code != .cancelled {
                self.error = error.localizedDescription
            }
            isLoading = false
        }
    }

    /// Cherche le prochain jour (à partir de `startDate` + 1) disposant d'au
    /// moins un trajet, jusqu'à 14 jours en avance. Met à jour `selectedDate`
    /// et recharge l'horaire quand un jour est trouvé.
    func loadNextAvailableDay(from startDate: Date) async {
        isLoading = true
        error = nil
        if GTFSAppSource.isEnabled(networkId: route.networkId) {
            timetableLoadGeneration += 1
            let generation = timetableLoadGeneration
            let requestedDate = selectedDate
            let requestedDirection = directionId
            let next = await GtfsLineScheduleService.shared.nextServiceDate(
                networkId: route.networkId, routeId: route.routeId,
                from: startDate, gtfsDirections: [requestedDirection]
            )
            guard !Task.isCancelled, timetableLoadGeneration == generation,
                  selectedDate == requestedDate, directionId == requestedDirection else { return }
            if let next {
                selectedDate = next
                await load(force: true)
            } else {
                trips = []
                stopTimes = []
                connectionsByStopId = [:]
                isLoading = false
            }
            return
        }
        let calendar = Calendar.current
        var offset = 1
        while offset <= 60 {
            guard let candidate = calendar.date(byAdding: .day, value: offset, to: startDate) else { break }
            let dateStr = DateFormatter.yyyyMMdd.string(from: candidate)
            let dow = dayOfWeek(from: candidate)
            let allTrips: [AvailableTrip] = (try? await SupabaseService.shared.rpc(
                "get_available_trips",
                params: ["p_network_id": route.networkId, "p_route_id": route.routeId,
                         "p_direction_id": String(directionId), "p_current_date": dateStr,
                         "p_day_of_week": String(dow)],
                order: nil
            )) ?? []
            let filtered = allTrips.filter {
                ($0.networkId == nil || $0.networkId == route.networkId) &&
                ($0.routeId == nil || $0.routeId == route.routeId) &&
                ($0.directionId == nil || $0.directionId == directionId)
            }
            if !filtered.isEmpty {
                selectedDate = calendar.startOfDay(for: candidate)
                await load(force: true)
                return
            }
            offset += 1
        }
        trips = []
        stopTimes = []
        connectionsByStopId = [:]
        isLoading = false
    }

    /// Sélectionne un trajet par `trip_id` (liste courante ou rechargement ciblé).
    func selectTrip(tripId: String) async {
        if let index = preferredOccurrenceIndex(tripId: tripId, at: selectedDate) {
            if index != currentTripIndex {
                await selectTrip(at: index)
            }
            return
        }
        initialTripId = tripId
        await load(force: true)
    }

    func selectTrip(at index: Int) async {
        guard index != currentTripIndex, index < trips.count else { return }
        isSwitchingTrip = true
        defer { isSwitchingTrip = false }

        stickyTimelineVehicleId = nil
        stickyTimelineTripId = nil
        stickyTimelineJourneyId = nil
        stickyTimelineStopIndex = nil
        citywayReleasedCurrentTrip = false
        userDidSelectTrip = true
        // Couper toutes les animations implicites (isPassed, connexions, bus) :
        // sinon la timeline « glisse » comme un scroll auto vers l’icône.
        var tripChange = Transaction()
        tripChange.disablesAnimations = true
        withTransaction(tripChange) {
            currentTripIndex = index
        }

        // PURGE les délais temps réel de l'ancien trip — `realtimeStopDelaysByStopId`
        // et `realtimeStopDelaysBySequence` sont plats (pas indexés par trip),
        // donc s'ils ne sont pas vidés, les badges du trip précédent fuient
        // sur le nouveau trip si les arrêts partagent le même stop_id/sequence.
        // Cityway : aussi purger `realtimeTripDelays` + rebind strict, sinon le
        // +X min / « Véhicule connecté » du trajet d’arrivée reste affiché.
        // Invalide tout refresh encore en vol (sinon il réécrit l’ancien retard).
        realtimeStatusGeneration += 1
        tripSourceSnapshot = nil
        realtimeTripDelays = [:]
        realtimeStopDelaysByStopId = [:]
        realtimeStopDelaysBySequence = [:]
        realtimeSkippedStopIds = []
        realtimeSkippedStopSequences = []
        // Garde les arrêts affichés (◀ ▶ fluide) mais détache le véhicule
        // tout de suite — pas de rebind Cityway avant les nouveaux horaires.
        activeVehiclesByTripId = [:]
        currentTripVehicleDetails = nil
        heldTimelineVehicle = nil
        heldTimelineTripId = nil
        heldTimelineVehicleUntil = nil
        smoothedDistanceByStopKey = [:]
        smoothedDistanceTripId = nil
        invalidateTimelineTickCaches()
        // Nouveau trajet → relancer « Connexion… » jusqu’à 2 min.
        syncCitywayConnectingClock(reset: true)

        let tripId = trips[index].tripId
        await loadStopTimesCore(tripId: tripId)
        // Rebind dès que les NOUVEAUX arrêts sont là : StopTimeList ↔ trajet
        // + corriger un `resolved` resté sur l’ancien trip_id (◀ ▶).
        rebindCitywayVehiclesAfterTripChange(tripId: tripId)
        // Retards = GTFS-RT (pas Server R).
        Task(priority: .utility) { await enrichStopTimesInBackground(tripId: tripId) }
        // RT + détails véhicule en arrière-plan (comme avant, sans bloquer l'UI).
        Task(priority: .utility) { await refreshRealtimeStatus() }
    }

    /// Après ◀ ▶ / 1er load arrêts : rattache le *meilleur* bus dont le
    /// StopTimeList / tripId GTFS colle au trajet (un seul — pas toute la
    /// flotte, sinon 2 bus Aimed-voisins volent la timeline C2).
    private func rebindCitywayVehiclesAfterTripChange(tripId: String) {
        guard !citywayLiveVehicles.isEmpty, !stopTimes.isEmpty else {
            if !citywayLiveVehicles.isEmpty { publishCitywayVehicles() }
            return
        }
        let trip = trips.first(where: { $0.tripId == tripId })
        struct Candidate {
            let key: String
            let vehicle: ActiveVehiclePosition
            let strongAimed: Bool
        }
        var candidates: [Candidate] = []
        for (key, vehicle) in citywayLiveVehicles {
            guard !VehicleLastMovedStore.shouldDropFromMap(vehicle) else { continue }
            if vehicleDestinationPointsToOtherTrip(vehicle) { continue }
            if vehicleImplausibleForUnstartedCurrentTrip(vehicle) { continue }
            let list = citywayStopTimesByVehicleId[key]
                ?? citywayStopTimesByVehicleId[vehicle.id]
                ?? vehicle.vehicleId.flatMap { citywayStopTimesByVehicleId[$0] }
                ?? []
            let listMatch = !list.isEmpty
                && matchCitywayTripIdViaStopTimes(vehicle: vehicle, stopTimeList: list) == tripId
            let idMatch = vehicle.tripId.map {
                !CitywaySDHVehicleMatching.isUnresolvedCitywayTripId($0, trips: trips)
                    && SupabaseService.tripIdsMatch($0, tripId)
            } ?? false
            let resolvedMatch = citywayResolvedTripByVehicleId[vehicle.id]
                .map { SupabaseService.tripIdsMatch($0, tripId) } ?? false
            guard listMatch || idMatch || resolvedMatch else { continue }
            let strongAimed = listMatch
                && CitywaySDHVehicleMatching.stopTimeListMatchesStops(list, stops: stopTimes)
            candidates.append(Candidate(key: key, vehicle: vehicle, strongAimed: strongAimed))
        }
        // Un seul gagnant : Aimed fort + avancement horaire (GPS brut vs
        // plafond) — pas la proximité seule (course d'avant plus loin).
        let best: Candidate? = {
            if candidates.count <= 1 { return candidates.first }
            let strong = candidates.filter(\.strongAimed)
            let pool = strong.isEmpty ? candidates : strong
            let vehicles = pool.map(\.vehicle)
            guard let picked = bestVehicleForDisplayedTripSchedule(vehicles, maxDistance: 800)
            else {
                return pool.min {
                    vehicleDistanceToTrip($0.vehicle, stops: stopTimes)
                        < vehicleDistanceToTrip($1.vehicle, stops: stopTimes)
                }
            }
            return pool.first { $0.vehicle.id == picked.id }
        }()
        if let best {
            // Effacer les résolutions concurrentes vers CE trip (voisins).
            for (vid, resolved) in citywayResolvedTripByVehicleId
            where SupabaseService.tripIdsMatch(resolved, tripId)
                && vid != best.key
                && vid != best.vehicle.id
                && vid != best.vehicle.vehicleId {
                citywayResolvedTripByVehicleId.removeValue(forKey: vid)
            }
            citywayResolvedTripByVehicleId[best.key] = tripId
            citywayResolvedTripByVehicleId[best.vehicle.id] = tripId
            if let vid = best.vehicle.vehicleId, !vid.isEmpty {
                citywayResolvedTripByVehicleId[vid] = tripId
            }
            citywayLiveVehicles[best.key] = CitywaySDHVehicleMatching.withTripId(
                best.vehicle, tripId,
                directionId: trip?.directionId ?? best.vehicle.directionId
            )
        }
        publishCitywayVehicles()
    }

    /// Met à jour `currentTripVehicleDetails` à partir de Supabase pour le
    /// véhicule actuellement assigné au trajet affiché. Utilise un cache local
    /// pour éviter les requêtes redondantes.
    private func refreshCurrentTripVehicleDetails() async {
        guard let vehicle = currentTripVehicle,
              let vehicleId = vehicle.vehicleId,
              !vehicleId.isEmpty else {
            if currentTripVehicleDetails != nil {
                currentTripVehicleDetails = nil
            }
            return
        }
        // Même bus déjà affiché → ne pas republier `@Published` (lag scroll).
        if currentTripVehicleDetails?.vehicleId == vehicleId {
            return
        }
        if let cached = vehicleDetailsCache[vehicleId] {
            currentTripVehicleDetails = cached
            return
        }
        if vehicleDetailsMisses.contains(vehicleId) {
            if currentTripVehicleDetails != nil {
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
        } else {
            vehicleDetailsMisses.insert(vehicleId)
        }
        // Le trajet a pu changer pendant le fetch.
        guard currentTripVehicle?.vehicleId == vehicleId else { return }
        currentTripVehicleDetails = details
    }

    func switchDirection(to newDirectionId: Int) async {
        guard newDirectionId != directionId else { return }
        directionId = newDirectionId
        stickyTimelineVehicleId = nil
        stickyTimelineTripId = nil
        stickyTimelineJourneyId = nil
        stickyTimelineStopIndex = nil
        trips = []
        currentTripIndex = 0
        stopTimes = []
        connectionsByStopId = [:]
        cancelledTrips = [:]
        delayedTrips = [:]
        realtimeStatusGeneration += 1
        tripSourceSnapshot = nil
        realtimeTripDelays = [:]
        realtimeStopDelaysByStopId = [:]
        realtimeStopDelaysBySequence = [:]
        realtimeSkippedStopIds = []
        realtimeSkippedStopSequences = []
        await load(force: true)
    }

    /// Retard effectif (admin manuel ou temps réel) appliqué au départ ET à l'arrivée.
    private func tripDelayMinutes(for trip: AvailableTrip) -> Int {
        if let serviceDate = trip.gtfsServiceDate,
           GTFSAppSource.serviceDateString(on: serviceDate) != GTFSAppSource.serviceDateString(on: currentServiceDate) { return 0 }
        return delayMinutes(for: trip.tripId) ?? 0
    }

    /// Heure de départ réelle (théorique + retard), en minutes depuis minuit.
    private func departureMinutes(for trip: AvailableTrip) -> Int {
        let base = trip.realFirstMinutes != Int.max ? trip.realFirstMinutes : trip.sortMinutes
        guard base != Int.max else { return base }
        return base + trip.gtfsCivilDayOffset * 1440 + tripDelayMinutes(for: trip)
    }

    /// Heure d'arrivée réelle (théorique + retard), en minutes depuis minuit.
    private func arrivalMinutes(for trip: AvailableTrip) -> Int? {
        guard let base = Self.gtfsMinutes(from: trip.lastArrivalTime) else { return nil }
        return base + trip.gtfsCivilDayOffset * 1440 + tripDelayMinutes(for: trip)
    }

    /// Trajet réellement terminé : arrivée (retard inclus) dépassée. Sans heure
    /// d'arrivée connue, on retombe sur « départ passé » pour ne pas rester bloqué.
    /// Si `lastArrivalTime` est incohérent (avant le départ — ex. agrégat texte
    /// GTFS non paddé), on ne le traite pas comme terminé tant que le départ
    /// n'est pas loin derrière.
    private func isTripFinished(at nowMin: Int, trip: AvailableTrip) -> Bool {
        let dep = departureMinutes(for: trip)
        if let arr = arrivalMinutes(for: trip) {
            if arr >= dep { return nowMin > arr }
            // Arrivée < départ : donnée douteuse → garder tant que départ récent
            // ou futur (évite de sauter toute la matinée vers le soir).
            return dep < nowMin - 180
        }
        return dep < nowMin
    }

    /// Index du trajet dont l'heure de départ est la plus proche de `nowMin`,
    /// parmi `candidates`. Équivalent du « trip le plus proche » de bus-connect
    /// (Horaires.js), où l'écart absolu départ↔maintenant est minimisé.
    private func closestTripIndex(to nowMin: Int, among candidates: [Int]) -> Int? {
        candidates.min(by: {
            abs(departureMinutes(for: trips[$0]) - nowMin) < abs(departureMinutes(for: trips[$1]) - nowMin)
        })
    }

    /// Prochain départ (départ ≥ maintenant − 1 min).
    private func nextUpcomingTripIndex(nowMin: Int, among candidates: [Int]) -> Int? {
        candidates
            .filter { departureMinutes(for: trips[$0]) >= nowMin - 1 }
            .min(by: {
                departureMinutes(for: trips[$0]) < departureMinutes(for: trips[$1])
            })
    }

    /// Courses déjà parties et pas encore arrivées (parmi les candidats « live »).
    private func runningTripIndices(nowMin: Int, among candidates: [Int]) -> [Int] {
        candidates.filter { idx in
            let dep = departureMinutes(for: trips[idx])
            guard dep <= nowMin else { return false }
            if let arr = arrivalMinutes(for: trips[idx]) {
                if arr >= dep { return nowMin <= arr }
                // Arrivée incohérente : considérer en cours si départ < 3 h.
                return dep >= nowMin - 180
            }
            // Sans heure d'arrivée : fenêtre courte après le départ uniquement.
            return dep >= nowMin - 2
        }
    }

    /// À l’ouverture : course en cours si elle existe, sinon prochain départ.
    ///
    /// Ne pas utiliser l’écart absolu `|départ − maintenant|` seul : sur les
    /// réseaux peu fréquents (ex. MOBI), une course partie à 11h encore en
    /// route à 14h perdait face à un départ à 17h (`|17h−14h| < |11h−14h|`).
    ///
    /// Garde-fou boucle : course précédente bien engagée sans bus lié + prochain
    /// départ imminent → on ouvre sur le prochain (bus à quai = Départ).
    private func preferredLiveTripIndex(nowMin: Int, among candidates: [Int]) -> Int? {
        guard !candidates.isEmpty else { return nil }

        let upcoming = nextUpcomingTripIndex(nowMin: nowMin, among: candidates)
        let running = runningTripIndices(nowMin: nowMin, among: candidates)

        // Course en cours la plus récemment partie (évite de remonter trop tôt).
        if let runningIdx = running.max(by: {
            departureMinutes(for: trips[$0]) < departureMinutes(for: trips[$1])
        }) {
            let runningTrip = trips[runningIdx]
            let runningDep = departureMinutes(for: runningTrip)

            // Véhicule clairement lié → garder cette course.
            if let vehicle = activeVehiclesByTripId[runningTrip.tripId],
               citywayVehicleBelongs(to: runningTrip.tripId, vehicle: vehicle) {
                return runningIdx
            }

            let rawArr = arrivalMinutes(for: runningTrip)
            let runningArr = (rawArr.flatMap { $0 >= runningDep ? $0 : nil }) ?? (runningDep + 60)
            let span = max(1, runningArr - runningDep)
            let progress = Double(nowMin - runningDep) / Double(span)

            // Course déjà bien engagée (>45 %) sans bus lié : préférer le
            // prochain départ s'il est imminent (ligne boucle / bus à quai).
            if progress >= 0.45,
               let next = upcoming,
               next != runningIdx,
               departureMinutes(for: trips[next]) - nowMin <= 50 {
                return next
            }
            return runningIdx
        }

        // Pas de course en cours → prochain départ, sinon écart absolu.
        return upcoming ?? closestTripIndex(to: nowMin, among: candidates)
    }

    /// Garde la date choisie mais remet l’heure sur « maintenant » (ouverture horaire du jour).
    private func syncSelectedTimeToNow() {
        let cal = Calendar.current
        let now = Date()
        var comps = cal.dateComponents([.year, .month, .day], from: selectedDate)
        comps.hour = cal.component(.hour, from: now)
        comps.minute = cal.component(.minute, from: now)
        comps.second = 0
        if let updated = cal.date(from: comps) {
            selectedDate = updated
        }
    }

    /// Raw IDs repeat on consecutive service days. Select the occurrence at the requested civil time.
    private func preferredOccurrenceIndex(tripId: String, at date: Date) -> Int? {
        let indices = Array(trips.indices.filter { trips[$0].tripId == tripId })
        guard !indices.isEmpty else { return nil }
        let minute = Calendar.current.component(.hour, from: date) * 60
            + Calendar.current.component(.minute, from: date)
        let running = runningTripIndices(nowMin: minute, among: indices)
        return running.max { departureMinutes(for: trips[$0]) < departureMinutes(for: trips[$1]) }
            ?? nextUpcomingTripIndex(nowMin: minute, among: indices)
            ?? closestTripIndex(to: minute, among: indices)
    }

    private func selectCurrentTripIndex() {
        if let targetId = initialTripId,
           let targetIndex = preferredOccurrenceIndex(tripId: targetId, at: selectedDate) {
            currentTripIndex = targetIndex
            initialTripId = nil
            return
        }

        guard !trips.isEmpty else {
            currentTripIndex = 0
            return
        }

        // Aujourd'hui : on se base sur l'heure courante réelle (tick `now`) pour que
        // l'avance automatique suive le temps qui passe. Sinon : l'heure de `selectedDate`.
        let reference = isToday ? now : selectedDate
        let nowMin = Calendar.current.component(.hour, from: reference) * 60
                   + Calendar.current.component(.minute, from: reference)

        if isToday {
            // Courses non terminées : d’abord celle en cours, sinon le prochain
            // départ (pas l’écart absolu seul — cf. `preferredLiveTripIndex`).
            let liveCandidates = trips.indices.filter { !isTripFinished(at: nowMin, trip: trips[$0]) }
            if let idx = preferredLiveTripIndex(nowMin: nowMin, among: Array(liveCandidates)) {
                currentTripIndex = idx
                return
            }
            // Tous les trajets sont terminés : dernier trajet de la journée.
            currentTripIndex = trips.count - 1
            return
        }

        // Date/heure personnalisée : trajet dont le départ est le plus proche.
        currentTripIndex = closestTripIndex(to: nowMin, among: Array(trips.indices)) ?? 0
    }

    /// Minutes GTFS brutes (heures > 23 conservées) — `getTimeInMinutes` dans Horaires.js.
    private static func gtfsMinutes(from time: String?) -> Int? {
        guard let time, !time.isEmpty else { return nil }
        let parts = time.prefix(8).split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2, parts[0] >= 0, parts[1] >= 0 else { return nil }
        return parts[0] * 60 + parts[1]
    }

    /// Heure effective pour le tri — `getEffectiveTime` + `getTimeInMinutes` (Horaires.js).
    private static func effectiveSortMinutes(for trip: AvailableTrip, realFirstTime: String?) -> Int {
        if let realFirstTime, let minutes = gtfsMinutes(from: realFirstTime) {
            return minutes
        }
        if trip.sortMinutes != Int.max {
            return trip.sortMinutes
        }
        return 99 * 60 + 99
    }

    /// Tri par 1er arrêt réel — aligné bus-connect `tripsWithRealTimes` + `sortedTrips`.
    private static func sortTripsByRealFirstStopOffMain(
        _ input: [AvailableTrip],
        networkId: String
    ) async -> [AvailableTrip] {
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) { return input.sorted { $0.sortMinutes < $1.sortMinutes } }
        } catch { return input }
        struct FirstStop: Decodable {
            let departureTime: String?
            let arrivalTime: String?
        }

        var realFirstTimeByTrip: [String: String] = [:]
        await withTaskGroup(of: (String, String?).self) { group in
            for trip in input {
                let tripId = trip.tripId
                group.addTask {
                    let stops: [FirstStop] = (try? await SupabaseService.shared.fetch(
                        from: "stop_times",
                        query: [
                            "trip_id": "eq.\(tripId)",
                            "network_id": "eq.\(networkId)"
                        ],
                        select: "departure_time,arrival_time",
                        order: "stop_sequence",
                        limit: 1
                    )) ?? []
                    let time = stops.first?.departureTime ?? stops.first?.arrivalTime
                    return (tripId, time)
                }
            }
            for await (tripId, time) in group {
                if let time {
                    realFirstTimeByTrip[tripId] = time
                }
            }
        }

        return input
            .map { trip -> AvailableTrip in
                var copy = trip
                if let realFirst = realFirstTimeByTrip[trip.tripId] {
                    // Corrige aussi `firstDepartureTime` : `get_available_trips`
                    // fait MIN(stop_times) sans filtre network_id → collision
                    // d’ids (MOBI/dkbus/…) et départs matin faussés.
                    copy.firstDepartureTime = realFirst
                }
                copy.realFirstMinutes = effectiveSortMinutes(
                    for: copy,
                    realFirstTime: realFirstTimeByTrip[trip.tripId]
                )
                return copy
            }
            .sorted {
                let a = $0.realFirstMinutes
                let b = $1.realFirstMinutes
                if a != b { return a < b }
                return $0.tripId < $1.tripId
            }
    }

    /// Horaires bruts (stop_times) — chemin critique, comme `fetchTripDetails` non-awaité côté React.
    private func loadStopTimesCore(tripId: String) async {
        guard currentTripId == tripId, !Task.isCancelled else { return }
        stopTimesLoadGeneration += 1
        let generation = stopTimesLoadGeneration
        let requestedDate = selectedDate
        let requestedIdentity = currentScheduleIdentity
        let requestedDirection = directionId
        func isCurrentTripRequest() -> Bool {
            !Task.isCancelled && stopTimesLoadGeneration == generation
                && selectedDate == requestedDate && currentScheduleIdentity == requestedIdentity && directionId == requestedDirection
                && currentTripId == tripId
        }
        exceptionalTerminus = nil
        exceptionalDeparture = nil
        stopExceptionalFlags = []

        if GTFSAppSource.isEnabled(networkId: route.networkId) {
            do {
                let next = try await GTFSAppDataService.shared.tripStopTimes(
                    networkId: route.networkId, tripId: tripId
                ).sorted { ($0.stopSequence ?? 0) < ($1.stopSequence ?? 0) }
                guard isCurrentTripRequest() else { return }
                applyStopTimes(next, tripId: tripId)
                if !citywayLiveVehicles.isEmpty { publishCitywayVehicles() }
            } catch {
                guard isCurrentTripRequest() else { return }
                stopTimes = []
                connectionsByStopId = [:]
                self.error = error.localizedDescription
            }
            return
        }

        if await BusScheduleService.shared.supportsStorage(networkId: route.networkId) {
            do {
                let next = try await BusScheduleService.shared.loadTripStopTimes(
                    networkId: route.networkId,
                    tripId: tripId,
                    screen: "TimetableView.trip"
                ).sorted { ($0.stopSequence ?? 0) < ($1.stopSequence ?? 0) }
                guard isCurrentTripRequest() else { return }
                applyStopTimes(next, tripId: tripId)
                print("✅ \(stopTimes.count) arrêts (storage) pour trip \(tripId)")
                // Arrêts connus → recalculer le badge « X véhicules sur la ligne ».
                if !citywayLiveVehicles.isEmpty { publishCitywayVehicles() }
                return
            } catch {
                guard isCurrentTripRequest() else { return }
                print("❌ loadStopTimesCore storage error:", error)
                connectionsByStopId = [:]
                self.error = error.localizedDescription
                return
            }
        }

        do {
            BusScheduleDiagnostics.record(networkId: route.networkId, source: .postgres, screen: "TimetableView.trip")
            let raw: [StopTimeEntry] = try await SupabaseService.shared.fetch(
                from: "stop_times",
                query: ["trip_id": "eq.\(tripId)", "network_id": "eq.\(route.networkId)"],
                select: "stop_id,arrival_time,departure_time,stop_sequence,stops(stop_id,stop_name,city,stop_desc,stop_lat,stop_lon)",
                order: "stop_sequence"
            )
            guard isCurrentTripRequest() else { return }
            applyStopTimes(raw.sorted { ($0.stopSequence ?? 0) < ($1.stopSequence ?? 0) }, tripId: tripId)
            print("✅ \(stopTimes.count) arrêts (core) pour trip \(tripId)")
            if !citywayLiveVehicles.isEmpty { publishCitywayVehicles() }
        } catch {
            guard isCurrentTripRequest() else { return }
            print("❌ loadStopTimesCore error:", error)
            connectionsByStopId = [:]
            self.error = error.localizedDescription
        }
    }

    /// Pose les arrêts sans animer le ScrollView au ◀ ▶.
    private func applyStopTimes(_ next: [StopTimeEntry], tripId: String) {
        guard trips[safe: currentTripIndex]?.tripId == tripId else { return }
        // Les flags exceptionnels sont indexés sur la liste d'arrêts : une liste
        // d'une autre longueur les rend caducs (et hors bornes).
        if stopExceptionalFlags.count != next.count {
            stopExceptionalFlags = []
        }
        if userDidSelectTrip {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { stopTimes = next }
        } else {
            stopTimes = next
        }
        refreshTripShapeMatcher()
    }

    /// Villes PostGIS, correspondances, signalements, terminus exceptionnels — arrière-plan.
    private func enrichStopTimesInBackground(tripId: String) async {
        guard currentTripId == tripId, !stopTimes.isEmpty else { return }
        let requestedDate = selectedDate
        let requestedIdentity = currentScheduleIdentity
        let generation = stopTimesLoadGeneration

        let enriched = await enrichStopTimesWithCity(stopTimes)
        guard !Task.isCancelled, currentTripId == tripId, selectedDate == requestedDate && currentScheduleIdentity == requestedIdentity,
              stopTimesLoadGeneration == generation else { return }
        stopTimes = enriched

        await loadConnectionsForCurrentTrip()
        guard !Task.isCancelled, currentTripId == tripId, selectedDate == requestedDate && currentScheduleIdentity == requestedIdentity,
              stopTimesLoadGeneration == generation else { return }

        await loadTripReports()
        await loadExceptionalAdjustments(for: tripId)
    }

    private func loadStopTimes(tripId: String) async {
        await loadStopTimesCore(tripId: tripId)
        await enrichStopTimesInBackground(tripId: tripId)
    }

    private func loadConnectionsForCurrentTrip() async {
        struct StopMapRouteRow: Decodable {
            let routeId: String?
            let routeShortName: String?
            let routeColor: String?
            let routeType: Int?
            let routeLongName: String?
            let routeDesc: String?
        }

        let requestedTrip = currentTripId
        let requestedDate = selectedDate
        let requestedIdentity = currentScheduleIdentity
        let generation = stopTimesLoadGeneration
        let usesPrototype = GTFSAppSource.isEnabled(networkId: route.networkId)
        let stopIds = Array(Set(stopTimes.compactMap(\.stopId)))
        guard !stopIds.isEmpty else {
            connectionsByStopId = [:]
            return
        }

        let connectionBatchSize = 14
        var map: [String: [StopConnectionLine]] = [:]

        func fetchRoutes(forStop stopId: String) async -> (String, [StopConnectionLine]) {
            do {
                let rows: [StopMapRouteRow]
                if usesPrototype {
                    rows = try await GTFSAppDataService.shared.stopRoutes(
                        networkId: self.route.networkId, stopId: stopId
                    ).map { item in
                        StopMapRouteRow(
                            routeId: item.routeId, routeShortName: item.routeShortName,
                            routeColor: item.routeColor, routeType: item.routeType,
                            routeLongName: item.routeLongName, routeDesc: item.routeDesc
                        )
                    }
                } else {
                    rows = try await SupabaseService.shared.rpc(
                        "stopmap_get_routes",
                        params: ["p_network_id": self.route.networkId, "p_stop_id": stopId]
                    )
                }
                var seen = Set<String>()
                let lines = rows.compactMap { row -> StopConnectionLine? in
                    guard let routeId = row.routeId, !routeId.isEmpty else { return nil }
                    let haystack = [
                        row.routeShortName,
                        row.routeLongName,
                        row.routeDesc
                    ]
                    .compactMap { $0?.folding(options: .diacriticInsensitive, locale: .current).lowercased() }
                    .joined(separator: " ")

                    let isOnDemand = row.routeType == 715
                        || haystack.contains("transport a la demande")
                        || haystack.contains("transport à la demande")
                        || haystack.contains("tad")
                    if isOnDemand { return nil }
                    if routeId == self.route.routeId { return nil }
                    if !seen.insert(routeId).inserted { return nil }
                    let name = (row.routeShortName?.isEmpty == false ? (row.routeShortName ?? routeId) : routeId)
                    return StopConnectionLine(
                        routeId: routeId,
                        displayName: name,
                        routeColorHex: row.routeColor
                    )
                }
                .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
                return (stopId, lines)
            } catch {
                return (stopId, [])
            }
        }

        var sliceStart = stopIds.startIndex
        while sliceStart < stopIds.endIndex {
            guard !Task.isCancelled, currentTripId == requestedTrip, selectedDate == requestedDate && currentScheduleIdentity == requestedIdentity,
                  stopTimesLoadGeneration == generation else { return }
            let sliceEnd = stopIds.index(sliceStart, offsetBy: connectionBatchSize, limitedBy: stopIds.endIndex) ?? stopIds.endIndex
            let chunk = Array(stopIds[sliceStart..<sliceEnd])
            sliceStart = sliceEnd

            await withTaskGroup(of: (String, [StopConnectionLine]).self) { group in
                for stopId in chunk {
                    group.addTask { await fetchRoutes(forStop: stopId) }
                }
                for await (stopId, lines) in group {
                    if !lines.isEmpty {
                        map[stopId] = lines
                    }
                }
            }
        }
        guard !Task.isCancelled, currentTripId == requestedTrip, selectedDate == requestedDate && currentScheduleIdentity == requestedIdentity,
              stopTimesLoadGeneration == generation else { return }
        connectionsByStopId = map
    }

    private func loadExceptionalAdjustments(for tripId: String) async {
        let requestedServiceDate = currentServiceDate
        let requestedIdentity = currentScheduleIdentity
        async let terminusTask = ExceptionalTripsService.fetchTerminus(
            networkId: route.networkId,
            tripId: tripId,
            date: requestedServiceDate
        )
        async let departureTask = ExceptionalTripsService.fetchDeparture(
            networkId: route.networkId,
            tripId: tripId,
            date: requestedServiceDate
        )
        let (terminus, departure) = await (terminusTask, departureTask)
        // ◀ ▶ pendant le fetch : ces flags décrivent les arrêts d'une autre course.
        guard currentTripId == tripId, currentScheduleIdentity == requestedIdentity, currentServiceDate == requestedServiceDate else { return }
        exceptionalTerminus = terminus
        exceptionalDeparture = departure
        stopExceptionalFlags = ExceptionalTripStopProcessor.flags(
            for: stopTimes,
            terminus: terminus,
            departure: departure
        )
        refreshDisruptionSkippedStops()
        if let terminus {
            print("ℹ️ Terminus exceptionnel: \(terminus.exceptionalTerminusName ?? terminus.exceptionalTerminusStopId)")
        }
    }

    private func dayOfWeek(from date: Date) -> Int {
        Calendar.current.component(.weekday, from: date) - 1
    }

    /// Enrichit chaque arrêt avec la ville PostGIS (`get_city_at_point`), comme bus-connect Horaires.js.
    private func enrichStopTimesWithCity(_ entries: [StopTimeEntry]) async -> [StopTimeEntry] {
        if GTFSAppSource.isEnabled(networkId: route.networkId) { return entries }
        return await withTaskGroup(of: (Int, String?).self) { group in
            for (index, entry) in entries.enumerated() {
                group.addTask {
                    guard let stops = entry.stops,
                          let lat = stops.stopLat, let lon = stops.stopLon else {
                        return (index, nil)
                    }
                    let rpcCity: String? = try? await SupabaseService.shared.rpcOne(
                        "get_city_at_point",
                        params: ["p_lat": lat, "p_lon": lon]
                    )
                    let resolved = (rpcCity?.isEmpty == false ? rpcCity : nil) ?? stops.city
                    return (index, resolved)
                }
            }

            var lookups: [Int: String] = [:]
            for await (index, city) in group {
                if let city, !city.isEmpty { lookups[index] = city }
            }

            return entries.enumerated().map { index, entry in
                guard let newCity = lookups[index], let stops = entry.stops else { return entry }
                let enriched = StopInfo(
                    stopId: stops.stopId,
                    stopName: stops.stopName,
                    city: newCity,
                    stopDesc: stops.stopDesc,
                    stopLat: stops.stopLat,
                    stopLon: stops.stopLon
                )
                return StopTimeEntry(
                    stopId: entry.stopId,
                    arrivalTime: entry.arrivalTime,
                    departureTime: entry.departureTime,
                    stopSequence: entry.stopSequence,
                    stops: enriched
                )
            }
        }
    }
}

// MARK: - Info trafic (horaires)

private struct TimetableTrafficAccordion: View {
    let lineName: String
    let disruptions: [OiseMobDisruption]
    let route: BusRoute
    var citywayNetworkId: Int?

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
            ? [TrafficFooterItem(title: "Voir le détail", status: .active)]
            : items
    }

    var body: some View {
        NavigationLink {
            TimetableLineDisruptionsView(
                lineName: lineName,
                disruptions: disruptions,
                route: route,
                citywayNetworkId: citywayNetworkId
            )
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)

                AlternatingTrafficFooterLabel(items: footerItems)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.9))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(cardRed, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

struct TrafficFooterItem: Equatable {
    let title: String
    let status: OiseMobDisruptionStatus
}

/// Bandeau alertes : alterne titre + badge statut en fade in/out.
struct AlternatingTrafficFooterLabel: View {
    let items: [TrafficFooterItem]
    var compact: Bool = false

    @State private var currentIndex = 0

    private var safeIndex: Int {
        guard !items.isEmpty else { return 0 }
        return min(max(currentIndex, 0), items.count - 1)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(spacing: compact ? 5 : 7) {
                    Text(item.title)
                        .font(compact ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    TrafficStatusSquareBadge(status: item.status, onDark: true, compact: compact)
                }
                .opacity(index == safeIndex ? 1 : 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeInOut(duration: 0.4), value: safeIndex)
        .task(id: items.map { "\($0.title)|\($0.status)" }.joined(separator: "||")) {
            currentIndex = 0
            guard items.count > 1 else { return }

            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_800_000_000)
                guard !Task.isCancelled else { break }
                currentIndex = (safeIndex + 1) % items.count
            }
        }
    }
}

/// Badge carré « En cours » / « À venir ».
struct TrafficStatusSquareBadge: View {
    let status: OiseMobDisruptionStatus
    var onDark: Bool = false
    var compact: Bool = false

    private var label: String {
        status == .active ? "En cours" : "À venir"
    }

    private var fill: Color {
        if onDark {
            return status == .active
                ? Color.white.opacity(0.18)
                : Color.orange.opacity(0.85)
        }
        return status == .active
            ? Color.red.opacity(0.12)
            : Color.orange.opacity(0.14)
    }

    private var foreground: Color {
        if onDark {
            return .white
        }
        return status == .active ? Color.red : Color.orange
    }

    var body: some View {
        Text(label.uppercased())
            .font(.system(size: compact ? 8 : 9, weight: .bold))
            .tracking(0.3)
            .foregroundStyle(foreground)
            .padding(.horizontal, compact ? 5 : 6)
            .padding(.vertical, compact ? 2 : 3)
            .background(fill, in: Rectangle())
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel(label)
    }
}

struct TimetableLineDisruptionsView: View {
    let lineName: String
    let disruptions: [OiseMobDisruption]
    let route: BusRoute
    var citywayNetworkId: Int?
    @State private var refreshedDisruptions: [OiseMobDisruption]?
    @State private var trafficDate = Date()

    private var visibleDisruptions: [OiseMobDisruption] {
        (refreshedDisruptions ?? disruptions).filter { OiseMobDisruptionFormatting.isRelevant($0, at: trafficDate) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(visibleDisruptions) { disruption in
                    TimetableTrafficAlertRow(
                        disruption: disruption,
                        route: route,
                        citywayNetworkId: citywayNetworkId
                    )
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(.systemGroupedBackground))
        .task(id: route.routeId) {
            guard IDFMTransportSource.matches(route.networkId) else { return }
            while !Task.isCancelled {
                let items = await IDFMTrafficService.shared.disruptionsForLine(routeId: route.routeId, activeOnlyAt: nil)
                guard !Task.isCancelled else { break }
                refreshedDisruptions = items
                trafficDate = Date()
                let delay = await IDFMTrafficService.shared.refreshDelay()
                do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                catch { break }
                trafficDate = Date()
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(lineName)
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(route.badgeTextColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(minWidth: 36, minHeight: 30)
                    .background(route.badgeColor, in: Rectangle())
            }
        }
    }
}

private struct TimetableTrafficAlertRow: View {
    let disruption: OiseMobDisruption
    let route: BusRoute
    var citywayNetworkId: Int?

    private var style: (label: String, background: String, foreground: String) {
        OiseMobDisruptionFormatting.severityStyle(for: disruption)
    }

    private var cleanTitle: String {
        OiseMobDisruptionFormatting.stripHTML(disruption.title)
    }

    private var cleanDescription: String? {
        guard let html = disruption.description else { return nil }
        let text = OiseMobDisruptionFormatting.stripHTML(html)
        return text.isEmpty ? nil : text
    }

    private var visibleDescription: String? {
        guard let cleanDescription, cleanDescription != cleanTitle else { return nil }
        return cleanDescription
    }

    // Toutes les lignes du même réseau Cityway touchées par la perturbation.
    // Si le citywayNetworkId n'est pas connu, repli sur la ligne courante uniquement.
    private var filteredLines: [OiseMobLine] {
        if let netId = citywayNetworkId {
            return disruption.affectedLines.filter { $0.networkId == netId }
        }
        return disruption.affectedLines.filter {
            OiseMobDisruptionFormatting.lineMatches(
                apiLine: $0,
                routeShortName: route.routeShortName ?? route.routeId,
                routeId: route.routeId
            )
        }
    }

    private var disruptionStatus: OiseMobDisruptionStatus {
        OiseMobDisruptionFormatting.statusOf(disruption)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(style.label.uppercased())
                    .font(.system(size: 11, weight: .bold))
                    .tracking(0.3)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(badgeBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .foregroundStyle(badgeForeground)

                TrafficStatusSquareBadge(status: disruptionStatus)

                Spacer(minLength: 0)
            }

            Text(cleanTitle)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            if let visibleDescription {
                Text(visibleDescription)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !filteredLines.isEmpty {
                TimetableTrafficLineBadges(lines: filteredLines, route: route)
            }

            if let period = OiseMobDisruptionFormatting.periodLabel(disruption) {
                Label(period, systemImage: "calendar")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !disruption.attachments.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(disruption.attachments.indices, id: \.self) { i in
                        let att = disruption.attachments[i]
                        if let urlStr = att.url, let url = URL(string: urlStr) {
                            Link(destination: url) {
                                HStack(spacing: 8) {
                                    Image(systemName: "doc.richtext.fill")
                                        .font(.subheadline)
                                    Text(att.label?.isEmpty == false
                                         ? (att.label ?? "")
                                         : "Pour visualiser le plan de déviation, cliquez ici !")
                                        .font(.subheadline.weight(.semibold))
                                        .multilineTextAlignment(.leading)
                                    Spacer(minLength: 0)
                                    Image(systemName: "arrow.up.right")
                                        .font(.caption.weight(.semibold))
                                }
                                .foregroundStyle(.blue)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
    }

    private var badgeBackground: Color {
        Color(hex: style.background) ?? .blue.opacity(0.15)
    }

    private var badgeForeground: Color {
        Color(hex: style.foreground) ?? .blue
    }
}

private struct TimetableTrafficLineBadges: View {
    let lines: [OiseMobLine]
    let route: BusRoute

    /// Une seule pastille par numéro de ligne (pas le libellé long « Ligne … »).
    private var uniqueLines: [OiseMobLine] {
        var seen = Set<String>()
        return lines.compactMap { line in
            let short = lineShortName(line)
            guard !short.isEmpty, seen.insert(short.uppercased()).inserted else { return nil }
            return line
        }
    }

    var body: some View {
        CenteredConnectionFlowLayout(horizontalSpacing: 6, verticalSpacing: 6, centersRows: false) {
            ForEach(uniqueLines) { line in
                let short = lineShortName(line)
                let bg = lineBadgeBackground(for: line)
                Text(short)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(bg.readableTextColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(minWidth: 32, minHeight: 28)
                    .background(bg, in: Rectangle())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func lineShortName(_ line: OiseMobLine) -> String {
        let number = line.number.trimmingCharacters(in: .whitespacesAndNewlines)
        if !number.isEmpty {
            // Évite un éventuel préfixe « Ligne » venant de l'API.
            return number.replacingOccurrences(
                of: #"^(?i)ligne\s*"#,
                with: "",
                options: .regularExpression
            )
        }
        return (line.code ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func lineBadgeBackground(for line: OiseMobLine) -> Color {
        if let hex = line.color, !hex.isEmpty {
            let clean = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
            return Color(hex: clean) ?? route.badgeColor
        }
        return route.badgeColor
    }
}

/// Badge `route_short_name` (toolbar horaires) — blanc + texte couleur ligne.
private struct TimetableRouteShortNameBadge: View {
    let label: String
    let textColor: Color
    var showDisruption: Bool = false

    private var fontSize: CGFloat {
        let count = label.count
        if #available(iOS 26, *) {
            switch count {
            case 0...2: return 30
            case 3...4: return 28
            case 5...6: return 24
            case 7...8: return 20
            default: return 18
            }
        }
        switch count {
        case 0...2: return 20
        case 3...4: return 18
        case 5...6: return 16
        case 7...8: return 15
        default: return 14
        }
    }

    private var verticalPadding: CGFloat {
        let count = label.count
        if #available(iOS 26, *) {
            return count <= 4 ? 5 : 3
        }
        return count <= 4 ? 4 : 3
    }

    private var horizontalPadding: CGFloat {
        let count = label.count
        if #available(iOS 26, *) {
            return count <= 2 ? 18 : count <= 4 ? 14 : 10
        }
        return count <= 2 ? 14 : count <= 4 ? 12 : 9
    }

    var body: some View {
        Text(label)
            .font(.system(size: fontSize, weight: .black, design: .rounded))
            .foregroundStyle(textColor)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .allowsTightening(true)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .frame(minWidth: 72)
            .background(.white, in: Rectangle())
            .overlay(alignment: .topTrailing) {
                if showDisruption {
                    if #available(iOS 26, *) {
                        LineDisruptionDot(size: 15).offset(x: 6, y: -6)
                    } else {
                        LineDisruptionDot(size: 13).offset(x: 5, y: -5)
                    }
                }
            }
            .modifier(TimetableLineTitleChrome())
            .transaction { tx in
                tx.animation = nil
            }
    }
}

/// Chrome titre ligne : iOS 26 inchangé ; iOS 18 évite le clip bas.
private struct TimetableLineTitleChrome: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.offset(y: 2)
        } else {
            content
                .padding(.top, 4)
                .padding(.bottom, 2)
        }
    }
}

// MARK: - Stop schedule lazy screen (iOS 18–25 uniquement)

/// Push léger d’abord — `StopScheduleView` n’est créé qu’après la transition
/// (évite le freeze du push immédiat sur iOS 18, tout en gardant le swipe-retour).
private struct StopScheduleLazyScreen: View {
    let launch: StopScheduleLaunch
    @State private var showContent = false

    var body: some View {
        Group {
            if showContent {
                StopScheduleView(
                    stopId: launch.stopId,
                    stopName: launch.stopName,
                    city: launch.city,
                    networkId: launch.networkId,
                    stopLat: launch.stopLat,
                    stopLon: launch.stopLon,
                    timetableContext: launch.timetableContext
                )
            } else {
                ZStack {
                    Color(.systemGroupedBackground).ignoresSafeArea()
                    ProgressView()
                }
                .toolbar(.hidden, for: .navigationBar)
                .background(InteractivePopGestureEnabler())
            }
        }
        .task {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard !Task.isCancelled else { return }
            showContent = true
        }
    }
}

// MARK: - Route map lazy screen (iOS 18–25 uniquement)

/// Cover légère d’abord — `RouteMapView` n’est créé qu’après la transition.
/// Bouton retour en overlay (hors toolbar) : reste lisible même si la carte masque la nav bar.
private struct RouteMapLazyScreen: View {
    let route: BusRoute
    let launch: RouteMapLaunch
    @Environment(\.dismiss) private var dismiss
    @State private var showMap = false

    var body: some View {
        ZStack {
            if showMap {
                RouteMapView(
                    route: route,
                    stopTimes: launch.stopTimes,
                    directionName: launch.directionName,
                    currentTripId: launch.currentTripId,
                    selectedDate: launch.selectedDate,
                    suppressedStopIds: launch.suppressedStopIds,
                    initialDisruptionSkippedStops: launch.disruptionSkippedStops,
                    autoSelectVehicle: launch.autoSelectVehicle,
                    initialVehicle: launch.initialVehicle,
                    initialVehicles: launch.initialVehicles,
                    initialRealtime: launch.initialRealtime
                )
            } else {
                Color(.systemGroupedBackground).ignoresSafeArea()
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Ouverture du plan…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        // Bouton hors toolbar : reste lisible même avec `toolbarBackground(.hidden)` de la carte.
        .overlay(alignment: .topLeading) {
            Button {
                dismiss()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 14, weight: .bold))
                    Text("Retour")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
            }
            .buttonStyle(.plain)
            .padding(.leading, 16)
            .padding(.top, 8)
            .accessibilityLabel("Retour")
        }
        .task {
            // Laisser la cover s’animer avant toute init MapKit.
            await Task.yield()
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            showMap = true
        }
    }
}

// MARK: - Helpers

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

extension DateFormatter {
    static let displayDate: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .none
        f.locale = Locale(identifier: "fr_FR"); return f
    }()
    static let hhmmShort: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f
    }()
}
