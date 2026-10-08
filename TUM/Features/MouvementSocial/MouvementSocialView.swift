import SwiftUI
import UIKit

// MARK: - ViewModel

@MainActor
final class MouvementSocialViewModel: ObservableObject {
    @Published var event: MouvementSocialEvent?
    @Published var networksByRegion: [(region: String, items: [MSPublicNetworkItem])] = []
    @Published var favoriteNetworkIds: Set<String> = []
    @Published var isLoading = true
    @Published var isRefreshing = false
    @Published var notFound = false
    @Published var errorMessage: String?

    let slug: String

    init(slug: String) {
        self.slug = slug
    }

    var hasContent: Bool { event != nil }

    func load() async {
        isLoading = true
        errorMessage = nil
        notFound = false
        defer { isLoading = false }
        await fetchData()
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        await fetchData(preserveContentOnFailure: true)
    }

    private func fetchData(preserveContentOnFailure: Bool = false) async {
        do {
            guard let loadedEvent = try await MouvementSocialService.loadEvent(slug: slug) else {
                if !preserveContentOnFailure || event == nil {
                    notFound = true
                    event = nil
                }
                return
            }
            event = loadedEvent
            notFound = false
            errorMessage = nil

            let networks = try await MouvementSocialService.loadNetworks(eventId: loadedEvent.id)
            networksByRegion = Self.groupByRegion(networks)

            if let userId = AuthStore.shared.currentUser?.id {
                let favorites = try await SupabaseService.shared.fetchFavoriteNetworkIds(userId: userId)
                favoriteNetworkIds = Set(favorites)
            } else {
                favoriteNetworkIds = []
            }
        } catch {
            if Self.shouldIgnore(error) { return }
            if preserveContentOnFailure, event != nil { return }
            errorMessage = error.localizedDescription
        }
    }

    private static func shouldIgnore(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return false
    }

    var favoriteNetworks: [MSPublicNetworkItem] {
        networksByRegion
            .flatMap(\.items)
            .filter { favoriteNetworkIds.contains($0.networkId) }
            .sorted { $0.networkName.localizedCaseInsensitiveCompare($1.networkName) == .orderedAscending }
    }

    private static func groupByRegion(_ networks: [MSPublicNetworkItem]) -> [(region: String, items: [MSPublicNetworkItem])] {
        let grouped = Dictionary(grouping: networks, by: \.region)
        return grouped.keys.sorted { lhs, rhs in
            if lhs == "Autres" { return false }
            if rhs == "Autres" { return true }
            return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }.map { region in
            (
                region: region,
                items: (grouped[region] ?? []).sorted {
                    $0.networkName.localizedCaseInsensitiveCompare($1.networkName) == .orderedAscending
                }
            )
        }
    }
}

// MARK: - Page

struct MouvementSocialView: View {
    let slug: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var vm: MouvementSocialViewModel
    @ObservedObject private var auth = AuthStore.shared
    @State private var pdfSheet: PDFSheetItem?
    @State private var safariURL: SafariURL?
    @State private var showShareSheet = false
    @State private var shareItems: [Any] = []
    @State private var isPreparingShare = false

    init(slug: String) {
        self.slug = slug
        _vm = StateObject(wrappedValue: MouvementSocialViewModel(slug: slug))
    }

    var body: some View {
        Group {
            if vm.isLoading && !vm.hasContent {
                ProgressView("Chargement…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if vm.notFound && !vm.hasContent {
                EmptyStateView(
                    icon: "calendar.badge.exclamationmark",
                    title: "Événement introuvable",
                    subtitle: "Cette page n'existe pas ou n'est plus active."
                )
            } else if let error = vm.errorMessage, !vm.hasContent {
                VStack(spacing: 20) {
                    EmptyStateView(
                        icon: "exclamationmark.triangle",
                        title: "Erreur",
                        subtitle: error
                    )
                    Button("Réessayer") { Task { await vm.load() } }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if vm.hasContent {
                listContent
            } else {
                ProgressView("Chargement…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    MouvementSocialRouter.shared.clearPendingNavigation()
                    dismiss()
                } label: {
                    Label("Fermer", systemImage: "xmark")
                }
            }
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text(vm.event?.pageTitle ?? "Mouvement social")
                        .font(.headline)
                        .foregroundStyle(.white)
                    if let date = vm.event?.pageDate, !date.isEmpty {
                        Text(date)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
            }
            if vm.event != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await presentShareSheet() }
                    } label: {
                        if isPreparingShare {
                            ProgressView()
                                .tint(.white)
                        } else {
                            Image(systemName: "square.and.arrow.up")
                                .foregroundStyle(.white)
                        }
                    }
                    .disabled(isPreparingShare)
                }
            }
        }
        .toolbarBackground(toolbarColor, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .task { await vm.load() }
        .sheet(isPresented: $showShareSheet) {
            ShareSheet(items: shareItems)
        }
        .sheet(item: $pdfSheet) { item in
            CachedPDFViewer(remoteURL: item.url, title: item.title)
        }
        .sheet(item: $safariURL) { item in
            SafariSheet(url: item.url)
        }
        .trackNativeScreen(NativeAppScreen.mouvementSocialPath(slug))
    }

    private var listContent: some View {
        List {
            Section {
                Text(eventMessageText)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)

                if vm.event != nil {
                    Button {
                        Task { await presentShareSheet() }
                    } label: {
                        HStack(spacing: 8) {
                            if isPreparingShare {
                                ProgressView()
                                    .tint(.white)
                            } else {
                                Image(systemName: "square.and.arrow.up")
                            }
                            Text(isPreparingShare ? "Préparation…" : "Partager cette information")
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(toolbarColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(isPreparingShare)
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 12, trailing: 16))
                }
            } header: {
                Text(vm.event?.messageTitle ?? "Mouvement social")
            }

            Section {
                HStack(spacing: 0) {
                    legendChip(.aucunePerturbation)
                    Spacer(minLength: 8)
                    legendChip(.perturbations)
                    Spacer(minLength: 8)
                    legendChip(.enAttente)
                }
                .padding(.vertical, 4)
            } header: {
                Text("Légende")
            }

            if auth.isAuthenticated, !vm.favoriteNetworks.isEmpty {
                Section {
                    ForEach(vm.favoriteNetworks) { network in
                        MouvementSocialNetworkRow(
                            network: network,
                            isFavorite: true,
                            onOpenPDF: { pdfSheet = $0 },
                            onOpenSafari: { safariURL = $0 }
                        )
                    }
                } header: {
                    Text("Mes favoris")
                }
            }

            ForEach(vm.networksByRegion, id: \.region) { group in
                Section {
                    ForEach(group.items) { network in
                        MouvementSocialNetworkRow(
                            network: network,
                            isFavorite: vm.favoriteNetworkIds.contains(network.networkId),
                            onOpenPDF: { pdfSheet = $0 },
                            onOpenSafari: { safariURL = $0 }
                        )
                    }
                } header: {
                    Text(group.region)
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await vm.refresh() }
    }

    private var eventMessageText: String {
        let content = vm.event?.messageContent?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if content.isEmpty {
            return "Informations en cours de mise à jour."
        }
        return content
    }

    private func legendChip(_ status: MouvementSocialStatus) -> some View {
        VStack(spacing: 6) {
            Image(systemName: status.icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(status.color)
                .frame(width: 28, height: 28)
                .background(status.color.opacity(0.14), in: Circle())
            Text(status.label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity)
    }

    private var toolbarColor: Color {
        guard let event = vm.event else { return .orange }
        let name = colorScheme == .dark
            ? (event.navbarGradientDarkFrom ?? "orange-600")
            : (event.navbarGradientFrom ?? "orange-500")
        return MouvementSocialNavbarColors.color(name)
    }

    @MainActor
    private func presentShareSheet() async {
        guard let event = vm.event, !isPreparingShare else { return }
        isPreparingShare = true
        defer { isPreparingShare = false }

        let text = MouvementSocialFormatting.shareMessage(for: event)
        var items: [Any] = []

        if let image = MouvementSocialShareImageGenerator.generate(for: event, colorScheme: colorScheme) {
            items.append(image)
        }
        items.append(text)

        shareItems = items
        showShareSheet = true
    }
}

// MARK: - Network row

private struct MouvementSocialNetworkRow: View {
    let network: MSPublicNetworkItem
    let isFavorite: Bool
    let onOpenPDF: (PDFSheetItem) -> Void
    let onOpenSafari: (SafariURL) -> Void

    @State private var isExpanded = false
    @State private var attachments: [MouvementSocialAttachment] = []
    @State private var attachmentsLoading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                guard network.hasExpandableContent else { return }
                withAnimation(.easeInOut(duration: 0.2)) {
                    isExpanded.toggle()
                }
                if isExpanded {
                    Task { await loadAttachmentsIfNeeded() }
                }
            } label: {
                networkHeader
            }
            .buttonStyle(.plain)

            if isExpanded, network.hasExpandableContent {
                expandedContent
                    .padding(.top, 10)
                    .padding(.leading, 44)
            }
        }
        .padding(.vertical, 2)
    }

    private var networkHeader: some View {
        HStack(spacing: 12) {
            BundleLogoImage(
                url: network.logoURL,
                maxHeight: 24,
                horizontalPadding: 0,
                verticalPadding: 2
            )
            .frame(width: 32, height: 28)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(network.networkName)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if isFavorite {
                        Image(systemName: "heart.fill")
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }
                }
                Text(network.agencyName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            Image(systemName: network.entry.status.icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(network.entry.status.color)
                .accessibilityLabel(network.entry.status.label)

            if network.hasExpandableContent {
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var expandedContent: some View {
        let message = network.entry.message.trimmingCharacters(in: .whitespacesAndNewlines)
        if !message.isEmpty {
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }

        if attachmentsLoading {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
        } else if !attachments.isEmpty {
            VStack(spacing: 0) {
                ForEach(attachments) { attachment in
                    Button {
                        openAttachment(attachment)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: MouvementSocialAttachmentRules.icon(for: attachment.resolvedMimeType))
                                .foregroundStyle(.blue)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(attachment.fileName)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                    .lineLimit(3)
                                Text(MouvementSocialFormatting.fileSize(attachment.resolvedFileSize))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "doc.text.magnifyingglass")
                                .font(.caption)
                                .foregroundStyle(.blue)
                        }
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, message.isEmpty ? 0 : 8)
        }
    }

    private func openAttachment(_ attachment: MouvementSocialAttachment) {
        guard let url = MouvementSocialAttachmentRules.resolvedURL(for: attachment.fileUrl) else { return }
        if MouvementSocialAttachmentRules.isPDF(attachment) {
            onOpenPDF(PDFSheetItem(url: url, title: attachment.fileName))
        } else {
            onOpenSafari(SafariURL(url: url, title: attachment.fileName))
        }
    }

    private func loadAttachmentsIfNeeded() async {
        guard let msId = network.entry.id, attachments.isEmpty, !attachmentsLoading else { return }
        attachmentsLoading = true
        defer { attachmentsLoading = false }
        attachments = (try? await MouvementSocialService.loadAttachments(mouvementSocialId: msId)) ?? []
    }
}

// MARK: - Share image (Facebook ignore le texte seul)

private enum MouvementSocialShareImageGenerator {
    private static let canvasSize = CGSize(width: 1200, height: 630)
    private static let horizontalMargin: CGFloat = 40

    @MainActor
    static func generate(for event: MouvementSocialEvent, colorScheme: ColorScheme) -> UIImage? {
        let fromName = colorScheme == .dark
            ? (event.navbarGradientDarkFrom ?? "orange-600")
            : (event.navbarGradientFrom ?? "orange-500")
        let toName = colorScheme == .dark
            ? (event.navbarGradientDarkTo ?? "red-700")
            : (event.navbarGradientTo ?? "red-600")

        let renderer = UIGraphicsImageRenderer(size: canvasSize)
        return renderer.image { rendererContext in
            let context = rendererContext.cgContext
            drawGradient(from: UIColor(MouvementSocialNavbarColors.color(fromName)),
                         to: UIColor(MouvementSocialNavbarColors.color(toName)),
                         in: context)

            var y = horizontalMargin

            if let logo = UIImage(named: "busconnect-logo") {
                let logoHeight: CGFloat = 72
                let aspect = logo.size.width / max(logo.size.height, 1)
                let logoWidth = logoHeight * aspect
                logo.draw(in: CGRect(x: horizontalMargin, y: y, width: logoWidth, height: logoHeight))
                y += logoHeight + 48
            } else {
                y += 16
            }

            if let messageTitle = event.messageTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !messageTitle.isEmpty {
                y = drawLines(
                    [messageTitle.uppercased()],
                    at: y,
                    font: .boldSystemFont(ofSize: 32),
                    color: UIColor.white.withAlphaComponent(0.95),
                    lineHeight: 38,
                    context: context
                )
                y += 8
            }

            y = drawLines(
                [event.pageTitle],
                at: y,
                font: .boldSystemFont(ofSize: 48),
                color: .white,
                lineHeight: 54,
                context: context
            )
            y += 10

            y = drawLines(
                [event.pageDate],
                at: y,
                font: .boldSystemFont(ofSize: 36),
                color: UIColor.white.withAlphaComponent(0.92),
                lineHeight: 42,
                context: context
            )
            y += 20

            let message = event.messageContent?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !message.isEmpty {
                let lines = wrap(
                    message,
                    font: .systemFont(ofSize: 28, weight: .medium),
                    maxWidth: canvasSize.width - horizontalMargin * 2
                )
                y = drawLines(
                    Array(lines.prefix(7)),
                    at: y,
                    font: .systemFont(ofSize: 28, weight: .medium),
                    color: .white,
                    lineHeight: 36,
                    context: context
                )
            }

            let footer = "Téléchargez Bus Connect sur l'App Store"
            drawLines(
                [footer],
                at: canvasSize.height - 72,
                font: .systemFont(ofSize: 26, weight: .semibold),
                color: UIColor.white.withAlphaComponent(0.88),
                lineHeight: 32,
                context: context
            )
        }
    }

    private static func drawGradient(from: UIColor, to: UIColor, in context: CGContext) {
        let colors = [from.cgColor, to.cgColor] as CFArray
        let space = CGColorSpaceCreateDeviceRGB()
        guard let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) else { return }
        context.drawLinearGradient(
            gradient,
            start: .zero,
            end: CGPoint(x: canvasSize.width, y: 0),
            options: []
        )
    }

    @discardableResult
    private static func drawLines(
        _ lines: [String],
        at startY: CGFloat,
        font: UIFont,
        color: UIColor,
        lineHeight: CGFloat,
        context: CGContext
    ) -> CGFloat {
        var y = startY
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color
        ]
        for line in lines {
            (line as NSString).draw(at: CGPoint(x: horizontalMargin, y: y), withAttributes: attrs)
            y += lineHeight
        }
        return y
    }

    private static func wrap(_ text: String, font: UIFont, maxWidth: CGFloat) -> [String] {
        guard !text.isEmpty else { return [] }
        let words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        var lines: [String] = []
        var current = ""

        for word in words {
            let candidate = current.isEmpty ? word : "\(current) \(word)"
            let width = (candidate as NSString).size(withAttributes: [.font: font]).width
            if width <= maxWidth {
                current = candidate
            } else {
                if !current.isEmpty { lines.append(current) }
                current = word
            }
        }
        if !current.isEmpty { lines.append(current) }
        return lines
    }
}
