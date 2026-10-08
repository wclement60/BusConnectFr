import SwiftUI

// MARK: - Tableau de bord (page d'accueil admin — Admin.js DashboardHome)

struct AdminDashboardStats {
    var users = 0
    var networks = 0
    var totalReports = 0
    var todayReports = 0
}

struct AdminDashboardRecentReport: Identifiable {
    let id: String
    let createdAt: Date?
    let reportType: UserReportType?
    let delayMinutes: Int?
    let networkName: String?
    let routeShortName: String?
    let stopName: String?
    let stopCity: String?
    let tripHeadsign: String?
    let userDisplayName: String?
    let isAnonymous: Bool

    var titleLine: String {
        let typeLabel = reportType?.label ?? "Signalement"
        if let delayMinutes, reportType == .delay {
            return "\(typeLabel) · +\(delayMinutes) min"
        }
        return typeLabel
    }

    var detailLine: String {
        var parts: [String] = []
        if let networkName { parts.append(networkName) }
        if let routeShortName { parts.append("Ligne \(routeShortName)") }
        if let stopName { parts.append(stopName) }
        if let stopCity, !parts.contains(where: { $0 == stopCity }) { parts.append(stopCity) }
        if let tripHeadsign, parts.count < 3 { parts.append(tripHeadsign) }
        return parts.isEmpty ? "Détails indisponibles" : parts.joined(separator: " · ")
    }

    var authorLine: String {
        isAnonymous ? "Anonyme" : (userDisplayName ?? "Utilisateur")
    }
}

struct AdminDashboardRecentMember: Identifiable {
    let id: String
    let createdAt: Date?
    let email: String
    let firstName: String?
    let lastName: String?

    var displayName: String {
        let parts = [firstName, lastName]
            .compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? email : parts.joined(separator: " ")
    }
}

@MainActor
final class AdminDashboardViewModel: ObservableObject {
    @Published private(set) var stats = AdminDashboardStats()
    @Published private(set) var recentReports: [AdminDashboardRecentReport] = []
    @Published private(set) var recentMembers: [AdminDashboardRecentMember] = []
    @Published private(set) var isLoading = true
    @Published private(set) var loadError: String?

    func load() async {
        isLoading = true
        loadError = nil
        defer { isLoading = false }

        async let usersCount = (try? await SupabaseService.shared.count(from: "users")) ?? 0
        async let networksCount = (try? await SupabaseService.shared.count(
            from: "networks",
            selectColumn: "network_id"
        )) ?? 0
        async let totalReportsCount = (try? await SupabaseService.shared.count(from: "user_reports")) ?? 0
        async let todayReportsCount = fetchTodayReportsCount()
        async let reports = AdminDashboardAPI.fetchRecentReports(limit: 5)
        async let members = AdminDashboardAPI.fetchRecentMembers(limit: 5)

        let (users, networks, total, today, reportRows, memberRows) = await (
            usersCount, networksCount, totalReportsCount, todayReportsCount, reports, members
        )

        stats = AdminDashboardStats(
            users: users,
            networks: networks,
            totalReports: total,
            todayReports: today
        )
        recentReports = reportRows
        recentMembers = memberRows
    }

    private func fetchTodayReportsCount() async -> Int {
        let today = AdminDashboardAPI.gtfsDateString(Date())
        return (try? await SupabaseService.shared.count(
            from: "user_reports",
            query: ["report_date": "eq.\(today)"]
        )) ?? 0
    }
}

// MARK: - API (enrichissement aligné AdminUserReportsView)

private enum AdminDashboardAPI {
    private struct ReportRow: Decodable {
        let id: String
        let createdAt: String
        let reportType: String
        let delayMinutes: Int?
        let userId: String?
        let networkId: String?
        let routeId: String?
        let stopId: String?
        let tripId: String?
    }

    private struct RouteInfo { let shortName: String? }
    private struct StopInfo { let name: String?; let city: String? }
    private struct TripInfo { let headsign: String? }
    private struct UserInfo { let firstName: String?; let lastName: String?; let email: String? }

    static func fetchRecentReports(limit: Int) async -> [AdminDashboardRecentReport] {
        let rows: [ReportRow] = (try? await SupabaseService.shared.fetch(
            from: "user_reports",
            select: "id,created_at,report_type,delay_minutes,user_id,network_id,route_id,stop_id,trip_id",
            order: "created_at.desc",
            limit: limit
        )) ?? []
        return await enrichReports(rows)
    }

    static func fetchRecentMembers(limit: Int) async -> [AdminDashboardRecentMember] {
        struct Row: Decodable {
            let id: String
            let email: String
            let firstName: String?
            let lastName: String?
            let createdAt: String?
        }
        let rows: [Row] = (try? await SupabaseService.shared.fetch(
            from: "users",
            select: "id,email,first_name,last_name,created_at",
            order: "created_at.desc",
            limit: limit
        )) ?? []
        return rows.map { row in
            AdminDashboardRecentMember(
                id: row.id,
                createdAt: row.createdAt.flatMap(parseISODate),
                email: row.email,
                firstName: row.firstName,
                lastName: row.lastName
            )
        }
    }

    private static func enrichReports(_ rows: [ReportRow]) async -> [AdminDashboardRecentReport] {
        guard !rows.isEmpty else { return [] }

        let networkIds = Set(rows.compactMap(\.networkId))
        let routeKeys = Set(rows.compactMap { r -> String? in
            guard let rid = r.routeId, let nid = r.networkId else { return nil }
            return "\(rid)|\(nid)"
        })
        let stopKeys = Set(rows.compactMap { r -> String? in
            guard let sid = r.stopId, let nid = r.networkId else { return nil }
            return "\(sid)|\(nid)"
        })
        let tripKeys = Set(rows.compactMap { r -> String? in
            guard let tid = r.tripId, let nid = r.networkId else { return nil }
            return "\(tid)|\(nid)"
        })
        let userIds = Set(rows.compactMap(\.userId))

        async let networksTask = fetchNetworksMap(ids: networkIds)
        async let routesTask = fetchRoutesMap(keys: routeKeys, networkIds: networkIds)
        async let stopsTask = fetchStopsMap(keys: stopKeys, networkIds: networkIds)
        async let tripsTask = fetchTripsMap(keys: tripKeys, networkIds: networkIds)
        async let usersTask = fetchUsersMap(ids: userIds)

        let (networks, routes, stops, trips, users) = await (
            networksTask, routesTask, stopsTask, tripsTask, usersTask
        )

        return rows.map { row in
            let routeKey = row.routeId.flatMap { rid in row.networkId.map { "\(rid)|\($0)" } }
            let stopKey = row.stopId.flatMap { sid in row.networkId.map { "\(sid)|\($0)" } }
            let tripKey = row.tripId.flatMap { tid in row.networkId.map { "\(tid)|\($0)" } }
            let route = routeKey.flatMap { routes[$0] }
            let stop = stopKey.flatMap { stops[$0] }
            let trip = tripKey.flatMap { trips[$0] }
            let user = row.userId.flatMap { users[$0] }

            let displayName: String? = {
                guard let user else { return nil }
                let parts = [user.firstName, user.lastName]
                    .compactMap { $0?.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                return parts.isEmpty ? user.email : parts.joined(separator: " ")
            }()

            return AdminDashboardRecentReport(
                id: row.id,
                createdAt: parseISODate(row.createdAt),
                reportType: UserReportType(rawValue: row.reportType),
                delayMinutes: row.delayMinutes,
                networkName: row.networkId.flatMap { networks[$0] },
                routeShortName: route?.shortName,
                stopName: stop?.name,
                stopCity: stop?.city,
                tripHeadsign: trip?.headsign,
                userDisplayName: displayName,
                isAnonymous: row.userId == nil
            )
        }
    }

    private static func uniqueDictionary<Key: Hashable, Value>(_ pairs: [(Key, Value)]) -> [Key: Value] {
        Dictionary(pairs, uniquingKeysWith: { first, _ in first })
    }

    private static func fetchNetworksMap(ids: Set<String>) async -> [String: String] {
        guard !ids.isEmpty else { return [:] }
        struct Row: Decodable { let networkId: String; let networkName: String }
        let list = ids.joined(separator: ",")
        let rows: [Row] = (try? await SupabaseService.shared.fetch(
            from: "networks",
            query: ["network_id": "in.(\(list))"],
            select: "network_id,network_name"
        )) ?? []
        return uniqueDictionary(rows.map { ($0.networkId, $0.networkName) })
    }

    private static func fetchRoutesMap(keys: Set<String>, networkIds: Set<String>) async -> [String: RouteInfo] {
        struct Row: Decodable { let routeId: String; let networkId: String; let routeShortName: String? }
        var result: [String: RouteInfo] = [:]
        for networkId in networkIds {
            // Remove only the known network suffix: a raw GTFS ID may itself contain "|".
            let suffix = "|\(networkId)"
            let ids = keys.filter { $0.hasSuffix(suffix) }.map { String($0.dropLast(suffix.count)) }
            guard !ids.isEmpty else { continue }
            do {
                if try await GTFSAppSource.resolve(networkId: networkId) {
                    for row in try await GTFSAppDataService.shared.routes(networkId: networkId) where keys.contains("\(row.routeId)|\(networkId)") {
                        result["\(row.routeId)|\(networkId)"] = RouteInfo(shortName: row.routeShortName)
                    }
                } else {
                    let rows: [Row] = try await SupabaseService.shared.fetch(
                        from: "routes",
                        query: ["network_id": "eq.\(networkId)", "route_id": "in.(\(ids.joined(separator: ",")))"],
                        select: "route_id,network_id,route_short_name"
                    )
                    for row in rows { result["\(row.routeId)|\(networkId)"] = RouteInfo(shortName: row.routeShortName) }
                }
            } catch {
                // Labels are optional; retain the report's raw IDs, never fall back to an old feed.
                continue
            }
        }
        return result
    }

    private static func fetchStopsMap(keys: Set<String>, networkIds: Set<String>) async -> [String: StopInfo] {
        struct Row: Decodable { let stopId: String; let networkId: String; let stopName: String?; let city: String? }
        var result: [String: StopInfo] = [:]
        for networkId in networkIds {
            // Remove only the known network suffix: a raw GTFS ID may itself contain "|".
            let suffix = "|\(networkId)"
            let ids = keys.filter { $0.hasSuffix(suffix) }.map { String($0.dropLast(suffix.count)) }
            guard !ids.isEmpty else { continue }
            do {
                if try await GTFSAppSource.resolve(networkId: networkId) {
                    for row in try await GTFSAppDataService.shared.stops(networkId: networkId) where keys.contains("\(row.stopId)|\(networkId)") {
                        result["\(row.stopId)|\(networkId)"] = StopInfo(name: row.stopName, city: nil)
                    }
                } else {
                    let rows: [Row] = try await SupabaseService.shared.fetch(
                        from: "stops",
                        query: ["network_id": "eq.\(networkId)", "stop_id": "in.(\(ids.joined(separator: ",")))"],
                        select: "stop_id,network_id,stop_name,city"
                    )
                    for row in rows { result["\(row.stopId)|\(networkId)"] = StopInfo(name: row.stopName, city: row.city) }
                }
            } catch {
                // Labels are optional; retain the report's raw IDs, never fall back to an old feed.
                continue
            }
        }
        return result
    }

    private static func fetchTripsMap(keys: Set<String>, networkIds: Set<String>) async -> [String: TripInfo] {
        struct Row: Decodable { let tripId: String; let networkId: String; let tripHeadsign: String? }
        var result: [String: TripInfo] = [:]
        for networkId in networkIds {
            // Remove only the known network suffix: a raw GTFS ID may itself contain "|".
            let suffix = "|\(networkId)"
            let ids = keys.filter { $0.hasSuffix(suffix) }.map { String($0.dropLast(suffix.count)) }
            guard !ids.isEmpty else { continue }
            do {
                if try await GTFSAppSource.resolve(networkId: networkId) {
                    for id in ids {
                        if let row = try await GTFSAppDataService.shared.lookupTrip(networkId: networkId, tripId: id) {
                            result["\(id)|\(networkId)"] = TripInfo(headsign: row.tripHeadsign)
                        }
                    }
                } else {
                    let rows: [Row] = try await SupabaseService.shared.fetch(
                        from: "trips",
                        query: ["network_id": "eq.\(networkId)", "trip_id": "in.(\(ids.joined(separator: ",")))"],
                        select: "trip_id,network_id,trip_headsign"
                    )
                    for row in rows { result["\(row.tripId)|\(networkId)"] = TripInfo(headsign: row.tripHeadsign) }
                }
            } catch {
                // Labels are optional; retain the report's raw IDs, never fall back to an old feed.
                continue
            }
        }
        return result
    }

    private static func fetchUsersMap(ids: Set<String>) async -> [String: UserInfo] {
        guard !ids.isEmpty else { return [:] }
        let list = ids.joined(separator: ",")
        struct Row: Decodable { let id: String; let email: String?; let firstName: String?; let lastName: String? }
        let rows: [Row] = (try? await SupabaseService.shared.fetch(
            from: "users",
            query: ["id": "in.(\(list))"],
            select: "id,email,first_name,last_name"
        )) ?? []
        return uniqueDictionary(rows.map {
            ($0.id, UserInfo(firstName: $0.firstName, lastName: $0.lastName, email: $0.email))
        })
    }

    static func gtfsDateString(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    private static func parseISODate(_ value: String) -> Date? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: value) { return date }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: value) { return date }
        let trimmed = String(value.prefix(19))
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.date(from: trimmed)
    }
}

// MARK: - Vue

struct AdminDashboardView: View {
    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var admin = AdminPermissionsStore.shared
    @StateObject private var vm = AdminDashboardViewModel()
    let onSelectDestination: (AdminDestination) -> Void

    private static let brandGradient = LinearGradient(
        colors: [
            Color(red: 37 / 255, green: 99 / 255, blue: 235 / 255),
            Color(red: 147 / 255, green: 51 / 255, blue: 234 / 255),
            Color(red: 236 / 255, green: 72 / 255, blue: 153 / 255)
        ],
        startPoint: .leading,
        endPoint: .trailing
    )

    private var showsMembersOnDashboard: Bool {
        admin.hasAdminAccess || admin.hasPermission("admin.users.view")
    }

    private var hasRecentActivity: Bool {
        (admin.hasPermission("admin.reports.view") && !vm.recentReports.isEmpty)
            || (showsMembersOnDashboard && !vm.recentMembers.isEmpty)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                welcomeBanner
                statsSection
                if hasRecentActivity {
                    recentActivitySection
                }
                featuresSection
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .padding(.bottom, 28)
        }
        .background(Color(.systemGroupedBackground))
        .refreshable { await vm.load() }
        .task { await vm.load() }
    }

    // MARK: - En-tête

    private var welcomeBanner: some View {
        let name = auth.profile?.firstName ?? auth.profile?.displayName ?? "Administrateur"

        return VStack(alignment: .leading, spacing: 12) {
            Text("Bonjour, \(name) 👋")
                .font(.title2.bold())
                .foregroundStyle(.white)

            Text("Bienvenue dans le panneau d'administration")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.85))

            if !admin.roleBadges.isEmpty {
                AdminRoleBadgesRow(badges: admin.roleBadges, style: .adminBanner)
            }

            HStack(spacing: 8) {
                Label("Système opérationnel", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.white.opacity(0.2), in: Capsule())

                Text(Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(Self.brandGradient, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    // MARK: - Statistiques

    private var statsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let loadError = vm.loadError {
                Text(loadError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if vm.isLoading {
                VStack(spacing: 10) {
                    ForEach(0..<3, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color(.secondarySystemGroupedBackground))
                            .frame(height: 88)
                            .overlay { ProgressView() }
                    }
                }
            } else {
                VStack(spacing: 10) {
                    if showsMembersOnDashboard {
                        membersStatCard
                    }
                    if admin.hasPermission("admin.gtfs.view") {
                        statCard(
                            title: "Réseaux",
                            value: vm.stats.networks,
                            icon: "globe.europe.africa.fill",
                            gradient: LinearGradient(colors: [.blue, .cyan], startPoint: .topLeading, endPoint: .bottomTrailing),
                            subtitle: nil,
                            destination: .operators
                        )
                    }
                    if admin.hasPermission("admin.reports.view") {
                        let today = vm.stats.todayReports
                        statCard(
                            title: "Signalements",
                            value: vm.stats.totalReports,
                            icon: "megaphone.fill",
                            gradient: LinearGradient(colors: [.orange, .red.opacity(0.85)], startPoint: .topLeading, endPoint: .bottomTrailing),
                            subtitle: today > 0 ? "\(today) aujourd'hui" : nil,
                            destination: .userReports
                        )
                    }
                }
            }
        }
    }

    private var membersStatCard: some View {
        Group {
            if admin.hasPermission("admin.users.view") {
                statCard(
                    title: "Membres",
                    value: vm.stats.users,
                    icon: "person.3.fill",
                    gradient: LinearGradient(colors: [.purple, Color(red: 0.5, green: 0.3, blue: 0.9)], startPoint: .topLeading, endPoint: .bottomTrailing),
                    subtitle: nil,
                    destination: .users
                )
            } else {
                statCard(
                    title: "Membres",
                    value: vm.stats.users,
                    icon: "person.3.fill",
                    gradient: LinearGradient(colors: [.purple, Color(red: 0.5, green: 0.3, blue: 0.9)], startPoint: .topLeading, endPoint: .bottomTrailing),
                    subtitle: nil,
                    destination: nil
                )
            }
        }
    }

    private func statCard(
        title: String,
        value: Int,
        icon: String,
        gradient: LinearGradient,
        subtitle: String?,
        destination: AdminDestination?
    ) -> some View {
        Group {
            if let destination {
                Button { onSelectDestination(destination) } label: {
                    statCardContent(title: title, value: value, icon: icon, gradient: gradient, subtitle: subtitle)
                }
                .buttonStyle(.plain)
            } else {
                statCardContent(title: title, value: value, icon: icon, gradient: gradient, subtitle: subtitle)
            }
        }
    }

    private func statCardContent(
        title: String,
        value: Int,
        icon: String,
        gradient: LinearGradient,
        subtitle: String?
    ) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(value.formatted())
                    .font(.title.bold())
                    .foregroundStyle(.primary)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(subtitle == "À traiter" ? .orange : .secondary)
                }
            }
            Spacer()
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(gradient)
                    .frame(width: 52, height: 52)
                Image(systemName: icon)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Activité récente

    private var recentActivitySection: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Activité récente")
                .font(.headline)

            if admin.hasPermission("admin.reports.view"), !vm.recentReports.isEmpty {
                recentReportsBlock
            }

            if showsMembersOnDashboard, !vm.recentMembers.isEmpty {
                recentMembersBlock
            }
        }
    }

    private var recentReportsBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Derniers signalements", systemImage: "megaphone.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                Spacer()
                Button("Tout voir") { onSelectDestination(.userReports) }
                    .font(.caption.weight(.semibold))
            }

            activityCard {
                ForEach(vm.recentReports) { report in
                    Button { onSelectDestination(.userReports) } label: {
                        activityRow(
                            icon: report.reportType?.icon ?? "megaphone.fill",
                            tint: report.reportType?.tint ?? .orange,
                            title: report.titleLine,
                            subtitle: report.detailLine,
                            meta: report.authorLine,
                            date: report.createdAt
                        )
                    }
                    .buttonStyle(.plain)
                    if report.id != vm.recentReports.last?.id {
                        Divider()
                    }
                }
            }
        }
    }

    private var recentMembersBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Derniers inscrits", systemImage: "person.badge.plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.purple)
                Spacer()
                if admin.hasPermission("admin.users.view") {
                    Button("Tout voir") { onSelectDestination(.users) }
                        .font(.caption.weight(.semibold))
                }
            }

            activityCard {
                ForEach(vm.recentMembers) { member in
                    Group {
                        if admin.hasPermission("admin.users.view") {
                            Button { onSelectDestination(.users) } label: {
                                recentMemberRow(member)
                            }
                            .buttonStyle(.plain)
                        } else {
                            recentMemberRow(member)
                        }
                    }
                    if member.id != vm.recentMembers.last?.id {
                        Divider()
                    }
                }
            }
        }
    }

    private func recentMemberRow(_ member: AdminDashboardRecentMember) -> some View {
        activityRow(
            icon: "person.fill",
            tint: .purple,
            title: member.displayName,
            subtitle: member.email,
            meta: "Nouveau membre",
            date: member.createdAt
        )
    }

    private func activityCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            content()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func activityRow(
        icon: String,
        tint: Color,
        title: String,
        subtitle: String,
        meta: String,
        date: Date?
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle()
                    .fill(tint.opacity(0.15))
                    .frame(width: 40, height: 40)
                Image(systemName: icon)
                    .font(.subheadline)
                    .foregroundStyle(tint)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    Text(meta)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    if let date {
                        Text("·")
                            .font(.caption2)
                            .foregroundStyle(.quaternary)
                        Text(relativeDate(date))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
    }

    // MARK: - Grille fonctionnalités

    private var featuresSection: some View {
        let cards = AdminMenuCatalog.dashboardActionCards.sorted { lhs, rhs in
            let l = admin.hasPermission(lhs.permission)
            let r = admin.hasPermission(rhs.permission)
            if l != r { return l && !r }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }

        return VStack(alignment: .leading, spacing: 12) {
            Text("Toutes les fonctionnalités")
                .font(.headline)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(cards, id: \.self) { destination in
                    featureCard(destination)
                }
            }
        }
    }

    private func featureCard(_ destination: AdminDestination) -> some View {
        let allowed = admin.hasPermission(destination.permission)

        return Button {
            guard allowed else { return }
            onSelectDestination(destination)
        } label: {
            ZStack(alignment: .topTrailing) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(destination.dashboardGradient)
                                .frame(width: 44, height: 44)
                            Image(systemName: destination.icon)
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        Spacer(minLength: 0)
                    }
                    Text(destination.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(allowed ? .primary : .secondary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                    Text(destination.description)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .saturation(allowed ? 1 : 0)
                .opacity(allowed ? 1 : 0.5)

                if !allowed {
                    ZStack {
                        Circle()
                            .fill(Color(.tertiarySystemFill))
                            .frame(width: 24, height: 24)
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(8)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(!allowed)
        .accessibilityHint(allowed ? "" : "Permission requise")
    }

    private func relativeDate(_ date: Date) -> String {
        let seconds = Int(Date().timeIntervalSince(date))
        if seconds < 60 { return "À l'instant" }
        let minutes = seconds / 60
        if minutes < 60 { return "Il y a \(minutes) min" }
        let hours = minutes / 60
        if hours < 24 { return "Il y a \(hours) h" }
        let days = hours / 24
        if days < 7 { return "Il y a \(days) j" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}
