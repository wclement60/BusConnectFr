import SwiftUI

// MARK: - ViewModel

@MainActor
final class SupportTicketsViewModel: ObservableObject {
    @Published var tickets: [SupportTicket] = []
    @Published var isLoading = false
    @Published var error: String? = nil
    @Published var filterStatus: String? = nil

    var unreadCount: Int { tickets.filter { $0.hasUnreadReply }.count }

    func load() async {
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            tickets = try await SupabaseService.shared.getUserTickets(status: filterStatus)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func createTicket(
        subject: String,
        category: String,
        priority: String,
        message: String
    ) async throws -> String {
        let number = try await SupabaseService.shared.createSupportTicket(
            subject: subject,
            category: category,
            priority: priority,
            initialMessage: message
        )
        await load()
        return number
    }
}

// MARK: - Main view

struct SupportTicketsView: View {
    @StateObject private var vm = SupportTicketsViewModel()
    @ObservedObject private var router = NotificationRouter.shared
    @ObservedObject private var auth = AuthStore.shared
    @State private var showCreate = false
    @State private var createdTicketNumber: String? = nil
    @State private var showSuccess = false
    @State private var navigationPath: [(ticketId: Int, ticketNumber: String)] = []

    var body: some View {
        Group {
            if !auth.isAuthenticated {
                authRequiredState
            } else if vm.isLoading && vm.tickets.isEmpty {
                ProgressView("Chargement…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = vm.error {
                TicketEmptyState(
                    icon: "exclamationmark.triangle",
                    title: "Erreur",
                    subtitle: error,
                    actionLabel: "Réessayer"
                ) { Task { await vm.load() } }
            } else if vm.tickets.isEmpty {
                TicketEmptyState(
                    icon: "tray",
                    title: "Aucun ticket",
                    subtitle: "Vous n'avez pas encore de ticket de support.\nAppuyez sur + pour en créer un.",
                    actionLabel: "Nouveau ticket"
                ) { showCreate = true }
            } else {
                ticketList
            }
        }
        .navigationTitle("Support")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            if auth.isAuthenticated {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showCreate = true } label: {
                        Image(systemName: "plus")
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    filterMenu
                }
            }
        }
        .refreshable { await vm.load() }
        .sheet(isPresented: $showCreate) {
            CreateTicketSheet { number in
                createdTicketNumber = number
                showSuccess = true
            }
        }
        .alert("Ticket créé !", isPresented: $showSuccess) {
            Button("OK", role: .cancel) {}
        } message: {
            if let num = createdTicketNumber {
                Text("Votre ticket \(num) a bien été créé. Notre équipe vous répondra rapidement.")
            }
        }
        .task { await vm.load() }
        .onAppear {
            if let pending = router.pendingTicket {
                navigationPath = [pending]
                router.pendingTicket = nil
            }
        }
        .onChange(of: router.pendingTicket?.ticketId) { _ in
            if let pending = router.pendingTicket {
                navigationPath = [pending]
                router.pendingTicket = nil
            }
        }
    }

    // MARK: - Auth required

    private var authRequiredState: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "person.crop.circle.badge.exclamationmark")
                .font(.system(size: 52))
                .foregroundStyle(.secondary)
            VStack(spacing: 6) {
                Text("Connexion requise")
                    .font(.title3.bold())
                Text("Connectez-vous ou créez un compte pour accéder au support et créer des tickets.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - List

    private var ticketList: some View {
        List {
            ForEach(vm.tickets) { ticket in
                NavigationLink {
                    TicketDetailView(ticketId: ticket.id, ticketNumber: ticket.ticketNumber)
                } label: {
                    TicketCard(ticket: ticket)
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            }
        }
        .listStyle(.insetGrouped)
        // Navigation depuis notification push
        .navigationDestination(isPresented: Binding(
            get: { !navigationPath.isEmpty },
            set: { if !$0 { navigationPath = [] } }
        )) {
            if let dest = navigationPath.first {
                TicketDetailView(ticketId: dest.ticketId, ticketNumber: dest.ticketNumber)
            }
        }
    }

    // MARK: - Filter menu

    private var filterMenu: some View {
        Menu {
            Button {
                vm.filterStatus = nil
                Task { await vm.load() }
            } label: {
                Label("Tous", systemImage: vm.filterStatus == nil ? "checkmark" : "tray.full")
            }
            Divider()
            ForEach(["open", "in_progress", "waiting_user", "resolved", "closed"], id: \.self) { status in
                Button {
                    vm.filterStatus = status
                    Task { await vm.load() }
                } label: {
                    Label(statusLabel(status), systemImage: vm.filterStatus == status ? "checkmark" : "circle")
                }
            }
        } label: {
            Label("Filtrer", systemImage: "line.3.horizontal.decrease.circle\(vm.filterStatus != nil ? ".fill" : "")")
                .labelStyle(.iconOnly)
        }
    }

    private func statusLabel(_ status: String) -> String {
        switch status {
        case "open": return "Ouverts"
        case "in_progress": return "En cours"
        case "waiting_user": return "En attente"
        case "resolved": return "Résolus"
        case "closed": return "Fermés"
        default: return status
        }
    }
}

// MARK: - Empty state (iOS 16 compatible)

private struct TicketEmptyState: View {
    let icon: String
    let title: String
    let subtitle: String
    let actionLabel: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: icon)
                .font(.system(size: 52))
                .foregroundStyle(.secondary)
            VStack(spacing: 6) {
                Text(title)
                    .font(.title3.bold())
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            Button(actionLabel, action: action)
                .buttonStyle(.borderedProminent)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Ticket card

private struct TicketCard: View {
    let ticket: SupportTicket

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(ticket.ticketNumber)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    Text(ticket.subject)
                        .font(.subheadline.bold())
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                }
                Spacer()
                statusBadge
            }

            HStack(spacing: 8) {
                Label(ticket.categoryDisplay, systemImage: ticket.categoryIcon)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer()

                if let date = ticket.createdAt {
                    Text(Self.dateFormatter.string(from: date))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }

            if let count = ticket.messageCount, count > 0 {
                HStack(spacing: 4) {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(.caption2)
                    Text("\(count) message\(count > 1 ? "s" : "")")
                        .font(.caption)
                }
                .foregroundStyle(ticket.hasUnreadReply ? .purple : .secondary)
                .fontWeight(ticket.hasUnreadReply ? .semibold : .regular)
            }
        }
        .padding(.vertical, 4)
        .overlay(alignment: .leading) {
            if ticket.hasUnreadReply {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.purple)
                    .frame(width: 3)
                    .padding(.vertical, 2)
                    .offset(x: -16)
            }
        }
    }

    private var statusBadge: some View {
        Text(ticket.statusDisplay)
            .font(.caption2.bold())
            .foregroundStyle(ticket.statusColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(ticket.statusColor.opacity(0.12), in: Capsule())
            .overlay(Capsule().strokeBorder(ticket.statusColor.opacity(0.25), lineWidth: 0.5))
    }
}

// MARK: - Create ticket sheet

struct CreateTicketSheet: View {
    var initialCategory: String = "information"
    var initialPriority: String = "medium"
    var initialSubject: String = ""
    var initialMessage: String = ""
    var onCreated: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var connectPlus = ConnectPlusStore.shared
    @State private var subject = ""
    @State private var category = "information"
    @State private var priority = "medium"
    @State private var message = ""
    @State private var selectedNetwork: BusNetwork? = nil
    @State private var selectedRoute: BusRoute? = nil
    @State private var networks: [BusNetwork] = []
    @State private var routes: [BusRoute] = []
    @State private var loadingNetworks = false
    @State private var loadingRoutes = false
    @State private var isSubmitting = false
    @State private var error: String? = nil
    @State private var showNetworkPicker = false
    @State private var showRoutePicker = false

    private let categories: [(id: String, label: String, icon: String)] = [
        ("retard_avance", "Retard / Avance", "clock.badge.exclamationmark"),
        ("information", "Information", "info.circle"),
        ("partenariat", "Partenariat", "briefcase"),
        ("technique", "Technique", "wrench.and.screwdriver")
    ]

    private let priorities: [(id: String, label: String)] = [
        ("low", "Basse"),
        ("medium", "Moyenne"),
        ("high", "Haute"),
        ("urgent", "Urgente")
    ]

    private var isRetardCategory: Bool { category == "retard_avance" }

    private var canUseUrgentPriority: Bool { connectPlus.hasConnectPlusAccess }

    private var selectablePriorities: [(id: String, label: String)] {
        if canUseUrgentPriority { return priorities }
        return priorities.filter { $0.id != "urgent" }
    }

    private var effectivePriority: String {
        if priority == "urgent", !canUseUrgentPriority { return "high" }
        return priority
    }

    private func clampPriorityIfNeeded() {
        if priority == "urgent", !canUseUrgentPriority {
            priority = "high"
        }
    }

    var canSubmit: Bool {
        !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !isSubmitting
    }

    var body: some View {
        NavigationStack {
            Form {
                // Catégorie
                Section("Catégorie") {
                    ForEach(categories, id: \.id) { cat in
                        Button {
                            withAnimation { category = cat.id }
                            if cat.id != "retard_avance" {
                                selectedNetwork = nil
                                selectedRoute = nil
                                routes = []
                            }
                        } label: {
                            HStack {
                                Label(cat.label, systemImage: cat.icon)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if category == cat.id {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.blue)
                                        .fontWeight(.semibold)
                                }
                            }
                        }
                    }
                }

                // Réseau & Ligne (si retard/avance)
                if isRetardCategory {
                    Section {
                        // Réseau
                        Button {
                            if networks.isEmpty { Task { await loadNetworks() } }
                            showNetworkPicker = true
                        } label: {
                            HStack {
                                Label("Réseau", systemImage: "network")
                                    .foregroundStyle(.primary)
                                Spacer()
                                if loadingNetworks {
                                    ProgressView().scaleEffect(0.8)
                                } else if let net = selectedNetwork {
                                    Text(net.networkName)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                } else {
                                    Text("Sélectionner")
                                        .foregroundStyle(.secondary)
                                }
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }

                        // Ligne (si réseau sélectionné)
                        if selectedNetwork != nil {
                            Button {
                                showRoutePicker = true
                            } label: {
                                HStack {
                                    Label("Ligne", systemImage: "tram.fill")
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if loadingRoutes {
                                        ProgressView().scaleEffect(0.8)
                                    } else if let route = selectedRoute {
                                        routeBadge(route)
                                    } else {
                                        Text("Sélectionner")
                                            .foregroundStyle(.secondary)
                                    }
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                    } header: {
                        Text("Ligne concernée")
                    } footer: {
                        Text("Optionnel — permet à notre équipe de localiser le problème plus rapidement.")
                            .font(.caption)
                    }
                }

                // Sujet
                Section("Sujet") {
                    TextField("Décrivez brièvement votre problème", text: $subject)
                        .submitLabel(.next)
                }

                // Priorité
                Section {
                    Picker("Priorité", selection: $priority) {
                        ForEach(selectablePriorities, id: \.id) { p in
                            Text(p.label).tag(p.id)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.vertical, 2)
                } footer: {
                    if !canUseUrgentPriority {
                        Text("La priorité urgente est réservée aux abonnés CONNECT+.")
                            .font(.caption)
                    }
                }

                // Message
                Section("Message") {
                    TextEditor(text: $message)
                        .frame(minHeight: 120)
                }

                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .font(.callout)
                    }
                }

                Section {
                    Button {
                        Task { await submit() }
                    } label: {
                        HStack {
                            Spacer()
                            if isSubmitting {
                                ProgressView().padding(.trailing, 8)
                            }
                            Text(isSubmitting ? "Envoi en cours…" : "Envoyer le ticket")
                                .fontWeight(.semibold)
                            Spacer()
                        }
                    }
                    .disabled(!canSubmit)
                }
            }
            .navigationTitle("Nouveau ticket")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Annuler") { dismiss() }
                }
            }
            .sheet(isPresented: $showNetworkPicker) {
                NetworkPickerSheet(networks: networks, isLoading: loadingNetworks) { net in
                    selectedNetwork = net
                    selectedRoute = nil
                    routes = []
                    if net != nil { Task { await loadRoutes() } }
                }
            }
            .sheet(isPresented: $showRoutePicker) {
                RoutePickerSheet(routes: routes, isLoading: loadingRoutes) { route in
                    selectedRoute = route
                }
            }
            .task { await loadNetworks() }
            .onAppear {
                category = initialCategory
                priority = initialPriority
                clampPriorityIfNeeded()
                if subject.isEmpty, !initialSubject.isEmpty {
                    subject = initialSubject
                }
                if message.isEmpty, !initialMessage.isEmpty {
                    message = initialMessage
                }
            }
            .onChange(of: connectPlus.hasConnectPlusAccess) { _ in
                clampPriorityIfNeeded()
            }
        }
    }

    private func routeBadge(_ route: BusRoute) -> some View {
        Text(route.displayName)
            .font(.caption.bold())
            .foregroundStyle(route.badgeTextColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(route.badgeColor, in: RoundedRectangle(cornerRadius: 6))
    }

    private func loadNetworks() async {
        loadingNetworks = true
        defer { loadingNetworks = false }
        networks = (try? await SupabaseService.shared.fetch(
            from: "networks",
            select: "network_id,network_name,network_description,region",
            order: "network_name"
        )) ?? []
    }

    private func loadRoutes() async {
        guard let net = selectedNetwork else { return }
        loadingRoutes = true
        defer { loadingRoutes = false }
        routes = (try? await SupabaseService.shared.fetch(
            from: "routes",
            query: ["network_id": "eq.\(net.networkId)"],
            select: "route_id,network_id,route_short_name,route_long_name,route_desc,route_type,route_color,route_text_color,etat,display_order,route_sort_order",
            order: "display_order,route_short_name"
        )) ?? []
    }

    private func submit() async {
        guard canSubmit else { return }
        isSubmitting = true
        error = nil
        defer { isSubmitting = false }
        do {
            let number = try await SupabaseService.shared.createSupportTicket(
                subject: subject.trimmingCharacters(in: .whitespacesAndNewlines),
                category: category,
                priority: effectivePriority,
                initialMessage: message.trimmingCharacters(in: .whitespacesAndNewlines),
                networkId: selectedNetwork?.networkId,
                routeId: selectedRoute?.routeId
            )
            dismiss()
            onCreated(number)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Network picker sheet

private struct NetworkPickerSheet: View {
    let networks: [BusNetwork]
    let isLoading: Bool
    let onSelect: (BusNetwork?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var filtered: [BusNetwork] {
        guard !search.isEmpty else { return networks }
        return networks.filter {
            $0.networkName.localizedCaseInsensitiveContains(search) ||
            $0.agencyName.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("Chargement des réseaux…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Button {
                            onSelect(nil)
                            dismiss()
                        } label: {
                            HStack {
                                Text("Aucun réseau").foregroundStyle(.secondary)
                                Spacer()
                            }
                        }
                        ForEach(filtered) { network in
                            Button {
                                onSelect(network)
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(network.networkName)
                                        .foregroundStyle(.primary)
                                        .fontWeight(.medium)
                                    if let region = network.region {
                                        Text(region)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    .searchable(text: $search, prompt: "Rechercher un réseau")
                }
            }
            .navigationTitle("Choisir un réseau")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Annuler") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Route picker sheet

private struct RoutePickerSheet: View {
    let routes: [BusRoute]
    let isLoading: Bool
    let onSelect: (BusRoute?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var filtered: [BusRoute] {
        guard !search.isEmpty else { return routes }
        return routes.filter {
            ($0.routeShortName ?? "").localizedCaseInsensitiveContains(search) ||
            ($0.routeLongName ?? "").localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("Chargement des lignes…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Button {
                            onSelect(nil)
                            dismiss()
                        } label: {
                            Text("Aucune ligne").foregroundStyle(.secondary)
                        }
                        ForEach(filtered) { route in
                            Button {
                                onSelect(route)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    Text(route.displayName)
                                        .font(.caption.bold())
                                        .foregroundStyle(route.badgeTextColor)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(route.badgeColor, in: RoundedRectangle(cornerRadius: 6))
                                        .frame(minWidth: 44)

                                    VStack(alignment: .leading, spacing: 2) {
                                        if let long = route.routeLongName, !long.isEmpty {
                                            Text(long)
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                        }
                                        if let desc = route.routeDesc, !desc.isEmpty {
                                            Text(desc)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .searchable(text: $search, prompt: "Rechercher une ligne")
                }
            }
            .navigationTitle("Choisir une ligne")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Annuler") { dismiss() }
                }
            }
        }
    }
}
