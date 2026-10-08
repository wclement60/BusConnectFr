import Foundation
import Combine

enum NetworkFavoriteToggleOutcome {
    case completed
    /// Retrait bloqué tant que l'utilisateur n'a pas confirmé (lignes favorites sur ce réseau).
    case needsConfirmation(network: BusNetwork, favoriteLineCount: Int)
}

extension Notification.Name {
    /// Publié quand la liste des réseaux favoris côté serveur peut avoir changé (accueil, etc.).
    static let favoriteNetworksDidChange = Notification.Name("com.tum.favoriteNetworksDidChange")
    /// Menu → Accueil : revenir à la racine du NavigationStack (sans page blanche).
    static let popHomeToRoot = Notification.Name("com.tum.popHomeToRoot")
    /// Menu → Plan interactif (navigation push depuis l'accueil).
    static let showInteractivePlan = Notification.Name("com.tum.showInteractivePlan")
    /// Menu → Calcul d'itinéraire (navigation push depuis l'accueil).
    static let showItinerary = Notification.Name("com.tum.showItinerary")
    /// Menu → Horaires train SNCF (navigation push depuis l'accueil).
    static let showTrainSchedules = Notification.Name("com.tum.showTrainSchedules")
    /// Menu → Info Trafic (sheet depuis MainTabView).
    static let showAlertsSheet = Notification.Name("com.tum.showAlertsSheet")
    /// Réseau par défaut modifié (object: String? networkId ou absent).
    static let defaultNetworkDidChange = Notification.Name("com.tum.defaultNetworkDidChange")
}

/// Résultat de recherche « ligne » sur tous les réseaux (accueil, liste réseaux).
struct GlobalLineSearchHit: Identifiable {
    let network: BusNetwork
    let route: BusRoute
    var id: String { route.id }
}

@MainActor
final class HomeViewModel: ObservableObject {
    @Published var networksByRegion: [(region: String, networks: [BusNetwork])] = []
    @Published var favoriteNetworks: [BusNetwork] = []
    @Published var favoriteNetworkIds: Set<String> = []
    @Published var selectedRegion: String = "Toutes"
    @Published var activeAlerts: [TrafficInfo] = []
    @Published var isLoading = false
    @Published var error: String? = nil
    @Published var defaultNetworkId: String? = nil
    /// Lignes correspondant à la recherche (tous réseaux chargés).
    @Published private(set) var globalLineSearchResults: [GlobalLineSearchHit] = []
    @Published private(set) var globalLineSearchLoading = false

    private var lineSearchDebounceTask: Task<Void, Never>?

    var regions: [String] {
        networksByRegion.map(\.region)
    }

    var displayedGroups: [(region: String, networks: [BusNetwork])] {
        guard selectedRegion != "Toutes" else { return networksByRegion }
        return networksByRegion.filter { $0.region == selectedRegion }
    }

    /// Vide les données liées au compte (favoris, réseau par défaut) sans toucher aux réseaux globaux.
    func clearUserData() {
        favoriteNetworks = []
        favoriteNetworkIds = []
        defaultNetworkId = nil
    }

    var defaultNetwork: BusNetwork? {
        guard let id = defaultNetworkId else { return nil }
        return networksByRegion.flatMap(\.networks).first {
            SupabaseService.networkIdsMatch($0.networkId, id)
        }
    }

    func cancelScheduledLineSearch() {
        lineSearchDebounceTask?.cancel()
        lineSearchDebounceTask = nil
    }

    func clearGlobalLineSearch() {
        cancelScheduledLineSearch()
        globalLineSearchResults = []
        globalLineSearchLoading = false
    }

    /// Recherche de lignes (debounce côté appelant via `scheduleGlobalLineSearch`).
    func scheduleGlobalLineSearch(query raw: String) {
        lineSearchDebounceTask?.cancel()
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            globalLineSearchResults = []
            globalLineSearchLoading = false
            return
        }
        globalLineSearchLoading = true
        lineSearchDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard let self, !Task.isCancelled else { return }
            await self.performGlobalLineSearch(trimmed: trimmed)
        }
    }

    private func performGlobalLineSearch(trimmed: String) async {
        defer { if !Task.isCancelled { globalLineSearchLoading = false } }
        guard let pattern = Self.makePostgrestIlikePattern(trimmed) else {
            globalLineSearchResults = []
            return
        }
        let netMap = Dictionary(uniqueKeysWithValues: networksByRegion.flatMap(\.networks).map { ($0.networkId, $0) })
        guard !netMap.isEmpty else {
            globalLineSearchResults = []
            return
        }
        let publishedIDFM = (try? await GTFSAppSource.resolve(networkId: IDFMTransportSource.networkId))
        let cachedIDFM = publishedIDFM == false ? await IDFMTransportService.shared.cachedRoutes() : nil
        guard !Task.isCancelled else { return }
        let cachedMatches = Self.matchingIDFMRoutes(cachedIDFM ?? [], query: trimmed)
        if cachedIDFM != nil {
            publishLineSearch(routes: cachedMatches, networks: netMap)
        }
        async let idfmRoutes: [BusRoute]? = loadIDFMSearchRoutes(published: publishedIDFM)
        var routes: [BusRoute] = []
        do {
            let orClause =
                "(route_short_name.ilike.\(pattern),route_long_name.ilike.\(pattern),route_desc.ilike.\(pattern),route_id.ilike.\(pattern))"
            routes = try await SupabaseService.shared.fetch(
                from: "routes",
                query: ["or": orClause],
                order: "network_id,route_short_name",
                limit: 120
            )
        } catch {
            // Le catalogue API reste consultable si la recherche des autres réseaux échoue.
        }
        guard !Task.isCancelled else { return }
        routes.removeAll { IDFMTransportSource.matches($0.networkId) }
        if cachedIDFM != nil {
            publishLineSearch(routes: routes + cachedMatches, networks: netMap)
            // Les résultats locaux sont déjà complets. Le rafraîchissement du
            // catalogue IDFM ne bloque ni l'affichage ni la recherche des autres réseaux.
            globalLineSearchLoading = false
        }
        let refreshedIDFM = await idfmRoutes
        guard !Task.isCancelled else { return }
        let apiMatches = refreshedIDFM.map { Self.matchingIDFMRoutes($0, query: trimmed) } ?? cachedMatches
        publishLineSearch(routes: routes + apiMatches, networks: netMap)
    }

    private static func matchingIDFMRoutes(_ routes: [BusRoute], query: String) -> [BusRoute] {
        Array(routes.lazy.filter { route in
            [route.routeShortName, route.routeLongName, route.routeDesc, route.routeId]
                .compactMap { $0 }
                .contains { $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }.prefix(120))
    }

    private func loadIDFMSearchRoutes(published: Bool?) async -> [BusRoute]? {
        guard let published else { return nil }
        if published {
            return try? await GTFSAppDataService.shared.routes(networkId: IDFMTransportSource.networkId)
        }
        return try? await IDFMTransportService.shared.routes()
    }

    private func publishLineSearch(routes: [BusRoute], networks: [String: BusNetwork]) {
        var hits: [GlobalLineSearchHit] = []
        var seenRouteKeys = Set<String>()
        for route in routes where BusRouteDisplaySort.isRouteVisible(route) {
            guard let net = networks[route.networkId] else { continue }
            guard seenRouteKeys.insert(route.id).inserted else { continue }
            hits.append(GlobalLineSearchHit(network: net, route: route))
        }
        hits.sort { a, b in
            let n = a.network.networkName.localizedCaseInsensitiveCompare(b.network.networkName)
            if n != .orderedSame { return n == .orderedAscending }
            return a.route.displayName.localizedStandardCompare(b.route.displayName) == .orderedAscending
        }
        globalLineSearchResults = hits
    }

    /// Motif `*…*` pour filtres PostgREST `ilike` (sans caractères réservés LIKE / filtres).
    private static func makePostgrestIlikePattern(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let blocked = "*%_\\(),"
        s = String(s.map { blocked.contains($0) ? " " : $0 })
        let collapsed = s.split(whereSeparator: \.isWhitespace).filter { !$0.isEmpty }.joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        return "*\(collapsed)*"
    }

    func load() async {
        guard networksByRegion.isEmpty else { return }
        await refresh()
    }

    func refresh() async {
        isLoading = true
        error = nil
        async let nets = fetchNetworksWithAgency()
        async let alerts = try? fetchAlerts()
        do {
            let allNets = try await nets
            networksByRegion = groupByRegion(allNets)
            await loadFavoriteNetworks(allNetworks: allNets)
            await loadDefaultNetworkId()
            // Couleurs primaires des logos avant l’affichage des cards.
            Task(priority: .utility) {
                await NetworkBrandColor.prefetch(networks: allNets)
            }
        } catch {
            // IDFM ne dépend pas du référentiel en BDD. Garder également les
            // réseaux déjà chargés lors d'un échec de rafraîchissement.
            let available = IDFMTransportSource.includingNetwork(in: networksByRegion.flatMap(\.networks))
            networksByRegion = groupByRegion(available)
            await loadFavoriteNetworks(allNetworks: available)
            await loadDefaultNetworkId()
        }
        if let loadedAlerts = await alerts { activeAlerts = loadedAlerts }
        isLoading = false
    }

    func loadDefaultNetworkId() async {
        guard let userId = AuthStore.shared.currentUser?.id else {
            defaultNetworkId = nil
            return
        }
        defaultNetworkId = try? await SupabaseService.shared.fetchDefaultNetworkId(userId: userId)
    }

    // MARK: - Favorite networks

    func loadFavoriteNetworks(allNetworks: [BusNetwork]? = nil) async {
        guard let userId = AuthStore.shared.currentUser?.id else {
            favoriteNetworks = []
            favoriteNetworkIds = []
            return
        }
        guard let ids = try? await SupabaseService.shared.fetchFavoriteNetworkIds(userId: userId) else { return }
        favoriteNetworkIds = Set(ids)
        let source = allNetworks ?? networksByRegion.flatMap(\.networks)
        let netMap = Dictionary(uniqueKeysWithValues: source.map { ($0.networkId, $0) })
        favoriteNetworks = ids.compactMap { netMap[$0] }
    }

    func toggleFavorite(
        network: BusNetwork,
        confirmRemoveDespiteFavoriteLines: Bool = false
    ) async -> NetworkFavoriteToggleOutcome {
        guard let userId = AuthStore.shared.currentUser?.id else { return .completed }
        if favoriteNetworkIds.contains(network.networkId) {
            if !confirmRemoveDespiteFavoriteLines {
                if let lineIds = try? await SupabaseService.shared.fetchFavoriteLineIds(
                    userId: userId,
                    networkId: network.networkId
                ), !lineIds.isEmpty {
                    return .needsConfirmation(network: network, favoriteLineCount: lineIds.count)
                }
            }
            favoriteNetworkIds.remove(network.networkId)
            favoriteNetworks.removeAll { $0.networkId == network.networkId }
            try? await SupabaseService.shared.removeFavoriteNetworkAndAssociatedLines(
                userId: userId,
                networkId: network.networkId
            )
            NotificationCenter.default.post(name: .favoriteNetworksDidChange, object: nil)
            return .completed
        } else {
            favoriteNetworkIds.insert(network.networkId)
            favoriteNetworks.insert(network, at: 0)
            try? await SupabaseService.shared.addFavoriteNetwork(userId: userId, networkId: network.networkId)
            NotificationCenter.default.post(name: .favoriteNetworksDidChange, object: nil)
            return .completed
        }
    }

    // MARK: - Fetch

    func fetchNetworksWithAgency() async throws -> [BusNetwork] {
        async let netsFetch: [BusNetwork] = SupabaseService.shared.fetch(
            from: "networks", order: "network_name"
        )
        async let agenciesFetch: [Agency]? = try? SupabaseService.shared.fetch(
            from: "agency",
            select: "agency_id,network_id,agency_name,network_type"
        )
        var nets = try await GTFSAppSource.includingNetworks(in: IDFMTransportSource.includingNetwork(in: try await netsFetch))
        let agencies = await agenciesFetch ?? []
        let agencyMap = Dictionary(
            agencies.map { ($0.networkId, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for i in nets.indices {
            if let a = agencyMap[nets[i].networkId] {
                nets[i].agencyName = a.agencyName
                nets[i].networkType = a.networkType
            }
        }
        RemoteLogoRegistry.register(networks: nets)
        let logoURLs = nets.compactMap(\.logoURL)
        Task.detached(priority: .utility) {
            await LogoFileLoader.prefetchRemoteLogos(logoURLs)
        }
        return nets
    }

    private func fetchAlerts() async throws -> [TrafficInfo] {
        let today = DateFormatter.shortDate.string(from: Date())
        return try await SupabaseService.shared.fetch(
            from: "traffic_info",
            query: ["active": "eq.true", "end_date": "gte.\(today)"],
            order: "created_at.desc",
            limit: 5
        )
    }

    private func groupByRegion(_ networks: [BusNetwork]) -> [(region: String, networks: [BusNetwork])] {
        var dict: [String: [BusNetwork]] = [:]
        for net in networks {
            dict[net.regionDisplay, default: []].append(net)
        }
        return dict
            .map { (region: $0.key, networks: $0.value) }
            .sorted {
                if $0.region == "Autres" { return false }
                if $1.region == "Autres" { return true }
                return $0.region < $1.region
            }
    }
}

extension DateFormatter {
    static let shortDate: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f
    }()
    static let yyyyMMdd: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd"; return f
    }()
    static let hhmm: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f
    }()
    static let hhmmss: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f
    }()
}
