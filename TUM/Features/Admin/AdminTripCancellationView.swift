import SwiftUI

// MARK: - ViewModel

@MainActor
final class AdminTripCancellationViewModel: ObservableObject {
    @Published var networks: [BusNetwork] = []
    @Published var routes: [AdminRouteOption] = []
    @Published var directions: [RouteDirection] = []
    @Published var trips: [AvailableTrip] = []
    @Published var cancelledTrips: [CancelledTripRecord] = []

    @Published var selectedNetworkId = ""
    @Published var selectedRouteId = ""
    @Published var selectedDirectionId: Int?
    @Published var selectedDate = Date()
    @Published var selectedReason = TripAdminReasons.cancellationAndDelay[0]
    @Published var selectedTripIds: Set<String> = []

    @Published var isLoading = false
    @Published var actionLoading = false
    @Published var loadingCityway = false
    @Published var showCitywaySheet = false
    @Published var citywayItems: [AdminCitywayImportItem] = []
    @Published var selectedCitywayIds: Set<String> = []
    @Published var tripIdSearch = ""
    @Published var tripSearchResults: [TripSearchPick] = []
    @Published var selectedSearchTrip: TripSearchPick?
    @Published var errorMessage: String?
    @Published var successMessage: String?

    var selectedNetwork: BusNetwork? {
        networks.first { $0.networkId == selectedNetworkId }
    }

    var cancellableTrips: [AvailableTrip] {
        let cancelled = Set(cancelledTrips.map(\.tripId))
        return trips.filter { !cancelled.contains($0.tripId) }
    }

    func reloadNetworks() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            networks = try await AdminTripsAPI.loadNetworks()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func onNetworkChanged() async {
        selectedRouteId = ""
        selectedDirectionId = nil
        routes = []
        directions = []
        trips = []
        selectedTripIds = []
        guard !selectedNetworkId.isEmpty else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            routes = try await AdminTripsAPI.loadRoutes(networkId: selectedNetworkId)
            await reloadCancelled()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func onRouteChanged() async {
        selectedDirectionId = nil
        directions = []
        trips = []
        selectedTripIds = []
        guard !selectedRouteId.isEmpty else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            directions = try await AdminTripsAPI.loadDirections(
                networkId: selectedNetworkId,
                routeId: selectedRouteId
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func reloadTrips() async {
        guard !selectedNetworkId.isEmpty,
              !selectedRouteId.isEmpty,
              let directionId = selectedDirectionId else {
            trips = []
            return
        }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            async let tripsTask = AdminTripsAPI.loadAvailableTrips(
                networkId: selectedNetworkId,
                routeId: selectedRouteId,
                directionId: directionId,
                date: selectedDate
            )
            async let cancelledTask = AdminTripsAPI.loadCancelledTrips(
                networkId: selectedNetworkId,
                date: selectedDate
            )
            trips = try await tripsTask
            cancelledTrips = try await cancelledTask
            selectedTripIds = selectedTripIds.intersection(Set(cancellableTrips.map(\.tripId)))
        } catch {
            errorMessage = error.localizedDescription
            trips = []
        }
    }

    func reloadCancelled() async {
        guard !selectedNetworkId.isEmpty else {
            cancelledTrips = []
            return
        }
        cancelledTrips = (try? await AdminTripsAPI.loadCancelledTrips(
            networkId: selectedNetworkId,
            date: selectedDate
        )) ?? []
    }

    func cancelSelected() async {
        guard !selectedTripIds.isEmpty else {
            errorMessage = "Sélectionnez au moins un voyage."
            return
        }
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminTripsAPI.markTripsCancelled(
                networkId: selectedNetworkId,
                tripIds: Array(selectedTripIds),
                date: selectedDate,
                reason: selectedReason
            )
            successMessage = "\(selectedTripIds.count) voyage(s) supprimé(s)."
            selectedTripIds = []
            await reloadTrips()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func restore(_ record: CancelledTripRecord) async {
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminTripsAPI.restoreCancelledTrip(id: record.id)
            successMessage = "Voyage \(record.tripId) restauré."
            await reloadTrips()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func restoreAll() async {
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminTripsAPI.restoreAllCancelledTrips(
                networkId: selectedNetworkId,
                date: selectedDate
            )
            successMessage = "Tous les voyages restaurés."
            await reloadTrips()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func loadCitywayDisruptions() async {
        loadingCityway = true
        errorMessage = nil
        defer { loadingCityway = false }
        do {
            if networks.isEmpty {
                networks = try await AdminTripsAPI.loadNetworks()
            }
            let parsed = try await AdminCitywayDisruptionAPI.fetchParsedDisruptions()
            let build = await AdminCitywayDisruptionAPI.buildImportItems(
                parsed: parsed,
                for: selectedDate,
                networks: networks
            )
            citywayItems = build.items
            selectedCitywayIds = []
            showCitywaySheet = true
            if citywayItems.isEmpty {
                errorMessage =
                    "Aucune perturbation importable pour cette date (\(build.dateFilteredCount)/\(build.parsedCount) avec course reconnue — déjà traitées, ligne non trouvée en base, ou date différente."
            } else {
                successMessage =
                    "\(citywayItems.count) perturbation(s) à importer (\(build.dateFilteredCount) pour la date, \(build.parsedCount) courses extraites de l’API)."
            }
        } catch {
            errorMessage = "Erreur Cityway : \(error.localizedDescription)"
        }
    }

    func importSelectedCityway() async {
        let selected = citywayItems.filter { selectedCitywayIds.contains($0.uniqueId) }
        guard !selected.isEmpty else {
            errorMessage = "Sélectionnez au moins une perturbation."
            return
        }
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            let result = try await AdminCitywayDisruptionAPI.importItems(selected)
            var parts: [String] = []
            if result.cancelled > 0 { parts.append("\(result.cancelled) voyage(s) supprimé(s)") }
            if result.delayed > 0 { parts.append("\(result.delayed) voyage(s) retardé(s)") }
            successMessage = (parts.joined(separator: ", ") + " depuis l'API Cityway.")
            showCitywaySheet = false
            selectedCitywayIds = []
            citywayItems = []
            if let networkId = selected.first?.networkId, !networkId.isEmpty {
                selectedNetworkId = networkId
                await reloadCancelled()
            }
            if !selectedNetworkId.isEmpty,
               !selectedRouteId.isEmpty,
               selectedDirectionId != nil {
                await reloadTrips()
            }
        } catch {
            if (error as? SupabaseError)?.httpStatusCode == 403 {
                errorMessage = "Permission refusée (admin.trips.manage ou modtools requis)."
            } else {
                errorMessage = "Erreur import : \(error.localizedDescription)"
            }
        }
    }

    func toggleCitywaySelection(_ item: AdminCitywayImportItem) {
        if selectedCitywayIds.contains(item.uniqueId) {
            selectedCitywayIds.remove(item.uniqueId)
        } else {
            selectedCitywayIds.insert(item.uniqueId)
        }
    }

    func searchByTripId() async {
        let query = tripIdSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            errorMessage = "Veuillez entrer un numéro de course."
            return
        }
        isLoading = true
        errorMessage = nil
        successMessage = nil
        tripSearchResults = []
        selectedSearchTrip = nil
        defer { isLoading = false }

        do {
            if networks.isEmpty {
                networks = try await AdminTripsAPI.loadNetworks()
            }
            let networkNames = Dictionary(uniqueKeysWithValues: networks.map { ($0.networkId, $0.networkName) })
            let rows = try await AdminTripsAPI.searchTrips(byTripId: query)

            guard !rows.isEmpty else {
                errorMessage = "Aucun voyage trouvé avec ce numéro de course."
                return
            }

            var picks: [TripSearchPick] = []
            var alreadyCancelled = 0
            for row in rows {
                if await AdminTripsAPI.isTripCancelledOnDate(
                    networkId: row.networkId,
                    tripId: row.tripId,
                    date: selectedDate
                ) {
                    alreadyCancelled += 1
                    continue
                }
                picks.append(
                    TripSearchPick(
                        networkId: row.networkId,
                        networkName: networkNames[row.networkId] ?? row.networkId,
                        tripId: row.tripId,
                        routeShortName: row.routes?.routeShortName,
                        routeLongName: row.routes?.routeLongName
                    )
                )
            }

            if picks.isEmpty {
                if alreadyCancelled > 0 {
                    errorMessage = "Ce voyage est déjà supprimé pour cette date (\(alreadyCancelled) réseau(x))."
                } else {
                    errorMessage = "Aucun voyage disponible pour cette date."
                }
                return
            }

            tripSearchResults = picks
            if picks.count == 1 {
                selectedSearchTrip = picks[0]
                selectedNetworkId = picks[0].networkId
                await reloadCancelled()
                successMessage = "Voyage trouvé."
            } else {
                successMessage = "\(picks.count) voyages trouvés. Sélectionnez un réseau."
            }
        } catch {
            errorMessage = "Erreur de recherche : \(error.localizedDescription)"
        }
    }

    func selectSearchResult(_ pick: TripSearchPick) async {
        selectedSearchTrip = pick
        selectedNetworkId = pick.networkId
        tripSearchResults = []
        successMessage = "Voyage sélectionné (\(pick.networkName))."
        await reloadCancelled()
    }

    func cancelSearchedTrip() async {
        guard let pick = selectedSearchTrip else {
            errorMessage = "Recherchez et sélectionnez un voyage."
            return
        }
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminTripsAPI.markTripsCancelled(
                networkId: pick.networkId,
                tripIds: [pick.tripId],
                date: selectedDate,
                reason: selectedReason
            )
            successMessage = "Course \(pick.tripId) supprimée (\(pick.networkName)) pour le \(DateFormatter.shortDate.string(from: selectedDate))."
            selectedSearchTrip = nil
            tripIdSearch = ""
            tripSearchResults = []
            selectedNetworkId = pick.networkId
            await reloadCancelled()
            if selectedNetworkId == pick.networkId,
               !selectedRouteId.isEmpty,
               selectedDirectionId != nil {
                await reloadTrips()
            }
        } catch {
            if (error as? SupabaseError)?.httpStatusCode == 403 {
                errorMessage = "Permission refusée pour supprimer ce voyage (admin.trips.manage ou modtools)."
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Vue

struct AdminTripCancellationView: View {
    @StateObject private var vm = AdminTripCancellationViewModel()

    var body: some View {
        Group {
            if vm.isLoading && vm.networks.isEmpty {
                ProgressView("Chargement…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content
            }
        }
        .navigationTitle("Suppression voyages")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await vm.reloadTrips() } } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(vm.selectedNetworkId.isEmpty)
            }
        }
        .sheet(isPresented: $vm.showCitywaySheet) {
            AdminCitywayImportSheet(vm: vm)
        }
        .task {
            await vm.reloadNetworks()
        }
        .refreshable {
            await vm.reloadTrips()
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
        Binding(get: { vm.errorMessage != nil }, set: { if !$0 { vm.errorMessage = nil } })
    }

    private var content: some View {
        List {
            Section {
                DatePicker("Date", selection: $vm.selectedDate, displayedComponents: .date)
                    .onChange(of: vm.selectedDate) { _ in
                        vm.selectedSearchTrip = nil
                        vm.tripSearchResults = []
                        Task { await vm.reloadTrips() }
                    }
            }

            Section("Import API Cityway") {
                Text("Importe les suppressions et retards signalés par l’API Cityway pour la date ci-dessus.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button {
                    Task { await vm.loadCitywayDisruptions() }
                } label: {
                    HStack {
                        Spacer()
                        if vm.loadingCityway {
                            ProgressView()
                                .tint(.white)
                        } else {
                            Label("Import API Cityway", systemImage: "arrow.triangle.2.circlepath")
                                .font(.headline)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)
                .disabled(vm.loadingCityway || vm.actionLoading)
            }

            Section("Recherche par numéro de course") {
                TextField("Numéro de course (trip_id)", text: $vm.tripIdSearch)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button {
                    Task { await vm.searchByTripId() }
                } label: {
                    HStack {
                        Spacer()
                        if vm.isLoading {
                            ProgressView()
                        } else {
                            Text("Rechercher")
                                .fontWeight(.semibold)
                        }
                        Spacer()
                    }
                }
                .disabled(vm.isLoading || vm.tripIdSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Text("Recherche directe sans sélectionner réseau, ligne ou direction.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                if !vm.tripSearchResults.isEmpty {
                    ForEach(vm.tripSearchResults) { pick in
                        Button {
                            Task { await vm.selectSearchResult(pick) }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(pick.networkName)
                                    .font(.subheadline.weight(.semibold))
                                Text("Course \(pick.tripId) · Ligne \(pick.routeLabel)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                if let pick = vm.selectedSearchTrip {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Voyage sélectionné", systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.green)
                        Text("\(pick.networkName) — course \(pick.tripId) · ligne \(pick.routeLabel)")
                            .font(.caption)
                        Button("Supprimer ce voyage") {
                            Task { await vm.cancelSearchedTrip() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .disabled(vm.actionLoading)
                    }
                    .padding(.vertical, 4)
                }
            }

            Section("Filtres (réseau / ligne / direction)") {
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
                    .onChange(of: vm.selectedDirectionId) { _ in Task { await vm.reloadTrips() } }
                }

                Picker("Motif", selection: $vm.selectedReason) {
                    ForEach(TripAdminReasons.cancellationAndDelay, id: \.self) { reason in
                        Text(reason).tag(reason)
                    }
                }
            }

            if !vm.cancellableTrips.isEmpty {
                Section {
                    Button("Tout sélectionner") {
                        vm.selectedTripIds = Set(vm.cancellableTrips.map(\.tripId))
                    }
                    Button("Supprimer la sélection (\(vm.selectedTripIds.count))") {
                        Task { await vm.cancelSelected() }
                    }
                    .disabled(vm.selectedTripIds.isEmpty || vm.actionLoading)
                }

                Section("Voyages disponibles (\(vm.cancellableTrips.count))") {
                    ForEach(vm.cancellableTrips, id: \.tripId) { trip in
                        Button {
                            toggleTrip(trip.tripId)
                        } label: {
                            HStack {
                                Image(systemName: vm.selectedTripIds.contains(trip.tripId) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(vm.selectedTripIds.contains(trip.tripId) ? .blue : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Course \(trip.tripId)")
                                        .font(.subheadline.weight(.medium))
                                    Text("\(trip.formattedDeparture) · \(trip.tripHeadsign ?? "—")")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else if vm.selectedDirectionId != nil {
                Section {
                    Text("Aucun voyage disponible pour cette sélection.")
                        .foregroundStyle(.secondary)
                }
            }

            if !vm.cancelledTrips.isEmpty {
                Section {
                    Button("Tout restaurer (\(vm.cancelledTrips.count))") {
                        Task { await vm.restoreAll() }
                    }
                    .disabled(vm.actionLoading)
                }
                Section("Voyages supprimés (\(vm.cancelledTrips.count))") {
                    ForEach(vm.cancelledTrips) { record in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Course \(record.tripId)")
                                    .font(.subheadline.weight(.medium))
                                if let reason = record.reason, !reason.isEmpty {
                                    Text(reason)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button("Restaurer") {
                                Task { await vm.restore(record) }
                            }
                            .buttonStyle(.bordered)
                            .disabled(vm.actionLoading)
                        }
                    }
                }
            }
        }
    }

    private func toggleTrip(_ tripId: String) {
        if vm.selectedTripIds.contains(tripId) {
            vm.selectedTripIds.remove(tripId)
        } else {
            vm.selectedTripIds.insert(tripId)
        }
    }
}

// MARK: - Import Cityway

private struct AdminCitywayImportSheet: View {
    @ObservedObject var vm: AdminTripCancellationViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if vm.citywayItems.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("Aucune perturbation")
                            .font(.headline)
                        Text("Rien à importer pour le \(formattedDate).")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding()
                } else {
                    List {
                        Section {
                            Text("Sélectionnez les perturbations à importer. Chaque ligne correspond à une course dans un réseau.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Section("Perturbations (\(vm.citywayItems.count))") {
                            ForEach(vm.citywayItems) { item in
                                Button {
                                    vm.toggleCitywaySelection(item)
                                } label: {
                                    AdminCitywayImportRow(
                                        item: item,
                                        isSelected: vm.selectedCitywayIds.contains(item.uniqueId)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Import API Cityway")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") {
                        vm.showCitywaySheet = false
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await vm.importSelectedCityway() }
                    } label: {
                        if vm.actionLoading {
                            ProgressView()
                        } else {
                            Text("Importer (\(vm.selectedCitywayIds.count))")
                        }
                    }
                    .disabled(vm.selectedCitywayIds.isEmpty || vm.actionLoading)
                }
            }
            .disabled(vm.actionLoading)
        }
    }

    private var formattedDate: String {
        DateFormatter.displayDate.string(from: vm.selectedDate)
    }
}

private struct AdminCitywayImportRow: View {
    let item: AdminCitywayImportItem
    let isSelected: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isSelected ? .blue : .secondary)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    if let line = item.routeShortName, !line.isEmpty {
                        Text("Ligne \(line)")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(routeBadgeBackground)
                            .foregroundStyle(routeBadgeForeground)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    } else if let apiLine = item.parsed.lineNumber {
                        Text("Ligne \(apiLine)")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.blue.opacity(0.15))
                            .foregroundStyle(.blue)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    Text("Course \(item.parsed.tripId)")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.red.opacity(0.12))
                        .foregroundStyle(.red)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    if item.parsed.isDelay {
                        Text("Retard \(item.parsed.delayMinutes ?? 10) min")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.orange)
                    } else {
                        Text("Suppression")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.red)
                    }
                }

                Text(item.parsed.title)
                    .font(.subheadline.weight(.medium))
                    .multilineTextAlignment(.leading)

                if let description = item.parsed.description, !description.isEmpty {
                    Text(OiseMobDisruptionFormatting.stripHTML(description))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }

                HStack(spacing: 8) {
                    Label(item.networkName, systemImage: "checkmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(.green)
                    Text(item.parsed.reason)
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.12))
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var routeBadgeBackground: Color {
        Color(hex: item.routeColor ?? "808080") ?? .gray
    }

    private var routeBadgeForeground: Color {
        Color(hex: item.routeTextColor ?? "FFFFFF") ?? .white
    }
}
