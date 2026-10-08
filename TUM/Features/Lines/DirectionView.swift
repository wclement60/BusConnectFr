import SwiftUI

struct DirectionView: View {
    let route: BusRoute
    let directions: [RouteDirection]
    var networkType: String? = nil
    /// `nil` = pas encore tranché : on ne peint pas le GTFS (évite le flash).
    var isCitywayNetwork: Bool? = nil
    /// Liste des lignes : tant que le routage n’est pas connu, ne pas afficher le GTFS.
    var hideGtfsUntilResolved: Bool = false
    /// Direction actuellement ouverte dans l’horaire (checkbox au retour).
    let selectedDirectionId: Int?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var hasDisruption = false
    @State private var highlightedDirectionId: Int?
    @State private var displayDirections: [RouteDirection]
    @State private var waitingCitywayTermini: Bool

    init(
        route: BusRoute,
        directions: [RouteDirection],
        selectedDirectionId: Int? = nil,
        networkType: String? = nil,
        isCitywayNetwork: Bool? = nil,
        hideGtfsUntilResolved: Bool = false
    ) {
        self.route = route
        self.directions = directions
        self.selectedDirectionId = selectedDirectionId
        self.networkType = networkType
        self.isCitywayNetwork = isCitywayNetwork
        self.hideGtfsUntilResolved = hideGtfsUntilResolved
        _highlightedDirectionId = State(initialValue: selectedDirectionId)
        let hideGtfs = CitywayDirectionTermini.hidesGtfsTermini(
            networkId: route.networkId,
            networkType: networkType,
            isCitywayNetwork: isCitywayNetwork,
            hideUntilResolved: hideGtfsUntilResolved
        )
        if hideGtfs {
            if let cached = CitywayDirectionTermini.cachedDisplay(
                gtfs: directions,
                route: route
            ) {
                _displayDirections = State(initialValue: cached)
                _waitingCitywayTermini = State(initialValue: false)
            } else {
                _displayDirections = State(initialValue: [])
                _waitingCitywayTermini = State(initialValue: true)
            }
        } else {
            _displayDirections = State(initialValue: directions)
            _waitingCitywayTermini = State(initialValue: false)
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 10) {
                    LinesRouteBadge(
                        label: badgeLabel,
                        backgroundColor: route.badgeColor,
                        textColor: route.badgeTextColor,
                        mode: IDFMTransportSource.badgeMode(for: route)
                    )
                    .overlay(alignment: .topTrailing) {
                        if hasDisruption {
                            LineDisruptionDot()
                                .offset(x: 5, y: -5)
                        }
                    }
                    Text(route.routeLongName ?? route.displayName)
                        .font(.headline.weight(.semibold))
                        .lineLimit(3)
                        .truncationMode(.tail)
                        .accessibilityLabel(route.routeLongName ?? route.displayName)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Sélectionner une direction")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
                .padding(.bottom, 8)

                LazyVGrid(columns: gridColumns, spacing: 12) {
                    if waitingCitywayTermini, displayDirections.isEmpty {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 28)
                    }
                    ForEach(displayDirections) { direction in
                        NavigationLink {
                            LineScheduleDestination(
                                route: route,
                                directionId: direction.directionId,
                                directionName: direction.displayName,
                                preloadedDirections: displayDirections,
                                networkType: networkType
                            )
                        } label: {
                            DirectionCard(
                                route: route,
                                direction: direction,
                                isSelected: highlightedDirectionId == direction.directionId
                            )
                        }
                        .buttonStyle(.plain)
                        .simultaneousGesture(TapGesture().onEnded {
                            highlightedDirectionId = direction.directionId
                        })
                    }
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Directions")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let selectedDirectionId {
                highlightedDirectionId = selectedDirectionId
            }
        }
        .task {
            // Published IDFM schedules already supply the exact direction names.
            // Browsing them must not start a parallel Cityway catalogue read.
            if IDFMTransportSource.matches(route.networkId), GTFSAppSource.isEnabled(networkId: route.networkId) {
                while !Task.isCancelled {
                    let result = await OiseMobDisruptionService.shared.disruptionsForLine(
                        networkId: route.networkId, routeShortName: route.routeShortName ?? route.routeId,
                        routeId: route.routeId, activeOnlyAt: nil)
                    guard !Task.isCancelled else { break }
                    hasDisruption = result.disruptions.contains { OiseMobDisruptionFormatting.isRelevant($0) }
                    let delay = await IDFMTrafficService.shared.refreshDelay()
                    do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                    catch { break }
                    hasDisruption = false
                }
                return
            }
            if IDFMTransportSource.matches(route.networkId) {
                await applyCitywayTerminiIfNeeded()
                return
            }
            async let cityway: Void = applyCitywayTerminiIfNeeded()
            async let line: CitywaySDHResolvedLine? = CitywaySDHLineResolver.resolve(
                networkId: route.networkId,
                routeShortName: route.routeShortName ?? route.routeId,
                routeId: route.routeId
            )
            async let disruptions = OiseMobDisruptionService.shared.disruptionsForLine(
                networkId: route.networkId,
                routeShortName: route.routeShortName ?? route.routeId,
                routeId: route.routeId,
                activeOnlyAt: nil
            )
            await cityway
            _ = await line
            let result = await disruptions
            let now = Date()
            hasDisruption = result.disruptions.contains { disruption in
                OiseMobDisruptionFormatting.isCurrentlyActive(disruption, at: now)
                    || OiseMobDisruptionFormatting.statusOf(disruption) == .upcoming
            }
        }
    }

    private var gridColumns: [GridItem] {
        if horizontalSizeClass == .compact {
            return [GridItem(.flexible())]
        }
        return [GridItem(.flexible()), GridItem(.flexible())]
    }

    private var badgeLabel: String {
        if IDFMTransportSource.matches(route.networkId) { return IDFMTransportSource.badgeLabel(for: route) }
        if let short = route.routeShortName?.trimmingCharacters(in: .whitespacesAndNewlines), !short.isEmpty {
            return short
        }
        return route.displayName
    }

    private func applyCitywayTerminiIfNeeded() async {
        let merged = await CitywayDirectionTermini.resolved(
            gtfs: directions,
            route: route,
            networkType: networkType,
            isCitywayNetwork: isCitywayNetwork
        )
        let current = displayDirections.map(\.terminusNames)
        let next = merged.map(\.terminusNames)
        if displayDirections.isEmpty || current != next {
            displayDirections = merged.isEmpty ? directions : merged
        }
        waitingCitywayTermini = false
    }
}

enum CitywayDirectionTermini {
    static func hidesGtfsTermini(
        networkId: String,
        networkType: String?,
        isCitywayNetwork: Bool?,
        hideUntilResolved: Bool = false
    ) -> Bool {
        if GTFSAppSource.isEnabled(networkId: networkId) { return false }
        if IDFMTransportSource.matches(networkId) { return true }
        if InstantSystemNetworkSource.source(forTumNetworkId: networkId) != nil { return false }
        if IleviaTrafficSource.matches(tumNetworkId: networkId) { return false }
        if let isCitywayNetwork { return isCitywayNetwork }
        if CitywaySDHLineResolver.matchesCitywayNetworkType(networkType) { return true }
        return hideUntilResolved
    }

    static func cachedDisplay(gtfs: [RouteDirection], route: BusRoute) -> [RouteDirection]? {
        guard let names = CitywayDirectionNamesMemory.peek(
            networkId: route.networkId,
            routeId: route.routeId
        ) else { return nil }
        let merged = displaying(gtfs: gtfs, directionNames: names)
        return merged.isEmpty ? nil : merged
    }

    static func resolved(
        gtfs: [RouteDirection],
        route: BusRoute,
        networkType: String?,
        isCitywayNetwork: Bool? = nil
    ) async -> [RouteDirection] {
        if GTFSAppSource.isEnabled(networkId: route.networkId) { return gtfs }
        let isCityway: Bool
        if IDFMTransportSource.matches(route.networkId) {
            isCityway = true
        } else if let isCitywayNetwork {
            isCityway = isCitywayNetwork
        } else if InstantSystemNetworkSource.source(forTumNetworkId: route.networkId) != nil
            || IleviaTrafficSource.matches(tumNetworkId: route.networkId) {
            isCityway = false
        } else if CitywaySDHLineResolver.matchesCitywayNetworkType(networkType) {
            isCityway = true
        } else {
            isCityway = await LineScheduleRoutingCache.shared.usesCitywayMap(
                networkId: route.networkId,
                networkType: networkType
            )
        }
        guard isCityway else { return gtfs }

        if let cached = cachedDisplay(gtfs: gtfs, route: route) {
            return cached
        }

        let names = await CitywayLineScheduleService.shared.directionNames(
            networkId: route.networkId,
            routeShortName: route.routeShortName ?? route.routeId,
            routeId: route.routeId
        )
        return displaying(gtfs: gtfs, directionNames: names)
    }

    static func displaying(gtfs: [RouteDirection], directionNames names: [Int: String]) -> [RouteDirection] {
        let stub = CitywayLineScheduleBundle(
            lineId: 0,
            baseURL: "",
            lineNumber: nil,
            schedules: [:],
            geometries: [:],
            directionNames: names
        )
        return coalescing(cityway: merging(gtfs: gtfs, bundle: stub), gtfs: gtfs)
    }

    /// Cityway sans course à venir : `GetLinesDetails` peut omettre les noms.
    /// On garde quand même les cartes de direction (libellés GTFS en repli).
    static func coalescing(cityway: [RouteDirection], gtfs: [RouteDirection]) -> [RouteDirection] {
        if cityway.isEmpty { return gtfs }
        let fallback = Dictionary(
            gtfs.map { ($0.directionId, $0.terminusNames) },
            uniquingKeysWith: { first, _ in first }
        )
        return cityway.map { dir in
            if !dir.terminusNames.isEmpty { return dir }
            return RouteDirection(
                directionId: dir.directionId,
                terminusNames: fallback[dir.directionId] ?? []
            )
        }
    }

    static func merging(gtfs: [RouteDirection], bundle: CitywayLineScheduleBundle) -> [RouteDirection] {
        let keys = (bundle.schedules.isEmpty
            ? Array(bundle.directionNames.keys)
            : Array(bundle.schedules.keys)).sorted()
        guard !keys.isEmpty else { return [] }

        let namesByDirection = Dictionary(uniqueKeysWithValues: keys.map { dir in
            (dir, terminusNames(for: dir, bundle: bundle))
        })
        if gtfs.isEmpty {
            return keys.map { dir in
                let gtfsId = dir == 1 ? 0 : (dir == 2 ? 1 : dir)
                return RouteDirection(
                    directionId: gtfsId,
                    terminusNames: dropShortDuplicates(namesByDirection[dir] ?? [])
                )
            }
        }
        var used = Set<Int>()
        return gtfs.map { gtfsDir in
            let citywayDir = matchDirection(gtfsDir, keys: keys, bundle: bundle, used: used)
            used.insert(citywayDir)
            let names = dropShortDuplicates(namesByDirection[citywayDir] ?? [])
            return RouteDirection(directionId: gtfsDir.directionId, terminusNames: names)
        }
    }

    private static func matchDirection(
        _ gtfs: RouteDirection,
        keys: [Int],
        bundle: CitywayLineScheduleBundle,
        used: Set<Int>
    ) -> Int {
        let available = keys.filter { !used.contains($0) }
        let mapped = gtfs.directionId == 0 ? 1 : (gtfs.directionId == 1 ? 2 : gtfs.directionId)
        let ranked = available.map { dir -> (Int, Int) in
            let hay = normalize(
                bundle.directionNames[dir]
                    ?? bundle.schedules[dir]?.directionName
                    ?? ""
            )
            let extra = (bundle.schedules[dir]?.stops.last?.name).map(normalize) ?? ""
            let score = gtfs.terminusNames.reduce(0) { acc, name in
                let needle = normalize(name)
                guard needle.count >= 3 else { return acc }
                let hit = hay.contains(needle) || needle.contains(hay)
                    || extra.contains(needle) || needle.contains(extra)
                return acc + (hit ? 2 : 0)
            }
            return (dir, score)
        }
        .sorted { $0.1 > $1.1 }
        if let best = ranked.first, best.1 > 0 { return best.0 }
        if available.contains(mapped) { return mapped }
        return available.first ?? keys[0]
    }

    private static func terminusNames(for direction: Int, bundle: CitywayLineScheduleBundle) -> [String] {
        let official = bundle.directionNames[direction]
        let fromOfficial = splitOfficialTermini(official)
        if !fromOfficial.isEmpty { return dropShortDuplicates(fromOfficial) }

        if let schedule = bundle.schedules[direction],
           let first = schedule.stops.first,
           let last = schedule.stops.last,
           schedule.stops.count > 1,
           first.id == last.id {
            return [first.name]
        }

        var counts: [String: (name: String, count: Int)] = [:]

        func add(_ raw: String, weight: Int = 1) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2 else { return }
            if trimmed.contains("→") || trimmed.contains("->") { return }
            let key = normalize(trimmed)
            guard !key.isEmpty else { return }
            if let existing = counts[key] {
                counts[key] = (existing.name, existing.count + weight)
            } else {
                counts[key] = (trimmed, weight)
            }
        }

        if let schedule = bundle.schedules[direction] {
            for trip in schedule.trips {
                add(trip.destination)
            }
            if let last = schedule.stops.last(where: { $0.isLast }) ?? schedule.stops.last {
                add(last.name, weight: schedule.trips.isEmpty ? 8 : 1)
            }
        }

        let ranked = counts.values.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        .map(\.name)
        return dropShortDuplicates(ranked)
    }

    private static func splitOfficialTermini(_ raw: String?) -> [String] {
        guard let raw else { return [] }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }
        if trimmed.contains("→") || trimmed.contains("->") { return [trimmed] }
        var seen = Set<String>()
        var result: [String] = []
        for chunk in trimmed.components(separatedBy: " / ") {
            let item = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            guard item.count >= 2 else { continue }
            let key = normalize(item)
            guard seen.insert(key).inserted else { continue }
            result.append(item)
        }
        return result
    }

    /// « Zola » disparaît si « Montataire - Zola » est déjà là.
    private static func dropShortDuplicates(_ names: [String]) -> [String] {
        let normalized = names.map { ($0, normalize($0)) }
        return names.enumerated().compactMap { index, name in
            let key = normalized[index].1
            let covered = normalized.contains { other, otherKey in
                otherKey != key && otherKey.contains(key) && key.count + 3 <= otherKey.count
            }
            return covered ? nil : name
        }
    }

    private static func normalize(_ raw: String) -> String {
        raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }
}

struct DirectionCard: View {
    let route: BusRoute
    let direction: RouteDirection
    var isSelected: Bool = false
    @State private var showAllTerminus = false

    private var visibleTerminus: [String] {
        showAllTerminus ? direction.terminusNames : Array(direction.terminusNames.prefix(3))
    }

    private var hiddenCount: Int {
        max(0, direction.terminusNames.count - 3)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Vers :")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .tracking(0.35)
                Spacer(minLength: 8)
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(isSelected ? route.badgeColor : Color.secondary.opacity(0.55))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(route.badgeColor.opacity(isSelected ? 0.18 : 0.12))

            VStack(alignment: .leading, spacing: 8) {
                if direction.terminusNames.isEmpty {
                    Text("Terminus non défini")
                        .font(.caption)
                        .italic()
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(visibleTerminus, id: \.self) { name in
                        HStack(spacing: 8) {
                            Rectangle()
                                .fill(route.badgeColor.opacity(0.16))
                                .frame(width: 16, height: 16)
                                .overlay(
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 8, weight: .bold))
                                        .foregroundStyle(route.badgeColor)
                                )
                            Text(name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                    }

                    if hiddenCount > 0 {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                showAllTerminus.toggle()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text(showAllTerminus ? "Voir moins" : "Voir +\(hiddenCount)")
                                    .font(.caption.weight(.semibold))
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 10, weight: .bold))
                                    .rotationEffect(.degrees(showAllTerminus ? 180 : 0))
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(Color(.tertiarySystemBackground), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(12)

            HStack {
                Text(isSelected ? "Direction actuelle" : "Voir les horaires")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(route.badgeTextColor)
                Spacer()
                Image(systemName: isSelected ? "checkmark" : "arrow.right")
                    .font(.caption.bold())
                    .foregroundStyle(route.badgeTextColor)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(route.badgeColor)
        }
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(route.badgeColor.opacity(isSelected ? 0.9 : 0.45), lineWidth: isSelected ? 2 : 1.2)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(isSelected ? 0.08 : 0.05), radius: isSelected ? 7 : 5, y: 2)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Accès direct (recherche accueil → directions / horaires)

/// Ouvre directions ou horaires directement depuis une recherche (sans écran liste des lignes).
struct DirectRouteFlowView: View {
    let route: BusRoute
    var networkType: String? = nil

    private enum Phase {
        case loading
        case error(String)
        case pickDirection([RouteDirection])
        case timetable(RouteDirection)
    }

    @State private var phase: Phase = .loading
    @State private var directionLoadGeneration = 0

    var body: some View {
        Group {
            switch phase {
            case .loading:
                LoadingView()
            case .error(let message):
                ErrorView(message: message) { Task { await loadDirections() } }
            case .pickDirection(let directions):
                DirectionView(
                    route: route,
                    directions: directions,
                    networkType: networkType,
                    isCitywayNetwork: CitywaySDHLineResolver.matchesCitywayNetworkType(networkType) ? true : nil,
                    hideGtfsUntilResolved: true
                )
            case .timetable(let direction):
                LineScheduleDestination(
                    route: route,
                    directionId: direction.directionId,
                    directionName: direction.displayName,
                    preloadedDirections: [direction],
                    networkType: networkType
                )
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadDirections() }
        .onReceive(NotificationCenter.default.publisher(for: .gtfsPublishedDataDidChange)) { event in
            guard (event.object as? String) == nil || event.object as? String == route.networkId else { return }
            Task { await loadDirections() }
        }
    }

    private func loadDirections() async {
        directionLoadGeneration &+= 1
        let generation = directionLoadGeneration
        phase = .loading
        do {
            let isIDFM = IDFMTransportSource.matches(route.networkId)
            let dirs: [RouteDirection]
            if try await GTFSAppSource.resolve(networkId: route.networkId) {
                dirs = try await GTFSAppDataService.shared.directions(networkId: route.networkId, routeId: route.routeId)
            } else if isIDFM {
                let names = try await IDFMTransportService.shared.directionNames(routeId: route.routeId)
                dirs = CitywayDirectionTermini.displaying(gtfs: [], directionNames: names)
            } else {
                dirs = try await SupabaseService.shared.rpc(
                    "get_route_directions",
                    params: ["route_id_param": route.routeId, "network_id_param": route.networkId]
                )
            }
            guard !Task.isCancelled, generation == directionLoadGeneration else { return }
            if dirs.count == 1, let only = dirs.first {
                phase = .timetable(only)
            } else {
                let displayDirs = dirs.isEmpty
                    ? [
                        RouteDirection(directionId: 0, terminusNames: [isIDFM ? "Aller" : "Direction 0"]),
                        RouteDirection(directionId: 1, terminusNames: [isIDFM ? "Retour" : "Direction 1"])
                    ]
                    : dirs
                phase = .pickDirection(displayDirs)
            }
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled || generation != directionLoadGeneration { return }
            phase = .error(error.localizedDescription)
        }
    }
}

/// Shell léger avant horaire (accès direct 1 direction) — iOS 18 uniquement.
private struct DirectRouteTimetableLazyScreen: View {
    let route: BusRoute
    let direction: RouteDirection
    @State private var showTimetable = false

    var body: some View {
        Group {
            if showTimetable {
                TimetableView(
                    route: route,
                    directionId: direction.directionId,
                    directionName: direction.displayName,
                    preloadedDirections: [direction]
                )
            } else {
                ZStack {
                    Color(.systemGroupedBackground).ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Ouverture des horaires…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .task {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            showTimetable = true
        }
    }
}
