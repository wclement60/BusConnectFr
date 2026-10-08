import SwiftUI

// MARK: - Présentation (un seul sheet — évite le conflit iOS)

enum AdminVehicleMonitoringSheet: Identifiable {
    case history(AdminMonitoredVehicleRow)
    case trip(AdminVehicleTripDetailRequest, vehicle: AdminMonitoredVehicleRow)

    var id: String {
        switch self {
        case .history(let row): return "history-\(row.id)"
        case .trip(let req, _): return "trip-\(req.id)"
        }
    }
}

// MARK: - Badge ligne (route_color GTFS)

struct RouteLineBadge: View {
    let label: String
    let routeColor: String?
    var muted: Bool = false

    private var fill: Color {
        let base = Color(hex: routeColor ?? "3B82F6") ?? .blue
        return muted ? base.opacity(0.5) : base.darken(by: 0.18)
    }

    var body: some View {
        Text(label)
            .font(.caption.weight(.bold))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(fill.readableTextColor)
            .background(fill, in: Capsule())
    }
}

// MARK: - ViewModel

@MainActor
final class AdminVehicleMonitoringViewModel: ObservableObject {
    @Published var networks: [AdminVehicleNetworkInfo] = []
    @Published var regions: [String] = []
    @Published var selectedNetworkId: String?
    @Published var selectedTab: AdminMonitoringTab = .active

    @Published var loading = false
    @Published var errorMessage: String?

    @Published var monitoringConfig: [String: Bool] = [:]
    @Published var configSavingNetworkId: String?

    @Published var activeVehicles: [AdminMonitoredVehicleRow] = []
    @Published var punctualityStats: AdminPunctualityStats?
    @Published var statsLoading = false
    @Published var dailyBundle: AdminDailyMonitoringBundle?
    @Published var dailyLoading = false
    @Published var dailyDate = Calendar.current.startOfDay(for: Date())

    @Published var presentedSheet: AdminVehicleMonitoringSheet?

    @Published var tripHistory: [AdminVehicleTripHistoryRow] = []
    @Published var historyLoading = false

    private var hasPerformedInitialLoad = false
    private var refreshTask: Task<Void, Never>?

    var selectedNetwork: AdminVehicleNetworkInfo? {
        networks.first { $0.networkId == selectedNetworkId }
    }

    var isMonitoringEnabled: Bool {
        guard let selectedNetworkId else { return false }
        return monitoringConfig[selectedNetworkId] ?? false
    }

    var vehiclesInCirculation: Int {
        activeVehicles.filter { $0.vehicle.isInCirculation }.count
    }

    deinit {
        refreshTask?.cancel()
    }

    func performInitialLoadIfNeeded() async {
        guard !hasPerformedInitialLoad else { return }
        hasPerformedInitialLoad = true
        await reloadAll()
    }

    func reloadAll() async {
        loading = true
        errorMessage = nil
        defer { loading = false }

        do {
            networks = try await AdminVehiclesAPI.loadNetworks()
            regions = AdminVehiclesAPI.regions(from: networks)
            monitoringConfig = await AdminVehicleMonitoringAPI.loadMonitoringConfig()
            if selectedNetworkId == nil || !networks.contains(where: { $0.networkId == selectedNetworkId }) {
                selectedNetworkId = networks.first?.networkId
            }
            await reloadTabContent()
        } catch {
            if !Task.isCancelled {
                errorMessage = error.localizedDescription
            }
        }
    }

    func onTabChanged() async {
        await reloadTabContent()
        restartAutoRefresh()
    }

    func reloadTabContent() async {
        guard let networkId = selectedNetworkId, !networkId.isEmpty else { return }
        switch selectedTab {
        case .active:
            await reloadActive()
        case .daily:
            await reloadDaily()
        case .stats:
            await reloadStats()
        case .config:
            break
        }
    }

    func reloadActive(showBlocking: Bool = true) async {
        guard let networkId = selectedNetworkId, !networkId.isEmpty else { return }
        if showBlocking && activeVehicles.isEmpty { loading = true }
        defer { if showBlocking && activeVehicles.isEmpty { loading = false } }

        do {
            let raw = try await AdminVehicleMonitoringAPI.loadActiveVehicles(
                networkId: networkId,
                minutesAgo: 1440
            )
            activeVehicles = await AdminVehicleMonitoringAPI.enrichVehicles(raw, networkId: networkId)
            activeVehicles.sort { lhs, rhs in
                if lhs.vehicle.isInCirculation != rhs.vehicle.isInCirculation {
                    return lhs.vehicle.isInCirculation && !rhs.vehicle.isInCirculation
                }
                return (lhs.vehicle.minutesSinceUpdate ?? 999) < (rhs.vehicle.minutesSinceUpdate ?? 999)
            }
        } catch {
            if !Task.isCancelled {
                errorMessage = error.localizedDescription
            }
        }
    }

    func reloadStats() async {
        guard let networkId = selectedNetworkId, !networkId.isEmpty else { return }
        statsLoading = true
        defer { statsLoading = false }
        punctualityStats = await AdminVehicleMonitoringAPI.fetchPunctualityStats(
            networkId: networkId
        )
    }

    func reloadDaily() async {
        guard let networkId = selectedNetworkId, !networkId.isEmpty else { return }
        dailyLoading = true
        defer { dailyLoading = false }
        dailyDate = Calendar.current.startOfDay(for: dailyDate)
        do {
            dailyBundle = try await AdminVehicleMonitoringAPI.loadDailyMonitoring(
                networkId: networkId,
                date: dailyDate
            )
        } catch {
            errorMessage = error.localizedDescription
            dailyBundle = nil
        }
    }

    func setMonitoringEnabled(_ enabled: Bool, for networkId: String) async {
        configSavingNetworkId = networkId
        defer { configSavingNetworkId = nil }
        do {
            try await AdminVehicleMonitoringAPI.setMonitoringEnabled(networkId: networkId, enabled: enabled)
            monitoringConfig[networkId] = enabled
        } catch {
            errorMessage = error.localizedDescription
            monitoringConfig = await AdminVehicleMonitoringAPI.loadMonitoringConfig()
        }
    }

    func openHistory(for vehicle: AdminMonitoredVehicleRow) async {
        guard let networkId = selectedNetworkId else { return }
        presentedSheet = .history(vehicle)
        historyLoading = true
        tripHistory = []
        defer { historyLoading = false }

        let history = await AdminVehicleMonitoringAPI.fetchVehicleDayHistory(
            vehicle: vehicle,
            networkId: networkId
        )
        tripHistory = history.trips
    }

    func openTripMap(for vehicle: AdminMonitoredVehicleRow, trip: AdminVehicleTripHistoryRow? = nil) {
        guard let networkId = selectedNetworkId,
              let request = AdminVehicleMonitoringAPI.makeTripDetailRequest(
                  vehicle: vehicle,
                  trip: trip,
                  networkId: networkId
              ) else { return }
        presentedSheet = .trip(request, vehicle: vehicle)
    }

    func selectNetwork(_ networkId: String) async {
        guard selectedNetworkId != networkId else { return }
        selectedNetworkId = networkId
        activeVehicles = []
        await reloadTabContent()
        restartAutoRefresh()
    }

    func stopAutoRefresh() {
        refreshTask?.cancel()
        refreshTask = nil
    }

    func restartAutoRefresh() {
        stopAutoRefresh()
        guard selectedTab == .active, let networkId = selectedNetworkId, !networkId.isEmpty else { return }
        refreshTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard !Task.isCancelled, selectedTab == .active else { break }
                await reloadActive(showBlocking: false)
            }
        }
    }
}

// MARK: - Vue principale

struct AdminVehicleMonitoringView: View {
    @StateObject private var vm = AdminVehicleMonitoringViewModel()

    var body: some View {
        ZStack {
            if let error = vm.errorMessage, vm.networks.isEmpty, !vm.loading {
                monitoringErrorView(error)
            } else {
                mainContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if vm.loading && vm.networks.isEmpty {
                ProgressView("Chargement…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemGroupedBackground))
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Surveillance véhicules")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await vm.reloadAll() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(vm.loading)
            }
        }
        .task {
            await vm.performInitialLoadIfNeeded()
            vm.restartAutoRefresh()
        }
        .onDisappear { vm.stopAutoRefresh() }
        .onChange(of: vm.selectedTab) { _ in
            Task { await vm.onTabChanged() }
        }
        .onChange(of: vm.dailyDate) { _ in
            if vm.selectedTab == .daily {
                Task { await vm.reloadDaily() }
            }
        }
        .sheet(item: $vm.presentedSheet) { sheet in
            switch sheet {
            case .history(let vehicle):
                AdminVehicleMonitoringFlowView(vm: vm, vehicle: vehicle)
            case .trip(let request, let vehicle):
                NavigationStack {
                    AdminVehicleTripDetailsView(
                        request: request,
                        vehicleRow: vehicle,
                        embeddedInHistory: false
                    )
                }
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
        }
        .alert("Erreur", isPresented: Binding(
            get: { vm.errorMessage != nil && !vm.networks.isEmpty },
            set: { if !$0 { vm.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { vm.errorMessage = nil }
        } message: {
            Text(vm.errorMessage ?? "")
        }
    }

    private var mainContent: some View {
        VStack(spacing: 0) {
            networkPicker
            tabPicker
            tabContent
        }
    }

    private var networkPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Réseau")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            if vm.networks.isEmpty {
                Text("Chargement…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Menu {
                    ForEach(vm.regions, id: \.self) { region in
                        Section(region) {
                            ForEach(AdminVehiclesAPI.networks(in: region, from: vm.networks)) { network in
                                Button(network.networkName) {
                                    Task { await vm.selectNetwork(network.networkId) }
                                }
                            }
                        }
                    }
                } label: {
                    HStack {
                        Text(vm.selectedNetwork?.networkName ?? "Choisir un réseau")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
    }

    private var tabPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(AdminMonitoringTab.allCases) { tab in
                    Button {
                        vm.selectedTab = tab
                    } label: {
                        Label(tab.title, systemImage: tab.systemImage)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                vm.selectedTab == tab ? Color.accentColor : Color(.secondarySystemGroupedBackground),
                                in: Capsule()
                            )
                            .foregroundStyle(vm.selectedTab == tab ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch vm.selectedTab {
        case .active:
            AdminMonitoringActiveTab(vm: vm)
        case .daily:
            AdminDailyMonitoringView(vm: vm)
        case .stats:
            AdminMonitoringStatsView(vm: vm)
        case .config:
            AdminMonitoringConfigTab(vm: vm)
        }
    }

    private func monitoringErrorView(_ message: String) -> some View {
        VStack(spacing: 16) {
            EmptyStateView(icon: "exclamationmark.triangle", title: "Erreur", subtitle: message)
            Button("Réessayer") { Task { await vm.reloadAll() } }
                .buttonStyle(.borderedProminent)
        }
        .padding()
    }
}

// MARK: - Onglet véhicules actifs

private struct AdminMonitoringActiveTab: View {
    @ObservedObject var vm: AdminVehicleMonitoringViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !vm.isMonitoringEnabled {
                    monitoringBanner
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(vm.vehiclesInCirculation) en circulation")
                            .font(.headline)
                        Text("\(max(0, vm.activeVehicles.count - vm.vehiclesInCirculation)) déconnecté(s) · rafraîch. 30 s")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        Task { await vm.reloadActive() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(vm.loading)
                }
                .padding(.horizontal)

                if vm.activeVehicles.isEmpty && !vm.loading {
                    EmptyStateView(
                        icon: "bus",
                        title: "Aucun véhicule détecté",
                        subtitle: "Vérifiez que l'API temps réel de ce réseau est configurée."
                    )
                    .padding(.top, 24)
                } else if !vm.activeVehicles.isEmpty {
                    LazyVStack(spacing: 8) {
                        ForEach(vm.activeVehicles) { row in
                            AdminMonitoredVehicleCard(
                                row: row,
                                onHistory: { Task { await vm.openHistory(for: row) } },
                                onTripMap: row.vehicle.tripId != nil
                                    ? { vm.openTripMap(for: row) }
                                    : nil
                            )
                        }
                    }
                    .padding(.horizontal)
                }
            }
            .padding(.bottom, 24)
        }
        .refreshable { await vm.reloadActive() }
    }

    private var monitoringBanner: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 6) {
                Text("Surveillance non activée")
                    .font(.subheadline.weight(.semibold))
                Text("Activez le monitoring automatique pour ce réseau.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Aller à Monitoring") { vm.selectedTab = .config }
                    .font(.caption.weight(.semibold))
            }
        }
        .padding()
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal)
    }
}

private struct AdminMonitoredVehicleCard: View {
    let row: AdminMonitoredVehicleRow
    let onHistory: () -> Void
    let onTripMap: (() -> Void)?

    private var isActive: Bool { row.vehicle.isInCirculation }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onHistory) {
                cardContent
            }
            .buttonStyle(.plain)

            if let onTripMap {
                Button(action: onTripMap) {
                    Image(systemName: "map")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .frame(width: 36, height: 36)
                        .background(Color(.tertiarySystemGroupedBackground), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Voir la carte de la course")
            }
        }
    }

    private var cardContent: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(isActive ? Color.green : Color.gray.opacity(0.45))
                .frame(width: 10, height: 10)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(row.vehicle.displayLabel)
                        .font(.headline)
                        .foregroundStyle(isActive ? .primary : .secondary)
                    if let line = row.routeShortName {
                        RouteLineBadge(label: line, routeColor: row.routeColor, muted: !isActive)
                    }
                }
                if let label = row.brandModelLabel {
                    Text(label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let tripId = row.vehicle.tripId, !tripId.isEmpty {
                    Text("Course : \(tripId)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                statusLine
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        .opacity(isActive ? 1 : 0.72)
    }

    @ViewBuilder
    private var statusLine: some View {
        if isActive {
            HStack(spacing: 4) {
                Text("En circulation")
                    .foregroundStyle(.green)
                    .fontWeight(.medium)
                if let seen = row.vehicle.firstSeenAt ?? row.vehicle.lastUpdateDate {
                    Text("depuis \(AdminVehicleMonitoringAPI.formatTime(seen))")
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        } else {
            HStack(spacing: 4) {
                Label("Déconnecté", systemImage: "moon.zzz.fill")
                if let last = row.vehicle.lastUpdateDate {
                    Text("· \(AdminVehicleMonitoringAPI.formatTime(last))")
                } else {
                    Text("· \(AdminVehicleMonitoringAPI.formatMinutesAgo(row.vehicle.minutesSinceUpdate))")
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Configuration monitoring

private struct AdminMonitoringConfigTab: View {
    @ObservedObject var vm: AdminVehicleMonitoringViewModel

    var body: some View {
        List {
            Section {
                Text("Cochez les réseaux à surveiller. Un CRON enregistre les positions GPS chaque minute. Positions : 24 h · Snapshots : 7 jours.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ForEach(vm.regions, id: \.self) { region in
                Section(region) {
                    ForEach(AdminVehiclesAPI.networks(in: region, from: vm.networks)) { network in
                        Toggle(isOn: binding(for: network.networkId)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(network.networkName)
                                if vm.monitoringConfig[network.networkId] == true {
                                    Text("Enregistrement actif")
                                        .font(.caption2)
                                        .foregroundStyle(.green)
                                }
                            }
                        }
                        .disabled(vm.configSavingNetworkId == network.networkId)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private func binding(for networkId: String) -> Binding<Bool> {
        Binding(
            get: { vm.monitoringConfig[networkId] ?? false },
            set: { newValue in
                Task { await vm.setMonitoringEnabled(newValue, for: networkId) }
            }
        )
    }
}

// MARK: - Flow historique → carte (NavigationStack, un seul sheet)

private struct AdminVehicleMonitoringFlowView: View {
    @ObservedObject var vm: AdminVehicleMonitoringViewModel
    let vehicle: AdminMonitoredVehicleRow
    @State private var navigationPath = NavigationPath()

    var body: some View {
        NavigationStack(path: $navigationPath) {
            AdminVehicleHistorySheet(
                vehicle: vehicle,
                trips: vm.tripHistory,
                isLoading: vm.historyLoading,
                onSelectTrip: { trip in
                    guard let networkId = vm.selectedNetworkId,
                          let request = AdminVehicleMonitoringAPI.makeTripDetailRequest(
                              vehicle: vehicle,
                              trip: trip,
                              networkId: networkId
                          ) else { return }
                    navigationPath.append(request)
                }
            )
            .navigationDestination(for: AdminVehicleTripDetailRequest.self) { request in
                AdminVehicleTripDetailsView(
                    request: request,
                    vehicleRow: vehicle,
                    embeddedInHistory: true
                )
            }
        }
    }
}

// MARK: - Historique véhicule

private struct AdminVehicleHistorySheet: View {
    let vehicle: AdminMonitoredVehicleRow
    let trips: [AdminVehicleTripHistoryRow]
    let isLoading: Bool
    let onSelectTrip: (AdminVehicleTripHistoryRow) -> Void
    @Environment(\.dismiss) private var dismiss

    private var tripsByDay: [(day: Date, label: String, trips: [AdminVehicleTripHistoryRow])] {
        AdminVehicleMonitoringAPI.groupTripsByDay(trips)
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("Chargement…")
                } else {
                    List {
                        if trips.isEmpty {
                            Section("Courses") {
                                Text("Aucune course enregistrée")
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            ForEach(tripsByDay, id: \.day) { group in
                                Section(group.label) {
                                    ForEach(group.trips) { trip in
                                        Button {
                                            onSelectTrip(trip)
                                        } label: {
                                            tripRow(trip)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(vehicle.vehicle.displayLabel)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fermer") { dismiss() }
                }
            }
        }
    }

    private func tripRow(_ trip: AdminVehicleTripHistoryRow) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    RouteLineBadge(label: trip.lineLabel, routeColor: trip.routeColor)
                    Text(trip.statusLabel)
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                        .foregroundStyle(.secondary)
                }
                if let headsign = trip.tripHeadsign, !headsign.isEmpty {
                    Text(AdminVehicleMonitoringAPI.tripDestinationLabel(headsign))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(
                    AdminVehicleMonitoringAPI.formatTripTimeRange(
                        start: trip.startedAt,
                        end: trip.endedAt,
                        durationMinutes: trip.durationMinutes,
                        isActive: trip.status?.lowercased() == "active"
                    )
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "map")
                .foregroundStyle(.secondary)
        }
    }
}
