import Foundation

/// Passenger-facing category. `networkType` also carries technical routing values,
/// so its raw value must never be used as a label in the favorite-trip picker.
enum FavoriteTripNetworkKind: String, CaseIterable, Identifiable {
    case urban
    case interurban
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .urban: return "Urbain"
        case .interurban: return "Interurbain"
        case .other: return "Autre"
        }
    }

    static func kind(for network: BusNetwork) -> Self {
        guard let raw = network.networkType else { return .other }
        let normalized = raw
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR"))
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let words = normalized.split(whereSeparator: { !$0.isLetter }).map(String.init)
        let interurbanWords: Set<String> = ["interurbain", "interurbaine", "interurbains", "interurbaines"]
        let urbanWords: Set<String> = ["urbain", "urbaine", "urbains", "urbaines"]
        if !interurbanWords.isDisjoint(with: words)
            || (words.contains("inter") && !urbanWords.isDisjoint(with: words)) {
            return .interurban
        }
        if !urbanWords.isDisjoint(with: words) { return .urban }
        // Providers such as CITYWAY, SIRI or GTFS are deliberately not categories.
        return .other
    }
}

/// Regroupe les libellés de région sans changer l'identité des réseaux.
struct FavoriteTripNetworkRegion: Identifiable {
    let id: String
    let title: String

    private static let frenchLocale = Locale(identifier: "fr_FR")
    private static let unassignedID = "unassigned"

    static func id(for network: BusNetwork) -> String {
        let title = cleanedTitle(network.region)
        guard !title.isEmpty else { return unassignedID }
        return "region:" + title
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: frenchLocale)
            .lowercased()
    }

    static func regions(in networks: [BusNetwork]) -> [Self] {
        var regionsByID: [String: Self] = [:]
        for network in networks {
            let regionID = id(for: network)
            guard regionsByID[regionID] == nil else { continue }
            // Garder une graphie fournie par le catalogue, avec ses accents.
            let title = regionID == unassignedID ? "Autres réseaux" : cleanedTitle(network.region)
            regionsByID[regionID] = Self(id: regionID, title: title)
        }
        return regionsByID.values.sorted { lhs, rhs in
            if lhs.id == unassignedID { return false }
            if rhs.id == unassignedID { return true }
            let order = lhs.title.compare(rhs.title, options: [.caseInsensitive, .diacriticInsensitive],
                                          range: nil, locale: frenchLocale)
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
        }
    }

    private static func cleanedTitle(_ raw: String?) -> String {
        (raw ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// Small read-only catalogue for the dedicated favorite-trip flow. Loading it does
/// not start Home's adverts, alerts, subscriptions or default-network side effects.
actor FavoriteTripCatalogService {
    static let shared = FavoriteTripCatalogService()

    private struct Cached<Value> {
        let value: Value
        let expiresAt: Date

        var isFresh: Bool { expiresAt > Date() }
    }

    private let cacheLifetime: TimeInterval = 5 * 60
    private var networkCache: Cached<[BusNetwork]>?
    private var routeCache: [String: Cached<[BusRoute]>] = [:]
    private var pendingNetworks: Task<[BusNetwork], Error>?
    private var pendingRoutes: [String: Task<[BusRoute], Error>] = [:]

    init() {}

    /// One network query and one agency query per refresh; search/filtering stays local.
    func networks() async throws -> [BusNetwork] {
        if let cached = networkCache, cached.isFresh {
            return try await GTFSAppSource.includingNetworks(in: cached.value)
        }
        if let pendingNetworks {
            do { return try await GTFSAppSource.includingNetworks(in: pendingNetworks.value) }
            catch {
                if error is CancellationError || Task.isCancelled { throw error }
                return try await GTFSAppSource.includingNetworks(
                    in: IDFMTransportSource.includingNetwork(in: networkCache?.value ?? []))
            }
        }

        let task = Task { try await Self.fetchNetworks() }
        pendingNetworks = task
        defer { pendingNetworks = nil }
        do {
            let networks = try await task.value
            networkCache = Cached(value: networks, expiresAt: Date().addingTimeInterval(cacheLifetime))
            return try await GTFSAppSource.includingNetworks(in: networks)
        } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            // Une panne du catalogue des autres réseaux ne désactive pas IDFM.
            // Ne pas mettre ce repli en cache : la prochaine ouverture réessaie.
            return try await GTFSAppSource.includingNetworks(
                in: IDFMTransportSource.includingNetwork(in: networkCache?.value ?? []))
        }
    }

    /// Uses the same visible lines and ordering as LinesView. Storage networks keep
    /// their existing disk/memory cache and never fall back to a Postgres line query.
    func routes(for network: BusNetwork) async throws -> [BusRoute] {
        let networkId = network.networkId
        if try await GTFSAppSource.resolve(networkId: networkId) {
            // The shared adapter owns the versioned cache. A five-minute cache
            // here would keep an old catalogue after a foreground publication.
            let routes = try await GTFSAppDataService.shared.routes(networkId: networkId)
            return BusRouteDisplaySort.sortedForDisplay(routes.filter(BusRouteDisplaySort.isRouteVisible))
        }
        if let cached = routeCache[networkId], cached.isFresh { return cached.value }
        if let pending = pendingRoutes[networkId] { return try await pending.value }

        let task = Task { try await Self.fetchRoutes(networkId: networkId) }
        pendingRoutes[networkId] = task
        defer { pendingRoutes[networkId] = nil }
        let routes = try await task.value
        routeCache[networkId] = Cached(value: routes, expiresAt: Date().addingTimeInterval(cacheLifetime))
        return routes
    }

    private static func fetchNetworks() async throws -> [BusNetwork] {
        async let networksRequest: [BusNetwork] = SupabaseService.shared.fetch(
            from: "networks",
            order: "network_name"
        )
        async let agenciesRequest: [Agency] = SupabaseService.shared.fetch(
            from: "agency",
            select: "agency_id,network_id,agency_name,network_type",
            order: "agency_id"
        )
        var (networks, agencies) = try await (networksRequest, agenciesRequest)
        let agenciesByNetwork = Dictionary(
            agencies.map { ($0.networkId, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for index in networks.indices {
            guard let agency = agenciesByNetwork[networks[index].networkId] else { continue }
            networks[index].agencyName = agency.agencyName
            // Preserve provider metadata for the schedule resolver. The UI uses
            // FavoriteTripNetworkKind instead of displaying this raw value.
            networks[index].networkType = agency.networkType
        }
        networks = IDFMTransportSource.includingNetwork(in: networks)
        RemoteLogoRegistry.register(networks: networks)
        return networks
    }

    private static func fetchRoutes(networkId: String) async throws -> [BusRoute] {
        if IDFMTransportSource.matches(networkId) {
            return try await IDFMTransportService.shared.routes()
        }
        let routes: [BusRoute]
        if await BusScheduleService.shared.supportsStorage(networkId: networkId) {
            let index = try await BusScheduleService.shared.loadRoutesIndex(networkId: networkId)
            routes = index.routes.map { BusRoute(storageEntry: $0, networkId: networkId) }
        } else {
            routes = try await SupabaseService.shared.fetch(
                from: "routes",
                query: ["network_id": "eq.\(networkId)"],
                order: "route_short_name"
            )
        }
        return BusRouteDisplaySort.sortedForDisplay(routes.filter(BusRouteDisplaySort.isRouteVisible))
    }
}
