import SwiftUI

// MARK: - ViewModel

@MainActor
final class AdminSpecialScheduleViewModel: ObservableObject {
    @Published var networks: [BusNetwork] = []
    @Published var routes: [AdminRouteOption] = []
    @Published var directions: [RouteDirection] = []
    @Published var routeStops: [RouteStopItem] = []
    @Published var shapes: [String] = []
    @Published var scheduleData = SpecialScheduleData(schedules: [], stops: [])

    @Published var selectedNetworkId = ""
    @Published var selectedRouteId = ""
    @Published var selectedDirectionId: Int?
    @Published var scheduleDate = Date()
    @Published var selectedShapeId = ""
    @Published var tripHeadsign = ""
    @Published var tripShortName = ""
    @Published var activeStops: [RouteStopItem] = []
    @Published var stopTimes: [String: String] = [:]
    @Published var editingTrip: SpecialTripRecord?

    @Published var tripPendingDelete: SpecialTripRecord?
    @Published var isLoading = false
    @Published var actionLoading = false
    @Published var errorMessage: String?
    @Published var successMessage: String?

    func reloadNetworks() async {
        networks = (try? await AdminTripsAPI.loadNetworks()) ?? []
    }

    func onNetworkChanged() async {
        selectedRouteId = ""
        selectedDirectionId = nil
        routes = []
        directions = []
        resetFormState()
        guard !selectedNetworkId.isEmpty else { return }
        routes = (try? await AdminTripsAPI.loadRoutes(networkId: selectedNetworkId)) ?? []
    }

    func onRouteChanged() async {
        selectedDirectionId = nil
        directions = []
        resetFormState(keepTripFields: false)
        guard !selectedRouteId.isEmpty else { return }
        directions = (try? await AdminTripsAPI.loadDirections(
            networkId: selectedNetworkId,
            routeId: selectedRouteId
        )) ?? []
    }

    func onDirectionChanged() async {
        resetFormState(keepTripFields: false)
        guard let directionId = selectedDirectionId else { return }
        isLoading = true
        defer { isLoading = false }
        async let stopsTask = AdminSpecialScheduleAPI.loadStops(
            networkId: selectedNetworkId,
            routeId: selectedRouteId,
            directionId: directionId
        )
        async let shapesTask = AdminSpecialScheduleAPI.loadShapeIds(
            networkId: selectedNetworkId,
            routeId: selectedRouteId,
            directionId: directionId
        )
        routeStops = (try? await stopsTask) ?? []
        shapes = (try? await shapesTask) ?? []
        activeStops = routeStops
        if shapes.count == 1 {
            selectedShapeId = shapes[0]
        }
        await reloadSchedules()
    }

    func reloadSchedules() async {
        guard !selectedNetworkId.isEmpty,
              !selectedRouteId.isEmpty,
              let directionId = selectedDirectionId else {
            scheduleData = SpecialScheduleData(schedules: [], stops: [])
            return
        }
        isLoading = true
        defer { isLoading = false }
        scheduleData = (try? await AdminSpecialScheduleAPI.loadSchedules(
            networkId: selectedNetworkId,
            routeId: selectedRouteId,
            directionId: directionId,
            date: scheduleDate
        )) ?? SpecialScheduleData(schedules: [], stops: [])
    }

    func beginEdit(_ trip: SpecialTripRecord) {
        editingTrip = trip
        selectedShapeId = trip.shapeId ?? ""
        tripHeadsign = trip.tripHeadsign ?? ""
        tripShortName = trip.tripShortName ?? ""
        var times: [String: String] = [:]
        for st in trip.stopTimes {
            times[st.stopId] = formatTimeForInput(st.departureTime)
        }
        stopTimes = times
        let ordered = trip.stopTimes.compactMap { st in
            scheduleData.stops.first { $0.stopId == st.stopId }
                ?? routeStops.first { $0.stopId == st.stopId }
                ?? RouteStopItem(stopId: st.stopId, stopName: st.stopName ?? st.stopId)
        }
        activeStops = ordered.isEmpty ? routeStops : ordered
    }

    func cancelEdit() {
        editingTrip = nil
        resetFormState(keepTripFields: false)
        activeStops = routeStops
    }

    func saveSchedule() async {
        guard !selectedNetworkId.isEmpty,
              !selectedRouteId.isEmpty,
              let directionId = selectedDirectionId,
              !selectedShapeId.isEmpty,
              !tripHeadsign.trimmingCharacters(in: .whitespaces).isEmpty else {
            errorMessage = "Remplissez réseau, ligne, direction, tracé et destination."
            return
        }

        let filled = activeStops.compactMap { stop -> (String, String)? in
            guard let time = stopTimes[stop.stopId]?.trimmingCharacters(in: .whitespaces),
                  !time.isEmpty else { return nil }
            return (stop.stopId, time)
        }
        guard !filled.isEmpty else {
            errorMessage = "Renseignez au moins un horaire."
            return
        }

        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }

        do {
            let response: AdminRpcSuccessResponse
            if let editingTrip {
                response = try await AdminSpecialScheduleAPI.updateSpecialTrip(
                    networkId: selectedNetworkId,
                    tripId: editingTrip.tripId,
                    headsign: tripHeadsign,
                    shapeId: selectedShapeId,
                    shortName: tripShortName,
                    stopTimes: filled
                )
            } else {
                response = try await AdminSpecialScheduleAPI.createSpecialTrip(
                    networkId: selectedNetworkId,
                    routeId: selectedRouteId,
                    directionId: directionId,
                    headsign: tripHeadsign,
                    date: scheduleDate,
                    shapeId: selectedShapeId,
                    shortName: tripShortName,
                    stopTimes: filled
                )
            }

            if response.success == true {
                successMessage = editingTrip != nil
                    ? "Horaire mis à jour."
                    : "Horaire spécial créé (\(response.tripId ?? ""))."
                cancelEdit()
                await reloadSchedules()
            } else {
                errorMessage = response.error ?? "Erreur lors de l'enregistrement."
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteTrip(_ trip: SpecialTripRecord) async {
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            let response = try await AdminSpecialScheduleAPI.deleteSpecialTrip(
                networkId: selectedNetworkId,
                tripId: trip.tripId
            )
            if response.success == true {
                successMessage = "Voyage supprimé."
                if editingTrip?.tripId == trip.tripId {
                    cancelEdit()
                }
                await reloadSchedules()
            } else {
                errorMessage = response.error ?? "Erreur lors de la suppression."
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func moveStops(from source: IndexSet, to destination: Int) {
        activeStops.move(fromOffsets: source, toOffset: destination)
    }

    private func resetFormState(keepTripFields: Bool = true) {
        routeStops = []
        shapes = []
        activeStops = []
        stopTimes = [:]
        if !keepTripFields {
            selectedShapeId = ""
            tripHeadsign = ""
            tripShortName = ""
            editingTrip = nil
        }
    }

    private func formatTimeForInput(_ value: String) -> String {
        let parts = value.split(separator: ":").map(String.init)
        guard parts.count >= 2 else { return value }
        return "\(parts[0]):\(parts[1])"
    }
}

// MARK: - Vue

struct AdminSpecialScheduleView: View {
    @StateObject private var vm = AdminSpecialScheduleViewModel()

    var body: some View {
        Group {
            if vm.isLoading && vm.networks.isEmpty {
                ProgressView("Chargement…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content
            }
        }
        .navigationTitle("Horaires spéciaux")
        .navigationBarTitleDisplayMode(.inline)
        .task { await vm.reloadNetworks() }
        .alert("Supprimer ce voyage ?", isPresented: Binding(
            get: { vm.tripPendingDelete != nil },
            set: { if !$0 { vm.tripPendingDelete = nil } }
        )) {
            Button("Supprimer", role: .destructive) {
                if let trip = vm.tripPendingDelete {
                    Task { await vm.deleteTrip(trip) }
                }
            }
            Button("Annuler", role: .cancel) { vm.tripPendingDelete = nil }
        } message: {
            if let trip = vm.tripPendingDelete {
                Text(trip.tripId)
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
        .overlay {
            if vm.actionLoading {
                ProgressView()
            }
        }
    }

    private var successBinding: Binding<Bool> {
        Binding(get: { vm.successMessage != nil }, set: { if !$0 { vm.successMessage = nil } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { vm.errorMessage != nil }, set: { if !$0 { vm.errorMessage = nil } })
    }

    private var content: some View {
        List {
            Section("Sélection") {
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
                            Text(direction.displayName).tag(direction.directionId)
                        }
                    }
                    .onChange(of: vm.selectedDirectionId) { _ in Task { await vm.onDirectionChanged() } }
                }

                if vm.selectedDirectionId != nil {
                    DatePicker("Date", selection: $vm.scheduleDate, displayedComponents: .date)
                        .onChange(of: vm.scheduleDate) { _ in Task { await vm.reloadSchedules() } }
                }
            }

            if !vm.scheduleData.schedules.isEmpty {
                Section("Horaires existants (\(vm.scheduleData.schedules.count))") {
                    ForEach(vm.scheduleData.schedules) { schedule in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(schedule.tripHeadsign ?? schedule.tripId)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Button("Modifier") { vm.beginEdit(schedule) }
                                    .font(.caption)
                                Button("Supprimer", role: .destructive) {
                                    vm.tripPendingDelete = schedule
                                }
                                .font(.caption)
                            }
                            Text(schedule.tripId)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                            if let first = schedule.stopTimes.first {
                                Text("Départ \(formatTimeForDisplay(first.departureTime))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            } else if vm.selectedDirectionId != nil && !vm.isLoading {
                Section {
                    Text("Aucun horaire pour cette date.")
                        .foregroundStyle(.secondary)
                }
            }

            if vm.selectedDirectionId != nil {
                Section(vm.editingTrip != nil ? "Modifier l'horaire" : "Nouvel horaire") {
                    if !vm.shapes.isEmpty {
                        Picker("Tracé", selection: $vm.selectedShapeId) {
                            Text("Choisir…").tag("")
                            ForEach(vm.shapes, id: \.self) { shape in
                                Text(shape).tag(shape)
                            }
                        }
                    }

                    TextField("Destination (headsign)", text: $vm.tripHeadsign)
                    TextField("Nom court (optionnel)", text: $vm.tripShortName)
                }

                if !vm.activeStops.isEmpty {
                    Section("Arrêts et horaires") {
                        ForEach(vm.activeStops) { stop in
                            HStack {
                                Image(systemName: "line.3.horizontal")
                                    .foregroundStyle(.secondary)
                                Text(stop.stopName)
                                    .font(.subheadline)
                                Spacer()
                                TextField("HH:MM", text: Binding(
                                    get: { vm.stopTimes[stop.stopId] ?? "" },
                                    set: { vm.stopTimes[stop.stopId] = $0 }
                                ))
                                .keyboardType(.numbersAndPunctuation)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 72)
                            }
                        }
                        .onMove(perform: vm.moveStops)
                    }
                }

                if vm.selectedDirectionId != nil && !vm.activeStops.isEmpty {
                    Section {
                        Button(vm.editingTrip != nil ? "Enregistrer les modifications" : "Enregistrer l'horaire") {
                            Task { await vm.saveSchedule() }
                        }
                        .disabled(vm.selectedShapeId.isEmpty || vm.tripHeadsign.isEmpty)

                        if vm.editingTrip != nil {
                            Button("Annuler la modification", role: .cancel) {
                                vm.cancelEdit()
                            }
                        }
                    }
                }
            }
        }
        .toolbar {
            if vm.selectedDirectionId != nil && !vm.activeStops.isEmpty {
                EditButton()
            }
        }
    }

    private func formatTimeForDisplay(_ value: String) -> String {
        let parts = value.split(separator: ":").map(String.init)
        guard parts.count >= 2 else { return value }
        return "\(parts[0]):\(parts[1])"
    }
}
