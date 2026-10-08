import Foundation
import Combine

@MainActor
final class ItineraryViewModel: ObservableObject {
    @Published var networks: [BusNetwork] = []
    @Published var favoriteNetworkIds: Set<String> = []
    @Published var selectedNetwork: BusNetwork?
    @Published var originQuery = ""
    @Published var destinationQuery = ""
    @Published var originResults: [ItinerarySearchStop] = []
    @Published var destinationResults: [ItinerarySearchStop] = []
    @Published var selectedOrigin: ItinerarySearchStop?
    @Published var selectedDestination: ItinerarySearchStop?
    @Published var selectedDate = Date()
    @Published var selectedTime = Date()
    @Published var activeFilter: ItineraryResultFilter = .recommended
    /// Recherche des trajets à 2 correspondances encore en cours (après affichage des directs).
    @Published private(set) var isSearchingMoreTransfers = false
    @Published var isLoadingNetworks = false
    @Published var isSearchingStops = false
    @Published var isSearchingRoutes = false
    @Published var errorMessage: String?
    @Published private(set) var isResultUnavailable = false
    @Published var isSearchingOrigin = false
    @Published var isSearchingDestination = false
    @Published var showNetworkPicker = false

    @Published private(set) var directResults: [ItineraryResult] = []
    @Published private(set) var transferResults: [ItineraryResult] = []
    @Published private(set) var transfer2Results: [ItineraryResult] = []
    @Published private(set) var filteredResults: [ItineraryResult] = []
    @Published private(set) var hasSearched = false
    /// Nombre de trajets affichés (pagination locale, +5 par « Voir plus »).
    @Published private(set) var visibleResultCount = ItineraryViewModel.resultsPageSize

    static let resultsPageSize = 5

    private var originSearchTask: Task<Void, Never>?
    private var destinationSearchTask: Task<Void, Never>?
    private var routeSearchTask: Task<Void, Never>?
    private var searchGeneration = 0
    private var publicationObserver: AnyCancellable?

    init() {
        publicationObserver = NotificationCenter.default.publisher(for: .gtfsPublishedDataDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let self, let network = self.selectedNetwork,
                      GTFSAppSource.isEnabled(networkId: network.networkId),
                      notification.object == nil || notification.object as? String == network.networkId else { return }
                self.searchGeneration += 1
                self.clearResults()
                self.originResults = []
                self.destinationResults = []
                self.errorMessage = "Les horaires ont été mis à jour. La recherche est actualisée."
                self.scheduleAutoSearchIfReady()
            }
    }

    var canSearch: Bool {
        selectedNetwork != nil && selectedOrigin != nil && selectedDestination != nil
    }

    func loadNetworks(favoriteIds: Set<String> = []) async {
        guard networks.isEmpty else { return }
        favoriteNetworkIds = favoriteIds
        isLoadingNetworks = true
        defer { isLoadingNetworks = false }

        do {
            let published = Config.gtfsServiceURL == nil ? nil : try await GTFSNetworkRegistry.shared.refresh()
            let managed = GTFSNetworkSelection.shared.networkIds
            async let netsFetch: [BusNetwork] = SupabaseService.shared.fetch(from: "networks", order: "network_name")
            async let agenciesFetch: [Agency] = SupabaseService.shared.fetch(
                from: "agency",
                select: "agency_id,network_id,agency_name,network_type"
            )
            var (nets, agencies) = try await (netsFetch, agenciesFetch)
            let active = Set(published?.networks.map(\.networkId) ?? [])
            nets.removeAll { managed.contains($0.networkId) && !active.contains($0.networkId) }
            for item in published?.networks ?? [] where !nets.contains(where: { $0.networkId == item.networkId }) {
                nets.append(BusNetwork(networkId: item.networkId, networkName: item.name, networkDescription: nil, region: nil, logoUrl: nil))
            }
            let agencyMap = Dictionary(agencies.map { ($0.networkId, $0) }, uniquingKeysWith: { first, _ in first })
            for i in nets.indices {
                if let agency = agencyMap[nets[i].networkId] {
                    nets[i].agencyName = agency.agencyName
                    nets[i].networkType = agency.networkType
                }
            }
            networks = nets.sorted { a, b in
                let aFav = favoriteIds.contains(a.networkId)
                let bFav = favoriteIds.contains(b.networkId)
                if aFav != bFav { return aFav }
                return a.networkName.localizedCaseInsensitiveCompare(b.networkName) == .orderedAscending
            }
            if selectedNetwork == nil,
               let userId = AuthStore.shared.currentUser?.id,
               let defaultId = try? await SupabaseService.shared.fetchDefaultNetworkId(userId: userId),
               !defaultId.isEmpty {
                selectedNetwork = networks.first { SupabaseService.networkIdsMatch($0.networkId, defaultId) }
            }
        } catch {
            errorMessage = "Impossible de charger les réseaux."
        }
    }

    func selectNetwork(_ network: BusNetwork) {
        guard selectedNetwork?.networkId != network.networkId else {
            showNetworkPicker = false
            return
        }
        searchGeneration += 1
        routeSearchTask?.cancel()
        originSearchTask?.cancel()
        destinationSearchTask?.cancel()
        selectedNetwork = network
        originQuery = ""
        destinationQuery = ""
        selectedOrigin = nil
        selectedDestination = nil
        originResults = []
        destinationResults = []
        clearResults()
        hasSearched = false
        showNetworkPicker = false
    }

    func onOriginQueryChanged() {
        if selectedOrigin?.stopName != originQuery.trimmingCharacters(in: .whitespacesAndNewlines) {
            selectedOrigin = nil
        }
        scheduleOriginSearch()
    }

    func onDestinationQueryChanged() {
        if selectedDestination?.stopName != destinationQuery.trimmingCharacters(in: .whitespacesAndNewlines) {
            selectedDestination = nil
        }
        scheduleDestinationSearch()
    }

    private func scheduleOriginSearch() {
        originSearchTask?.cancel()
        guard selectedNetwork != nil else {
            originResults = []
            isSearchingOrigin = false
            return
        }
        let query = originQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else {
            originResults = []
            isSearchingOrigin = false
            return
        }
        isSearchingOrigin = true
        originSearchTask = Task {
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }
            guard let network = selectedNetwork else {
                isSearchingOrigin = false
                return
            }
            do {
                let rows = try await ItineraryService.searchStopsChecked(networkId: network.networkId, query: query)
                guard !Task.isCancelled, selectedNetwork?.networkId == network.networkId, originQuery.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return }
                originResults = rows
            } catch {
                guard !Task.isCancelled, !ItineraryService.isRequestCancelled(error) else { return }
                originResults = []; errorMessage = error.localizedDescription
            }
            isSearchingOrigin = false
        }
    }

    private func scheduleDestinationSearch() {
        destinationSearchTask?.cancel()
        guard selectedNetwork != nil else {
            destinationResults = []
            isSearchingDestination = false
            return
        }
        let query = destinationQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else {
            destinationResults = []
            isSearchingDestination = false
            return
        }
        isSearchingDestination = true
        destinationSearchTask = Task {
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }
            guard let network = selectedNetwork else {
                isSearchingDestination = false
                return
            }
            do {
                let rows = try await ItineraryService.searchStopsChecked(networkId: network.networkId, query: query)
                guard !Task.isCancelled, selectedNetwork?.networkId == network.networkId, destinationQuery.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return }
                destinationResults = rows
            } catch {
                guard !Task.isCancelled, !ItineraryService.isRequestCancelled(error) else { return }
                destinationResults = []; errorMessage = error.localizedDescription
            }
            isSearchingDestination = false
        }
    }

    func selectOrigin(_ stop: ItinerarySearchStop) {
        selectedOrigin = stop
        originQuery = stop.stopName
        originResults = []
        if selectedDestination != nil {
            scheduleAutoSearchIfReady()
        }
    }

    func selectDestination(_ stop: ItinerarySearchStop) {
        selectedDestination = stop
        destinationQuery = stop.stopName
        destinationResults = []
        scheduleAutoSearchIfReady()
    }

    func swapStops() {
        swap(&originQuery, &destinationQuery)
        swap(&selectedOrigin, &selectedDestination)
        originResults = []
        destinationResults = []
        scheduleAutoSearchIfReady()
    }

    /// Recherche auto dès que départ + arrivée sont choisis (comme avant).
    private func scheduleAutoSearchIfReady() {
        routeSearchTask?.cancel()
        guard canSearch else { return }
        routeSearchTask = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, self.canSearch else { return }
            await self.search()
        }
    }

    func search() async {
        guard let network = selectedNetwork,
              let origin = selectedOrigin,
              let destination = selectedDestination else {
            errorMessage = "Choisissez le départ et l'arrivée dans la liste."
            return
        }

        searchGeneration += 1
        let generation = searchGeneration
        isSearchingRoutes = true
        isSearchingMoreTransfers = false
        errorMessage = nil
        isResultUnavailable = false
        hasSearched = true
        visibleResultCount = Self.resultsPageSize

        do {
            if try await GTFSAppSource.resolve(networkId: network.networkId) {
                let result = try await ItineraryService.publishedSearch(networkId: network.networkId, origin: origin,
                    destination: destination, date: selectedDate, time: selectedTime)
                guard generation == searchGeneration, !Task.isCancelled else { return }
                directResults = result.filter { $0.kind == .direct }
                transferResults = result.filter { $0.kind == .transfer }
                transfer2Results = result.filter { $0.kind == .transfer2 }
                refreshFilteredResults()
                isSearchingRoutes = false
                updateEmptyMessage()
                return
            }
        } catch {
            guard generation == searchGeneration, !Task.isCancelled else { return }
            clearResults()
            isSearchingRoutes = false
            isSearchingMoreTransfers = false
            isResultUnavailable = true
            errorMessage = error.localizedDescription
            return
        }

        let routingIds = await ItineraryService.resolveRoutingStopIds(
            networkId: network.networkId,
            origin: origin,
            destination: destination
        )
        guard generation == searchGeneration, !Task.isCancelled else {
            isSearchingRoutes = false
            return
        }

        // Phase 1 : directs + 1 corresp. (rapide) → affichage immédiat
        let main = await ItineraryService.fetchDirectAndTransferItineraries(
            networkId: network.networkId,
            originIds: routingIds.origin,
            destinationIds: routingIds.destination,
            date: selectedDate,
            time: selectedTime
        )

        guard generation == searchGeneration, !Task.isCancelled else {
            isSearchingRoutes = false
            return
        }
        directResults = main.direct
        transferResults = main.transfer
        transfer2Results = []
        refreshFilteredResults()
        isSearchingRoutes = false
        updateEmptyMessage()

        // Phase 2 : 2 corresp. en arrière-plan (ne bloque pas l'écran)
        isSearchingMoreTransfers = true
        let transfer2 = await ItineraryService.fetchTransfer2Itineraries(
            networkId: network.networkId,
            originIds: routingIds.origin,
            destinationIds: routingIds.destination,
            date: selectedDate,
            time: selectedTime
        )
        guard generation == searchGeneration, !Task.isCancelled else {
            isSearchingMoreTransfers = false
            return
        }
        transfer2Results = transfer2
        refreshFilteredResults()
        isSearchingMoreTransfers = false
        updateEmptyMessage()
    }

    func setFilter(_ filter: ItineraryResultFilter) {
        activeFilter = filter
        visibleResultCount = Self.resultsPageSize
        refreshFilteredResults()
    }

    func loadMoreResults() {
        visibleResultCount = min(visibleResultCount + Self.resultsPageSize, filteredResults.count)
    }

    var canLoadMore: Bool {
        visibleResultCount < filteredResults.count
    }

    var remainingResultsCount: Int {
        max(0, filteredResults.count - visibleResultCount)
    }

    var hasAnyResults: Bool {
        !directResults.isEmpty || !transferResults.isEmpty || !transfer2Results.isEmpty
    }

    var isSearchComplete: Bool {
        !isSearchingRoutes && !isSearchingMoreTransfers
    }

    /// Directs / corresp. visibles selon la pagination (priorité : direct → 1 corresp. → 2 corresp.).
    var paginatedDirect: [ItineraryResult] {
        paginatedBuckets().direct
    }

    var paginatedTransfer: [ItineraryResult] {
        paginatedBuckets().transfer
    }

    var paginatedTransfer2: [ItineraryResult] {
        paginatedBuckets().transfer2
    }

    var paginatedFlatResults: [ItineraryResult] {
        Array(filteredResults.prefix(visibleResultCount))
    }

    /// Message si aucun direct mais des correspondances existent.
    var noDirectHint: String? {
        guard hasSearched, directResults.isEmpty, hasAnyResults else { return nil }
        return "Pas de ligne directe à cet horaire — voici les trajets avec correspondance."
    }

    func reset() {
        searchGeneration += 1
        originQuery = ""
        destinationQuery = ""
        selectedOrigin = nil
        selectedDestination = nil
        originResults = []
        destinationResults = []
        clearResults()
        activeFilter = .recommended
        errorMessage = nil
        isResultUnavailable = false
        hasSearched = false
        isSearchingRoutes = false
        isSearchingMoreTransfers = false
        routeSearchTask?.cancel()
    }

    var filterCounts: [ItineraryResultFilter: Int] {
        [
            .recommended: ItineraryFormatting.recommendedResults(
                direct: directResults, transfer: transferResults, transfer2: transfer2Results
            ).count,
            .direct: directResults.count,
            .oneTransfer: transferResults.count,
            .twoTransfers: transfer2Results.count,
        ]
    }

    /// Libellé du trajet recherché pour l'en-tête des résultats.
    var routeSummary: String? {
        guard let o = selectedOrigin, let d = selectedDestination else { return nil }
        return "\(o.stopName) → \(d.stopName)"
    }

    /// Pré-remplit la sélection horaire avec un raccourci ("maintenant", "+15 min"…)
    /// et déclenche la recherche si possible.
    func onScheduleChanged() {
        guard canSearch, hasSearched else { return }
        scheduleAutoSearchIfReady()
    }

    func applyTimeShortcut(minutesFromNow: Int) {
        let now = Date()
        let target = Calendar.current.date(byAdding: .minute, value: minutesFromNow, to: now) ?? now
        selectedDate = target
        selectedTime = target
        onScheduleChanged()
    }

    private func clearResults() {
        directResults = []
        transferResults = []
        transfer2Results = []
        filteredResults = []
    }

    private func refreshFilteredResults() {
        filteredResults = ItineraryFormatting.filterResults(
            direct: directResults,
            transfer: transferResults,
            transfer2: transfer2Results,
            filter: activeFilter
        )
        if !filteredResults.isEmpty {
            visibleResultCount = min(visibleResultCount, filteredResults.count)
        }
    }

    private func updateEmptyMessage() {
        if hasAnyResults {
            errorMessage = nil
        } else if isSearchComplete {
            errorMessage = "Aucun trajet à cet horaire."
        } else {
            errorMessage = nil
        }
    }

    private func paginatedBuckets() -> (direct: [ItineraryResult], transfer: [ItineraryResult], transfer2: [ItineraryResult]) {
        let slice = Array(filteredResults.prefix(visibleResultCount))
        var d: [ItineraryResult] = []
        var t: [ItineraryResult] = []
        var t2: [ItineraryResult] = []
        for r in slice {
            switch r.kind {
            case .direct: d.append(r)
            case .transfer: t.append(r)
            case .transfer2: t2.append(r)
            }
        }
        return (d, t, t2)
    }
}
