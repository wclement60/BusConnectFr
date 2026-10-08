import SwiftUI

// MARK: - ViewModel

@MainActor
final class AdminGtfsAutoUpdateViewModel: ObservableObject {
    @Published var configs: [GtfsAutoUpdateConfig] = []
    @Published var availableNetworks: [BusNetwork] = []
    @Published var isLoading = false
    @Published var actionLoading = false
    @Published var errorMessage: String?
    @Published var successMessage: String?
    @Published var searchText = ""

    @Published var showEditor = false
    @Published var editingConfig: GtfsAutoUpdateConfig?
    @Published var form = GtfsAutoUpdateForm()

    @Published var historyConfig: GtfsAutoUpdateConfig?
    @Published var historyEntries: [GtfsUpdateHistoryEntry] = []
    @Published var historyLoading = false

    @Published var runningConfigId: String?
    @Published var configPendingDelete: GtfsAutoUpdateConfig?

    var filteredConfigs: [GtfsAutoUpdateConfig] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return configs }
        return configs.filter {
            $0.networkName.lowercased().contains(query)
                || $0.networkId.lowercased().contains(query)
                || $0.region.lowercased().contains(query)
        }
    }

    var groupedConfigs: [(region: String, items: [GtfsAutoUpdateConfig])] {
        let grouped = Dictionary(grouping: filteredConfigs) { $0.region }
        return grouped.keys.sorted { lhs, rhs in
            if lhs == "Autres" { return false }
            if rhs == "Autres" { return true }
            return lhs.localizedCompare(rhs) == .orderedAscending
        }.map { region in
            (region, grouped[region]?.sorted { $0.networkName.localizedCompare($1.networkName) == .orderedAscending } ?? [])
        }
    }

    func reload() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            configs = try await AdminGtfsAutoUpdateAPI.loadConfigs()
            let existing = Set(configs.map(\.networkId))
            availableNetworks = try await AdminGtfsAutoUpdateAPI.loadAvailableNetworks(existingNetworkIds: existing)
        } catch {
            errorMessage = error.localizedDescription
            configs = []
            availableNetworks = []
        }
    }

    func beginCreate() {
        editingConfig = nil
        form = GtfsAutoUpdateForm()
        showEditor = true
    }

    func beginEdit(_ config: GtfsAutoUpdateConfig) {
        editingConfig = config
        form = GtfsAutoUpdateForm(config: config)
        showEditor = true
    }

    func saveEditor() async -> Bool {
        guard form.isValid else {
            errorMessage = "Renseignez un réseau et une URL GTFS valide."
            return false
        }
        if !form.updateAllTables && form.selectedTables.isEmpty {
            errorMessage = "Sélectionnez au moins une table GTFS."
            return false
        }

        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }

        do {
            if let editingConfig {
                try await AdminGtfsAutoUpdateAPI.updateConfig(id: editingConfig.id, form: form)
                successMessage = "Configuration mise à jour."
            } else {
                let userId = AuthStore.shared.currentUser?.id
                try await AdminGtfsAutoUpdateAPI.createConfig(form: form, createdBy: userId)
                successMessage = "Configuration créée."
            }
            showEditor = false
            await reload()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func toggle(_ config: GtfsAutoUpdateConfig) async {
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminGtfsAutoUpdateAPI.toggleConfig(id: config.id, isEnabled: !config.isEnabled)
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteConfig(_ config: GtfsAutoUpdateConfig) async {
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminGtfsAutoUpdateAPI.deleteConfig(id: config.id)
            configPendingDelete = nil
            successMessage = "Configuration supprimée."
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func triggerUpdate(_ config: GtfsAutoUpdateConfig) async {
        actionLoading = true
        runningConfigId = config.id
        errorMessage = nil
        successMessage = nil
        defer {
            actionLoading = false
            runningConfigId = nil
        }
        do {
            let response = try await AdminGtfsAutoUpdateAPI.triggerManualUpdate(config: config)
            if let results = response.results, !results.isEmpty {
                let match = results.first { $0.networkId == config.networkId }
                if match?.success == false {
                    errorMessage = match?.error ?? "La mise à jour a échoué."
                } else {
                    successMessage = response.message ?? "Mise à jour lancée sur le serveur."
                }
            } else if response.message?.contains("No pending") == true {
                successMessage = "Requête envoyée. Actualisez dans quelques instants pour voir le statut."
            } else {
                successMessage = response.message ?? "Mise à jour lancée."
            }
            await reload()
        } catch {
            errorMessage = error.localizedDescription
            await reload()
        }
    }

    func forceStop(_ config: GtfsAutoUpdateConfig) async {
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminGtfsAutoUpdateAPI.forceStop(config: config)
            successMessage = "Mise à jour marquée comme arrêtée."
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func loadHistory(for config: GtfsAutoUpdateConfig) async {
        historyConfig = config
        historyLoading = true
        historyEntries = []
        defer { historyLoading = false }
        do {
            historyEntries = try await AdminGtfsAutoUpdateAPI.loadHistory(configId: config.id)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Vue principale

struct AdminGtfsAutoUpdateView: View {
    @StateObject private var vm = AdminGtfsAutoUpdateViewModel()

    var body: some View {
        Group {
            if vm.isLoading && vm.configs.isEmpty {
                ProgressView("Chargement…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content
            }
        }
        .navigationTitle("MAJ Auto GTFS")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $vm.searchText, prompt: "Rechercher un réseau")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await vm.reload() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(vm.isLoading)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: vm.beginCreate) {
                    Image(systemName: "plus")
                }
            }
        }
        .task { await vm.reload() }
        .refreshable { await vm.reload() }
        .sheet(isPresented: $vm.showEditor) {
            AdminGtfsConfigEditorSheet(
                form: $vm.form,
                isEditing: vm.editingConfig != nil,
                networks: vm.editingConfig == nil ? vm.availableNetworks : [],
                isSaving: vm.actionLoading,
                onCancel: { vm.showEditor = false },
                onSave: { await vm.saveEditor() }
            )
        }
        .sheet(item: $vm.historyConfig) { config in
            AdminGtfsHistorySheet(
                config: config,
                entries: vm.historyEntries,
                isLoading: vm.historyLoading
            )
        }
        .alert("Supprimer la configuration ?", isPresented: Binding(
            get: { vm.configPendingDelete != nil },
            set: { if !$0 { vm.configPendingDelete = nil } }
        )) {
            Button("Supprimer", role: .destructive) {
                if let config = vm.configPendingDelete {
                    Task { await vm.deleteConfig(config) }
                }
            }
            Button("Annuler", role: .cancel) { vm.configPendingDelete = nil }
        } message: {
            if let config = vm.configPendingDelete {
                Text("Supprimer la configuration GTFS pour \(config.networkName) ?")
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        List {
            if let error = vm.errorMessage {
                Section {
                    Text(error)
                        .foregroundStyle(.red)
                        .font(.subheadline)
                }
            }

            if let success = vm.successMessage {
                Section {
                    Text(success)
                        .foregroundStyle(.green)
                        .font(.subheadline)
                }
            }

            if vm.filteredConfigs.isEmpty {
                Section {
                    VStack(spacing: 12) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("Aucune configuration")
                            .font(.headline)
                        Text("Créez une configuration pour automatiser les imports GTFS.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("Nouvelle configuration", action: vm.beginCreate)
                            .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                }
            } else {
                ForEach(vm.groupedConfigs, id: \.region) { group in
                    Section(group.region) {
                        ForEach(group.items) { config in
                            AdminGtfsConfigRow(
                                config: config,
                                isRunning: vm.runningConfigId == config.id || config.status == "running",
                                onToggle: { Task { await vm.toggle(config) } },
                                onEdit: { vm.beginEdit(config) },
                                onDelete: { vm.configPendingDelete = config },
                                onRun: { Task { await vm.triggerUpdate(config) } },
                                onHistory: { Task { await vm.loadHistory(for: config) } },
                                onForceStop: { Task { await vm.forceStop(config) } }
                            )
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if vm.actionLoading {
                ProgressView()
                    .padding(16)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }
}

// MARK: - Ligne configuration

private struct AdminGtfsConfigRow: View {
    let config: GtfsAutoUpdateConfig
    let isRunning: Bool
    let onToggle: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void
    let onRun: () -> Void
    let onHistory: () -> Void
    let onForceStop: () -> Void

    private var status: GtfsUpdateStatus {
        GtfsUpdateStatus(rawValue: config.status) ?? .pending
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(config.networkName)
                        .font(.headline)
                    Text(config.networkId)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: .constant(config.isEnabled))
                    .labelsHidden()
                    .disabled(true)
                    .overlay {
                        Button(action: onToggle) {
                            Color.clear
                        }
                        .buttonStyle(.plain)
                    }
            }

            HStack(spacing: 8) {
                statusBadge
                frequencyBadge
                if !config.isEnabled {
                    Text("Désactivée")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.orange.opacity(0.15), in: Capsule())
                        .foregroundStyle(.orange)
                }
            }

            if GtfsAutoUpdateFormatting.isUpdateStuck(config) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text("Mise à jour bloquée depuis plus de 10 minutes")
                        .font(.caption)
                        .foregroundStyle(.red)
                    Spacer()
                    Button("Forcer l'arrêt", action: onForceStop)
                        .font(.caption.weight(.semibold))
                }
                .padding(10)
                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }

            VStack(alignment: .leading, spacing: 4) {
                Label(GtfsAutoUpdateFormatting.scheduleSummary(for: config), systemImage: "clock")
                Label("Dernière MAJ : \(GtfsAutoUpdateFormatting.date(config.lastUpdateAt))", systemImage: "calendar")
                if let error = config.lastErrorMessage, config.status == "error" {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if let url = URL(string: config.gtfsUrl) {
                Link(destination: url) {
                    Label(config.sourceName ?? "Source GTFS", systemImage: "link")
                        .font(.caption)
                        .lineLimit(1)
                }
            }

            HStack(spacing: 12) {
                Button(action: onRun) {
                    Label("Lancer", systemImage: "play.circle")
                }
                .disabled(isRunning || !config.isEnabled)

                Button(action: onHistory) {
                    Label("Historique", systemImage: "clock.arrow.circlepath")
                }

                Button(action: onEdit) {
                    Label("Modifier", systemImage: "pencil")
                }

                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                }
            }
            .font(.caption.weight(.medium))
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
    }

    private var statusBadge: some View {
        HStack(spacing: 4) {
            if isRunning {
                ProgressView()
                    .scaleEffect(0.7)
            }
            Text(status.label)
        }
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(status.color.opacity(0.15), in: Capsule())
        .foregroundStyle(status.color)
    }

    private var frequencyBadge: some View {
        Text(GtfsAutoUpdateFormatting.frequencyLabel(config.updateFrequency))
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.purple.opacity(0.15), in: Capsule())
            .foregroundStyle(.purple)
    }
}

// MARK: - Éditeur

private struct AdminGtfsConfigEditorSheet: View {
    @Binding var form: GtfsAutoUpdateForm
    let isEditing: Bool
    let networks: [BusNetwork]
    let isSaving: Bool
    let onCancel: () -> Void
    let onSave: () async -> Bool

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if !isEditing {
                    Section("Réseau") {
                        Picker("Réseau", selection: $form.networkId) {
                            Text("Choisir…").tag("")
                            ForEach(networks) { network in
                                Text(network.networkName).tag(network.networkId)
                            }
                        }
                    }
                }

                Section("Source GTFS") {
                    TextField("URL du fichier ZIP GTFS", text: $form.gtfsUrl)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                    TextField("Nom de la source (optionnel)", text: $form.sourceName)
                    TextField("URL info source (optionnel)", text: $form.sourceInfoUrl)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                }

                Section("Fréquence") {
                    Picker("Fréquence", selection: $form.updateFrequency) {
                        ForEach(GtfsUpdateFrequency.allCases) { option in
                            Text(option.label).tag(option.rawValue)
                        }
                    }

                    if form.updateFrequency != "manual" {
                        Stepper("Heure : \(form.preferredUpdateHour)h", value: $form.preferredUpdateHour, in: 0...23)
                        Stepper("Minute : \(String(format: "%02d", form.preferredUpdateMinute))", value: $form.preferredUpdateMinute, in: 0...59)
                        if form.updateFrequency == "weekly" || form.updateFrequency == "monthly" {
                            Picker("Jour", selection: $form.preferredUpdateDay) {
                                ForEach(GtfsWeekday.allCases) { day in
                                    Text(day.label).tag(day.rawValue)
                                }
                            }
                        }
                    }
                }

                Section("Options") {
                    Toggle("Configuration active", isOn: $form.isEnabled)
                    Toggle("Supprimer les anciennes données", isOn: $form.deleteOldData)
                    Toggle("Générer les villes automatiquement", isOn: $form.autoGenerateCities)
                    Toggle("Notifier en cas d'erreur", isOn: $form.notifyOnError)
                }

                Section("Tables GTFS") {
                    Toggle("Mettre à jour toutes les tables", isOn: $form.updateAllTables)
                    if !form.updateAllTables {
                        ForEach(GtfsSelectableTable.allCases) { table in
                            Toggle(table.label, isOn: Binding(
                                get: { form.selectedTables.contains(table.rawValue) },
                                set: { checked in
                                    if checked {
                                        form.selectedTables.insert(table.rawValue)
                                    } else {
                                        form.selectedTables.remove(table.rawValue)
                                    }
                                }
                            ))
                        }
                    }
                }
            }
            .navigationTitle(isEditing ? "Modifier" : "Nouvelle config")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "…" : "Enregistrer") {
                        Task {
                            if await onSave() {
                                dismiss()
                            }
                        }
                    }
                    .disabled(isSaving || !form.isValid)
                }
            }
        }
    }
}

// MARK: - Historique

private struct AdminGtfsHistorySheet: View {
    let config: GtfsAutoUpdateConfig
    let entries: [GtfsUpdateHistoryEntry]
    let isLoading: Bool

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("Chargement…")
                } else if entries.isEmpty {
                    EmptyStateView(
                        icon: "clock.arrow.circlepath",
                        title: "Aucun historique",
                        subtitle: "Aucune mise à jour enregistrée pour ce réseau."
                    )
                } else {
                    List(entries) { entry in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                let status = GtfsUpdateStatus(rawValue: entry.status) ?? .pending
                                Text(status.label)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(status.color)
                                Spacer()
                                if let duration = entry.durationSeconds {
                                    Text("\(duration)s")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text("Début : \(GtfsAutoUpdateFormatting.date(entry.startedAt))")
                                .font(.caption)
                            if let completed = entry.completedAt {
                                Text("Fin : \(GtfsAutoUpdateFormatting.date(completed))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if let error = entry.errorMessage, !error.isEmpty {
                                Text(error)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Historique")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fermer") { dismiss() }
                }
            }
            .safeAreaInset(edge: .top) {
                Text(config.networkName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(.bar)
            }
        }
    }
}

extension GtfsAutoUpdateConfig: Hashable {
    static func == (lhs: GtfsAutoUpdateConfig, rhs: GtfsAutoUpdateConfig) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
