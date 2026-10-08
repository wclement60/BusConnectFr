import SwiftUI

// MARK: - Derived view models

private typealias DisruptionStatus = OiseMobDisruptionStatus

private struct NetworkGroup: Identifiable {
    /// Clé stable : `network_id` TUM ou identifiant Cityway de repli.
    var id: String { networkKey }
    let networkKey: String
    let citywayNetworkId: Int
    let displayName: String
    let subtitle: String?
    let region: String
    let logoURL: URL?
    let networkType: String?
    let tumNetworkId: String?
    let disruptions: [OiseMobDisruption]

    var formattedName: (main: String, sub: String?) {
        (displayName, subtitle)
    }

    var activeCount: Int { disruptions.filter { OiseMobDisruptionFormatting.isRelevant($0) && statusOf($0) == .active }.count }
    var upcomingCount: Int { disruptions.filter { OiseMobDisruptionFormatting.isRelevant($0) && statusOf($0) == .upcoming }.count }
}

private struct LineGroup: Identifiable {
    var id: String { line.id }
    let line: OiseMobLine
    let disruptions: [OiseMobDisruption]
}

private func statusOf(_ d: OiseMobDisruption) -> DisruptionStatus {
    OiseMobDisruptionFormatting.statusOf(d)
}

private func formatDate(_ str: String) -> String {
    OiseMobDisruptionFormatting.formatDate(str)
}

private func lineColor(_ hex: String?) -> Color {
    guard let hex, !hex.isEmpty else { return .blue }
    let clean = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
    return Color(hex: clean) ?? .blue
}

private func lineBadgeStyle(for line: OiseMobLine, routesByShortName: [String: BusRoute]) -> (background: Color, foreground: Color) {
    if line.networkId == IDFMTrafficService.catalogNetworkId {
        let background = lineColor(line.color).darken(by: 0.16)
        return (background, background.readableTextColor)
    }
    let key = line.number.trimmingCharacters(in: .whitespacesAndNewlines)
    if let route = routesByShortName[key] ?? routesByShortName[key.uppercased()] ?? routesByShortName[key.lowercased()] {
        return (route.badgeColor, route.badgeTextColor)
    }
    let base = lineColor(line.color)
    let background = base.darken(by: 0.16)
    return (background, background.readableTextColor)
}

private func transportIcon(_ mode: String) -> String {
    switch mode.uppercased() {
    case "TRAM":  return "tram.fill"
    case "METRO": return "arrow.triangle.swap"
    case "TRAIN": return "train.side.front.car"
    case "TAD":   return "car.fill"
    default:      return "bus.fill"
    }
}

// MARK: - Build grouped data

private let generalNetworkCitywayId = -1

private func mainName(_ fullName: String) -> String {
    fullName.components(separatedBy: " - ").first ?? fullName
}

private func apiNetworkName(
    forCitywayId citywayId: Int,
    in disruptions: [OiseMobDisruption]
) -> String? {
    for disruption in disruptions {
        if let line = disruption.affectedLines.first(where: { $0.networkId == citywayId }) {
            return mainName(line.networkName)
        }
    }
    return nil
}

@MainActor
private func buildNetworkGroups(
    from disruptions: [OiseMobDisruption],
    entries: [Int: CitywayNetworkCatalog.Entry]
) -> [NetworkGroup] {
    var dict: [Int: [OiseMobDisruption]] = [:]
    for disruption in disruptions where OiseMobDisruptionFormatting.isRelevant(disruption) {
        var keys = Set(disruption.affectedLines.map(\.networkId))
        if keys.isEmpty { keys.insert(generalNetworkCitywayId) }
        for key in keys {
            dict[key, default: []].append(disruption)
        }
    }

    return dict.map { citywayId, items in
        let unique = Array(Dictionary(grouping: items, by: \.id).values.compactMap(\.first))
            .sorted { $0.effectiveStartDate > $1.effectiveStartDate }

        if citywayId == generalNetworkCitywayId {
            return NetworkGroup(
                networkKey: "general",
                citywayNetworkId: generalNetworkCitywayId,
                displayName: "Réseau général",
                subtitle: nil,
                region: "Autres",
                logoURL: nil,
                networkType: nil,
                tumNetworkId: nil,
                disruptions: unique
            )
        }

        if citywayId == IDFMTrafficService.catalogNetworkId {
            return NetworkGroup(networkKey: "IDFM", citywayNetworkId: citywayId,
                displayName: "Île-de-France Mobilités", subtitle: nil, region: "Île-de-France",
                logoURL: BusNetwork.logoURL(for: "IDFM"), networkType: nil, tumNetworkId: "IDFM", disruptions: unique)
        }
        if let entry = entries[citywayId] {
            return NetworkGroup(
                networkKey: entry.networkId,
                citywayNetworkId: citywayId,
                displayName: entry.displayName,
                subtitle: entry.subtitle,
                region: entry.region,
                logoURL: entry.logoURL,
                networkType: entry.networkType,
                tumNetworkId: entry.networkId,
                disruptions: unique
            )
        }

        let fallbackName = apiNetworkName(forCitywayId: citywayId, in: unique) ?? "Réseau \(citywayId)"
        return NetworkGroup(
            networkKey: "cityway-\(citywayId)",
            citywayNetworkId: citywayId,
            displayName: fallbackName,
            subtitle: nil,
            region: "Autres",
            logoURL: nil,
            networkType: nil,
            tumNetworkId: nil,
            disruptions: unique
        )
    }
    .sorted { lhs, rhs in
        if lhs.region == "Autres" { return false }
        if rhs.region == "Autres" { return true }
        if lhs.region != rhs.region { return lhs.region < rhs.region }
        return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
    }
}

private func buildLineGroups(
    citywayNetworkId: Int,
    disruptions: [OiseMobDisruption]
) -> [LineGroup] {
    var dict: [String: (OiseMobLine, [OiseMobDisruption])] = [:]
    for disruption in disruptions where OiseMobDisruptionFormatting.isRelevant(disruption) {
        for line in disruption.affectedLines where line.networkId == citywayNetworkId {
            if let existing = dict[line.id] {
                dict[line.id] = (existing.0, existing.1 + [disruption])
            } else {
                dict[line.id] = (line, [disruption])
            }
        }
        if citywayNetworkId == generalNetworkCitywayId && disruption.affectedLines.isEmpty {
            let fallback = OiseMobLine(
                id: "general", name: "Réseau", number: "—", code: nil,
                color: nil, transportMode: "BUS", networkId: 0, networkName: "Réseau général",
                affectedDirections: nil
            )
            dict["general"] = (fallback, (dict["general"]?.1 ?? []) + [disruption])
        }
    }
    return dict.values
        .map { LineGroup(line: $0, disruptions: $1) }
        .sorted {
            let a = Int($0.line.number) ?? Int.max
            let b = Int($1.line.number) ?? Int.max
            return a == b ? $0.line.number < $1.line.number : a < b
        }
}

private func networkGroupsByRegion(_ groups: [NetworkGroup]) -> [(region: String, groups: [NetworkGroup])] {
    Dictionary(grouping: groups, by: \.region)
        .map { (region: $0.key, groups: $0.value.sorted {
            $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }) }
        .sorted { lhs, rhs in
            if lhs.region == "Autres" { return false }
            if rhs.region == "Autres" { return true }
            return lhs.region < rhs.region
        }
}

private struct AlertNetworkSection: Identifiable {
    var id: String { title }
    let title: String
    let groups: [NetworkGroup]
}

private func isFavoriteNetworkGroup(_ group: NetworkGroup, favoriteIds: Set<String>) -> Bool {
    guard let tumNetworkId = group.tumNetworkId else { return false }
    return favoriteIds.contains { SupabaseService.networkIdsMatch($0, tumNetworkId) }
}

private func isFavoriteLineGroup(
    _ lineGroup: LineGroup,
    favoriteRouteIds: Set<String>,
    routesByShortName: [String: BusRoute]
) -> Bool {
    if lineGroup.line.networkId == IDFMTrafficService.catalogNetworkId {
        return favoriteRouteIds.contains(lineGroup.line.id)
    }
    let number = lineGroup.line.number.trimmingCharacters(in: .whitespacesAndNewlines)
    if let route = routesByShortName[number]
        ?? routesByShortName[number.uppercased()]
        ?? routesByShortName[number.lowercased()] {
        return favoriteRouteIds.contains(route.routeId)
    }
    return favoriteRouteIds.contains(lineGroup.line.id)
}

private func sortedLineGroups(
    _ lines: [LineGroup],
    favoriteRouteIds: Set<String>,
    routesByShortName: [String: BusRoute]
) -> (favorites: [LineGroup], others: [LineGroup]) {
    let favorites = lines.filter {
        isFavoriteLineGroup($0, favoriteRouteIds: favoriteRouteIds, routesByShortName: routesByShortName)
    }
    let others = lines.filter {
        !isFavoriteLineGroup($0, favoriteRouteIds: favoriteRouteIds, routesByShortName: routesByShortName)
    }
    return (favorites, others)
}

private func networkSections(
    groups: [NetworkGroup],
    favoriteIds: Set<String>
) -> [AlertNetworkSection] {
    let favorites = groups
        .filter { isFavoriteNetworkGroup($0, favoriteIds: favoriteIds) }
        .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }

    let others = groups.filter { !isFavoriteNetworkGroup($0, favoriteIds: favoriteIds) }
    var sections: [AlertNetworkSection] = []

    if !favorites.isEmpty {
        sections.append(AlertNetworkSection(title: "Mes favoris", groups: favorites))
    }

    sections.append(contentsOf: networkGroupsByRegion(others).map {
        AlertNetworkSection(title: $0.region, groups: $0.groups)
    })

    return sections
}

// MARK: - ViewModel

@MainActor
final class AlertsViewModel: ObservableObject {
    @Published fileprivate var allDisruptions: [OiseMobDisruption] = []
    @Published var favoriteNetworkIds: Set<String> = []
    @Published var isLoading = false
    @Published var error: String? = nil

    fileprivate var networkGroups: [NetworkGroup] {
        buildNetworkGroups(from: allDisruptions, entries: CitywayNetworkCatalog.shared.byCitywayCode)
    }

    func load(force: Bool = false) async {
        if !force && !allDisruptions.isEmpty && !allDisruptions.contains(where: {
            $0.sourceExpiresAt.map { $0 <= Date() } ?? false
        }) {
            await syncFavorites()
            return
        }
        isLoading = true
        error = nil
        do {
            async let disruptionsTask = OiseMobDisruptionService.shared.fetchDisruptions()
            async let catalogTask: Void = {
                try? await CitywayNetworkCatalog.shared.load(force: force)
            }()
            async let favoritesTask: Void = syncFavorites()
            allDisruptions = try await disruptionsTask
            _ = await (catalogTask, favoritesTask)
        } catch {
            if !(error is CancellationError), (error as? URLError)?.code != .cancelled {
                self.error = error.localizedDescription
            }
        }
        isLoading = false
    }

    func refreshIDFMTraffic() async {
        allDisruptions.removeAll { $0.sourceActivePeriods != nil && !OiseMobDisruptionFormatting.isRelevant($0) }
        let current = (try? await IDFMTrafficService.shared.fetchDisruptions()) ?? []
        guard !Task.isCancelled else { return }
        allDisruptions.removeAll { $0.affectedLines.contains { $0.networkId == IDFMTrafficService.catalogNetworkId } }
        allDisruptions.append(contentsOf: current)
    }

    func syncFavorites() async {
        guard let userId = AuthStore.shared.currentUser?.id else {
            favoriteNetworkIds = []
            return
        }
        guard let ids = try? await SupabaseService.shared.fetchFavoriteNetworkIds(userId: userId) else { return }
        favoriteNetworkIds = Set(ids)
    }
}

// MARK: - AlertsView — Networks

struct AlertsView: View {
    @StateObject private var vm = AlertsViewModel()
    @ObservedObject private var auth = AuthStore.shared

    var body: some View {
        NavigationStack {
            Group {
                if vm.isLoading {
                    LoadingView()
                } else if let err = vm.error {
                    ErrorView(message: err) { Task { await vm.load(force: true) } }
                } else if vm.networkGroups.isEmpty {
                    EmptyStateView(
                        icon: "checkmark.shield.fill",
                        title: "Aucune perturbation",
                        subtitle: "Aucune information trafic disponible pour le moment."
                    )
                } else {
                    networksList
                }
            }
            .navigationTitle("Info Trafic")
            .navigationBarTitleDisplayMode(.large)
            .task {
                await vm.load()
                while !Task.isCancelled {
                    let delay = await IDFMTrafficService.shared.refreshDelay()
                    do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                    catch { break }
                    await vm.refreshIDFMTraffic()
                }
            }
            .refreshable { await vm.load(force: true) }
            .onReceive(NotificationCenter.default.publisher(for: .networkDidBecomeAvailable)) { _ in
                Task { await vm.load(force: true) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .favoriteNetworksDidChange)) { _ in
                Task { await vm.syncFavorites() }
            }
            .onChange(of: auth.currentUser?.id) { _ in
                Task { await vm.syncFavorites() }
            }
            .trackNativeScreen(NativeAppScreen.alerts.path)
        }
    }

    private var networksList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                ForEach(networkSections(groups: vm.networkGroups, favoriteIds: vm.favoriteNetworkIds)) { section in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 6) {
                            if section.title == "Mes favoris" {
                                Image(systemName: "star.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.yellow)
                            }
                            Text(section.title)
                                .font(.headline)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 4)

                        ForEach(section.groups) { group in
                            NavigationLink(destination: AlertLinesView(group: group, allDisruptions: vm.allDisruptions)) {
                                NetworkAlertRow(
                                    group: group,
                                    isFavorite: isFavoriteNetworkGroup(group, favoriteIds: vm.favoriteNetworkIds)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(.systemGroupedBackground))
    }
}

// MARK: - Network row

private struct NetworkAlertRow: View {
    let group: NetworkGroup
    var isFavorite: Bool = false

    var body: some View {
        HStack(spacing: 14) {
            networkIcon

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if isFavorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.yellow)
                    }

                    Text(group.formattedName.main)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                }

                if let sub = group.formattedName.sub {
                    Text(sub)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 6) {
                    if group.activeCount > 0 {
                        AlertChip(label: "\(group.activeCount) en cours", color: .red)
                    }
                    if group.upcomingCount > 0 {
                        AlertChip(label: "\(group.upcomingCount) à venir", color: .orange)
                    }
                }
                .padding(.top, 2)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 1) {
                Text("\(group.disruptions.count)")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.primary)
                Text("perturbation\(group.disruptions.count > 1 ? "s" : "")")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(.tertiaryLabel))
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color(.separator).opacity(0.12), lineWidth: 0.5)
        )
        .overlay(alignment: .topTrailing) {
            NetworkTypeBadge(type: group.networkType)
                .offset(x: 4, y: -4)
        }
        .padding(.top, 6)
        .padding(.trailing, 6)
    }

    @ViewBuilder
    private var networkIcon: some View {
        if let logoURL = group.logoURL {
            BundleLogoImage(url: logoURL, maxHeight: 34, horizontalPadding: 4, verticalPadding: 4)
                .frame(width: 46, height: 46)
                .background(Color(.tertiarySystemFill).opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.orange.opacity(0.12))
                    .frame(width: 46, height: 46)
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.orange)
            }
        }
    }
}

private struct AlertChip: View {
    let label: String
    let color: Color

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label).font(.caption).foregroundStyle(color)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color.opacity(0.10))
        .clipShape(Capsule())
    }
}

// MARK: - Lines view — grid

private struct AlertLinesView: View {
    let group: NetworkGroup
    let allDisruptions: [OiseMobDisruption]

    @ObservedObject private var auth = AuthStore.shared
    @State private var routesByShortName: [String: BusRoute] = [:]
    @State private var favoriteRouteIds: Set<String> = []
    @State private var refreshedDisruptions: [OiseMobDisruption]?

    private var lines: [LineGroup] {
        buildLineGroups(citywayNetworkId: group.citywayNetworkId, disruptions: refreshedDisruptions ?? allDisruptions)
    }

    private var lineSections: (favorites: [LineGroup], others: [LineGroup]) {
        sortedLineGroups(lines, favoriteRouteIds: favoriteRouteIds, routesByShortName: routesByShortName)
    }

    private let columns = [GridItem(.adaptive(minimum: 82), spacing: 10)]

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if !lineSections.favorites.isEmpty {
                    lineSection(title: "Mes lignes favorites", showStar: true, items: lineSections.favorites)
                }

                if !lineSections.others.isEmpty {
                    lineSection(
                        title: lineSections.favorites.isEmpty ? "Lignes" : "Autres lignes",
                        showStar: false,
                        items: lineSections.others
                    )
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 20)
        }
        .background(Color(.systemGroupedBackground))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                networkLogoTitle
            }
        }
        .task(id: group.tumNetworkId) {
            await loadRouteColors()
            await loadFavoriteLines()
            guard group.citywayNetworkId == IDFMTrafficService.catalogNetworkId else { return }
            while !Task.isCancelled {
                let items = (try? await IDFMTrafficService.shared.fetchDisruptions()) ?? []
                guard !Task.isCancelled else { break }
                refreshedDisruptions = items
                let delay = await IDFMTrafficService.shared.refreshDelay()
                do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                catch { break }
                refreshedDisruptions?.removeAll { !OiseMobDisruptionFormatting.isRelevant($0) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .favoriteNetworksDidChange)) { _ in
            Task { await loadFavoriteLines() }
        }
        .onChange(of: auth.currentUser?.id) { _ in
            Task { await loadFavoriteLines() }
        }
    }

    @ViewBuilder
    private var networkLogoTitle: some View {
        Group {
            if let logoURL = group.logoURL {
                BundleLogoImage(url: logoURL, maxHeight: 36, horizontalPadding: 0, verticalPadding: 4)
                    .frame(maxWidth: 200, minHeight: 44)
                    .overlay(alignment: .topTrailing) {
                        NetworkTypeBadge(type: group.networkType)
                            .offset(x: 4, y: -4)
                    }
            } else {
                Image(systemName: "bus.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.orange)
                    .frame(minHeight: 44)
                    .overlay(alignment: .topTrailing) {
                        NetworkTypeBadge(type: group.networkType)
                            .offset(x: 4, y: -4)
                    }
            }
        }
        .padding(.trailing, 10)
        .padding(.top, 6)
    }

    @ViewBuilder
    private func lineSection(title: String, showStar: Bool, items: [LineGroup]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if showStar {
                    Image(systemName: "star.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.yellow)
                }
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(items) { lg in
                    NavigationLink(destination: AlertDisruptionsView(lineGroup: lg)) {
                        LineAlertBadge(
                            lineGroup: lg,
                            routesByShortName: routesByShortName,
                            isFavorite: isFavoriteLineGroup(
                                lg,
                                favoriteRouteIds: favoriteRouteIds,
                                routesByShortName: routesByShortName
                            )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func loadRouteColors() async {
        // IDFM colours already come from the published GTFS catalogue in the
        // traffic model. A legacy routes lookup would also conflate bus/metro IDs.
        if group.citywayNetworkId == IDFMTrafficService.catalogNetworkId {
            routesByShortName = [:]
            return
        }
        guard let networkId = group.tumNetworkId else {
            routesByShortName = [:]
            return
        }
        guard let routes: [BusRoute] = try? await SupabaseService.shared.fetch(
            from: "routes",
            query: ["network_id": "eq.\(networkId)"],
            select: "route_id,network_id,route_short_name,route_type,route_color,route_text_color"
        ) else {
            routesByShortName = [:]
            return
        }

        var index: [String: BusRoute] = [:]
        for route in routes {
            guard let short = route.routeShortName?.trimmingCharacters(in: .whitespacesAndNewlines), !short.isEmpty else { continue }
            index[short] = route
            index[short.uppercased()] = route
            index[short.lowercased()] = route
        }
        routesByShortName = index
    }

    private func loadFavoriteLines() async {
        guard let networkId = group.tumNetworkId,
              let userId = AuthStore.shared.currentUser?.id else {
            favoriteRouteIds = []
            return
        }
        guard let ids = try? await SupabaseService.shared.fetchFavoriteLineIds(
            userId: userId,
            networkId: networkId
        ) else { return }
        favoriteRouteIds = Set(ids)
    }
}

private struct LineAlertBadge: View {
    let lineGroup: LineGroup
    let routesByShortName: [String: BusRoute]
    var isFavorite: Bool = false

    private var colors: (background: Color, foreground: Color) {
        lineBadgeStyle(for: lineGroup.line, routesByShortName: routesByShortName)
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 5) {
                Image(systemName: transportIcon(lineGroup.line.transportMode))
                    .font(.system(size: 13, weight: .bold))
                Text(lineGroup.line.number)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .padding(.horizontal, 6)
            .background(colors.background)
            .foregroundStyle(colors.foreground)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(alignment: .topLeading) {
                if isFavorite {
                    Image(systemName: "star.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.yellow)
                        .padding(4)
                        .background(Circle().fill(Color.black.opacity(0.28)))
                        .offset(x: -4, y: -4)
                }
            }

            ZStack {
                Circle().fill(Color.red).frame(width: 18, height: 18)
                Text("!").font(.system(size: 10, weight: .black)).foregroundStyle(.white)
            }
            .offset(x: 5, y: -5)
        }
    }
}

// MARK: - Disruptions view — tabs + cards

private struct AlertDisruptionsView: View {
    let lineGroup: LineGroup

    @State private var selectedTab = 0
    @State private var expandedIds = Set<String>()
    @State private var refreshedDisruptions: [OiseMobDisruption]?
    @State private var trafficDate = Date()
    private var relevant: [OiseMobDisruption] {
        (refreshedDisruptions ?? lineGroup.disruptions).filter { OiseMobDisruptionFormatting.isRelevant($0, at: trafficDate) }
    }

    private var activeAlerts: [OiseMobDisruption] { relevant.filter { statusOf($0) == .active } }
    private var upcomingAlerts: [OiseMobDisruption] { relevant.filter { statusOf($0) == .upcoming } }
    private var displayed: [OiseMobDisruption] { selectedTab == 0 ? activeAlerts : upcomingAlerts }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                // Tabs
                HStack(spacing: 0) {
                    AlertTabButton(title: "En cours (\(activeAlerts.count))", isSelected: selectedTab == 0) {
                        withAnimation(.easeInOut(duration: 0.2)) { selectedTab = 0 }
                    }
                    AlertTabButton(title: "À venir (\(upcomingAlerts.count))", isSelected: selectedTab == 1) {
                        withAnimation(.easeInOut(duration: 0.2)) { selectedTab = 1 }
                    }
                }
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .padding(.top, 4)

                if displayed.isEmpty {
                    emptyState
                } else {
                    ForEach(displayed) { d in
                        DisruptionCard(
                            disruption: d,
                            isExpanded: expandedIds.contains(d.id),
                            onToggle: {
                                withAnimation(.easeInOut(duration: 0.25)) {
                                    if expandedIds.contains(d.id) { expandedIds.remove(d.id) }
                                    else { expandedIds.insert(d.id) }
                                }
                            }
                        )
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Color(.systemGroupedBackground))
        .task(id: lineGroup.line.id) {
            guard lineGroup.line.networkId == IDFMTrafficService.catalogNetworkId else { return }
            while !Task.isCancelled {
                let items = await IDFMTrafficService.shared.disruptionsForLine(routeId: lineGroup.line.id, activeOnlyAt: nil)
                guard !Task.isCancelled else { break }
                refreshedDisruptions = items
                trafficDate = Date()
                let delay = await IDFMTrafficService.shared.refreshDelay()
                do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                catch { break }
                trafficDate = Date()
            }
        }
        .navigationTitle("Ligne \(lineGroup.line.number)")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 44))
                .foregroundStyle(.green.opacity(0.7))
            Text("Aucune perturbation \(selectedTab == 0 ? "en cours" : "à venir")")
                .font(.headline)
            Text(selectedTab == 0
                 ? "Aucune information trafic disponible pour le moment"
                 : "Aucune perturbation prévue pour cette ligne")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 52)
    }
}

private struct AlertTabButton: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(isSelected ? Color.blue : Color.clear)
                .foregroundStyle(isSelected ? .white : .primary)
                .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .padding(2)
    }
}

private struct DisruptionCard: View {
    let disruption: OiseMobDisruption
    let isExpanded: Bool
    let onToggle: () -> Void

    private var statusColor: Color { statusOf(disruption) == .active ? .red : .orange }
    private var cleanDesc: String? {
        guard let html = disruption.description, !html.isEmpty else { return nil }
        let s = OiseMobDisruptionFormatting.stripHTML(html)
        return s.isEmpty ? nil : s
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            Button(action: onToggle) {
                HStack(alignment: .top, spacing: 0) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(statusColor)
                        .frame(width: 3)
                        .padding(.vertical, 14)
                        .padding(.leading, 14)

                    VStack(alignment: .leading, spacing: 5) {
                        if disruption.isMajor {
                            Label("Perturbation majeure", systemImage: "star.fill")
                                .font(.caption.bold())
                                .foregroundStyle(.red)
                        }
                        Text(disruption.title)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)

                        if let period = OiseMobDisruptionFormatting.periodLabel(disruption) {
                            Label(period, systemImage: "calendar")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 14)
                    .padding(.horizontal, 12)

                    Spacer()

                    VStack(alignment: .trailing, spacing: 6) {
                        Text(statusOf(disruption) == .active ? "En cours" : "À venir")
                            .font(.system(size: 11, weight: .bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(statusColor)
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 6))

                        Image(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isExpanded ? 180 : 0))
                            .animation(.easeInOut(duration: 0.2), value: isExpanded)
                    }
                    .padding(.vertical, 14)
                    .padding(.trailing, 14)
                }
            }
            .buttonStyle(.plain)

            // Expanded detail
            if isExpanded {
                Divider().padding(.leading, 32)

                VStack(alignment: .leading, spacing: 12) {
                    // Description
                    if let desc = cleanDesc {
                        Text(desc)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    // Type + cause chips
                    HStack(spacing: 8) {
                        Label(disruption.type, systemImage: typeIcon(disruption.type))
                            .font(.caption)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color(.tertiarySystemGroupedBackground))
                            .clipShape(Capsule())
                            .foregroundStyle(.secondary)

                        if let cause = disruption.cause {
                            Text(causeLabel(cause.code))
                                .font(.caption)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color(.tertiarySystemGroupedBackground))
                                .clipShape(Capsule())
                                .foregroundStyle(.secondary)
                        }
                    }

                    // Attachments (PDF plans de déviation Amétis, docs Cityway…)
                    if !disruption.attachments.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Plan / documents", systemImage: "doc.richtext.fill")
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)

                            ForEach(disruption.attachments.indices, id: \.self) { i in
                                let att = disruption.attachments[i]
                                if let urlStr = att.url, let url = URL(string: urlStr) {
                                    let label: String = {
                                        let raw = att.label ?? ""
                                        if !raw.isEmpty { return raw }
                                        let filename = url.lastPathComponent
                                        if filename.lowercased().hasSuffix(".pdf") {
                                            return "Pour visualiser le plan de déviation, cliquez ici !"
                                        }
                                        return filename.isEmpty ? "Document" : filename
                                    }()
                                    Link(destination: url) {
                                        HStack(spacing: 10) {
                                            Image(systemName: url.pathExtension.lowercased() == "pdf"
                                                  ? "doc.richtext.fill" : "arrow.down.doc.fill")
                                                .font(.system(size: 18))
                                                .foregroundStyle(.blue)
                                            Text(label)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.blue)
                                                .lineLimit(3)
                                                .multilineTextAlignment(.leading)
                                            Spacer()
                                            Image(systemName: "arrow.up.right")
                                                .font(.caption)
                                                .foregroundStyle(.blue.opacity(0.6))
                                        }
                                        .padding(10)
                                        .background(Color.blue.opacity(0.08))
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
            }
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private func typeIcon(_ type: String) -> String {
        switch type {
        case "Travaux": return "hammer.fill"
        case "Arrêt non desservi": return "nosign"
        default: return "info.circle.fill"
        }
    }

    private func causeLabel(_ code: String) -> String {
        switch code {
        case "Works":          return "Travaux"
        case "Strike":         return "Grève"
        case "Accident":       return "Accident"
        case "Weather":        return "Météo"
        case "Demonstration":  return "Manifestation"
        case "SpecialEvent":   return "Événement spécial"
        default:               return code
        }
    }
}

