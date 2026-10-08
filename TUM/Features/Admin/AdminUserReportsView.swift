import SwiftUI

// MARK: - Types (userReportsService.js + adminReportsService.js)

enum UserReportType: String, CaseIterable, Identifiable {
    case delay
    case cancelled
    case notArrived = "not_arrived"
    case crowded
    case early
    case onTime = "on_time"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .delay: return "En retard"
        case .cancelled: return "Supprimé"
        case .notArrived: return "Bus absent"
        case .crowded: return "Affluence voyageurs"
        case .early: return "En avance"
        case .onTime: return "À l'heure"
        }
    }

    var icon: String {
        switch self {
        case .delay, .early: return "clock.fill"
        case .cancelled: return "nosign"
        case .notArrived: return "exclamationmark.circle.fill"
        case .crowded: return "bus.fill"
        case .onTime: return "checkmark.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .delay, .cancelled: return .red
        case .notArrived: return .gray
        case .crowded, .early: return .orange
        case .onTime: return .green
        }
    }
}

struct AdminUserReportsFilters: Equatable {
    var networkId = ""
    var reportType = ""
    var routeId = ""
    var dateFrom = ""
    var dateTo = ""
    var userType = "" // authenticated | anonymous
    var stopName = ""
}

struct AdminUserReportsStats {
    var total = 0
    var today = 0
    var thisWeek = 0
    var delayCount = 0
}

// MARK: - Modèles Supabase

private struct UserReportRow: Decodable {
    let id: String
    let createdAt: String
    let reportDate: String
    let reportType: String
    let delayMinutes: Int?
    let userId: String?
    let networkId: String?
    let routeId: String?
    let stopId: String?
    let tripId: String?
}

struct AdminUserReport: Identifiable, Hashable {
    let id: String
    let createdAt: Date?
    let reportDate: String
    let reportType: UserReportType?
    let delayMinutes: Int?
    let userId: String?
    let networkId: String?
    let routeId: String?
    let stopId: String?
    let tripId: String?

    let networkName: String?
    let routeShortName: String?
    let routeColor: String?
    let routeTextColor: String?
    let stopName: String?
    let stopCity: String?
    let tripShortName: String?
    let tripHeadsign: String?

    let userFirstName: String?
    let userLastName: String?
    let userEmail: String?

    var userDisplayName: String {
        if let userFirstName, let userLastName {
            return "\(userFirstName) \(userLastName)"
        }
        return "Anonyme"
    }

    var isAnonymous: Bool { userId == nil }
}

// MARK: - Service

private enum AdminUserReportsAPI {
    static let pageSize = 20

    static func fetchReports(
        filters: AdminUserReportsFilters,
        page: Int
    ) async throws -> (reports: [AdminUserReport], totalCount: Int) {
        var query = buildQuery(from: filters)
        let offset = (page - 1) * pageSize

        let (rows, total): ([UserReportRow], Int) = try await SupabaseService.shared.fetchWithTotalCount(
            from: "user_reports",
            query: query,
            select: "id,created_at,report_date,report_type,delay_minutes,user_id,network_id,route_id,stop_id,trip_id",
            order: "created_at.desc",
            offset: offset,
            limit: pageSize
        )

        var enriched = await enrich(rows)
        if !filters.stopName.trimmingCharacters(in: .whitespaces).isEmpty {
            let q = filters.stopName.lowercased()
            enriched = enriched.filter {
                ($0.stopName ?? "").lowercased().contains(q)
            }
        }
        return (enriched, total)
    }

    static func fetchStats() async throws -> AdminUserReportsStats {
        let total = try await SupabaseService.shared.count(from: "user_reports")

        let today = gtfsDateString(Date())
        let todayCount = try await SupabaseService.shared.count(
            from: "user_reports",
            query: ["report_date": "eq.\(today)"]
        )

        let weekAgo = Calendar.current.date(byAdding: .day, value: -7, to: Date())!
        let weekStr = gtfsDateString(weekAgo)
        let weekCount = try await SupabaseService.shared.count(
            from: "user_reports",
            query: ["report_date": "gte.\(weekStr)"]
        )

        let delayCount = try await SupabaseService.shared.count(
            from: "user_reports",
            query: ["report_type": "eq.\(UserReportType.delay.rawValue)"]
        )

        return AdminUserReportsStats(
            total: total,
            today: todayCount,
            thisWeek: weekCount,
            delayCount: delayCount
        )
    }

    static func fetchNetworks() async throws -> [(id: String, name: String)] {
        struct Row: Decodable { let networkId: String; let networkName: String }
        let rows: [Row] = try await SupabaseService.shared.fetch(
            from: "networks",
            select: "network_id,network_name",
            order: "network_name"
        )
        return rows.map { ($0.networkId, $0.networkName) }
    }

    static func fetchRoutes(networkId: String) async throws -> [(id: String, name: String)] {
        if try await GTFSAppSource.resolve(networkId: networkId) {
            return try await GTFSAppDataService.shared.routes(networkId: networkId).map {
                ($0.routeId, $0.routeShortName ?? $0.routeId)
            }
        }
        struct Row: Decodable { let routeId: String; let routeShortName: String? }
        let rows: [Row] = try await SupabaseService.shared.fetch(
            from: "routes",
            query: ["network_id": "eq.\(networkId)"],
            select: "route_id,route_short_name",
            order: "route_short_name"
        )
        return rows.map { ($0.routeId, $0.routeShortName ?? $0.routeId) }
    }

    static func deleteReport(id: String) async throws {
        try await SupabaseService.shared.delete(
            from: "user_reports",
            query: ["id": "eq.\(id)"]
        )
    }

    static func deleteReports(ids: [String]) async throws {
        guard !ids.isEmpty else { return }
        let joined = ids.joined(separator: ",")
        try await SupabaseService.shared.delete(
            from: "user_reports",
            query: ["id": "in.(\(joined))"]
        )
    }

    static func exportCSV(filters: AdminUserReportsFilters, maskEmails: Bool) async throws -> String {
        var query = buildQuery(from: filters)
        let rows: [UserReportRow] = try await SupabaseService.shared.fetch(
            from: "user_reports",
            query: query,
            select: "id,created_at,report_date,report_type,delay_minutes,user_id,network_id,route_id,stop_id,trip_id",
            order: "created_at.desc",
            limit: 5000
        )

        var reports = await enrich(rows)
        if !filters.stopName.trimmingCharacters(in: .whitespaces).isEmpty {
            let q = filters.stopName.lowercased()
            reports = reports.filter { ($0.stopName ?? "").lowercased().contains(q) }
        }

        let header = [
            "ID", "Date création", "Date signalement", "Type", "Retard (min)",
            "Utilisateur", "Réseau", "Ligne", "Course", "Direction", "Arrêt", "Ville"
        ]
        var lines = [header.joined(separator: ",")]

        for r in reports {
            let user: String
            if r.isAnonymous {
                user = "Anonyme"
            } else if maskEmails {
                user = "\(r.userDisplayName) (***@***)"
            } else {
                user = "\(r.userDisplayName) (\(r.userEmail ?? ""))"
            }

            let row = [
                r.id,
                r.createdAt.map { $0.formatted() } ?? "",
                r.reportDate,
                r.reportType?.label ?? "",
                r.delayMinutes.map(String.init) ?? "",
                user,
                r.networkName ?? "",
                r.routeShortName ?? "",
                r.tripShortName ?? r.tripId ?? "",
                r.tripHeadsign ?? "",
                r.stopName ?? "",
                r.stopCity ?? ""
            ]
            lines.append(row.map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" }.joined(separator: ","))
        }

        return lines.joined(separator: "\n")
    }

    private static func buildQuery(from filters: AdminUserReportsFilters) -> [String: String] {
        var query: [String: String] = [:]
        if !filters.networkId.isEmpty { query["network_id"] = "eq.\(filters.networkId)" }
        if !filters.reportType.isEmpty { query["report_type"] = "eq.\(filters.reportType)" }
        if !filters.routeId.isEmpty { query["route_id"] = "eq.\(filters.routeId)" }
        if !filters.dateFrom.isEmpty, !filters.dateTo.isEmpty {
            query["and"] = "(report_date.gte.\(filters.dateFrom),report_date.lte.\(filters.dateTo))"
        } else if !filters.dateFrom.isEmpty {
            query["report_date"] = "gte.\(filters.dateFrom)"
        } else if !filters.dateTo.isEmpty {
            query["report_date"] = "lte.\(filters.dateTo)"
        }
        if filters.userType == "authenticated" { query["user_id"] = "not.is.null" }
        if filters.userType == "anonymous" { query["user_id"] = "is.null" }
        return query
    }

    private static func enrich(_ rows: [UserReportRow]) async -> [AdminUserReport] {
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
            let routeKey = row.routeId.flatMap { rid in
                row.networkId.map { nid in "\(rid)|\(nid)" }
            }
            let stopKey = row.stopId.flatMap { sid in
                row.networkId.map { nid in "\(sid)|\(nid)" }
            }
            let tripKey = row.tripId.flatMap { tid in
                row.networkId.map { nid in "\(tid)|\(nid)" }
            }
            let route = routeKey.flatMap { routes[$0] }
            let stop = stopKey.flatMap { stops[$0] }
            let trip = tripKey.flatMap { trips[$0] }
            let user = row.userId.flatMap { users[$0] }

            return AdminUserReport(
                id: row.id,
                createdAt: parseISODate(row.createdAt),
                reportDate: row.reportDate,
                reportType: UserReportType(rawValue: row.reportType),
                delayMinutes: row.delayMinutes,
                userId: row.userId,
                networkId: row.networkId,
                routeId: row.routeId,
                stopId: row.stopId,
                tripId: row.tripId,
                networkName: row.networkId.flatMap { networks[$0] },
                routeShortName: route?.shortName,
                routeColor: route?.color,
                routeTextColor: route?.textColor,
                stopName: stop?.name,
                stopCity: stop?.city,
                tripShortName: trip?.shortName,
                tripHeadsign: trip?.headsign,
                userFirstName: user?.firstName,
                userLastName: user?.lastName,
                userEmail: user?.email
            )
        }
    }

    private struct RouteInfo { let shortName: String?; let color: String?; let textColor: String? }
    private struct StopInfo { let name: String?; let city: String? }
    private struct TripInfo { let shortName: String?; let headsign: String? }
    private struct UserInfo { let firstName: String?; let lastName: String?; let email: String? }

    /// Évite le crash `Duplicate values for key` quand la base a des doublons.
    private static func uniqueDictionary<Key: Hashable, Value>(
        _ pairs: [(Key, Value)]
    ) -> [Key: Value] {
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
        struct Row: Decodable { let routeId: String; let networkId: String; let routeShortName: String?; let routeColor: String?; let routeTextColor: String? }
        var result: [String: RouteInfo] = [:]
        for networkId in networkIds {
            // Remove only the known network suffix: a raw GTFS ID may itself contain "|".
            let suffix = "|\(networkId)"
            let ids = keys.filter { $0.hasSuffix(suffix) }.map { String($0.dropLast(suffix.count)) }
            guard !ids.isEmpty else { continue }
            do {
                if try await GTFSAppSource.resolve(networkId: networkId) {
                    for row in try await GTFSAppDataService.shared.routes(networkId: networkId) where keys.contains("\(row.routeId)|\(networkId)") {
                        result["\(row.routeId)|\(networkId)"] = RouteInfo(shortName: row.routeShortName, color: row.routeColor, textColor: row.routeTextColor)
                    }
                } else {
                    let rows: [Row] = try await SupabaseService.shared.fetch(
                        from: "routes",
                        query: ["network_id": "eq.\(networkId)", "route_id": "in.(\(ids.joined(separator: ",")))"],
                        select: "route_id,network_id,route_short_name,route_color,route_text_color"
                    )
                    for row in rows { result["\(row.routeId)|\(networkId)"] = RouteInfo(shortName: row.routeShortName, color: row.routeColor, textColor: row.routeTextColor) }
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
        struct Row: Decodable { let tripId: String; let networkId: String; let tripHeadsign: String?; let tripShortName: String? }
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
                            result["\(id)|\(networkId)"] = TripInfo(shortName: nil, headsign: row.tripHeadsign)
                        }
                    }
                } else {
                    let rows: [Row] = try await SupabaseService.shared.fetch(
                        from: "trips",
                        query: ["network_id": "eq.\(networkId)", "trip_id": "in.(\(ids.joined(separator: ",")))"],
                        select: "trip_id,network_id,trip_headsign,trip_short_name"
                    )
                    for row in rows { result["\(row.tripId)|\(networkId)"] = TripInfo(shortName: row.tripShortName, headsign: row.tripHeadsign) }
                }
            } catch {
                // Labels are optional; retain the report's raw IDs, never fall back to an old feed.
                continue
            }
        }
        return result
    }

    private static func parseISODate(_ value: String) -> Date? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: value) { return date }
        iso.formatOptions = [.withInternetDateTime]
        return iso.date(from: value)
    }

    private static func gtfsDateString(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = .current
        return f.string(from: date)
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
}

// MARK: - ViewModel

@MainActor
final class AdminUserReportsViewModel: ObservableObject {
    @Published private(set) var reports: [AdminUserReport] = []
    @Published private(set) var stats = AdminUserReportsStats()
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published var searchText = ""
    @Published var filters = AdminUserReportsFilters()
    private var hasPerformedInitialLoad = false
    private var loadInFlight = false
    @Published var currentPage = 1
    @Published private(set) var totalPages = 0
    @Published private(set) var totalCount = 0
    @Published var selectedIds: Set<String> = []
    @Published var expandedIds: Set<String> = []
    @Published private(set) var networks: [(id: String, name: String)] = []
    @Published private(set) var routes: [(id: String, name: String)] = []
    @Published var showFilters = false
    @Published var showDeleteConfirm = false
    @Published var reportToDelete: String?
    @Published var isExporting = false
    @Published var exportURL: URL?

    let pageSize = AdminUserReportsAPI.pageSize

    func performInitialLoadIfNeeded() async {
        guard !hasPerformedInitialLoad else { return }
        hasPerformedInitialLoad = true
        await loadNetworks()
        await load()
    }

    func load() async {
        guard !loadInFlight else { return }
        loadInFlight = true
        let showBlockingLoader = reports.isEmpty
        if showBlockingLoader { isLoading = true }
        errorMessage = nil
        defer {
            isLoading = false
            loadInFlight = false
        }

        await loadReports()
        Task { await loadStats() }
    }

    func loadReports() async {
        do {
            let result = try await AdminUserReportsAPI.fetchReports(filters: filters, page: currentPage)
            reports = result.reports
            totalCount = result.totalCount
            totalPages = max(1, Int(ceil(Double(result.totalCount) / Double(pageSize))))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func loadStats() async {
        if let s = try? await AdminUserReportsAPI.fetchStats() {
            stats = s
        }
    }

    func loadNetworks() async {
        networks = (try? await AdminUserReportsAPI.fetchNetworks()) ?? []
    }

    func loadRoutes(for networkId: String) async {
        guard !networkId.isEmpty else {
            routes = []
            return
        }
        routes = (try? await AdminUserReportsAPI.fetchRoutes(networkId: networkId)) ?? []
    }

    func applyFilters() async {
        filters.stopName = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        currentPage = 1
        selectedIds = []
        await load()
    }

    func deleteSelected(canManage: Bool) async {
        guard canManage, !selectedIds.isEmpty else { return }
        do {
            try await AdminUserReportsAPI.deleteReports(ids: Array(selectedIds))
            selectedIds = []
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteOne(id: String, canManage: Bool) async {
        guard canManage else { return }
        do {
            try await AdminUserReportsAPI.deleteReport(id: id)
            reportToDelete = nil
            showDeleteConfirm = false
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func export(maskEmails: Bool) async {
        isExporting = true
        defer { isExporting = false }
        do {
            let csv = try await AdminUserReportsAPI.exportCSV(filters: filters, maskEmails: maskEmails)
            let name = "signalements_\(ISO8601DateFormatter().string(from: Date()).prefix(10)).csv"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            try csv.write(to: url, atomically: true, encoding: .utf8)
            exportURL = url
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func toggleExpanded(_ id: String) {
        if expandedIds.contains(id) {
            expandedIds.remove(id)
        } else {
            expandedIds.insert(id)
        }
    }

    func toggleSelection(_ id: String) {
        if selectedIds.contains(id) {
            selectedIds.remove(id)
        } else {
            selectedIds.insert(id)
        }
    }
}

// MARK: - Vue

struct AdminUserReportsView: View {
    @StateObject private var vm = AdminUserReportsViewModel()

    private var canManage: Bool {
        AdminPermissionsStore.shared.hasPermission("admin.reports.manage")
    }
    private var showEmails: Bool {
        AdminPermissionsStore.shared.hasPermission("admin.all")
    }

    var body: some View {
        ZStack {
            if let error = vm.errorMessage, vm.reports.isEmpty, !vm.isLoading {
                errorView(error)
            } else {
                reportsContent
            }

            if vm.isLoading && vm.reports.isEmpty {
                ProgressView("Chargement des signalements…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemGroupedBackground))
            }
        }
        .navigationTitle("Signalements")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $vm.searchText, prompt: "Rechercher un arrêt")
        .onSubmit(of: .search) { Task { await vm.applyFilters() } }
        .toolbar { toolbarItems }
        .refreshable { await vm.load() }
        .task {
            await vm.performInitialLoadIfNeeded()
        }
        .onChange(of: vm.filters.networkId) { newValue in
            vm.filters.routeId = ""
            Task { await vm.loadRoutes(for: newValue) }
        }
        .sheet(isPresented: $vm.showFilters) { filtersSheet }
        .sheet(isPresented: Binding(
            get: { vm.exportURL != nil },
            set: { if !$0 { vm.exportURL = nil } }
        )) {
            if let url = vm.exportURL {
                ShareSheet(items: [url])
            }
        }
        .confirmationDialog(
            "Supprimer ce signalement ?",
            isPresented: $vm.showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Supprimer", role: .destructive) {
                if let id = vm.reportToDelete {
                    Task { await vm.deleteOne(id: id, canManage: canManage) }
                }
            }
            Button("Annuler", role: .cancel) { vm.reportToDelete = nil }
        } message: {
            Text("Cette action est irréversible.")
        }
    }

    private var reportsContent: some View {
        List {
            Section {
                statsRow
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)

            if !vm.selectedIds.isEmpty && canManage {
                Section {
                    Button(role: .destructive) {
                        Task { await vm.deleteSelected(canManage: canManage) }
                    } label: {
                        Label("Supprimer (\(vm.selectedIds.count))", systemImage: "trash")
                    }
                }
            }

            if vm.reports.isEmpty {
                Section {
                    EmptyStateView(
                        icon: "megaphone",
                        title: "Aucun signalement",
                        subtitle: "Aucun signalement ne correspond aux critères."
                    )
                }
            } else {
                Section {
                    ForEach(vm.reports) { report in
                        UserReportCard(
                            report: report,
                            isExpanded: vm.expandedIds.contains(report.id),
                            isSelected: vm.selectedIds.contains(report.id),
                            canManage: canManage,
                            showEmail: showEmails,
                            onToggleExpand: { vm.toggleExpanded(report.id) },
                            onToggleSelect: { vm.toggleSelection(report.id) },
                            onDelete: {
                                vm.reportToDelete = report.id
                                vm.showDeleteConfirm = true
                            }
                        )
                    }
                }

                if vm.totalPages > 1 {
                    Section {
                        paginationBar
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private var statsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ReportStatCard(title: "Total", value: vm.stats.total, color: .blue, icon: "megaphone.fill")
                ReportStatCard(title: "Aujourd'hui", value: vm.stats.today, color: .green, icon: "clock.fill")
                ReportStatCard(title: "Semaine", value: vm.stats.thisWeek, color: .orange, icon: "bus.fill")
                ReportStatCard(title: "Retards", value: vm.stats.delayCount, color: .red, icon: "exclamationmark.triangle.fill")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private var paginationBar: some View {
        HStack {
            Text("\(paginationStart)–\(paginationEnd) sur \(vm.totalCount)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Préc.") {
                vm.currentPage = max(1, vm.currentPage - 1)
                Task { await vm.loadReports() }
            }
            .disabled(vm.currentPage <= 1)
            Text("\(vm.currentPage)/\(vm.totalPages)")
                .font(.caption.weight(.semibold))
            Button("Suiv.") {
                vm.currentPage = min(vm.totalPages, vm.currentPage + 1)
                Task { await vm.loadReports() }
            }
            .disabled(vm.currentPage >= vm.totalPages)
        }
        .padding(.vertical, 4)
    }

    private var paginationStart: Int {
        (vm.currentPage - 1) * vm.pageSize + 1
    }

    private var paginationEnd: Int {
        min(vm.currentPage * vm.pageSize, vm.totalCount)
    }

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button { vm.showFilters = true } label: {
                Image(systemName: "line.3.horizontal.decrease.circle")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                Task { await vm.export(maskEmails: !showEmails) }
            } label: {
                Image(systemName: "square.and.arrow.up")
            }
            .disabled(vm.isExporting)
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button { Task { await vm.load() } } label: {
                Image(systemName: "arrow.clockwise")
            }
            .disabled(vm.isLoading)
        }
    }

    private var filtersSheet: some View {
        NavigationStack {
            Form {
                Section("Réseau") {
                    Picker("Réseau", selection: $vm.filters.networkId) {
                        Text("Tous").tag("")
                        ForEach(vm.networks, id: \.id) { net in
                            Text(net.name).tag(net.id)
                        }
                    }
                }

                Section("Ligne") {
                    Picker("Ligne", selection: $vm.filters.routeId) {
                        Text("Toutes").tag("")
                        ForEach(vm.routes, id: \.id) { route in
                            Text(route.name).tag(route.id)
                        }
                    }
                    .disabled(vm.filters.networkId.isEmpty)
                }

                Section("Type") {
                    Picker("Type", selection: $vm.filters.reportType) {
                        Text("Tous").tag("")
                        ForEach(UserReportType.allCases) { type in
                            Text(type.label).tag(type.rawValue)
                        }
                    }
                }

                Section("Utilisateur") {
                    Picker("Utilisateur", selection: $vm.filters.userType) {
                        Text("Tous").tag("")
                        Text("Connectés").tag("authenticated")
                        Text("Anonymes").tag("anonymous")
                    }
                }

                Section("Dates") {
                    TextField("Date début (AAAA-MM-JJ)", text: $vm.filters.dateFrom)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Date fin (AAAA-MM-JJ)", text: $vm.filters.dateTo)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .navigationTitle("Filtres")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Réinitialiser") {
                        vm.filters = AdminUserReportsFilters()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Appliquer") {
                        vm.showFilters = false
                        Task { await vm.applyFilters() }
                    }
                }
            }
        }
        .presentationDetents([.large])
    }

    private func errorView(_ message: String) -> some View {
        VStack(spacing: 20) {
            EmptyStateView(
                icon: "exclamationmark.triangle",
                title: "Erreur",
                subtitle: message
            )
            Button("Réessayer") { Task { await vm.load() } }
                .buttonStyle(.borderedProminent)
        }
        .padding()
    }
}

// MARK: - Sous-vues

private struct ReportStatCard: View {
    let title: String
    let value: Int
    let color: Color
    let icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon).foregroundStyle(color)
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text("\(value)").font(.title3.bold())
        }
        .frame(width: 100, alignment: .leading)
        .padding(12)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct UserReportCard: View {
    let report: AdminUserReport
    let isExpanded: Bool
    let isSelected: Bool
    let canManage: Bool
    let showEmail: Bool
    let onToggleExpand: () -> Void
    let onToggleSelect: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggleExpand) {
                HStack(alignment: .top, spacing: 10) {
                    Button(action: onToggleSelect) {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            if let short = report.routeShortName {
                                routeBadge(short)
                            }
                            typeBadge
                            Spacer()
                            if canManage {
                                Button(action: onDelete) {
                                    Image(systemName: "trash")
                                        .font(.caption)
                                        .foregroundStyle(.red)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        HStack(spacing: 4) {
                            Text(report.stopName ?? "—")
                                .font(.body.weight(.semibold))
                            if let city = report.stopCity {
                                Text("• \(city)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        HStack(spacing: 6) {
                            Image(systemName: report.isAnonymous ? "person.fill.questionmark" : "person.fill")
                                .font(.caption2)
                            Text(report.userDisplayName)
                                .font(.caption)
                            Text("•")
                                .foregroundStyle(.tertiary)
                            if let created = report.createdAt {
                                Text(created.formatted(.dateTime.day().month(.twoDigits).hour().minute()))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    detailRow("Réseau", report.networkName ?? "—")
                    detailRow("Course", report.tripShortName ?? report.tripId ?? "—")
                    if let headsign = report.tripHeadsign {
                        detailRow("Direction", headsign)
                    }
                    detailRow("Date signalement", report.reportDate)
                    if let email = report.userEmail, !report.isAnonymous {
                        detailRow("Email", showEmail ? email : "***@***")
                    }
                }
                .padding(.top, 10)
                .padding(.leading, 34)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var typeBadge: some View {
        if let delay = report.delayMinutes, delay != 0,
           report.reportType == .delay || report.reportType == .early {
            Text(report.reportType == .delay
                 ? "En retard de \(abs(delay)) min"
                 : "En avance de \(abs(delay)) min")
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background((report.reportType == .delay ? Color.red : Color.orange).opacity(0.15), in: Capsule())
                .foregroundStyle(report.reportType == .delay ? .red : .orange)
        } else if let type = report.reportType {
            Label(type.label, systemImage: type.icon)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(type.tint.opacity(0.15), in: Capsule())
                .foregroundStyle(type.tint)
        }
    }

    private func routeBadge(_ short: String) -> some View {
        let bg = Color(hex: report.routeColor ?? "") ?? .blue
        let fg = Color(hex: report.routeTextColor ?? "") ?? .white
        return Text(short)
            .font(.caption.weight(.bold))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(bg.opacity(0.85), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .foregroundStyle(fg)
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            Text(value).font(.caption)
        }
    }
}

/// Partage CSV (export).
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
