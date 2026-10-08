import SwiftUI

/// Liste des fiches horaires (PDF) d'un réseau via le portail Cityway.
struct CitywayTimetablesView: View {
    let network: BusNetwork
    let routes: [BusRoute]
    let searchText: String

    @StateObject private var vm: CitywayTimetablesViewModel
    @State private var pdfSheet: PDFSheetItem? = nil

    init(network: BusNetwork, routes: [BusRoute] = [], searchText: String = "") {
        self.network = network
        self.routes = routes
        self.searchText = searchText
        _vm = StateObject(wrappedValue: CitywayTimetablesViewModel(networkId: network.networkId))
    }

    /// Conserve l'ordre de l'onglet « Lignes » pour les fiches qui ont une
    /// correspondance avec une ligne du réseau. Les fiches sans correspondance
    /// connue restent ensuite dans l'ordre fourni par leur portail source.
    private var linesInDisplayOrder: [CitywayLine] {
        vm.lines.enumerated()
            .sorted { lhs, rhs in
                let lhsRouteIndex = matchedRoute(for: lhs.element)
                    .flatMap { route in routes.firstIndex(where: { $0.routeId == route.routeId }) }
                let rhsRouteIndex = matchedRoute(for: rhs.element)
                    .flatMap { route in routes.firstIndex(where: { $0.routeId == route.routeId }) }

                switch (lhsRouteIndex, rhsRouteIndex) {
                case let (lhsIndex?, rhsIndex?):
                    return lhsIndex == rhsIndex ? lhs.offset < rhs.offset : lhsIndex < rhsIndex
                case (.some, nil):
                    return true
                case (nil, .some):
                    return false
                case (nil, nil):
                    return lhs.offset < rhs.offset
                }
            }
            .map(\.element)
    }

    private var filteredLines: [CitywayLine] {
        let query = searchText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: .diacriticInsensitive, locale: .current)
            .lowercased()
        guard !query.isEmpty else { return linesInDisplayOrder }
        return linesInDisplayOrder.filter { line in
            let candidates: [String] = [
                line.code,
                line.number,
                line.name,
                line.displayName
            ].compactMap { $0 }
            return candidates.contains {
                $0.folding(options: .diacriticInsensitive, locale: .current).lowercased().contains(query)
            }
        }
    }

    var body: some View {
        Group {
            if vm.isLoading && vm.lines.isEmpty {
                loadingState
            } else if let error = vm.error, vm.lines.isEmpty {
                errorState(error)
            } else if vm.isMissingConfiguration {
                unsupportedNetworkState
            } else if vm.lines.isEmpty && !vm.isLoading {
                emptyState
            } else {
                content
            }
        }
        .task(id: network.networkId) { await vm.load() }
        .refreshable { await vm.reload() }
        .sheet(item: $pdfSheet) { item in
            CachedPDFViewer(remoteURL: item.url, title: item.title)
        }
    }

    // MARK: - States

    private var loadingState: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Chargement des fiches horaires…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private func errorState(_: String) -> some View {
        VStack(spacing: 14) {
            timetableUnavailableContent
            Button {
                Task { await vm.reload() }
            } label: {
                Label("Réessayer", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Color.blue, in: Capsule())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private var emptyState: some View {
        timetableUnavailableState
    }

    private var unsupportedNetworkState: some View {
        timetableUnavailableState
    }

    private var timetableUnavailableState: some View {
        timetableUnavailableContent
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
    }

    private var timetableUnavailableContent: some View {
        VStack(spacing: 14) {
            Image(systemName: "doc.richtext")
                .font(.system(size: 32, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("Fiches horaires indisponibles")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text("Les fiches horaires PDF ne sont pas disponibles pour ce réseau pour le moment.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 8)
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        let lines = filteredLines
        ScrollView {
            LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) {
                if lines.isEmpty {
                    EmptyStateView(
                        icon: "magnifyingglass",
                        title: "Aucun résultat",
                        subtitle: "Aucune fiche horaire ne correspond à votre recherche."
                    )
                    .padding(.vertical, 8)
                } else {
                    Section {
                        VStack(spacing: 0) {
                            ForEach(lines) { line in
                                LineTimetableRow(
                                    line: line,
                                    matchedRoute: matchedRoute(for: line),
                                    baseUrl: vm.baseUrl,
                                    onOpenAttachment: openAttachment
                                )
                            }
                        }
                        .background(Color(.secondarySystemGroupedBackground))
                    } header: {
                        Text("Fiches horaires PDF")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)
                            .tracking(0.4)
                            .padding(.horizontal, 16)
                            .padding(.top, 10)
                            .padding(.bottom, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(.systemBackground))
                    }
                }
            }
            .padding(.bottom, 20)
        }
        .background(Color(.systemBackground))
    }

    // MARK: - Interactions

    private func matchedRoute(for line: CitywayLine) -> BusRoute? {
        routes.first { route in
            OiseMobDisruptionFormatting.lineMatches(
                citywayLine: line,
                routeShortName: route.routeShortName ?? route.displayName,
                routeId: route.routeId
            )
        }
    }

    private func openAttachment(_ attachment: CitywayAttachment, baseUrl: String?) {
        guard let raw = attachment.url?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return
        }
        // Ilévia (media.ilevia.fr) : Cloudflare → proxy bus-connect.
        if IleviaTimetableService.needsProxy(raw),
           let proxied = IleviaTimetableService.proxiedURL(for: raw) {
            pdfSheet = PDFSheetItem(url: proxied)
            return
        }
        guard let url = CitywayService.shared.resolveAttachmentURL(raw, baseUrl: baseUrl) else { return }
        pdfSheet = PDFSheetItem(url: url)
    }
}

// MARK: - Row

private struct LineTimetableRow: View {
    let line: CitywayLine
    let matchedRoute: BusRoute?
    let baseUrl: String?
    let onOpenAttachment: (CitywayAttachment, String?) -> Void

    @State private var isExpanded = false

    private var attachments: [CitywayAttachment] {
        line.visibleAttachments
    }

    private var accentColor: Color {
        matchedRoute?.badgeColor ?? fallbackBadgeColor
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.22)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    badge

                    VStack(alignment: .leading, spacing: 2) {
                        AdaptiveMarqueeText(
                            text: line.displayName,
                            textStyle: .subheadline,
                            fontWeight: .medium,
                            foregroundStyle: .primary,
                            lineHeight: 20,
                            edgeFadeWidth: 8,
                            mode: .bounce
                        )
                        .layoutPriority(1)

                        if !attachments.isEmpty {
                            Text(attachmentsSummary)
                                .font(.caption2)
                                .foregroundStyle(Color(.tertiaryLabel))
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 8) {
                        if attachments.count > 1 {
                            Text("\(attachments.count)")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(accentColor.readableTextColor)
                                .frame(minWidth: 22, minHeight: 22)
                                .background(accentColor.opacity(0.88), in: Circle())
                        }

                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color(.tertiaryLabel))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, minHeight: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Ligne \(line.displayCode), \(line.displayName)"))
            .accessibilityHint(Text(isExpanded ? "Replier les fiches horaires" : "Déplier les fiches horaires"))

            if isExpanded {
                VStack(spacing: 8) {
                    ForEach(Array(attachments.enumerated()), id: \.offset) { _, attachment in
                        Button {
                            onOpenAttachment(attachment, baseUrl)
                        } label: {
                            attachmentRow(attachment)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 4)
                .padding(.leading, 16 + RouteBadgeMetrics.width + 12)
                .padding(.trailing, 16)
                .padding(.bottom, 12)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private var attachmentsSummary: String {
        switch attachments.count {
        case 0: return ""
        case 1: return "1 fiche horaire PDF"
        default: return "\(attachments.count) fiches horaires PDF"
        }
    }

    private func attachmentRow(_ attachment: CitywayAttachment) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(accentColor.opacity(0.14))
                    .frame(width: 40, height: 40)

                Image(systemName: "doc.richtext.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(accentColor)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(attachment.displayTitle)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)

                Label("PDF", systemImage: "arrow.down.doc")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .labelStyle(.titleAndIcon)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(accentColor)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(.tertiarySystemGroupedBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(accentColor.opacity(0.18), lineWidth: 0.8)
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityLabel(Text("Télécharger \(attachment.displayTitle)"))
        .accessibilityHint(Text("Ouvre la fiche horaire PDF"))
    }

    private var badge: some View {
        LinesRouteBadge(
            label: line.displayCode,
            backgroundColor: accentColor,
            textColor: matchedRoute?.badgeTextColor ?? fallbackBadgeColor.readableTextColor
        )
    }

    private var fallbackBadgeColor: Color {
        (Color(hex: line.color ?? "") ?? .blue).darken(by: 0.16)
    }
}

// MARK: - ViewModel

@MainActor
final class CitywayTimetablesViewModel: ObservableObject {
    let networkId: String

    @Published private(set) var lines: [CitywayLine] = []
    @Published private(set) var isLoading: Bool = false
    @Published private(set) var error: String? = nil
    @Published private(set) var isMissingConfiguration: Bool = false
    @Published private(set) var baseUrl: String? = nil

    private var didLoadOnce: Bool = false

    init(networkId: String) {
        self.networkId = networkId
    }

    func load() async {
        guard !didLoadOnce else { return }
        await fetch()
    }

    func reload() async {
        await fetch()
    }

    private func fetch() async {
        if isLoading { return }
        isLoading = true
        error = nil
        defer {
            isLoading = false
            didLoadOnce = true
        }

        do {
            // Ilévia : pas de Cityway — catalogue PDF via ilevia.fr (proxy Cloudflare).
            if IleviaTrafficSource.matches(tumNetworkId: networkId) {
                isMissingConfiguration = false
                baseUrl = IleviaTimetableService.mediaBaseURL
                let fetched = try await IleviaTimetableService.shared.fetchLines(force: didLoadOnce)
                lines = fetched.filter { !$0.visibleAttachments.isEmpty }
                if lines.isEmpty {
                    error = IleviaTimetableError.emptyCatalog.errorDescription
                }
                return
            }

            // Amétis (KEOL) : fiches PDF WordPress ametis.fr (+ couleurs Instant System).
            if InstantSystemNetworkSource.source(forTumNetworkId: networkId) != nil {
                isMissingConfiguration = false
                baseUrl = AmetisTimetableService.siteOrigin
                let fetched = try await AmetisTimetableService.shared.fetchLines(force: didLoadOnce)
                lines = fetched.filter { !$0.visibleAttachments.isEmpty }
                if lines.isEmpty {
                    error = AmetisTimetableError.emptyCatalog.errorDescription
                }
                return
            }

            let agency = try await fetchAgency()
            guard let agency else {
                isMissingConfiguration = true
                lines = []
                return
            }

            isMissingConfiguration = false
            baseUrl = agency.citywayBaseUrl

            let fetched = try await CitywayService.shared.fetchLines(
                tumNetworkId: networkId,
                networkCode: agency.networkCode,
                baseUrl: agency.citywayBaseUrl
            )
            lines = fetched.filter { !$0.visibleAttachments.isEmpty }
        } catch {
            if !(error is CancellationError) {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func fetchAgency() async throws -> Agency? {
        let agencies: [Agency] = try await SupabaseService.shared.fetch(
            from: "agency",
            query: ["network_id": "eq.\(networkId)"],
            select: "agency_id,network_id,agency_name,network_type,network_code,cityway_base_url",
            limit: 1
        )
        return agencies.first
    }
}
