import SwiftUI

// MARK: - ViewModel

@MainActor
final class AdminStopSuppressionViewModel: ObservableObject {
    @Published var networks: [BusNetwork] = []
    @Published var routes: [AdminRouteOption] = []
    @Published var directions: [RouteDirection] = []
    @Published var trips: [AvailableTrip] = []
    @Published var stops: [AdminTripStopRow] = []
    @Published var suppressions: [GroupedStopSuppression] = []

    @Published var listDate = Date()
    @Published var selectedNetworkId = ""
    @Published var selectedRouteId = ""
    @Published var selectedDirectionId: Int?
    @Published var serviceDate = Date()
    @Published var selectedTripIds: Set<String> = []
    @Published var selectedStopIds: Set<String> = []
    @Published var form = StopSuppressionCreateForm()
    @Published var showForm = false

    @Published var isLoading = false
    @Published var actionLoading = false
    @Published var errorMessage: String?
    @Published var successMessage: String?
    @Published var suppressionPendingDelete: GroupedStopSuppression?

    var uniqueStops: [AdminTripStopRow] {
        var seen = Set<String>()
        return stops
            .filter { seen.insert($0.stopId).inserted }
            .sorted { ($0.stopSequence ?? 0) < ($1.stopSequence ?? 0) }
    }

    func reloadNetworks() async {
        isLoading = true
        defer { isLoading = false }
        networks = (try? await AdminTripsAPI.loadNetworks()) ?? []
    }

    func reloadSuppressions() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            suppressions = try await AdminStopSuppressionAPI.loadSuppressions(for: listDate)
        } catch {
            errorMessage = error.localizedDescription
            suppressions = []
        }
    }

    func onNetworkChanged() async {
        selectedRouteId = ""
        selectedDirectionId = nil
        routes = []
        directions = []
        trips = []
        stops = []
        selectedTripIds = []
        selectedStopIds = []
        guard !selectedNetworkId.isEmpty else { return }
        routes = (try? await AdminTripsAPI.loadRoutes(networkId: selectedNetworkId)) ?? []
    }

    func onRouteChanged() async {
        selectedDirectionId = nil
        directions = []
        trips = []
        stops = []
        selectedTripIds = []
        selectedStopIds = []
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
    }

    func onTripToggled(_ tripId: String, selected: Bool) async {
        if selected {
            selectedTripIds.insert(tripId)
            let loaded = (try? await AdminTripsAPI.loadStopsForTrip(
                networkId: selectedNetworkId,
                tripId: tripId
            )) ?? []
            stops.append(contentsOf: loaded)
        } else {
            selectedTripIds.remove(tripId)
            stops.removeAll { $0.tripId == tripId }
            selectedStopIds = selectedStopIds.filter { stopId in
                stops.contains { $0.stopId == stopId }
            }
        }
    }

    func toggleStop(_ stopId: String) {
        if selectedStopIds.contains(stopId) {
            selectedStopIds.remove(stopId)
        } else {
            selectedStopIds.insert(stopId)
        }
    }

    func createSuppressions() async -> Bool {
        let selectedStops = stops.filter { selectedStopIds.contains($0.stopId) }
        guard !selectedStops.isEmpty else {
            errorMessage = "Sélectionnez au moins un arrêt."
            return false
        }
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminStopSuppressionAPI.createSuppressions(
                networkId: selectedNetworkId,
                stops: selectedStops,
                form: form,
                createdBy: AuthStore.shared.currentUser?.id
            )
            successMessage = "Suppressions d'arrêts créées."
            resetForm()
            await reloadSuppressions()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func deleteSuppression(_ item: GroupedStopSuppression) async {
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminStopSuppressionAPI.deleteSuppression(ids: item.recordIds)
            suppressionPendingDelete = nil
            successMessage = "Suppression retirée."
            await reloadSuppressions()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func resetForm() {
        showForm = false
        selectedNetworkId = ""
        selectedRouteId = ""
        selectedDirectionId = nil
        serviceDate = Date()
        selectedTripIds = []
        selectedStopIds = []
        trips = []
        stops = []
        routes = []
        directions = []
        form = StopSuppressionCreateForm()
    }
}

// MARK: - Vue

struct AdminStopSuppressionView: View {
    @StateObject private var vm = AdminStopSuppressionViewModel()

    var body: some View {
        Group {
            if vm.isLoading && vm.networks.isEmpty && vm.suppressions.isEmpty {
                ProgressView("Chargement…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content
            }
        }
        .navigationTitle("Suppression arrêts")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await vm.reloadSuppressions() } } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    vm.showForm = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .task {
            await vm.reloadNetworks()
            await vm.reloadSuppressions()
        }
        .refreshable { await vm.reloadSuppressions() }
        .sheet(isPresented: $vm.showForm) {
            AdminStopSuppressionFormSheet(vm: vm)
        }
        .alert("Supprimer cette suppression ?", isPresented: Binding(
            get: { vm.suppressionPendingDelete != nil },
            set: { if !$0 { vm.suppressionPendingDelete = nil } }
        )) {
            Button("Supprimer", role: .destructive) {
                if let item = vm.suppressionPendingDelete {
                    Task { await vm.deleteSuppression(item) }
                }
            }
            Button("Annuler", role: .cancel) { vm.suppressionPendingDelete = nil }
        } message: {
            if let item = vm.suppressionPendingDelete {
                Text("Voyage \(item.tripId) — \(item.stopNames.joined(separator: ", "))")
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
            Section {
                DatePicker("Date consultée", selection: $vm.listDate, displayedComponents: .date)
                    .onChange(of: vm.listDate) { _ in Task { await vm.reloadSuppressions() } }
            }

            if vm.suppressions.isEmpty {
                Section {
                    Text("Aucune suppression d'arrêt pour cette date.")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section("Suppressions actives (\(vm.suppressions.count))") {
                    ForEach(vm.suppressions) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Voyage \(item.tripId)")
                                .font(.subheadline.weight(.semibold))
                            Text(item.stopNames.joined(separator: ", "))
                                .font(.caption)
                            Text("\(item.dateFrom) → \(item.dateTo) · \(item.reason)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            if let description = item.description, !description.isEmpty {
                                Text(description)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Button("Retirer", role: .destructive) {
                                vm.suppressionPendingDelete = item
                            }
                            .font(.caption)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
    }
}

// MARK: - Formulaire

private struct AdminStopSuppressionFormSheet: View {
    @ObservedObject var vm: AdminStopSuppressionViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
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
                            set: { vm.selectedDirectionId = $0 >= 0 ? $0 : nil }
                        )) {
                            Text("Choisir…").tag(-1)
                            ForEach(vm.directions) { direction in
                                Text(direction.displayName).tag(direction.directionId)
                            }
                        }
                        .onChange(of: vm.selectedDirectionId) { _ in
                            Task { await vm.reloadTrips() }
                        }
                    }

                    DatePicker("Jour de service", selection: $vm.serviceDate, displayedComponents: .date)
                        .onChange(of: vm.serviceDate) { _ in Task { await vm.reloadTrips() } }
                }

                if !vm.trips.isEmpty {
                    Section("Voyages") {
                        ForEach(vm.trips, id: \.tripId) { trip in
                            Toggle(isOn: Binding(
                                get: { vm.selectedTripIds.contains(trip.tripId) },
                                set: { newValue in Task { await vm.onTripToggled(trip.tripId, selected: newValue) } }
                            )) {
                                VStack(alignment: .leading) {
                                    Text("Course \(trip.tripId)")
                                    Text("\(trip.formattedDeparture) · \(trip.tripHeadsign ?? "—")")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                if !vm.uniqueStops.isEmpty {
                    Section("Arrêts à supprimer") {
                        ForEach(vm.uniqueStops) { stop in
                            Toggle(isOn: Binding(
                                get: { vm.selectedStopIds.contains(stop.stopId) },
                                set: { _ in vm.toggleStop(stop.stopId) }
                            )) {
                                Text(stop.stopName ?? stop.stopId)
                                    .font(.subheadline)
                            }
                        }
                    }
                }

                Section("Période & motif") {
                    DatePicker("Du", selection: $vm.form.dateFrom, displayedComponents: .date)
                    DatePicker("Au", selection: $vm.form.dateTo, displayedComponents: .date)
                    Picker("Motif", selection: $vm.form.reason) {
                        ForEach(TripAdminStopReasons.all, id: \.self) { reason in
                            Text(reason).tag(reason)
                        }
                    }
                    TextField("Description (optionnel)", text: $vm.form.description, axis: .vertical)
                        .lineLimit(2...4)
                }

                if let error = vm.errorMessage, vm.showForm {
                    Section {
                        Text(error).foregroundStyle(.red).font(.caption)
                    }
                }
            }
            .navigationTitle("Nouvelle suppression")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") {
                        vm.resetForm()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task {
                            if await vm.createSuppressions() {
                                dismiss()
                            }
                        }
                    } label: {
                        if vm.actionLoading { ProgressView() } else { Text("Créer") }
                    }
                    .disabled(vm.actionLoading)
                }
            }
        }
    }
}
