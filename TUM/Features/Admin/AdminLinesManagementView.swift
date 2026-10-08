import SwiftUI
import UIKit

// MARK: - ViewModel

@MainActor
final class AdminLinesManagementViewModel: ObservableObject {
    @Published var networks: [BusNetwork] = []
    @Published var selectedNetworkId = ""
    @Published var routes: [BusRoute] = []
    @Published var searchText = ""
    @Published var selectedRouteIds: Set<String> = []
    @Published var loadingNetworks = true
    @Published var loadingRoutes = false
    @Published var actionLoading = false
    @Published var errorMessage: String?

    @Published var editingRoute: BusRoute?
    @Published var editForm = AdminRouteEditForm()
    @Published var routePendingDelete: BusRoute?
    @Published var showBulkDeleteConfirm = false

    var selectedNetwork: BusNetwork? {
        networks.first { $0.networkId == selectedNetworkId }
    }

    var filteredRoutes: [BusRoute] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return routes }
        return routes.filter {
            ($0.routeShortName?.lowercased().contains(query) ?? false)
                || ($0.routeLongName?.lowercased().contains(query) ?? false)
                || $0.routeId.lowercased().contains(query)
        }
    }

    var allFilteredSelected: Bool {
        !filteredRoutes.isEmpty && selectedRouteIds.count == filteredRoutes.count
    }

    func loadNetworks() async {
        loadingNetworks = true
        errorMessage = nil
        defer { loadingNetworks = false }
        do {
            networks = try await AdminLinesManagementAPI.loadNetworks()
        } catch {
            errorMessage = error.localizedDescription
            networks = []
        }
    }

    func loadRoutes() async {
        guard !selectedNetworkId.isEmpty else {
            routes = []
            selectedRouteIds = []
            return
        }
        loadingRoutes = true
        errorMessage = nil
        defer { loadingRoutes = false }
        do {
            routes = try await AdminLinesManagementAPI.loadRoutes(networkId: selectedNetworkId)
            selectedRouteIds = []
        } catch {
            errorMessage = error.localizedDescription
            routes = []
        }
    }

    func beginEdit(_ route: BusRoute) {
        editingRoute = route
        editForm = AdminRouteEditForm(route: route)
    }

    func saveEdit() async -> Bool {
        guard let route = editingRoute else { return false }
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminLinesManagementAPI.updateRoute(
                networkId: route.networkId,
                routeId: route.routeId,
                payload: editForm.updatePayload
            )
            editingRoute = nil
            await loadRoutes()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func setStatus(_ route: BusRoute, etat: Int) async {
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminLinesManagementAPI.updateRouteStatus(
                networkId: route.networkId,
                routeId: route.routeId,
                etat: etat
            )
            await loadRoutes()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteRoute(_ route: BusRoute) async -> Bool {
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            let result = try await AdminLinesManagementAPI.deleteRoute(
                networkId: route.networkId,
                routeId: route.routeId
            )
            guard result.success == true else {
                errorMessage = result.error ?? result.message ?? "Suppression impossible"
                return false
            }
            routePendingDelete = nil
            await loadRoutes()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func deleteSelectedRoutes() async {
        guard !selectedNetworkId.isEmpty, !selectedRouteIds.isEmpty else { return }
        actionLoading = true
        errorMessage = nil
        defer {
            actionLoading = false
            showBulkDeleteConfirm = false
        }
        do {
            let deleted = try await AdminLinesManagementAPI.deleteRoutes(
                networkId: selectedNetworkId,
                routeIds: Array(selectedRouteIds)
            )
            if deleted == 0 {
                errorMessage = "Aucune ligne n'a pu être supprimée"
            }
            selectedRouteIds = []
            await loadRoutes()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func toggleSelection(_ routeId: String) {
        if selectedRouteIds.contains(routeId) {
            selectedRouteIds.remove(routeId)
        } else {
            selectedRouteIds.insert(routeId)
        }
    }

    func toggleSelectAllFiltered() {
        if allFilteredSelected {
            selectedRouteIds = []
        } else {
            selectedRouteIds = Set(filteredRoutes.map(\.routeId))
        }
    }
}

// MARK: - Vue principale

struct AdminLinesManagementView: View {
    @StateObject private var vm = AdminLinesManagementViewModel()

    var body: some View {
        Group {
            if vm.loadingNetworks && vm.networks.isEmpty {
                ProgressView("Chargement…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        headerSection
                        networkPicker
                        if !vm.selectedNetworkId.isEmpty {
                            searchField
                            routesToolbar
                            routesContent
                        } else {
                            emptyNetworkPrompt
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 24)
                }
            }
        }
        .navigationTitle("Gestion des lignes")
        .navigationBarTitleDisplayMode(.large)
        .refreshable {
            await vm.loadNetworks()
            await vm.loadRoutes()
        }
        .task {
            await vm.loadNetworks()
        }
        .onChange(of: vm.selectedNetworkId) { _ in
            Task { await vm.loadRoutes() }
        }
        .sheet(item: $vm.editingRoute) { route in
            AdminRouteEditSheet(route: route, form: $vm.editForm, isSaving: vm.actionLoading) {
                Task {
                    if await vm.saveEdit() {
                        vm.editingRoute = nil
                    }
                }
            }
        }
        .alert("Supprimer la ligne ?", isPresented: Binding(
            get: { vm.routePendingDelete != nil },
            set: { if !$0 { vm.routePendingDelete = nil } }
        )) {
            Button("Annuler", role: .cancel) { vm.routePendingDelete = nil }
            Button("Supprimer", role: .destructive) {
                guard let route = vm.routePendingDelete else { return }
                Task { _ = await vm.deleteRoute(route) }
            }
        } message: {
            if let route = vm.routePendingDelete {
                Text("La ligne \(route.displayName) et toutes ses courses associées seront supprimées définitivement.")
            }
        }
        .confirmationDialog(
            "Supprimer \(vm.selectedRouteIds.count) ligne(s) ?",
            isPresented: $vm.showBulkDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Supprimer", role: .destructive) {
                Task { await vm.deleteSelectedRoutes() }
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Cette action est irréversible.")
        }
    }

    private var headerSection: some View {
        Text("Gérez les lignes de transport : nom, couleurs, statut d'activation.")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .padding(.top, 4)
    }

    private var networkPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Réseau")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Picker("Réseau", selection: $vm.selectedNetworkId) {
                Text("Choisir un réseau…").tag("")
                ForEach(vm.networks, id: \.networkId) { network in
                    Text("\(network.networkName) (\(network.networkId))")
                        .tag(network.networkId)
                }
            }
            .pickerStyle(.menu)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Rechercher une ligne…", text: $vm.searchText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !vm.searchText.isEmpty {
                Button { vm.searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private var routesToolbar: some View {
        if vm.loadingRoutes {
            HStack {
                ProgressView()
                Text("Chargement des lignes…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            HStack {
                Text("\(vm.filteredRoutes.count) ligne\(vm.filteredRoutes.count > 1 ? "s" : "")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !vm.selectedRouteIds.isEmpty {
                    Text("· \(vm.selectedRouteIds.count) sélectionnée(s)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.blue)
                }
                Spacer()
                if !vm.filteredRoutes.isEmpty {
                    Button(vm.allFilteredSelected ? "Tout désélectionner" : "Tout sélectionner") {
                        vm.toggleSelectAllFiltered()
                    }
                    .font(.caption)
                }
                if !vm.selectedRouteIds.isEmpty {
                    Button(role: .destructive) {
                        vm.showBulkDeleteConfirm = true
                    } label: {
                        Label("Supprimer", systemImage: "trash")
                            .font(.caption.weight(.semibold))
                    }
                    .disabled(vm.actionLoading)
                }
            }
        }

        if let error = vm.errorMessage {
            Label(error, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.red)
        }
    }

    @ViewBuilder
    private var routesContent: some View {
        if vm.loadingRoutes {
            EmptyView()
        } else if vm.filteredRoutes.isEmpty {
            EmptyStateView(
                icon: "list.bullet.rectangle",
                title: vm.searchText.isEmpty ? "Aucune ligne" : "Aucun résultat",
                subtitle: vm.searchText.isEmpty
                    ? "Ce réseau n'a pas de lignes enregistrées."
                    : "Aucune ligne ne correspond à « \(vm.searchText) »."
            )
            .padding(.top, 24)
        } else {
            LazyVStack(spacing: 12) {
                ForEach(vm.filteredRoutes, id: \.id) { route in
                    AdminRouteCard(
                        route: route,
                        isSelected: vm.selectedRouteIds.contains(route.routeId),
                        isBusy: vm.actionLoading,
                        onToggleSelect: { vm.toggleSelection(route.routeId) },
                        onEdit: { vm.beginEdit(route) },
                        onSetStatus: { etat in Task { await vm.setStatus(route, etat: etat) } },
                        onDelete: { vm.routePendingDelete = route }
                    )
                }
            }
        }
    }

    private var emptyNetworkPrompt: some View {
        EmptyStateView(
            icon: "network",
            title: "Sélectionnez un réseau",
            subtitle: "Choisissez un réseau pour afficher et gérer ses lignes."
        )
        .padding(.top, 32)
    }
}

// MARK: - Carte ligne

private struct AdminRouteCard: View {
    let route: BusRoute
    let isSelected: Bool
    let isBusy: Bool
    let onToggleSelect: () -> Void
    let onEdit: () -> Void
    let onSetStatus: (Int) -> Void
    let onDelete: () -> Void

    private var etat: AdminRouteEtat {
        AdminRouteEtat(rawValue: route.etat ?? 1) ?? .active
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Button(action: onToggleSelect) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? .blue : .secondary)
                }
                .buttonStyle(.plain)

                Text(route.displayName)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(route.badgeTextColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(route.badgeColor, in: RoundedRectangle(cornerRadius: 8))

                Text(etat.label)
                    .font(.caption2.bold())
                    .foregroundStyle(etat.color)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(etat.color.opacity(0.12), in: Capsule())

                Spacer()
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(route.routeLongName ?? "Sans nom")
                    .font(.subheadline.weight(.semibold))
                Text("ID: \(route.routeId)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                Text("Type: \(AdminRouteTypeLabel.label(for: route.routeType))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 16) {
                colorSwatch(title: "Fond", hex: route.routeColor ?? "3B82F6")
                colorSwatch(title: "Texte", hex: route.routeTextColor ?? "FFFFFF")
            }

            Button(action: onEdit) {
                Text("Modifier")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.blue)
            .disabled(isBusy)

            HStack(spacing: 8) {
                statusButton("Activer", etat: 1, current: route.etat ?? 1, color: .green)
                statusButton("Désactiver", etat: 0, current: route.etat ?? 1, color: .red)
                statusButton("Invisible", etat: 2, current: route.etat ?? 1, color: .secondary)
            }

            Button(role: .destructive, action: onDelete) {
                Label("Supprimer", systemImage: "trash")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(isBusy)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(isSelected ? Color.blue : Color.clear, lineWidth: 2)
        }
    }

    private func colorSwatch(title: String, hex: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(hex: hex) ?? .blue)
                    .frame(width: 28, height: 28)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(.separator), lineWidth: 0.5))
                Text("#\(hex.uppercased())")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func statusButton(_ title: String, etat: Int, current: Int, color: Color) -> some View {
        Button {
            onSetStatus(etat)
        } label: {
            Text(title)
                .font(.caption2.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(current == etat ? color.opacity(0.2) : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(current == etat ? color : .primary)
        }
        .buttonStyle(.plain)
        .disabled(isBusy || current == etat)
    }
}

// MARK: - Édition

private struct AdminRouteEditSheet: View {
    let route: BusRoute
    @Binding var form: AdminRouteEditForm
    let isSaving: Bool
    let onSave: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Identification") {
                    TextField("Nom court (numéro)", text: $form.shortName)
                    TextField("Nom long (destination)", text: $form.longName)
                }

                Section("Couleurs") {
                    hexColorRow(title: "Couleur de fond", hex: $form.routeColor, defaultHex: "3B82F6")
                    hexColorRow(title: "Couleur du texte", hex: $form.routeTextColor, defaultHex: "FFFFFF")
                }

                Section("Aperçu") {
                    HStack(spacing: 12) {
                        Text(form.shortName.isEmpty ? "?" : form.shortName)
                            .font(.headline.weight(.bold))
                            .foregroundStyle(previewTextColor)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(previewBackground, in: RoundedRectangle(cornerRadius: 8))
                        Text(form.longName.isEmpty ? "Sans nom" : form.longName)
                            .font(.subheadline)
                    }
                }

                Section("Statut") {
                    Picker("Statut", selection: $form.etat) {
                        ForEach(AdminRouteEtat.allCases) { status in
                            Text(status.label).tag(status.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text("Active : visible · Inactive : désactivée · Invisible : masquée")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Ligne \(route.displayName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Enregistrer", action: onSave)
                        .disabled(isSaving)
                }
            }
        }
    }

    private var previewBackground: Color {
        Color(hex: form.routeColor.isEmpty ? "3B82F6" : form.routeColor) ?? .blue
    }

    private var previewTextColor: Color {
        Color(hex: form.routeTextColor.isEmpty ? "FFFFFF" : form.routeTextColor) ?? .white
    }

    @ViewBuilder
    private func hexColorRow(title: String, hex: Binding<String>, defaultHex: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                ColorPicker("", selection: Binding(
                    get: { Color(hex: hex.wrappedValue.isEmpty ? defaultHex : hex.wrappedValue) ?? .blue },
                    set: { hex.wrappedValue = $0.toHexRGB() ?? defaultHex }
                ), supportsOpacity: false)
                .labelsHidden()
                TextField(defaultHex, text: hex)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
            }
        }
    }
}

// MARK: - Helpers couleur

private extension Color {
    func toHexRGB() -> String? {
        guard let components = UIColor(self).cgColor.components, components.count >= 3 else { return nil }
        let r = Int(components[0] * 255)
        let g = Int(components[1] * 255)
        let b = Int(components[2] * 255)
        return String(format: "%02X%02X%02X", r, g, b)
    }
}