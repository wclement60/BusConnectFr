import SwiftUI
import UniformTypeIdentifiers

// MARK: - Générateur d'images (InfoImageGenerator.js)

@MainActor
final class AdminInfoImageGeneratorViewModel: ObservableObject {
    @Published var config = InfoImageFormConfig()
    @Published var networks: [InfoImageNetworkOption] = []
    @Published var routes: [InfoImageRouteOption] = []
    @Published var savedImages: [InfoImageSavedRecord] = []
    @Published var svgPreview = ""
    @Published var isPreviewActive = false
    @Published var isLoading = false
    @Published var isBusy = false
    @Published var errorMessage: String?
    @Published var successMessage: String?
    @Published var sharePNGURL: URL?
    @Published var shareSVGURL: URL?

    func loadInitial() async {
        isLoading = true
        defer { isLoading = false }
        networks = await InfoImageAPI.fetchNetworks()
        savedImages = await InfoImageAPI.fetchSavedImages()
        if config.startDate.isEmpty {
            config.startDate = Self.isoToday()
            refreshDateText()
        } else if config.dateText.isEmpty {
            refreshDateText()
        }
    }

    func loadRoutes() async {
        routes = await InfoImageAPI.fetchRoutes(networkIds: config.selectedNetworkIds)
        config.selectedRouteKeys = config.selectedRouteKeys.filter { key in
            routes.contains { $0.id == key }
        }
    }

    func refreshDateText() {
        config.dateText = InfoImageDateFormatter.generateDateText(
            start: config.startDate,
            end: config.endDate
        )
        refreshPreviewIfNeeded()
    }

    func updateStartDate(_ value: String) {
        config.startDate = value
        refreshDateText()
    }

    func updateEndDate(_ value: String) {
        config.endDate = value
        refreshDateText()
    }

    func applyColorPreset(_ preset: InfoImageColorPreset) {
        config.backgroundColor = preset.background
        config.textColor = preset.text
        refreshPreviewIfNeeded()
    }

    func refreshPreviewIfNeeded() {
        guard isPreviewActive else { return }
        svgPreview = livePreviewSVG()
    }

    private static func isoToday() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone.current
        return f.string(from: Date())
    }

    func toggleNetwork(_ id: String) {
        if config.selectedNetworkIds.contains(id) {
            config.selectedNetworkIds.removeAll { $0 == id }
        } else {
            config.selectedNetworkIds.append(id)
        }
        Task { await loadRoutes() }
        refreshPreviewIfNeeded()
    }

    func networksSelectionSummary() -> String {
        let ids = config.selectedNetworkIds
        guard !ids.isEmpty else { return "Sélectionner des réseaux…" }
        let names = networks
            .filter { ids.contains($0.networkId) }
            .map(\.networkName)
        if names.count <= 2 {
            return names.joined(separator: ", ")
        }
        return "\(names.prefix(2).joined(separator: ", ")) +\(names.count - 2)"
    }

    func applyNetworksSelection() {
        Task { await loadRoutes() }
        refreshPreviewIfNeeded()
    }

    func toggleRoute(_ id: String) {
        if config.selectedRouteKeys.contains(id) {
            config.selectedRouteKeys.removeAll { $0 == id }
        } else {
            config.selectedRouteKeys.append(id)
        }
        refreshPreviewIfNeeded()
    }

    func routesSelectionSummary() -> String {
        let keys = config.selectedRouteKeys
        guard !keys.isEmpty else { return "Sélectionner des lignes…" }
        let names = routes
            .filter { keys.contains($0.id) }
            .map(\.shortName)
        if names.count <= 4 {
            return names.joined(separator: ", ")
        }
        return "\(names.prefix(4).joined(separator: ", ")) +\(names.count - 4)"
    }

    func applyRoutesSelection() {
        refreshPreviewIfNeeded()
    }

    func networkName(for route: InfoImageRouteOption) -> String? {
        networks.first { $0.networkId == route.networkId }?.networkName
    }

    func generatePreview() async {
        isBusy = true
        errorMessage = nil
        successMessage = nil
        defer { isBusy = false }
        isPreviewActive = true
        svgPreview = livePreviewSVG()
        if svgPreview.isEmpty {
            errorMessage = "Impossible de générer l'aperçu"
            isPreviewActive = false
        }
    }

    /// SVG à jour (icône, texte, réseaux…) — recalculé à chaque affichage de l’aperçu.
    func livePreviewSVG() -> String {
        InfoImageAPI.enrichAndGenerate(config: config, networks: networks, routes: routes)
    }

    private func currentSVG() -> String {
        InfoImageAPI.enrichAndGenerate(
            config: config,
            networks: networks,
            routes: routes,
            uniqueId: InfoImageSVGGenerator.exportUniqueId()
        )
    }

    func downloadPNG() async {
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        let svg = currentSVG()
        svgPreview = svg
        guard let data = await InfoImagePNGRenderer.renderPNG(from: svg) else {
            errorMessage = "Échec export PNG — réessayez après l'aperçu"
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bus-connect-info-\(Int(Date().timeIntervalSince1970)).png")
        try? data.write(to: url)
        sharePNGURL = url
        successMessage = "PNG prêt à partager"
    }

    func downloadSVG() async {
        isBusy = true
        defer { isBusy = false }
        let svg = currentSVG()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bus-connect-info-\(Int(Date().timeIntervalSince1970)).svg")
        try? svg.data(using: .utf8)?.write(to: url)
        shareSVGURL = url
        successMessage = "SVG prêt à partager"
    }

    func saveImage(userId: String) async {
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        let svg = currentSVG()
        guard let png = await InfoImagePNGRenderer.renderPNG(from: svg) else {
            errorMessage = "Échec génération PNG"
            return
        }
        do {
            _ = try await InfoImageAPI.saveImage(config: config, svg: svg, pngData: png, userId: userId)
            successMessage = "Image sauvegardée"
            savedImages = await InfoImageAPI.fetchSavedImages()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func loadSaved(_ record: InfoImageSavedRecord) {
        guard let cfg = record.config else { return }
        config = cfg
        refreshDateText()
        Task { await loadRoutes() }
        if isPreviewActive {
            svgPreview = livePreviewSVG()
        }
        successMessage = "Configuration chargée"
    }

    func deleteSaved(id: String) async {
        isBusy = true
        defer { isBusy = false }
        do {
            try await InfoImageAPI.deleteImage(id: id)
            savedImages = await InfoImageAPI.fetchSavedImages()
            successMessage = "Image supprimée"
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct AdminInfoImageGeneratorView: View {
    @StateObject private var vm = AdminInfoImageGeneratorViewModel()
    @ObservedObject private var auth = AuthStore.shared
    @State private var showDeleteConfirm = false
    @State private var deleteTargetId: String?
    @State private var showNetworksSelect = false
    @State private var showRoutesSelect = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerBanner
                if let err = vm.errorMessage {
                    banner(text: err, color: .red)
                }
                if let ok = vm.successMessage {
                    banner(text: ok, color: .green)
                }
                formSection
                actionsSection
                previewSection
                savedSection
            }
            .padding(16)
            .padding(.bottom, 28)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Générateur d'images")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if vm.isBusy {
                ProgressView("Génération…")
                    .padding(20)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .task { await vm.loadInitial() }
        .onChange(of: vm.config.selectedNetworkIds) { _ in
            Task { await vm.loadRoutes() }
        }
        .sheet(item: $vm.sharePNGURL) { url in
            ShareSheet(items: [url])
        }
        .sheet(item: $vm.shareSVGURL) { url in
            ShareSheet(items: [url])
        }
        .confirmationDialog("Supprimer cette image ?", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("Supprimer", role: .destructive) {
                if let id = deleteTargetId {
                    Task { await vm.deleteSaved(id: id) }
                }
            }
            Button("Annuler", role: .cancel) {}
        }
    }

    private var headerBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Générateur d'images", systemImage: "photo.fill")
                .font(.title2.bold())
                .foregroundStyle(.white)
            Text("Visuels 1080×1080 pour Instagram et Facebook")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.9))
            Text("\(vm.savedImages.count) image(s) enregistrée(s)")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.75))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(
            LinearGradient(colors: [.red, .orange], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
    }

    private func banner(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }

    private var formSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Configuration")
                .font(.headline)

            Group {
                Picker("Titre", selection: $vm.config.title) {
                    ForEach(InfoImageCatalog.presetTitles, id: \.self) { t in
                        Text(t).tag(t)
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Date ou période")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        DatePickerField(label: "Date de début", isoDate: $vm.config.startDate) {
                            vm.updateStartDate(vm.config.startDate)
                        }
                        DatePickerField(label: "Date de fin (opt.)", isoDate: $vm.config.endDate) {
                            vm.updateEndDate(vm.config.endDate)
                        }
                    }
                    dateOnImagePreview
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Description").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    TextEditor(text: $vm.config.description)
                        .frame(minHeight: 100)
                        .padding(8)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                    Text("Astuce : **texte** pour le gras")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            networksPicker
            if !vm.config.selectedNetworkIds.isEmpty {
                routesPicker
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Icône").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(InfoImageIconType.allCases) { icon in
                        Button {
                            vm.config.iconType = icon.rawValue
                            if vm.isPreviewActive {
                                vm.svgPreview = vm.livePreviewSVG()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: icon.systemImage)
                                Text(icon.label).font(.caption)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(
                                vm.config.iconType == icon.rawValue
                                    ? Color.blue.opacity(0.15)
                                    : Color(.secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 8)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Toggle("Afficher le QR code", isOn: $vm.config.showQRCode)

            VStack(alignment: .leading, spacing: 10) {
                Text("Couleur de la bande")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(InfoImageCatalog.colorPresets) { preset in
                        Button {
                            vm.applyColorPreset(preset)
                        } label: {
                            Text(preset.name)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color(hex: preset.text) ?? .white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(Color(hex: preset.background) ?? .red, in: RoundedRectangle(cornerRadius: 8))
                                .overlay {
                                    if vm.config.backgroundColor == preset.background {
                                        RoundedRectangle(cornerRadius: 8)
                                            .stroke(Color.blue, lineWidth: 3)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Couleur personnalisée (pipette)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    InfoImageHexColorPicker(
                        label: "Couleur de fond",
                        hex: $vm.config.backgroundColor
                    ) {
                        vm.refreshPreviewIfNeeded()
                    }
                    InfoImageHexColorPicker(
                        label: "Couleur du texte",
                        hex: $vm.config.textColor
                    ) {
                        vm.refreshPreviewIfNeeded()
                    }
                }
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var dateOnImagePreview: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Texte affiché sur l'image")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Group {
                if vm.config.dateText.isEmpty {
                    Text("Choisissez une date de début")
                        .foregroundStyle(.orange)
                } else {
                    Text(vm.config.dateText)
                        .font(.subheadline.weight(.bold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Color(hex: vm.config.textColor) ?? .white)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .padding(.horizontal, 10)
            .background(
                Color(hex: vm.config.backgroundColor) ?? .red,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
        }
    }

    private var networksPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Réseaux concernés (optionnel)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Button { showNetworksSelect = true } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(vm.networksSelectionSummary())
                            .font(.subheadline)
                            .foregroundStyle(
                                vm.config.selectedNetworkIds.isEmpty ? .secondary : .primary
                            )
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if !vm.config.selectedNetworkIds.isEmpty {
                            Text("\(vm.config.selectedNetworkIds.count) réseau(x) sélectionné(s)")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(12)
                .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .disabled(vm.networks.isEmpty)

            if !vm.config.selectedNetworkIds.isEmpty {
                FlowWrap(spacing: 6) {
                    ForEach(vm.networks.filter { vm.config.selectedNetworkIds.contains($0.networkId) }) { net in
                        Button { vm.toggleNetwork(net.networkId) } label: {
                            HStack(spacing: 4) {
                                Text(net.networkName)
                                    .font(.caption2.weight(.medium))
                                Image(systemName: "xmark")
                                    .font(.system(size: 8, weight: .bold))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.blue.opacity(0.12), in: Capsule())
                            .foregroundStyle(.blue)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .sheet(isPresented: $showNetworksSelect) {
            InfoImageNetworksSelectSheet(
                networks: vm.networks,
                selectedIds: $vm.config.selectedNetworkIds,
                onApply: { vm.applyNetworksSelection() }
            )
        }
    }

    private var routesPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Lignes concernées (optionnel)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            if vm.routes.isEmpty {
                Text(vm.config.selectedNetworkIds.isEmpty ? "Choisissez d'abord un réseau" : "Chargement des lignes…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
            } else {
                Button { showRoutesSelect = true } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(vm.routesSelectionSummary())
                                .font(.subheadline)
                                .foregroundStyle(
                                    vm.config.selectedRouteKeys.isEmpty ? .secondary : .primary
                                )
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if !vm.config.selectedRouteKeys.isEmpty {
                                Text("\(vm.config.selectedRouteKeys.count) ligne(s) sélectionnée(s)")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(12)
                    .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)

                if !vm.config.selectedRouteKeys.isEmpty {
                    FlowWrap(spacing: 6) {
                        ForEach(vm.routes.filter { vm.config.selectedRouteKeys.contains($0.id) }) { route in
                            Button { vm.toggleRoute(route.id) } label: {
                                HStack(spacing: 4) {
                                    Text(route.shortName)
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(Color(hex: route.textColor) ?? .primary)
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8, weight: .bold))
                                        .foregroundStyle(Color(hex: route.textColor) ?? .primary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color(hex: route.color) ?? .gray, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showRoutesSelect) {
            InfoImageRoutesSelectSheet(
                routes: vm.routes,
                networkName: { vm.networkName(for: $0) },
                selectedKeys: $vm.config.selectedRouteKeys,
                onApply: { vm.applyRoutesSelection() }
            )
        }
    }

    private var actionsSection: some View {
        VStack(spacing: 10) {
            Button { Task { await vm.generatePreview() } } label: {
                Label("Prévisualiser", systemImage: "eye.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)

            HStack(spacing: 10) {
                Button { Task { await vm.downloadPNG() } } label: {
                    Label("PNG", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button { Task { await vm.downloadSVG() } } label: {
                    Label("SVG", systemImage: "doc.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }

            if let userId = auth.currentUser?.id {
                Button { Task { await vm.saveImage(userId: userId) } } label: {
                    Label("Sauvegarder", systemImage: "square.and.arrow.down.on.square")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var previewSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Aperçu")
                .font(.headline)
            if vm.isPreviewActive {
                InfoImageSVGWebView(svg: vm.livePreviewSVG())
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color(.separator), lineWidth: 0.5)
                    }
            } else {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(.tertiarySystemGroupedBackground))
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        VStack(spacing: 8) {
                            Image(systemName: "photo")
                                .font(.largeTitle)
                                .foregroundStyle(.tertiary)
                            Text("Appuyez sur Prévisualiser")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
            }
        }
    }

    private var savedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Images sauvegardées")
                .font(.headline)
            if vm.savedImages.isEmpty {
                Text("Aucune image enregistrée")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(vm.savedImages) { record in
                    HStack(spacing: 12) {
                        InfoImageSavedThumbnail(record: record)
                            .frame(width: 56, height: 56)
                            .background(Color(.tertiarySystemGroupedBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(record.title ?? "Sans titre")
                                .font(.subheadline.weight(.semibold))
                            Text(record.dateText ?? "")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button { vm.loadSaved(record) } label: {
                            Image(systemName: "arrow.counterclockwise")
                        }
                        Button {
                            deleteTargetId = record.id
                            showDeleteConfirm = true
                        } label: {
                            Image(systemName: "trash")
                                .foregroundStyle(.red)
                        }
                    }
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }

}

// MARK: - Sélection réseaux (multi-select)

private struct InfoImageNetworksSelectSheet: View {
    let networks: [InfoImageNetworkOption]
    @Binding var selectedIds: [String]
    let onApply: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var filtered: [InfoImageNetworkOption] {
        guard !search.isEmpty else { return networks }
        return networks.filter {
            $0.networkName.localizedCaseInsensitiveContains(search) ||
            $0.networkId.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if networks.isEmpty {
                    Text("Aucun réseau disponible")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(filtered) { net in
                        Button { toggle(net.networkId) } label: {
                            HStack(spacing: 12) {
                                Text(net.networkName)
                                    .foregroundStyle(.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                if selectedIds.contains(net.networkId) {
                                    Image(systemName: "checkmark")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.blue)
                                }
                            }
                        }
                    }
                }
            }
            .searchable(text: $search, prompt: "Rechercher un réseau")
            .navigationTitle("Réseaux")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Tout effacer") {
                        selectedIds = []
                    }
                    .disabled(selectedIds.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("OK") {
                        onApply()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private func toggle(_ id: String) {
        if selectedIds.contains(id) {
            selectedIds.removeAll { $0 == id }
        } else {
            selectedIds.append(id)
        }
    }
}

// MARK: - Sélection lignes (multi-select)

private struct InfoImageRoutesSelectSheet: View {
    let routes: [InfoImageRouteOption]
    let networkName: (InfoImageRouteOption) -> String?
    @Binding var selectedKeys: [String]
    let onApply: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var filtered: [InfoImageRouteOption] {
        guard !search.isEmpty else { return routes }
        return routes.filter { route in
            route.shortName.localizedCaseInsensitiveContains(search) ||
            route.routeId.localizedCaseInsensitiveContains(search) ||
            (networkName(route)?.localizedCaseInsensitiveContains(search) ?? false)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if routes.isEmpty {
                    Text("Aucune ligne pour les réseaux choisis")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(filtered) { route in
                        Button { toggle(route.id) } label: {
                            HStack(spacing: 12) {
                                Text(route.shortName)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(Color(hex: route.textColor) ?? .primary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color(hex: route.color) ?? .gray, in: RoundedRectangle(cornerRadius: 6))

                                if let net = networkName(route) {
                                    Text(net)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                } else {
                                    Spacer(minLength: 0)
                                }

                                if selectedKeys.contains(route.id) {
                                    Image(systemName: "checkmark")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.blue)
                                }
                            }
                        }
                    }
                }
            }
            .searchable(text: $search, prompt: "Rechercher une ligne")
            .navigationTitle("Lignes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Tout effacer") {
                        selectedKeys = []
                    }
                    .disabled(selectedKeys.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("OK") {
                        onApply()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private func toggle(_ id: String) {
        if selectedKeys.contains(id) {
            selectedKeys.removeAll { $0 == id }
        } else {
            selectedKeys.append(id)
        }
    }
}

// MARK: - Helpers UI

private struct DatePickerField: View {
    let label: String
    @Binding var isoDate: String
    let onChange: () -> Void
    @State private var date = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            DatePicker("", selection: $date, displayedComponents: .date)
                .labelsHidden()
                .datePickerStyle(.compact)
                .onAppear { bootstrapDate() }
                .onChange(of: isoDate) { _ in syncFromISO() }
                .onChange(of: date) { newValue in
                    isoDate = Self.isoString(from: newValue)
                    onChange()
                }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func bootstrapDate() {
        if isoDate.isEmpty {
            isoDate = Self.isoString(from: Date())
            date = Date()
            onChange()
        } else {
            syncFromISO()
        }
    }

    private func syncFromISO() {
        guard !isoDate.isEmpty else { return }
        if let d = Self.parseISO(isoDate) { date = d }
    }

    private static func isoString(from date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone.current
        return f.string(from: date)
    }

    private static func parseISO(_ iso: String) -> Date? {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone.current
        return f.date(from: String(iso.prefix(10)))
    }
}

/// Sélecteur système avec pipette (iOS 16+).
private struct InfoImageHexColorPicker: View {
    let label: String
    @Binding var hex: String
    let onChange: () -> Void

    private var colorBinding: Binding<Color> {
        Binding(
            get: { Color(hex: hex) ?? .red },
            set: { newColor in
                if let s = newColor.hexRGBString {
                    hex = s
                    onChange()
                }
            }
        )
    }

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(hex: hex) ?? .red)
                .frame(width: 44, height: 36)
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color(.separator), lineWidth: 0.5)
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(hex.uppercased())
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
            ColorPicker("", selection: colorBinding, supportsOpacity: false)
                .labelsHidden()
        }
        .padding(10)
        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct FlowWrap: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal: proposal, subviews: subviews).size
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(proposal: proposal, subviews: subviews)
        for (i, origin) in result.origins.enumerated() where i < subviews.count {
            subviews[i].place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }
    private func arrange(proposal: ProposedViewSize, subviews: Subviews) -> (size: CGSize, origins: [CGPoint]) {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        var origins: [CGPoint] = []
        for sub in subviews {
            let s = sub.sizeThatFits(.unspecified)
            if x > 0, x + s.width > maxW { x = 0; y += rowH + spacing; rowH = 0 }
            origins.append(CGPoint(x: x, y: y))
            rowH = max(rowH, s.height)
            x += s.width + spacing
        }
        return (CGSize(width: maxW, height: y + rowH), origins)
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}
