import SwiftUI

// MARK: - Modèles (UserAdmin.js)

enum MemberGenderFilter: String, CaseIterable, Identifiable {
    case all
    case male
    case female

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "Tous"
        case .male: return "H"
        case .female: return "F"
        }
    }

    var apiValue: String {
        switch self {
        case .all: return ""
        case .male: return "male"
        case .female: return "female"
        }
    }
}

struct AdminMemberNetwork: Hashable {
    let networkId: String
    let networkName: String
}

struct AdminMember: Identifiable, Hashable {
    let id: String
    let email: String
    let firstName: String?
    let lastName: String?
    let avatarUrl: String?
    let birthDate: String?
    let gender: String?
    let departement: String?
    let modtools: Int
    let connectPlusExpiresAt: Date?
    let createdAt: String?
    let defaultNetwork: AdminMemberNetwork?
    let favoriteNetworks: [AdminMemberNetwork]

    var isConnectPlus: Bool {
        guard let connectPlusExpiresAt else { return false }
        return connectPlusExpiresAt > Date()
    }

    var displayName: String {
        let parts = [firstName, lastName].compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return parts.isEmpty ? email : parts.joined(separator: " ")
    }

    var primaryNetworkName: String? {
        defaultNetwork?.networkName ?? favoriteNetworks.first?.networkName
    }

    var age: Int? {
        guard let birthDate, !birthDate.isEmpty else { return nil }
        let parts = birthDate.prefix(10).split(separator: "-")
        guard parts.count == 3,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              let birth = Calendar.current.date(from: DateComponents(year: y, month: m, day: d)) else { return nil }
        return Calendar.current.dateComponents([.year], from: birth, to: Date()).year
    }
}

struct AdminGenderStats {
    var total = 0
    var male = 0
    var female = 0
    var other = 0
}

struct AdminMemberRole: Identifiable, Hashable {
    let id: String
    let name: String
    let displayName: String
}

// MARK: - API

private enum AdminMembersAPI {
    static let pageSize = 15

    private static func uniqueDictionary<Key: Hashable, Value>(_ pairs: [(Key, Value)]) -> [Key: Value] {
        Dictionary(pairs, uniquingKeysWith: { first, _ in first })
    }

    /// Les IDs stockés peuvent inclure un suffixe sous-réseau (`id:sub`).
    private static func normalizeNetworkId(_ raw: String) -> String {
        guard let idx = raw.firstIndex(of: ":") else { return raw }
        return String(raw[..<idx])
    }

    private static func networkFrom(id: String, names: [String: String]) -> AdminMemberNetwork {
        let key = normalizeNetworkId(id)
        return AdminMemberNetwork(networkId: key, networkName: names[key] ?? key)
    }

    private static func networksFrom(
        defaultId: String?,
        favoriteIds: [String],
        names: [String: String]
    ) -> (default: AdminMemberNetwork?, favorites: [AdminMemberNetwork]) {
        let defaultNet = defaultId.map { networkFrom(id: $0, names: names) }
        var seen = Set<String>()
        if let defaultNet { seen.insert(defaultNet.networkId) }
        let favorites = favoriteIds
            .map { normalizeNetworkId($0) }
            .filter { seen.insert($0).inserted }
            .map { networkFrom(id: $0, names: names) }
        return (defaultNet, favorites)
    }

    private static func fetchUserNetworkIds(userId: String) async -> (defaultId: String?, favoriteIds: [String]) {
        struct Row: Decodable {
            let defaultNetworkId: String?
            let favoriteNetworkIds: [String]?
        }
        let rows: [Row] = (try? await SupabaseService.shared.rpc(
            "admin_get_user_networks",
            params: ["p_user_id": userId]
        )) ?? []
        guard let row = rows.first else { return (nil, []) }
        let defaultId = row.defaultNetworkId.map(normalizeNetworkId)
        let favoriteIds = (row.favoriteNetworkIds ?? []).map(normalizeNetworkId)
        return (defaultId, favoriteIds)
    }

    private static func resolveNetworkNames(ids: Set<String>) async -> [String: String] {
        guard !ids.isEmpty else { return [:] }
        struct NetRow: Decodable { let networkId: String; let networkName: String }
        let netList = ids.joined(separator: ",")
        let netRows: [NetRow] = (try? await SupabaseService.shared.fetch(
            from: "networks",
            query: ["network_id": "in.(\(netList))"],
            select: "network_id,network_name"
        )) ?? []
        return uniqueDictionary(netRows.map { ($0.networkId, $0.networkName) })
    }

    static func fetchGenderStats() async throws -> AdminGenderStats {
        struct Row: Decodable {
            let totalUsers: Int64
            let maleCount: Int64
            let femaleCount: Int64
            let otherCount: Int64
        }
        let rows: [Row] = try await SupabaseService.shared.rpc(
            "admin_get_gender_stats",
            params: [:] as [String: Any]
        )
        guard let row = rows.first else { return AdminGenderStats() }
        return AdminGenderStats(
            total: Int(row.totalUsers),
            male: Int(row.maleCount),
            female: Int(row.femaleCount),
            other: Int(row.otherCount)
        )
    }

    static func fetchNetworks() async throws -> [AdminMemberNetwork] {
        struct Row: Decodable { let networkId: String; let networkName: String }
        let rows: [Row] = try await SupabaseService.shared.fetch(
            from: "networks",
            select: "network_id,network_name",
            order: "network_name"
        )
        return rows.map { AdminMemberNetwork(networkId: $0.networkId, networkName: $0.networkName) }
    }

    static func fetchMembers(
        page: Int,
        search: String,
        gender: MemberGenderFilter,
        networkId: String
    ) async throws -> (members: [AdminMember], total: Int) {
        if !networkId.isEmpty {
            return try await fetchMembersByNetwork(
                page: page,
                search: search,
                gender: gender,
                networkId: networkId
            )
        }

        var query: [String: String] = [:]
        let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let term = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
            query["or"] = "(email.ilike.%\(term)%,first_name.ilike.%\(term)%,last_name.ilike.%\(term)%)"
        }
        if !gender.apiValue.isEmpty {
            query["gender"] = "eq.\(gender.apiValue)"
        }

        let offset = (page - 1) * pageSize
        struct Row: Decodable {
            let id: String
            let email: String
            let firstName: String?
            let lastName: String?
            let avatarUrl: String?
            let birthDate: String?
            let gender: String?
            let departement: String?
            let modtools: Int?
            let createdAt: String?
        }

        let (rows, total): ([Row], Int) = try await SupabaseService.shared.fetchWithTotalCount(
            from: "users",
            query: query,
            select: "id,email,first_name,last_name,avatar_url,birth_date,gender,departement,modtools,created_at",
            order: "created_at.desc",
            offset: offset,
            limit: pageSize
        )

        let members = await enrichMembers(rows.map { row in
            AdminMember(
                id: row.id,
                email: row.email,
                firstName: row.firstName,
                lastName: row.lastName,
                avatarUrl: row.avatarUrl,
                birthDate: row.birthDate,
                gender: row.gender,
                departement: row.departement,
                modtools: row.modtools ?? 0,
                connectPlusExpiresAt: nil,
                createdAt: row.createdAt,
                defaultNetwork: nil,
                favoriteNetworks: []
            )
        })
        let withConnectPlus = await enrichWithConnectPlus(members)
        return (withConnectPlus, total)
    }

    private static func fetchMembersByNetwork(
        page: Int,
        search: String,
        gender: MemberGenderFilter,
        networkId: String
    ) async throws -> (members: [AdminMember], total: Int) {
        let searchParam = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let params: [String: Any] = [
            "p_network_id": networkId,
            "p_page": page,
            "p_per_page": pageSize,
            "p_search": searchParam,
            "p_gender": gender.apiValue
        ]

        let total: Int = try await fetchNetworkUserCount(
            networkId: networkId,
            search: searchParam,
            gender: gender.apiValue
        )

        struct Row: Decodable {
            let userId: String
            let userEmail: String?
            let userFirstName: String?
            let userLastName: String?
            let userAvatarUrl: String?
            let userBirthDate: String?
            let userGender: String?
            let userDepartement: String?
            let userModtools: Int?
            let userCreatedAt: String?
            let defaultNetworkId: String?
            let defaultNetworkName: String?
            let favoriteNetworkIds: [String]?
            let favoriteNetworkNames: [String]?
        }

        let rows: [Row] = try await SupabaseService.shared.rpc(
            "admin_get_users_by_network",
            params: params
        )

        let members = rows.map { row in
            let defaultId = row.defaultNetworkId.map(normalizeNetworkId)
            let favoriteIds = (row.favoriteNetworkIds ?? []).map(normalizeNetworkId)
            let favoriteNames = row.favoriteNetworkNames ?? []
            let favorites = zip(favoriteIds, favoriteNames)
                .map { id, name in
                    AdminMemberNetwork(networkId: id, networkName: name.isEmpty ? id : name)
                }
                .filter { net in net.networkId != defaultId }
            let defaultNet: AdminMemberNetwork? = {
                guard let id = defaultId else { return nil }
                return AdminMemberNetwork(networkId: id, networkName: row.defaultNetworkName ?? id)
            }()
            return AdminMember(
                id: row.userId,
                email: row.userEmail ?? "",
                firstName: row.userFirstName,
                lastName: row.userLastName,
                avatarUrl: row.userAvatarUrl,
                birthDate: row.userBirthDate,
                gender: row.userGender,
                departement: row.userDepartement,
                modtools: row.userModtools ?? 0,
                connectPlusExpiresAt: nil,
                createdAt: row.userCreatedAt,
                defaultNetwork: defaultNet,
                favoriteNetworks: favorites
            )
        }
        let withConnectPlus = await enrichWithConnectPlus(members)
        return (withConnectPlus, total)
    }

    private static func enrichMembers(_ members: [AdminMember]) async -> [AdminMember] {
        guard !members.isEmpty else { return [] }

        var networkIdsByUser: [String: (defaultId: String?, favoriteIds: [String])] = [:]
        await withTaskGroup(of: (String, String?, [String]).self) { group in
            for member in members {
                let userId = member.id
                group.addTask {
                    let data = await fetchUserNetworkIds(userId: userId)
                    return (userId, data.defaultId, data.favoriteIds)
                }
            }
            for await (userId, defaultId, favoriteIds) in group {
                networkIdsByUser[userId] = (defaultId, favoriteIds)
            }
        }

        var allNetworkIds = Set<String>()
        for data in networkIdsByUser.values {
            if let defaultId = data.defaultId { allNetworkIds.insert(defaultId) }
            data.favoriteIds.forEach { allNetworkIds.insert($0) }
        }
        let names = await resolveNetworkNames(ids: allNetworkIds)

        return members.map { member in
            let data = networkIdsByUser[member.id] ?? (nil, [])
            let nets = networksFrom(
                defaultId: data.defaultId,
                favoriteIds: data.favoriteIds,
                names: names
            )
            return AdminMember(
                id: member.id,
                email: member.email,
                firstName: member.firstName,
                lastName: member.lastName,
                avatarUrl: member.avatarUrl,
                birthDate: member.birthDate,
                gender: member.gender,
                departement: member.departement,
                modtools: member.modtools,
                connectPlusExpiresAt: member.connectPlusExpiresAt,
                createdAt: member.createdAt,
                defaultNetwork: nets.default,
                favoriteNetworks: nets.favorites
            )
        }
    }

    private static func enrichWithConnectPlus(_ members: [AdminMember]) async -> [AdminMember] {
        guard !members.isEmpty else { return [] }
        struct Row: Decodable {
            let id: String
            let connectPlusExpiresAt: Date?
        }
        let ids = members.map(\.id).joined(separator: ",")
        let rows: [Row] = (try? await SupabaseService.shared.fetch(
            from: "users",
            query: ["id": "in.(\(ids))"],
            select: "id,connect_plus_expires_at"
        )) ?? []
        let expiryById = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.connectPlusExpiresAt) })
        return members.map { member in
            AdminMember(
                id: member.id,
                email: member.email,
                firstName: member.firstName,
                lastName: member.lastName,
                avatarUrl: member.avatarUrl,
                birthDate: member.birthDate,
                gender: member.gender,
                departement: member.departement,
                modtools: member.modtools,
                connectPlusExpiresAt: expiryById[member.id] ?? member.connectPlusExpiresAt,
                createdAt: member.createdAt,
                defaultNetwork: member.defaultNetwork,
                favoriteNetworks: member.favoriteNetworks
            )
        }
    }

    static func fetchConnectPlusExpiry(userId: String) async -> Date? {
        struct Row: Decodable { let connectPlusExpiresAt: Date? }
        let rows: [Row] = (try? await SupabaseService.shared.fetch(
            from: "users",
            query: ["id": "eq.\(userId)"],
            select: "connect_plus_expires_at",
            limit: 1
        )) ?? []
        return rows.first?.connectPlusExpiresAt
    }

    static func updateConnectPlus(userId: String, expiresAt: Date?) async throws {
        if let expiresAt {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            try await SupabaseService.shared.rpcVoid(
                "activate_connect_plus",
                params: [
                    "p_user_id": userId,
                    "p_expires_at": formatter.string(from: expiresAt)
                ]
            )
        } else {
            struct Payload: Encodable {
                enum CodingKeys: String, CodingKey { case connect_plus_expires_at }
                func encode(to encoder: Encoder) throws {
                    var container = encoder.container(keyedBy: CodingKeys.self)
                    try container.encodeNil(forKey: .connect_plus_expires_at)
                }
            }
            try await SupabaseService.shared.update(
                from: "users",
                query: ["id": "eq.\(userId)"],
                values: Payload()
            )
        }
    }

    static func grantConnectPlus(userId: String, months: Int = 1) async throws {
        let current = await fetchConnectPlusExpiry(userId: userId)
        let base = max(Date(), current ?? Date())
        let expiry = Calendar.current.date(byAdding: .month, value: months, to: base)
            ?? base.addingTimeInterval(60 * 60 * 24 * 30)
        try await updateConnectPlus(userId: userId, expiresAt: expiry)
    }

    static func fetchRoles() async throws -> [AdminMemberRole] {
        struct Row: Decodable {
            let id: String
            let name: String
            let displayName: String?
        }
        let rows: [Row] = try await SupabaseService.shared.fetch(
            from: "user_roles",
            select: "id,name,display_name",
            order: "level.desc"
        )
        return rows.map {
            AdminMemberRole(id: $0.id, name: $0.name, displayName: $0.displayName ?? $0.name)
        }
    }

    static func fetchUserRoleNames(userId: String) async -> [String] {
        struct Row: Decodable { let roleName: String }
        let rows: [Row] = (try? await SupabaseService.shared.rpc(
            "get_user_roles",
            params: ["user_uuid": userId]
        )) ?? []
        return rows.map(\.roleName)
    }

    static func updateMember(userId: String, updates: MemberUpdatePayload) async throws {
        try await SupabaseService.shared.update(
            from: "users",
            query: ["id": "eq.\(userId)"],
            values: updates
        )
    }

    static func deleteMember(userId: String) async throws {
        try await SupabaseService.shared.delete(from: "user_preferences", query: ["user_id": "eq.\(userId)"])
        try await SupabaseService.shared.delete(from: "favorite_networks", query: ["user_id": "eq.\(userId)"])
        try await SupabaseService.shared.delete(from: "favorite_lines", query: ["user_id": "eq.\(userId)"])
        try await SupabaseService.shared.delete(from: "favorite_stops", query: ["user_id": "eq.\(userId)"])
        try await SupabaseService.shared.delete(from: "users", query: ["id": "eq.\(userId)"])
    }

    static func assignRole(userId: String, roleId: String) async throws {
        struct Body: Encodable {
            let user_id: String
            let role_id: String
        }
        try await SupabaseService.shared.insert(
            into: "user_role_assignments",
            values: Body(user_id: userId, role_id: roleId)
        )
    }

    static func removeRole(userId: String, roleId: String) async throws {
        try await SupabaseService.shared.delete(
            from: "user_role_assignments",
            query: ["user_id": "eq.\(userId)", "role_id": "eq.\(roleId)"]
        )
    }

    private static func fetchNetworkUserCount(
        networkId: String,
        search: String,
        gender: String
    ) async throws -> Int {
        if let value: Int = try? await SupabaseService.shared.rpcOne(
            "admin_count_users_by_network",
            params: [
                "p_network_id": networkId,
                "p_search": search,
                "p_gender": gender
            ]
        ) {
            return value
        }
        struct CountRow: Decodable { let count: Int }
        let rows: [CountRow] = try await SupabaseService.shared.rpc(
            "admin_count_users_by_network",
            params: [
                "p_network_id": networkId,
                "p_search": search,
                "p_gender": gender
            ]
        )
        return rows.first?.count ?? 0
    }

    static func exportEmails(networkId: String) async throws -> [String] {
        struct Row: Decodable { let email: String }
        let rows: [Row] = try await SupabaseService.shared.rpc(
            "admin_export_users_by_network",
            params: ["p_network_id": networkId]
        )
        return rows.compactMap(\.email).filter { !$0.isEmpty }
    }
}

struct MemberUpdatePayload: Encodable {
    let first_name: String?
    let last_name: String?
    let email: String?
    let birth_date: String?
    let gender: String?
    let departement: String?
    let modtools: Int?
}

// MARK: - ViewModel

@MainActor
final class AdminMembersViewModel: ObservableObject {
    @Published private(set) var members: [AdminMember] = []
    @Published private(set) var stats = AdminGenderStats()
    @Published private(set) var networks: [AdminMemberNetwork] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published var searchText = ""
    @Published var genderFilter: MemberGenderFilter = .all
    @Published var networkFilterId = ""
    @Published var currentPage = 1
    @Published private(set) var totalCount = 0
    @Published private(set) var totalPages = 1
    @Published var selectedMember: AdminMember?
    @Published var showExportSheet = false
    @Published var exportNetworkId = ""
    @Published private(set) var exportEmails: [String] = []
    @Published private(set) var isExportLoading = false

    private var hasPerformedInitialLoad = false
    private var loadInFlight = false
    private var searchTask: Task<Void, Never>?

    let pageSize = AdminMembersAPI.pageSize

    func performInitialLoadIfNeeded() async {
        guard !hasPerformedInitialLoad else { return }
        hasPerformedInitialLoad = true
        networks = (try? await AdminMembersAPI.fetchNetworks()) ?? []
        await reload()
    }

    func reload() async {
        guard !loadInFlight else { return }
        loadInFlight = true
        let showBlocking = members.isEmpty
        if showBlocking { isLoading = true }
        errorMessage = nil
        defer {
            isLoading = false
            loadInFlight = false
        }

        do {
            async let statsTask = AdminMembersAPI.fetchGenderStats()
            async let listTask = AdminMembersAPI.fetchMembers(
                page: currentPage,
                search: searchText,
                gender: genderFilter,
                networkId: networkFilterId
            )
            let (fetchedStats, list) = try await (statsTask, listTask)
            stats = fetchedStats
            members = list.members
            totalCount = list.total
            totalPages = max(1, Int(ceil(Double(list.total) / Double(pageSize))))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func scheduleSearchReload() {
        searchTask?.cancel()
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            currentPage = 1
            await reload()
        }
    }

    func loadExportEmails() async {
        guard !exportNetworkId.isEmpty else {
            exportEmails = []
            return
        }
        isExportLoading = true
        defer { isExportLoading = false }
        exportEmails = (try? await AdminMembersAPI.exportEmails(networkId: exportNetworkId)) ?? []
    }
}

// MARK: - Vue principale

struct AdminMembersView: View {
    @StateObject private var vm = AdminMembersViewModel()

    var body: some View {
        ZStack {
            if let error = vm.errorMessage, vm.members.isEmpty, !vm.isLoading {
                errorView(error)
            } else {
                mainContent
            }

            if vm.isLoading && vm.members.isEmpty {
                ProgressView("Chargement des membres…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemGroupedBackground))
            }
        }
        .navigationTitle("Membres")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $vm.searchText, prompt: "Rechercher…")
        .onChange(of: vm.searchText) { _ in vm.scheduleSearchReload() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { vm.showExportSheet = true } label: {
                    Image(systemName: "envelope")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await vm.reload() } } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(vm.isLoading)
            }
        }
        .refreshable { await vm.reload() }
        .task { await vm.performInitialLoadIfNeeded() }
        .onChange(of: vm.genderFilter) { _ in
            vm.currentPage = 1
            Task { await vm.reload() }
        }
        .onChange(of: vm.networkFilterId) { _ in
            vm.currentPage = 1
            Task { await vm.reload() }
        }
        .sheet(item: $vm.selectedMember) { member in
            AdminMemberDetailSheet(
                member: member,
                onSaved: { Task { await vm.reload() } }
            )
        }
        .sheet(isPresented: $vm.showExportSheet) {
            AdminMemberExportSheet(
                networks: vm.networks,
                selectedNetworkId: $vm.exportNetworkId,
                emails: vm.exportEmails,
                isLoading: vm.isExportLoading,
                onNetworkChange: { Task { await vm.loadExportEmails() } }
            )
        }
    }

    private var mainContent: some View {
        List {
            Section {
                statsRow
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)

            Section {
                filtersRow
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 8, trailing: 16))
            .listRowBackground(Color.clear)

            if vm.members.isEmpty {
                Section {
                    EmptyStateView(
                        icon: "person.3",
                        title: "Aucun membre",
                        subtitle: "Aucun utilisateur ne correspond aux critères."
                    )
                }
            } else {
                Section {
                    HStack(spacing: 0) {
                        Text("Membre")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 72, alignment: .leading)
                        Text("CONNECT+")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 64, alignment: .center)
                        Spacer()
                    }
                    .padding(.horizontal, 4)
                    .padding(.bottom, 2)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 0, trailing: 16))

                    ForEach(vm.members) { member in
                        Button { vm.selectedMember = member } label: {
                            AdminMemberRow(member: member)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if vm.totalPages > 1 {
                    Section { paginationRow }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private var statsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                MemberStatCard(title: "Total", value: vm.stats.total, color: .indigo, icon: "person.3.fill")
                MemberStatCard(title: "Hommes", value: vm.stats.male, color: .blue, icon: "figure.stand")
                MemberStatCard(title: "Femmes", value: vm.stats.female, color: .pink, icon: "figure.stand.dress")
                MemberStatCard(title: "Autre", value: vm.stats.other, color: .purple, icon: "person.fill.questionmark")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private var filtersRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Genre", selection: $vm.genderFilter) {
                ForEach(MemberGenderFilter.allCases) { filter in
                    Text(filter.label).tag(filter)
                }
            }
            .pickerStyle(.segmented)

            Picker("Réseau", selection: $vm.networkFilterId) {
                Text("Tous les réseaux").tag("")
                ForEach(vm.networks, id: \.networkId) { net in
                    Text(net.networkName).tag(net.networkId)
                }
            }
        }
    }

    private var paginationRow: some View {
        HStack {
            Text(pageLabel)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Préc.") {
                vm.currentPage = max(1, vm.currentPage - 1)
                Task { await vm.reload() }
            }
            .disabled(vm.currentPage <= 1)
            Text("\(vm.currentPage)/\(vm.totalPages)")
                .font(.caption.weight(.semibold))
            Button("Suiv.") {
                vm.currentPage = min(vm.totalPages, vm.currentPage + 1)
                Task { await vm.reload() }
            }
            .disabled(vm.currentPage >= vm.totalPages)
        }
        .padding(.vertical, 4)
    }

    private var pageLabel: String {
        let start = (vm.currentPage - 1) * vm.pageSize + 1
        let end = min(vm.currentPage * vm.pageSize, vm.totalCount)
        return "\(start)–\(end) sur \(vm.totalCount)"
    }

    private func errorView(_ message: String) -> some View {
        VStack(spacing: 20) {
            EmptyStateView(icon: "person.crop.circle.badge.exclamationmark", title: "Erreur", subtitle: message)
            Button("Réessayer") { Task { await vm.reload() } }
                .buttonStyle(.borderedProminent)
        }
        .padding()
    }
}

// MARK: - Réseaux (badges)

private struct MemberNetworksBadges: View {
    let defaultNetwork: AdminMemberNetwork?
    let favoriteNetworks: [AdminMemberNetwork]
    var compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 10) {
            if let def = defaultNetwork {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(compact ? .caption2 : .subheadline)
                        .foregroundStyle(.green)
                    if compact {
                        Text(def.networkName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Par défaut")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(def.networkName)
                                .font(.body.weight(.medium))
                        }
                    }
                }
                .padding(.horizontal, compact ? 8 : 10)
                .padding(.vertical, compact ? 4 : 8)
                .background(Color.green.opacity(0.12), in: Capsule())
            }

            if !favoriteNetworks.isEmpty {
                if compact {
                    if favoriteNetworks.count <= 2 {
                        ForEach(favoriteNetworks, id: \.networkId) { net in
                            HStack(spacing: 4) {
                                Image(systemName: "star.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                                Text(net.networkName)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    } else {
                        HStack(spacing: 4) {
                            Image(systemName: "star.fill")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                            Text("\(favoriteNetworks.count) favoris")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Favoris", systemImage: "star.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        FlowLayout(spacing: 6) {
                            ForEach(favoriteNetworks, id: \.networkId) { net in
                                Text(net.networkName)
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Color.orange.opacity(0.12), in: Capsule())
                            }
                        }
                    }
                }
            }
        }
    }
}

/// Disposition simple en lignes pour les puces favoris (détail).
private struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let result = arrange(proposal: proposal, subviews: subviews)
        return result.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(proposal: proposal, subviews: subviews)
        for (index, origin) in result.origins.enumerated() where index < subviews.count {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                proposal: .unspecified
            )
        }
    }

    private func arrange(proposal: ProposedViewSize, subviews: Subviews) -> (size: CGSize, origins: [CGPoint]) {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var origins: [CGPoint] = []

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }

        return (CGSize(width: maxWidth, height: y + rowHeight), origins)
    }
}

// MARK: - Sous-vues liste

private struct MemberStatCard: View {
    let title: String
    let value: Int
    let color: Color
    let icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon).foregroundStyle(color)
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value.formatted()).font(.title3.bold())
        }
        .frame(width: 100, alignment: .leading)
        .padding(12)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct AdminMemberRow: View {
    let member: AdminMember

    var body: some View {
        HStack(spacing: 12) {
            avatar
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(member.displayName)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                    genderIcon
                }
                Text(member.email)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if let age = member.age {
                        Text("\(age) ans")
                    }
                    if member.age != nil,
                       member.defaultNetwork != nil || !member.favoriteNetworks.isEmpty {
                        Text("•")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
                MemberNetworksBadges(
                    defaultNetwork: member.defaultNetwork,
                    favoriteNetworks: member.favoriteNetworks,
                    compact: true
                )
            }
            Spacer(minLength: 0)
            AdminMemberConnectPlusBadge(member: member, style: .listColumn)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var avatar: some View {
        if let urlString = member.avatarUrl, let url = URL(string: urlString) {
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    initialsView
                }
            }
            .frame(width: 44, height: 44)
            .clipShape(Circle())
        } else {
            initialsView
        }
    }

    private var initialsView: some View {
        Circle()
            .fill(Color.indigo.opacity(0.85))
            .frame(width: 44, height: 44)
            .overlay {
                Text(String(member.displayName.prefix(1)).uppercased())
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.white)
            }
    }

    @ViewBuilder
    private var genderIcon: some View {
        switch member.gender {
        case "male":
            Image(systemName: "figure.stand").font(.caption).foregroundStyle(.blue)
        case "female":
            Image(systemName: "figure.stand.dress").font(.caption).foregroundStyle(.pink)
        case "other":
            Image(systemName: "sparkles").font(.caption).foregroundStyle(.purple)
        default:
            EmptyView()
        }
    }
}

// MARK: - CONNECT+

private struct AdminMemberConnectPlusBadge: View {
    enum Style {
        case listColumn
        case detail
    }

    let member: AdminMember
    var style: Style = .listColumn

    var body: some View {
        VStack(spacing: style == .listColumn ? 2 : 4) {
            Image(systemName: ConnectPlusIcon.subscription)
                .font(style == .listColumn ? .caption : .title3)
                .foregroundStyle(member.isConnectPlus ? .orange : .secondary.opacity(0.45))
            if style == .listColumn {
                Text(member.isConnectPlus ? "Actif" : "—")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(member.isConnectPlus ? Color.orange : Color.secondary)
            }
        }
        .frame(width: style == .listColumn ? 64 : nil)
    }
}

private struct AdminMemberConnectPlusSection: View {
    let member: AdminMember
    let onUpdated: () -> Void

    @State private var connectPlusActive: Bool
    @State private var expiresAt: Date?
    @State private var isUpdating = false
    @State private var errorMessage: String?

    init(member: AdminMember, onUpdated: @escaping () -> Void) {
        self.member = member
        self.onUpdated = onUpdated
        _connectPlusActive = State(initialValue: member.isConnectPlus)
        _expiresAt = State(initialValue: member.connectPlusExpiresAt)
    }

    var body: some View {
        Section {
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red).font(.caption)
            }

            Toggle("Abonnement CONNECT+ actif", isOn: $connectPlusActive)
                .disabled(isUpdating)
                .onChange(of: connectPlusActive) { active in
                    Task { await setConnectPlusActive(active) }
                }

            if let expiresAt {
                LabeledContent("Expire le") {
                    Text(expiresAt, format: .dateTime.day().month().year().hour().minute())
                }
                if connectPlusActive {
                    Button("+1 mois") {
                        Task { await extendConnectPlus(months: 1) }
                    }
                    .disabled(isUpdating)
                }
            } else if connectPlusActive {
                Text("Activation en cours…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Label("CONNECT+", systemImage: ConnectPlusIcon.subscription)
        } footer: {
            Text("Gestion manuelle de l'abonnement CONNECT+ (0,99 €/mois). L'activation accorde 1 mois ; « +1 mois » prolonge à partir de la date d'expiration ou d'aujourd'hui.")
        }
    }

    private func setConnectPlusActive(_ active: Bool) async {
        isUpdating = true
        errorMessage = nil
        defer { isUpdating = false }
        do {
            if active {
                try await AdminMembersAPI.grantConnectPlus(userId: member.id)
                expiresAt = await AdminMembersAPI.fetchConnectPlusExpiry(userId: member.id)
            } else {
                try await AdminMembersAPI.updateConnectPlus(userId: member.id, expiresAt: nil)
                expiresAt = nil
            }
            onUpdated()
        } catch {
            errorMessage = error.localizedDescription
            connectPlusActive = member.isConnectPlus
            expiresAt = member.connectPlusExpiresAt
        }
    }

    private func extendConnectPlus(months: Int) async {
        isUpdating = true
        errorMessage = nil
        defer { isUpdating = false }
        do {
            try await AdminMembersAPI.grantConnectPlus(userId: member.id, months: months)
            expiresAt = await AdminMembersAPI.fetchConnectPlusExpiry(userId: member.id)
            connectPlusActive = expiresAt.map { $0 > Date() } ?? false
            onUpdated()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Détail membre

private struct AdminMemberDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    let member: AdminMember
    let onSaved: () -> Void

    @State private var firstName: String
    @State private var lastName: String
    @State private var email: String
    @State private var birthDate: String
    @State private var gender: String
    @State private var departement: String
    @State private var roleNames: [String] = []
    @State private var availableRoles: [AdminMemberRole] = []
    @State private var modtoolsActive: Bool
    @State private var isSaving = false
    @State private var showDeleteConfirm = false
    @State private var errorMessage: String?

    init(member: AdminMember, onSaved: @escaping () -> Void) {
        self.member = member
        self.onSaved = onSaved
        _firstName = State(initialValue: member.firstName ?? "")
        _lastName = State(initialValue: member.lastName ?? "")
        _email = State(initialValue: member.email)
        _birthDate = State(initialValue: String((member.birthDate ?? "").prefix(10)))
        _gender = State(initialValue: member.gender ?? "")
        _departement = State(initialValue: member.departement ?? "")
        _modtoolsActive = State(initialValue: member.modtools == 1)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red).font(.caption)
                    }
                }

                Section("Profil") {
                    LabeledContent("Email", value: email)
                    TextField("Prénom", text: $firstName)
                    TextField("Nom", text: $lastName)
                    TextField("Date de naissance", text: $birthDate)
                        .textInputAutocapitalization(.never)
                    Picker("Genre", selection: $gender) {
                        Text("Non spécifié").tag("")
                        Text("Homme").tag("male")
                        Text("Femme").tag("female")
                        Text("Autre").tag("other")
                    }
                    TextField("Département (code)", text: $departement)
                }

                Section("Réseaux") {
                    if member.defaultNetwork == nil && member.favoriteNetworks.isEmpty {
                        Text("Aucun réseau enregistré")
                            .foregroundStyle(.secondary)
                    } else {
                        MemberNetworksBadges(
                            defaultNetwork: member.defaultNetwork,
                            favoriteNetworks: member.favoriteNetworks,
                            compact: false
                        )
                    }
                }

                AdminMemberConnectPlusSection(member: member, onUpdated: onSaved)

                Section("Admin legacy (modtools)") {
                    Toggle("Modtools actif", isOn: $modtoolsActive)
                        .onChange(of: modtoolsActive) { _ in
                            Task { await updateModtools() }
                        }
                }

                Section("Rôles") {
                    if roleNames.isEmpty {
                        Text("Aucun rôle").foregroundStyle(.secondary)
                    } else {
                        ForEach(roleNames, id: \.self) { name in
                            HStack {
                                Text(displayName(for: name))
                                Spacer()
                                Button(role: .destructive) {
                                    Task { await removeRole(named: name) }
                                } label: {
                                    Image(systemName: "minus.circle")
                                }
                            }
                        }
                    }
                    Picker("Ajouter un rôle", selection: Binding(
                        get: { "" },
                        set: { newValue in
                            guard !newValue.isEmpty else { return }
                            Task { await assignRole(named: newValue) }
                        }
                    )) {
                        Text("Choisir…").tag("")
                        ForEach(availableRoles.filter { !roleNames.contains($0.name) }) { role in
                            Text(role.displayName).tag(role.name)
                        }
                    }
                }
            }
            .navigationTitle(member.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
                ToolbarItem(placement: .destructiveAction) {
                    Button("Supprimer", role: .destructive) { showDeleteConfirm = true }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer") { Task { await save() } }
                        .disabled(isSaving)
                }
            }
            .confirmationDialog("Supprimer ce membre ?", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("Supprimer", role: .destructive) { Task { await deleteMember() } }
                Button("Annuler", role: .cancel) {}
            }
            .task {
                availableRoles = (try? await AdminMembersAPI.fetchRoles()) ?? []
                roleNames = await AdminMembersAPI.fetchUserRoleNames(userId: member.id)
            }
        }
    }

    private func displayName(for roleName: String) -> String {
        availableRoles.first(where: { $0.name == roleName })?.displayName ?? roleName
    }

    private func save() async {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        let payload = MemberUpdatePayload(
            first_name: firstName.nilIfEmpty,
            last_name: lastName.nilIfEmpty,
            email: email.nilIfEmpty,
            birth_date: birthDate.nilIfEmpty,
            gender: gender.nilIfEmpty,
            departement: departement.nilIfEmpty,
            modtools: nil
        )
        do {
            try await AdminMembersAPI.updateMember(userId: member.id, updates: payload)
            onSaved()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func deleteMember() async {
        do {
            try await AdminMembersAPI.deleteMember(userId: member.id)
            onSaved()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func updateModtools() async {
        do {
            try await AdminMembersAPI.updateMember(
                userId: member.id,
                updates: MemberUpdatePayload(
                    first_name: nil, last_name: nil, email: nil,
                    birth_date: nil, gender: nil, departement: nil,
                    modtools: modtoolsActive ? 1 : 0
                )
            )
            onSaved()
        } catch {
            errorMessage = error.localizedDescription
            modtoolsActive = member.modtools == 1
        }
    }

    private func assignRole(named roleName: String) async {
        guard let role = availableRoles.first(where: { $0.name == roleName }) else { return }
        do {
            try await AdminMembersAPI.assignRole(userId: member.id, roleId: role.id)
            roleNames = await AdminMembersAPI.fetchUserRoleNames(userId: member.id)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func removeRole(named roleName: String) async {
        guard let role = availableRoles.first(where: { $0.name == roleName }) else { return }
        do {
            try await AdminMembersAPI.removeRole(userId: member.id, roleId: role.id)
            roleNames = await AdminMembersAPI.fetchUserRoleNames(userId: member.id)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Export emails

private struct AdminMemberExportSheet: View {
    @Environment(\.dismiss) private var dismiss
    let networks: [AdminMemberNetwork]
    @Binding var selectedNetworkId: String
    let emails: [String]
    let isLoading: Bool
    let onNetworkChange: () -> Void

    @State private var copied = false

    var body: some View {
        NavigationStack {
            Form {
                Picker("Réseau", selection: $selectedNetworkId) {
                    Text("Choisir…").tag("")
                    ForEach(networks, id: \.networkId) { net in
                        Text(net.networkName).tag(net.networkId)
                    }
                }
                .onChange(of: selectedNetworkId) { _ in onNetworkChange() }

                if isLoading {
                    HStack { Spacer(); ProgressView(); Spacer() }
                } else if !selectedNetworkId.isEmpty {
                    Section("\(emails.count) email(s)") {
                        if emails.isEmpty {
                            Text("Aucun utilisateur pour ce réseau")
                                .foregroundStyle(.secondary)
                        } else {
                            Text(emails.prefix(8).joined(separator: ", ") + (emails.count > 8 ? "…" : ""))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Export emails")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(copied ? "Copié" : "Copier") {
                        UIPasteboard.general.string = emails.joined(separator: ", ")
                        copied = true
                    }
                    .disabled(emails.isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Helpers

private extension String {
    var nilIfEmpty: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
