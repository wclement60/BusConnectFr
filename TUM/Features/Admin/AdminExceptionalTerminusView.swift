import SwiftUI

// MARK: - ViewModel

@MainActor
final class AdminExceptionalTerminusViewModel: ObservableObject {
    @Published var networks: [BusNetwork] = []
    @Published var routes: [AdminRouteOption] = []
    @Published var directions: [RouteDirection] = []
    @Published var trips: [AvailableTrip] = []
    @Published var availableStops: [AdminStopOption] = []
    @Published var items: [ExceptionalTerminusItem] = []

    @Published var listNetworkId = ""
    @Published var listDate = Date()

    @Published var selectedNetworkId = ""
    @Published var selectedRouteId = ""
    @Published var selectedDirectionId: Int?
    @Published var serviceDate = Date()
    @Published var selectedTripIds: Set<String> = []
    @Published var selectedStopId = ""
    @Published var selectedReason = ExceptionalTripReasons.all[0]
    @Published var stopSearch = ""

    @Published var showForm = false
    @Published var editingItem: ExceptionalTerminusItem?
    @Published var itemPendingDelete: ExceptionalTerminusItem?

    @Published var isLoading = false
    @Published var actionLoading = false
    @Published var errorMessage: String?
    @Published var successMessage: String?

    var isEditing: Bool { editingItem != nil }

    func reloadNetworks() async {
        networks = (try? await AdminTripsAPI.loadNetworks()) ?? []
    }

    func reloadList() async {
        guard !listNetworkId.isEmpty else {
            items = []
            return
        }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            items = try await AdminExceptionalTerminusAPI.loadList(
                networkId: listNetworkId,
                date: listDate
            )
        } catch {
            errorMessage = error.localizedDescription
            items = []
        }
    }

    func onNetworkChanged() async {
        selectedRouteId = ""
        selectedDirectionId = nil
        routes = []
        directions = []
        trips = []
        availableStops = []
        selectedTripIds = []
        selectedStopId = ""
        guard !selectedNetworkId.isEmpty else { return }
        routes = (try? await AdminTripsAPI.loadRoutes(networkId: selectedNetworkId)) ?? []
    }

    func onRouteChanged() async {
        selectedDirectionId = nil
        directions = []
        trips = []
        availableStops = []
        selectedTripIds = []
        selectedStopId = ""
        guard !selectedRouteId.isEmpty else { return }
        directions = (try? await AdminTripsAPI.loadDirections(
            networkId: selectedNetworkId,
            routeId: selectedRouteId
        )) ?? []
    }

    func reloadTrips() async {
        guard !selectedNetworkId.isEmpty,
              !selectedRouteId.isEmpty,
              let directionId = selectedDirectionId else {
            trips = []
            return
        }
        isLoading = true
        defer { isLoading = false }
        trips = (try? await AdminTripsAPI.loadAvailableTrips(
            networkId: selectedNetworkId,
            routeId: selectedRouteId,
            directionId: directionId,
            date: serviceDate
        )) ?? []
        selectedTripIds = selectedTripIds.intersection(Set(trips.map(\.tripId)))
    }

    func reloadStops() async {
        guard !selectedNetworkId.isEmpty,
              !selectedRouteId.isEmpty,
              let directionId = selectedDirectionId else {
            availableStops = []
            return
        }
        availableStops = (try? await AdminExceptionalTripsAPI.loadStopsForRoute(
            networkId: selectedNetworkId,
            routeId: selectedRouteId,
            directionId: directionId,
            search: stopSearch
        )) ?? []
    }

    func openCreateForm() {
        editingItem = nil
        selectedNetworkId = listNetworkId
        serviceDate = listDate
        selectedRouteId = ""
        selectedDirectionId = nil
        selectedTripIds = []
        selectedStopId = ""
        selectedReason = ExceptionalTripReasons.all[0]
        stopSearch = ""
        trips = []
        availableStops = []
        showForm = true
        if !selectedNetworkId.isEmpty {
            Task { await onNetworkChanged() }
        }
    }

    func openEditForm(_ item: ExceptionalTerminusItem) {
        editingItem = item
        selectedStopId = item.exceptionalTerminusStopId
        selectedReason = item.reason ?? ExceptionalTripReasons.all[0]
        stopSearch = ""
        showForm = true
    }

    func save() async -> Bool {
        if let editingItem {
            return await update(editingItem)
        }
        return await create()
    }

    private func create() async -> Bool {
        guard !selectedTripIds.isEmpty else {
            errorMessage = "Sélectionnez au moins un voyage."
            return false
        }
        guard !selectedStopId.isEmpty else {
            errorMessage = "Sélectionnez un arrêt terminus exceptionnel."
            return false
        }
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }

        var created = 0
        var skipped = 0
        let userId = AuthStore.shared.currentUser?.id

        for tripId in selectedTripIds {
            do {
                if try await AdminExceptionalTerminusAPI.existingId(
                    networkId: selectedNetworkId,
                    tripId: tripId,
                    date: serviceDate
                ) != nil {
                    skipped += 1
                    continue
                }
                guard let original = try await AdminExceptionalTripsAPI.originalTerminusStop(
                    networkId: selectedNetworkId,
                    tripId: tripId
                ) else {
                    continue
                }
                try await AdminExceptionalTerminusAPI.create(
                    networkId: selectedNetworkId,
                    tripId: tripId,
                    originalStopId: original.stopId,
                    exceptionalStopId: selectedStopId,
                    date: serviceDate,
                    reason: selectedReason,
                    createdBy: userId
                )
                created += 1
            } catch {
                errorMessage = error.localizedDescription
                return false
            }
        }

        if created == 0 {
            errorMessage = skipped > 0
                ? "Aucun terminus créé — \(skipped) déjà existant(s)."
                : "Aucun terminus exceptionnel n'a pu être créé."
            return false
        }

        successMessage = "\(created) terminus exceptionnel(s) créé(s)"
            + (skipped > 0 ? ", \(skipped) déjà existant(s)" : "")
        listNetworkId = selectedNetworkId
        listDate = serviceDate
        await reloadList()
        return true
    }

    private func update(_ item: ExceptionalTerminusItem) async -> Bool {
        guard !selectedStopId.isEmpty else {
            errorMessage = "Sélectionnez un arrêt terminus exceptionnel."
            return false
        }
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminExceptionalTerminusAPI.update(
                id: item.id,
                exceptionalStopId: selectedStopId,
                reason: selectedReason
            )
            successMessage = "Terminus exceptionnel mis à jour."
            await reloadList()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func deactivate(_ item: ExceptionalTerminusItem) async {
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminExceptionalTerminusAPI.deactivate(id: item.id)
            successMessage = "Terminus exceptionnel supprimé."
            await reloadList()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Vue

struct AdminExceptionalTerminusView: View {
    @StateObject private var vm = AdminExceptionalTerminusViewModel()

    var body: some View {
        Group {
            if vm.isLoading && vm.networks.isEmpty {
                ProgressView("Chargement…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content
            }
        }
        .navigationTitle("Terminus exceptionnels")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { vm.openCreateForm() } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .task {
            await vm.reloadNetworks()
            if vm.listNetworkId.isEmpty, let first = vm.networks.first {
                vm.listNetworkId = first.networkId
            }
            await vm.reloadList()
        }
        .refreshable { await vm.reloadList() }
        .sheet(isPresented: $vm.showForm) {
            AdminExceptionalTerminusFormSheet(vm: vm)
        }
        .alert("Supprimer ce terminus exceptionnel ?", isPresented: Binding(
            get: { vm.itemPendingDelete != nil },
            set: { if !$0 { vm.itemPendingDelete = nil } }
        )) {
            Button("Supprimer", role: .destructive) {
                if let item = vm.itemPendingDelete {
                    Task { await vm.deactivate(item) }
                }
            }
            Button("Annuler", role: .cancel) { vm.itemPendingDelete = nil }
        } message: {
            if let item = vm.itemPendingDelete {
                Text("Voyage \(item.tripId) — \(item.exceptionalTerminusName ?? item.exceptionalTerminusStopId)")
            }
        }
        .alert("Succès", isPresented: successBinding) {
            Button("OK", role: .cancel) { vm.successMessage = nil }
        } message: {
            Text(vm.successMessage ?? "")
        }
        .alert("Erreur", isPresented: errorBinding) {
            Button("OK", role: .cancel) { vm.errorMessage = nil }
        } message: {
            Text(vm.errorMessage ?? "")
        }
    }

    private var successBinding: Binding<Bool> {
        Binding(get: { vm.successMessage != nil }, set: { if !$0 { vm.successMessage = nil } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { vm.errorMessage != nil && !vm.showForm }, set: { if !$0 { vm.errorMessage = nil } })
    }

    private var content: some View {
        List {
            Section("Consultation") {
                Picker("Réseau", selection: $vm.listNetworkId) {
                    Text("Choisir…").tag("")
                    ForEach(vm.networks) { network in
                        Text(network.networkName).tag(network.networkId)
                    }
                }
                .onChange(of: vm.listNetworkId) { _ in Task { await vm.reloadList() } }

                DatePicker("Date", selection: $vm.listDate, displayedComponents: .date)
                    .onChange(of: vm.listDate) { _ in Task { await vm.reloadList() } }
            }

            if vm.items.isEmpty {
                Section {
                    Text("Aucun terminus exceptionnel pour cette date.")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section("Actifs (\(vm.items.count))") {
                    ForEach(vm.items) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                if let line = item.routeShortName {
                                    Text("Ligne \(line)")
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.blue.opacity(0.15))
                                        .clipShape(Capsule())
                                }
                                Text(item.tripHeadsign ?? item.tripId)
                                    .font(.subheadline.weight(.semibold))
                            }
                            Label(item.exceptionalTerminusName ?? item.exceptionalTerminusStopId, systemImage: "mappin.circle.fill")
                                .font(.caption)
                            if let original = item.originalTerminusName {
                                Text("Terminus habituel : \(original)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            if let reason = item.reason {
                                Text(reason)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            HStack {
                                Button("Modifier") { vm.openEditForm(item) }
                                    .font(.caption)
                                Spacer()
                                Button("Supprimer", role: .destructive) {
                                    vm.itemPendingDelete = item
                                }
                                .font(.caption)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
    }
}

// MARK: - Formulaire

private struct AdminExceptionalTerminusFormSheet: View {
    @ObservedObject var vm: AdminExceptionalTerminusViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if vm.isEditing {
                    editSection
                } else {
                    createSections
                }
            }
            .navigationTitle(vm.isEditing ? "Modifier le terminus" : "Nouveau terminus")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(vm.isEditing ? "Enregistrer" : "Créer") {
                        Task {
                            if await vm.save() { dismiss() }
                        }
                    }
                    .disabled(vm.actionLoading)
                }
            }
            .overlay {
                if vm.actionLoading {
                    ProgressView()
                }
            }
        }
    }

    private var editSection: some View {
        Group {
            Section("Voyage") {
                if let item = vm.editingItem {
                    Text(item.tripHeadsign ?? item.tripId)
                    if let line = item.routeShortName {
                        Text("Ligne \(line)")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section("Terminus exceptionnel") {
                Picker("Motif", selection: $vm.selectedReason) {
                    ForEach(ExceptionalTripReasons.all, id: \.self) { reason in
                        Text(reason).tag(reason)
                    }
                }
                if let item = vm.editingItem {
                    Picker("Arrêt", selection: $vm.selectedStopId) {
                        Text(item.exceptionalTerminusName ?? item.exceptionalTerminusStopId)
                            .tag(item.exceptionalTerminusStopId)
                    }
                }
            }
        }
    }

    private var createSections: some View {
        Group {
            Section("Réseau & ligne") {
                Picker("Réseau", selection: $vm.selectedNetworkId) {
                    Text("Choisir…").tag("")
                    ForEach(vm.networks) { network in
                        Text(network.networkName).tag(network.networkId)
                    }
                }
                .onChange(of: vm.selectedNetworkId) { _ in Task { await vm.onNetworkChanged() } }

                if !vm.routes.isEmpty {
                    Picker("Ligne", selection: $vm.selectedRouteId) {
                        Text("Choisir…").tag("")
                        ForEach(vm.routes) { route in
                            Text(route.label).tag(route.routeId)
                        }
                    }
                    .onChange(of: vm.selectedRouteId) { _ in Task { await vm.onRouteChanged() } }
                }

                if !vm.directions.isEmpty {
                    Picker("Direction", selection: Binding(
                        get: { vm.selectedDirectionId ?? -1 },
                        set: { vm.selectedDirectionId = $0 == -1 ? nil : $0 }
                    )) {
                        Text("Choisir…").tag(-1)
                        ForEach(vm.directions) { direction in
                            Text(directionLabel(direction))
                                .tag(direction.directionId)
                        }
                    }
                    .onChange(of: vm.selectedDirectionId) { _ in
                        Task {
                            await vm.reloadTrips()
                            await vm.reloadStops()
                        }
                    }
                }

                DatePicker("Date d'application", selection: $vm.serviceDate, displayedComponents: .date)
                    .onChange(of: vm.serviceDate) { _ in Task { await vm.reloadTrips() } }
            }

            if vm.selectedDirectionId != nil {
                Section {
                    Button("Charger les voyages") {
                        Task { await vm.reloadTrips() }
                    }
                }

                if !vm.trips.isEmpty {
                    Section("Voyages (\(vm.selectedTripIds.count)/\(vm.trips.count))") {
                        ForEach(vm.trips, id: \.tripId) { trip in
                            Toggle(isOn: Binding(
                                get: { vm.selectedTripIds.contains(trip.tripId) },
                                set: { selected in
                                    if selected { vm.selectedTripIds.insert(trip.tripId) }
                                    else { vm.selectedTripIds.remove(trip.tripId) }
                                }
                            )) {
                                VStack(alignment: .leading) {
                                    Text(trip.tripHeadsign ?? trip.tripId)
                                        .font(.subheadline)
                                    if let dep = trip.firstDepartureTime {
                                        Text(dep)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            if vm.selectedDirectionId != nil {
                Section("Arrêt terminus exceptionnel") {
                    TextField("Rechercher un arrêt", text: $vm.stopSearch)
                        .onChange(of: vm.stopSearch) { _ in Task { await vm.reloadStops() } }

                    Picker("Arrêt", selection: $vm.selectedStopId) {
                        Text("Choisir…").tag("")
                        ForEach(vm.availableStops) { stop in
                            Text(stop.stopName).tag(stop.stopId)
                        }
                    }

                    Picker("Motif", selection: $vm.selectedReason) {
                        ForEach(ExceptionalTripReasons.all, id: \.self) { reason in
                            Text(reason).tag(reason)
                        }
                    }
                }
            }
        }
    }

    private func directionLabel(_ direction: RouteDirection) -> String {
        let name = direction.displayName
        return name.isEmpty ? "Direction \(direction.directionId)" : name
    }
}
