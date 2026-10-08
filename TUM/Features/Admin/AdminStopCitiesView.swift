import SwiftUI

// MARK: - ViewModel

@MainActor
final class AdminStopCitiesViewModel: ObservableObject {
    @Published var networks: [BusNetwork] = []
    @Published var selectedNetworkId = ""
    @Published var stats: StopCityStatsSummary?
    @Published var remainingCount = 0
    @Published var stops: [StopWithCity] = []
    @Published var totalStops = 0
    @Published var currentPage = 1

    @Published var editingStopId: String?
    @Published var editingCity = ""
    @Published var regeneratingStopId: String?
    @Published var showResetConfirm = false

    @Published var isLoading = false
    @Published var actionLoading = false
    @Published var generating = false
    @Published var generationProgress: Double = 0
    @Published var generationStatus = ""
    @Published var errorMessage: String?
    @Published var successMessage: String?

    var totalPages: Int {
        max(1, Int(ceil(Double(totalStops) / Double(AdminStopCitiesAPI.pageSize))))
    }

    func reloadNetworks() async {
        isLoading = true
        defer { isLoading = false }
        networks = (try? await AdminTripsAPI.loadNetworks()) ?? []
        if selectedNetworkId.isEmpty, let first = networks.first {
            selectedNetworkId = first.networkId
        }
    }

    func reloadAll() async {
        guard !selectedNetworkId.isEmpty else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            async let statsTask = AdminStopCitiesAPI.loadStats(networkId: selectedNetworkId)
            async let remainingTask = AdminStopCitiesAPI.loadRemainingCount(networkId: selectedNetworkId)
            async let stopsTask = AdminStopCitiesAPI.loadStops(networkId: selectedNetworkId, page: currentPage)
            let statsResult = try await statsTask
            stats = statsResult.summary
            remainingCount = try await remainingTask
            let stopsResult = try await stopsTask
            stops = stopsResult.stops
            totalStops = stopsResult.total
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func generateCities() async {
        guard !selectedNetworkId.isEmpty else { return }
        generating = true
        generationProgress = 0
        generationStatus = "Initialisation…"
        errorMessage = nil
        defer { generating = false }

        do {
            let initialRemaining = try await AdminStopCitiesAPI.loadRemainingCount(networkId: selectedNetworkId)
            guard initialRemaining > 0 else {
                successMessage = "Aucun arrêt à traiter."
                return
            }

            var processed = 0
            while processed < initialRemaining {
                generationStatus = "Génération… \(processed)/\(initialRemaining)"
                generationProgress = Double(processed) / Double(initialRemaining)

                let batch = try await AdminStopCitiesAPI.generateCitiesBatch(networkId: selectedNetworkId)
                let updated = batch.updatedCount ?? 0
                if updated == 0 { break }
                processed += updated
            }

            generationProgress = 1
            generationStatus = "Terminé"
            successMessage = "Génération terminée."
            await reloadAll()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func resetCities() async {
        guard !selectedNetworkId.isEmpty else { return }
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            let result = try await AdminStopCitiesAPI.resetCities(networkId: selectedNetworkId)
            successMessage = result.message ?? "Villes réinitialisées."
            currentPage = 1
            await reloadAll()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func startEditing(_ stop: StopWithCity) {
        editingStopId = stop.stopId
        editingCity = stop.city ?? ""
    }

    func cancelEditing() {
        editingStopId = nil
        editingCity = ""
    }

    func saveEditing(stopId: String) async {
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminStopCitiesAPI.updateStopCity(
                networkId: selectedNetworkId,
                stopId: stopId,
                city: editingCity.trimmingCharacters(in: .whitespaces)
            )
            successMessage = "Ville mise à jour."
            cancelEditing()
            await reloadAll()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func regenerateCity(for stop: StopWithCity) async {
        regeneratingStopId = stop.stopId
        errorMessage = nil
        defer { regeneratingStopId = nil }
        do {
            let result = try await AdminStopCitiesAPI.regenerateStopCity(
                networkId: selectedNetworkId,
                stopId: stop.stopId
            )
            if result.success == true {
                successMessage = "Ville régénérée : \(result.newCity ?? "OK")"
                await reloadAll()
            } else {
                errorMessage = result.error ?? "Impossible de déterminer la ville."
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Vue

struct AdminStopCitiesView: View {
    @StateObject private var vm = AdminStopCitiesViewModel()

    var body: some View {
        Group {
            if vm.isLoading && vm.networks.isEmpty {
                ProgressView("Chargement…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content
            }
        }
        .navigationTitle("Villes des arrêts")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await vm.reloadNetworks()
            await vm.reloadAll()
        }
        .refreshable { await vm.reloadAll() }
        .alert("Réinitialiser les villes ?", isPresented: $vm.showResetConfirm) {
            Button("Réinitialiser", role: .destructive) {
                Task { await vm.resetCities() }
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Toutes les villes de ce réseau seront effacées.")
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
            Section("Réseau") {
                Picker("Réseau", selection: $vm.selectedNetworkId) {
                    Text("Choisir…").tag("")
                    ForEach(vm.networks) { network in
                        Text(network.networkName).tag(network.networkId)
                    }
                }
                .onChange(of: vm.selectedNetworkId) { _ in
                    vm.currentPage = 1
                    Task { await vm.reloadAll() }
                }

                HStack {
                    Button {
                        Task { await vm.generateCities() }
                    } label: {
                        Label(
                            vm.remainingCount > 0 ? "Générer (\(vm.remainingCount))" : "Générer",
                            systemImage: "play.fill"
                        )
                    }
                    .disabled(vm.selectedNetworkId.isEmpty || vm.generating)

                    Button(role: .destructive) {
                        vm.showResetConfirm = true
                    } label: {
                        Label("Réinitialiser", systemImage: "arrow.counterclockwise")
                    }
                    .disabled(vm.selectedNetworkId.isEmpty || vm.actionLoading)
                }
            }

            if vm.generating {
                Section("Progression") {
                    ProgressView(value: vm.generationProgress)
                    Text(vm.generationStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let stats = vm.stats {
                Section("Statistiques") {
                    LabeledContent("Arrêts totaux", value: "\(stats.totalStops ?? 0)")
                    LabeledContent("Avec ville", value: "\(stats.stopsWithCity ?? 0)")
                    LabeledContent("Sans ville", value: "\(stats.stopsWithoutCity ?? 0)")
                    LabeledContent("Restants", value: "\(vm.remainingCount)")
                    if let total = stats.totalStops, total > 0, let withCity = stats.stopsWithCity {
                        LabeledContent("Complétude", value: "\(Int((Double(withCity) / Double(total)) * 100)) %")
                    }
                }
            }

            Section("Arrêts (\(vm.totalStops))") {
                if vm.stops.isEmpty {
                    Text("Aucun arrêt.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(vm.stops) { stop in
                        stopRow(stop)
                    }
                }

                if vm.totalPages > 1 {
                    HStack {
                        Button("Précédent") {
                            vm.currentPage = max(1, vm.currentPage - 1)
                            Task { await vm.reloadAll() }
                        }
                        .disabled(vm.currentPage <= 1)

                        Spacer()
                        Text("Page \(vm.currentPage)/\(vm.totalPages)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()

                        Button("Suivant") {
                            vm.currentPage = min(vm.totalPages, vm.currentPage + 1)
                            Task { await vm.reloadAll() }
                        }
                        .disabled(vm.currentPage >= vm.totalPages)
                    }
                }
            }
        }
        .overlay {
            if vm.actionLoading {
                ProgressView()
            }
        }
    }

    @ViewBuilder
    private func stopRow(_ stop: StopWithCity) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(stop.stopName ?? stop.stopId)
                .font(.subheadline.weight(.semibold))
            Text("ID: \(stop.stopId)")
                .font(.caption2)
                .foregroundStyle(.secondary)
            if let lat = stop.stopLat, let lon = stop.stopLon {
                Text(String(format: "%.5f, %.5f", lat, lon))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if vm.editingStopId == stop.stopId {
                TextField("Ville", text: $vm.editingCity)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Button("Enregistrer") {
                        Task { await vm.saveEditing(stopId: stop.stopId) }
                    }
                    .font(.caption)
                    Button("Annuler") { vm.cancelEditing() }
                        .font(.caption)
                }
            } else {
                HStack {
                    if let city = stop.city, !city.isEmpty {
                        Label(city, systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    } else {
                        Label("Ville manquante", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    Spacer()
                    Button {
                        vm.startEditing(stop)
                    } label: {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(.borderless)

                    Button {
                        Task { await vm.regenerateCity(for: stop) }
                    } label: {
                        if vm.regeneratingStopId == stop.stopId {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(vm.regeneratingStopId == stop.stopId)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
