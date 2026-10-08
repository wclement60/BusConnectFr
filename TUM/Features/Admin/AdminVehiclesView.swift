import SwiftUI

// MARK: - ViewModel

@MainActor
final class AdminVehiclesViewModel: ObservableObject {
    enum ViewMode {
        case regions
        case networks
        case vehicles
    }

    @Published var viewMode: ViewMode = .regions
    @Published var loading = true
    @Published var actionLoading = false
    @Published var errorMessage: String?

    @Published var networks: [AdminVehicleNetworkInfo] = []
    @Published var regions: [String] = []
    @Published var selectedRegion: String?
    @Published var selectedNetwork: AdminVehicleNetworkInfo?
    @Published var vehicleCounts: [String: Int] = [:]

    @Published var vehicles: [AdminVehicleRecord] = []
    @Published var totalVehicles = 0
    @Published var currentPage = 1
    @Published var searchTerm = ""
    @Published var sortOrder: AdminVehicleSortOrder = .newest
    @Published var selectedRowIds: Set<String> = []

    @Published var showVehicleForm = false
    @Published var showMultiIdsForm = false
    @Published var showMultiNetworksForm = false
    @Published var showBulkEdit = false
    @Published var form = AdminVehicleFormState()
    @Published var multiIdsText = ""
    @Published var multiNetworkIds: Set<String> = []
    @Published var bulkBrand = ""
    @Published var bulkModel = ""
    @Published var bulkType: AdminVehicleType?

    var totalPages: Int {
        max(1, Int(ceil(Double(totalVehicles) / Double(AdminVehiclesAPI.pageSize))))
    }

    private var hasPerformedInitialLoad = false
    private var countsLoadInFlight = false

    func performInitialLoadIfNeeded() async {
        guard !hasPerformedInitialLoad else { return }
        hasPerformedInitialLoad = true
        await reloadNetworks()
    }

    func reloadNetworks() async {
        loading = true
        errorMessage = nil
        defer { loading = false }

        do {
            networks = try await AdminVehiclesAPI.loadNetworks()
            regions = AdminVehiclesAPI.regions(from: networks)
        } catch {
            if !Task.isCancelled {
                errorMessage = error.localizedDescription
            }
            networks = []
            regions = []
        }
    }

    func selectRegion(_ region: String) async {
        selectedRegion = region
        viewMode = .networks
        guard !countsLoadInFlight else { return }
        countsLoadInFlight = true
        loading = true
        defer {
            loading = false
            countsLoadInFlight = false
        }
        let ids = AdminVehiclesAPI.networks(in: region, from: networks).map(\.networkId)
        vehicleCounts = await AdminVehiclesAPI.vehicleCounts(for: ids)
    }

    func selectNetwork(_ network: AdminVehicleNetworkInfo) async {
        selectedNetwork = network
        viewMode = .vehicles
        currentPage = 1
        selectedRowIds = []
        searchTerm = ""
        await reloadVehicles()
    }

    func goBack() {
        switch viewMode {
        case .vehicles:
            viewMode = .networks
            selectedNetwork = nil
            vehicles = []
            selectedRowIds = []
        case .networks:
            viewMode = .regions
            selectedRegion = nil
            vehicleCounts = [:]
        case .regions:
            break
        }
    }

    func reloadVehicles() async {
        guard let network = selectedNetwork else { return }
        let showBlocking = vehicles.isEmpty
        if showBlocking { loading = true }
        errorMessage = nil
        defer { if showBlocking { loading = false } }

        do {
            let result = try await AdminVehiclesAPI.fetchVehicles(
                networkId: network.networkId,
                search: searchTerm,
                sort: sortOrder,
                allNetworks: networks,
                page: currentPage
            )
            vehicles = result.records
            totalVehicles = result.total
            if currentPage > totalPages { currentPage = totalPages }
        } catch {
            if !Task.isCancelled {
                errorMessage = error.localizedDescription
            }
            vehicles = []
            totalVehicles = 0
        }
    }

    func applySearch() async {
        currentPage = 1
        await reloadVehicles()
    }

    func changePage(_ page: Int) async {
        currentPage = max(1, min(page, totalPages))
        await reloadVehicles()
    }

    func openAddForm() {
        guard let network = selectedNetwork else { return }
        form = AdminVehicleFormState(networkId: network.networkId)
        showVehicleForm = true
    }

    func openEditForm(_ record: AdminVehicleRecord) {
        form = AdminVehicleFormState(
            rowId: record.rowId,
            vehicleId: record.vehicleId,
            networkId: record.networkId,
            brand: record.brand,
            model: record.model,
            vehicleType: AdminVehicleType(rawValue: record.vehicleType.lowercased()) ?? .bus,
            isEdit: true
        )
        showVehicleForm = true
    }

    func saveForm() async -> Bool {
        actionLoading = true
        defer { actionLoading = false }
        do {
            try await AdminVehiclesAPI.saveSingle(form: form)
            showVehicleForm = false
            if let network = selectedNetwork {
                vehicleCounts[network.networkId] = await AdminVehiclesAPI.vehicleCount(networkId: network.networkId)
            }
            await reloadVehicles()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func saveMultiIds(brand: String, model: String, type: AdminVehicleType) async -> Bool {
        guard let network = selectedNetwork else { return false }
        let ids = AdminVehiclesAPI.parseMultipleIds(multiIdsText)
        guard !ids.isEmpty else {
            errorMessage = "Ajoutez au moins un identifiant véhicule."
            return false
        }
        actionLoading = true
        defer { actionLoading = false }
        do {
            try await AdminVehiclesAPI.insertMultiple(
                vehicleIds: ids,
                networkIds: [network.networkId],
                brand: brand.trimmingCharacters(in: .whitespacesAndNewlines),
                model: model.trimmingCharacters(in: .whitespacesAndNewlines),
                type: type
            )
            showMultiIdsForm = false
            multiIdsText = ""
            vehicleCounts[network.networkId] = await AdminVehiclesAPI.vehicleCount(networkId: network.networkId)
            await reloadVehicles()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func saveMultiNetworks(vehicleId: String, brand: String, model: String, type: AdminVehicleType) async -> Bool {
        let ids = Array(multiNetworkIds)
        guard !ids.isEmpty else {
            errorMessage = "Sélectionnez au moins un réseau."
            return false
        }
        let vid = vehicleId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !vid.isEmpty else {
            errorMessage = "Identifiant véhicule requis."
            return false
        }
        actionLoading = true
        defer { actionLoading = false }
        do {
            try await AdminVehiclesAPI.insertMultiple(
                vehicleIds: [vid],
                networkIds: ids,
                brand: brand.trimmingCharacters(in: .whitespacesAndNewlines),
                model: model.trimmingCharacters(in: .whitespacesAndNewlines),
                type: type
            )
            showMultiNetworksForm = false
            multiNetworkIds = []
            if let network = selectedNetwork {
                vehicleCounts[network.networkId] = await AdminVehiclesAPI.vehicleCount(networkId: network.networkId)
            }
            await reloadVehicles()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func deleteSelected() async {
        let ids = Array(selectedRowIds)
        guard !ids.isEmpty else { return }
        actionLoading = true
        defer { actionLoading = false }
        do {
            try await AdminVehiclesAPI.deleteVehicles(rowIds: ids)
            selectedRowIds = []
            if let network = selectedNetwork {
                vehicleCounts[network.networkId] = await AdminVehiclesAPI.vehicleCount(networkId: network.networkId)
            }
            await reloadVehicles()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteOne(_ record: AdminVehicleRecord) async {
        actionLoading = true
        defer { actionLoading = false }
        do {
            try await AdminVehiclesAPI.deleteVehicle(rowId: record.rowId)
            selectedRowIds.remove(record.rowId)
            if let network = selectedNetwork {
                vehicleCounts[network.networkId] = await AdminVehiclesAPI.vehicleCount(networkId: network.networkId)
            }
            await reloadVehicles()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func applyBulkEdit() async -> Bool {
        let ids = Array(selectedRowIds)
        guard !ids.isEmpty else { return false }
        let hasChange = !bulkBrand.isEmpty || !bulkModel.isEmpty || bulkType != nil
        guard hasChange else {
            errorMessage = "Renseignez au moins un champ à modifier."
            return false
        }
        actionLoading = true
        defer { actionLoading = false }
        do {
            try await AdminVehiclesAPI.bulkUpdate(
                rowIds: ids,
                brand: bulkBrand.isEmpty ? nil : bulkBrand,
                model: bulkModel.isEmpty ? nil : bulkModel,
                vehicleType: bulkType?.rawValue
            )
            showBulkEdit = false
            bulkBrand = ""
            bulkModel = ""
            bulkType = nil
            selectedRowIds = []
            await reloadVehicles()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func toggleSelection(_ rowId: String) {
        if selectedRowIds.contains(rowId) {
            selectedRowIds.remove(rowId)
        } else {
            selectedRowIds.insert(rowId)
        }
    }

    func selectAllOnPage() {
        let ids = vehicles.map(\.rowId)
        if ids.allSatisfy({ selectedRowIds.contains($0) }) {
            ids.forEach { selectedRowIds.remove($0) }
        } else {
            ids.forEach { selectedRowIds.insert($0) }
        }
    }
}

// MARK: - Vue principale

struct AdminVehiclesView: View {
    @StateObject private var vm = AdminVehiclesViewModel()

    var body: some View {
        ZStack {
            if let error = vm.errorMessage, vm.regions.isEmpty, !vm.loading {
                errorView(error)
            } else {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if vm.loading && vm.regions.isEmpty && vm.viewMode == .regions {
                ProgressView("Chargement des réseaux…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemGroupedBackground))
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.large)
        .toolbar { toolbarContent }
        .refreshable {
            if vm.viewMode == .regions {
                await vm.reloadNetworks()
            } else if vm.viewMode == .vehicles {
                await vm.reloadVehicles()
            } else if let region = vm.selectedRegion {
                await vm.selectRegion(region)
            }
        }
        .task { await vm.performInitialLoadIfNeeded() }
        .sheet(isPresented: $vm.showVehicleForm) {
            AdminVehicleFormSheet(vm: vm)
        }
        .sheet(isPresented: $vm.showMultiIdsForm) {
            AdminVehicleMultiIdsSheet(vm: vm)
        }
        .sheet(isPresented: $vm.showMultiNetworksForm) {
            AdminVehicleMultiNetworksSheet(vm: vm, allNetworks: vm.networks)
        }
        .sheet(isPresented: $vm.showBulkEdit) {
            AdminVehicleBulkEditSheet(vm: vm)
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

    private var navigationTitle: String {
        switch vm.viewMode {
        case .regions: return "Véhicules"
        case .networks: return vm.selectedRegion ?? "Réseaux"
        case .vehicles: return vm.selectedNetwork?.networkName ?? "Véhicules"
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if vm.viewMode != .regions {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    vm.goBack()
                } label: {
                    Label("Retour", systemImage: "chevron.left")
                }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                Task {
                    switch vm.viewMode {
                    case .regions:
                        await vm.reloadNetworks()
                    case .networks:
                        if let region = vm.selectedRegion { await vm.selectRegion(region) }
                    case .vehicles:
                        await vm.reloadVehicles()
                    }
                }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .disabled(vm.loading)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch vm.viewMode {
        case .regions:
            AdminVehicleRegionsGrid(vm: vm)
        case .networks:
            AdminVehicleNetworksGrid(vm: vm)
        case .vehicles:
            AdminVehicleListView(vm: vm)
        }
    }

    private func errorView(_ message: String) -> some View {
        VStack(spacing: 16) {
            EmptyStateView(icon: "exclamationmark.triangle", title: "Erreur", subtitle: message)
            Button("Réessayer") { Task { await vm.reloadNetworks() } }
                .buttonStyle(.borderedProminent)
        }
        .padding()
    }
}

// MARK: - Régions

private struct AdminVehicleRegionsGrid: View {
    @ObservedObject var vm: AdminVehiclesViewModel

    private let columns = [GridItem(.adaptive(minimum: 160), spacing: 12)]

    var body: some View {
        ScrollView {
            if vm.regions.isEmpty {
                EmptyStateView(
                    icon: "bus.doubledecker",
                    title: "Aucun réseau",
                    subtitle: "Impossible de charger la liste des réseaux."
                )
                .padding(.top, 48)
            } else {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(vm.regions, id: \.self) { region in
                        Button {
                            Task { await vm.selectRegion(region) }
                        } label: {
                            AdminVehicleRegionCard(region: region, networkCount: AdminVehiclesAPI.networks(in: region, from: vm.networks).count)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding()
            }
        }
    }
}

private struct AdminVehicleRegionCard: View {
    let region: String
    let networkCount: Int

    var body: some View {
        VStack(spacing: 12) {
            AdminRegionLogoView(region: region, size: 48)
            Text(region)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .foregroundStyle(.primary)
            Text("\(networkCount) réseau\(networkCount > 1 ? "x" : "")")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .padding(.horizontal, 12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct AdminRegionLogoView: View {
    let region: String
    var size: CGFloat = 40

    var body: some View {
        Group {
            if let url = BusNetwork.regionLogoURL(for: region) {
                BundleLogoImage(url: url, maxHeight: size, forceWhiteInDarkMode: false)
                    .frame(height: size + 8)
            } else {
                Text(AdminVehicleRegionEmoji.emoji(for: region))
                    .font(.system(size: size * 0.55))
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private enum AdminVehicleRegionEmoji {
    static func emoji(for region: String) -> String {
        let map: [String: String] = [
            "Île-de-France": "🗼", "Auvergne-Rhône-Alpes": "⛰️", "Provence-Alpes-Côte d'Azur": "🌊",
            "Occitanie": "🏞️", "Nouvelle-Aquitaine": "🍇", "Hauts-de-France": "🏭", "Grand Est": "🏰",
            "Bretagne": "⚓", "Normandie": "🧀", "Pays de la Loire": "🏰", "Bourgogne-Franche-Comté": "🍷",
            "Centre-Val de Loire": "🏯", "Corse": "🏝️", "Autres": "🚌"
        ]
        return map[region] ?? "🏙️"
    }
}

// MARK: - Réseaux

private struct AdminVehicleNetworksGrid: View {
    @ObservedObject var vm: AdminVehiclesViewModel

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 12)]

    var body: some View {
        ZStack {
            ScrollView {
                let regionNetworks = AdminVehiclesAPI.networks(in: vm.selectedRegion ?? "", from: vm.networks)
                if regionNetworks.isEmpty {
                    EmptyStateView(
                        icon: "point.topleft.down.to.point.bottomright.curvepath",
                        title: "Aucun réseau",
                        subtitle: "Cette région ne contient aucun réseau."
                    )
                    .padding(.top, 48)
                } else {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(regionNetworks) { network in
                            Button {
                                Task { await vm.selectNetwork(network) }
                            } label: {
                                AdminVehicleNetworkCard(
                                    network: network,
                                    vehicleCount: vm.vehicleCounts[network.networkId] ?? 0
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding()
                }
            }

            if vm.loading {
                ProgressView("Chargement…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemGroupedBackground).opacity(0.9))
            }
        }
    }
}

private struct AdminVehicleNetworkCard: View {
    let network: AdminVehicleNetworkInfo
    let vehicleCount: Int

    var body: some View {
        VStack(spacing: 10) {
            BundleLogoImage(url: BusNetwork.logoURL(for: network.networkId), maxHeight: 36, forceWhiteInDarkMode: false)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
            Text(network.networkName)
                .font(.caption.weight(.semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .foregroundStyle(.primary)
            Text("\(vehicleCount) véhicule\(vehicleCount > 1 ? "s" : "")")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .padding(.horizontal, 10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Liste véhicules

private struct AdminVehicleListView: View {
    @ObservedObject var vm: AdminVehiclesViewModel
    @State private var confirmDelete = false

    var body: some View {
        VStack(spacing: 0) {
            controlsBar
            if vm.loading && vm.vehicles.isEmpty {
                Spacer()
                ProgressView()
                Spacer()
            } else if vm.vehicles.isEmpty {
                Spacer()
                EmptyStateView(
                    icon: "bus",
                    title: "Aucun véhicule",
                    subtitle: vm.searchTerm.isEmpty ? "Ajoutez le premier véhicule de ce réseau." : "Aucun résultat pour cette recherche."
                )
                Spacer()
            } else {
                List {
                    ForEach(vm.vehicles) { vehicle in
                        AdminVehicleRow(
                            vehicle: vehicle,
                            isSelected: vm.selectedRowIds.contains(vehicle.rowId),
                            onToggleSelect: { vm.toggleSelection(vehicle.rowId) },
                            onEdit: { vm.openEditForm(vehicle) },
                            onDelete: { Task { await vm.deleteOne(vehicle) } }
                        )
                    }
                }
                .listStyle(.plain)
                paginationBar
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
        .refreshable { await vm.reloadVehicles() }
        .confirmationDialog(
            "Supprimer \(vm.selectedRowIds.count) véhicule(s) ?",
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button("Supprimer", role: .destructive) { Task { await vm.deleteSelected() } }
            Button("Annuler", role: .cancel) {}
        }
    }

    private var controlsBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Rechercher ID, marque, modèle…", text: $vm.searchTerm)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !vm.searchTerm.isEmpty {
                    Button { vm.searchTerm = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                }
                Button("OK") { Task { await vm.applySearch() } }
                    .font(.caption.weight(.semibold))
            }
            .padding(10)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))

            HStack {
                Picker("Tri", selection: $vm.sortOrder) {
                    ForEach(AdminVehicleSortOrder.allCases) { order in
                        Text(order.label).tag(order)
                    }
                }
                .pickerStyle(.menu)
                .onChange(of: vm.sortOrder) { _ in Task { await vm.reloadVehicles() } }

                Spacer()

                Menu {
                    Button { vm.openAddForm() } label: {
                        Label("Ajouter un véhicule", systemImage: "plus")
                    }
                    Button { vm.showMultiIdsForm = true } label: {
                        Label("Ajout multiple (IDs)", systemImage: "text.append")
                    }
                    Button { vm.showMultiNetworksForm = true } label: {
                        Label("Ajout multi-réseaux", systemImage: "square.grid.2x2")
                    }
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.title2)
                }
            }

            if !vm.selectedRowIds.isEmpty {
                HStack(spacing: 12) {
                    Button("Tout sélectionner") { vm.selectAllOnPage() }
                        .font(.caption)
                    Button("Modifier (\(vm.selectedRowIds.count))") { vm.showBulkEdit = true }
                        .font(.caption.weight(.semibold))
                    Button("Supprimer", role: .destructive) { confirmDelete = true }
                        .font(.caption.weight(.semibold))
                    Spacer()
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .onSubmit { Task { await vm.applySearch() } }
        .onChange(of: vm.searchTerm) { new in
            if new.isEmpty { Task { await vm.applySearch() } }
        }
    }

    private var paginationBar: some View {
        HStack {
            Button {
                Task { await vm.changePage(vm.currentPage - 1) }
            } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(vm.currentPage <= 1)

            Text("Page \(vm.currentPage) / \(vm.totalPages) · \(vm.totalVehicles) total")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button {
                Task { await vm.changePage(vm.currentPage + 1) }
            } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(vm.currentPage >= vm.totalPages)
        }
        .padding()
    }
}

private struct AdminVehicleRow: View {
    let vehicle: AdminVehicleRecord
    let isSelected: Bool
    let onToggleSelect: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    private var type: AdminVehicleType {
        AdminVehicleType(rawValue: vehicle.vehicleType.lowercased()) ?? .bus
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button(action: onToggleSelect) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
            }
            .buttonStyle(.plain)

            Image(systemName: type.systemImage)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 4) {
                Text(vehicle.vehicleId)
                    .font(.headline)
                if !vehicle.brand.isEmpty || !vehicle.model.isEmpty {
                    Text([vehicle.brand, vehicle.model].filter { !$0.isEmpty }.joined(separator: " "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    Text(type.label)
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                    if vehicle.associatedNetworks.count > 1 {
                        Text("\(vehicle.associatedNetworks.count) réseaux")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer()

            Menu {
                Button("Modifier", action: onEdit)
                Button("Supprimer", role: .destructive, action: onDelete)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .listRowBackground(isSelected ? Color.accentColor.opacity(0.08) : nil)
    }
}

// MARK: - Feuilles formulaire

private struct AdminVehicleFormSheet: View {
    @ObservedObject var vm: AdminVehiclesViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Identifiant") {
                    TextField("ID véhicule", text: $vm.form.vehicleId)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .disabled(vm.form.isEdit)
                }
                Section("Détails") {
                    TextField("Marque", text: $vm.form.brand)
                    TextField("Modèle", text: $vm.form.model)
                    Picker("Type", selection: $vm.form.vehicleType) {
                        ForEach(AdminVehicleType.allCases) { t in
                            Label(t.label, systemImage: t.systemImage).tag(t)
                        }
                    }
                }
            }
            .navigationTitle(vm.form.isEdit ? "Modifier" : "Nouveau véhicule")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer") {
                        Task {
                            if await vm.saveForm() { dismiss() }
                        }
                    }
                    .disabled(vm.actionLoading)
                }
            }
        }
    }
}

private struct AdminVehicleMultiIdsSheet: View {
    @ObservedObject var vm: AdminVehiclesViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var brand = ""
    @State private var model = ""
    @State private var type: AdminVehicleType = .bus

    var body: some View {
        NavigationStack {
            Form {
                Section("Identifiants (un par ligne ou séparés par des virgules)") {
                    TextEditor(text: $vm.multiIdsText)
                        .frame(minHeight: 120)
                }
                Section("Informations communes") {
                    TextField("Marque", text: $brand)
                    TextField("Modèle", text: $model)
                    Picker("Type", selection: $type) {
                        ForEach(AdminVehicleType.allCases) { t in
                            Text(t.label).tag(t)
                        }
                    }
                }
            }
            .navigationTitle("Ajout multiple")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Ajouter") {
                        Task {
                            if await vm.saveMultiIds(brand: brand, model: model, type: type) { dismiss() }
                        }
                    }
                }
            }
        }
    }
}

private struct AdminVehicleMultiNetworksSheet: View {
    @ObservedObject var vm: AdminVehiclesViewModel
    let allNetworks: [AdminVehicleNetworkInfo]
    @Environment(\.dismiss) private var dismiss
    @State private var vehicleId = ""
    @State private var brand = ""
    @State private var model = ""
    @State private var type: AdminVehicleType = .bus
    @State private var search = ""

    private var filtered: [AdminVehicleNetworkInfo] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return allNetworks }
        return allNetworks.filter {
            $0.networkName.lowercased().contains(q) || $0.networkId.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("ID véhicule", text: $vehicleId)
                        .textInputAutocapitalization(.never)
                    TextField("Marque", text: $brand)
                    TextField("Modèle", text: $model)
                    Picker("Type", selection: $type) {
                        ForEach(AdminVehicleType.allCases) { t in
                            Text(t.label).tag(t)
                        }
                    }
                }
                Section {
                    TextField("Filtrer réseaux", text: $search)
                }
                Section("Réseaux (\(vm.multiNetworkIds.count) sélectionné(s))") {
                    ForEach(filtered) { network in
                        Button {
                            if vm.multiNetworkIds.contains(network.networkId) {
                                vm.multiNetworkIds.remove(network.networkId)
                            } else {
                                vm.multiNetworkIds.insert(network.networkId)
                            }
                        } label: {
                            HStack {
                                Text(network.networkName)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if vm.multiNetworkIds.contains(network.networkId) {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Multi-réseaux")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Ajouter") {
                        Task {
                            if await vm.saveMultiNetworks(vehicleId: vehicleId, brand: brand, model: model, type: type) {
                                dismiss()
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct AdminVehicleBulkEditSheet: View {
    @ObservedObject var vm: AdminVehiclesViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Text("Laisser vide pour ne pas modifier le champ.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Marque", text: $vm.bulkBrand)
                TextField("Modèle", text: $vm.bulkModel)
                Picker("Type", selection: $vm.bulkType) {
                    Text("— inchangé —").tag(Optional<AdminVehicleType>.none)
                    ForEach(AdminVehicleType.allCases) { t in
                        Text(t.label).tag(Optional(t))
                    }
                }
            }
            .navigationTitle("Modification groupée")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Appliquer") {
                        Task {
                            if await vm.applyBulkEdit() { dismiss() }
                        }
                    }
                }
            }
        }
    }
}
