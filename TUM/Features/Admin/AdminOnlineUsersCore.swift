import Foundation

// MARK: - Modèles

struct OnlineUserRow: Decodable, Identifiable, Hashable {
    let presenceId: String
    let userId: String?
    let sessionId: String?
    let isAnonymous: Bool?
    let email: String?
    let firstName: String?
    let lastName: String?
    let avatarUrl: String?
    let status: String?
    let lastSeen: Date?
    let connectedAt: Date?
    let currentPage: String?
    let deviceType: String?
    let clientPlatform: String?
    let sessionDuration: String?
    let isActive: Bool?
    let defaultNetworkId: String?
    let defaultNetworkName: String?
    let disconnectedAt: Date?

    var id: String { presenceId }

    var displayName: String {
        if isAnonymous == true { return "Visiteur anonyme" }
        let parts = [firstName, lastName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !parts.isEmpty { return parts.joined(separator: " ") }
        return email ?? "Utilisateur"
    }

    var effectiveNetworkId: String? {
        OnlineUsersFormatting.networkId(from: currentPage) ?? defaultNetworkId
    }

    var effectiveNetworkName: String? {
        if let visited = OnlineUsersFormatting.networkId(from: currentPage) {
            return visited
        }
        return defaultNetworkName
    }

    var effectivePlatformLabel: String {
        OnlineUsersFormatting.platformLabel(clientPlatform: clientPlatform, deviceType: deviceType)
    }

    var effectivePlatformSymbol: String {
        OnlineUsersFormatting.platformSymbol(clientPlatform: clientPlatform, deviceType: deviceType)
    }

    init(
        presenceId: String,
        userId: String?,
        sessionId: String?,
        isAnonymous: Bool?,
        email: String?,
        firstName: String?,
        lastName: String?,
        avatarUrl: String?,
        status: String?,
        lastSeen: Date?,
        connectedAt: Date?,
        currentPage: String?,
        deviceType: String?,
        clientPlatform: String?,
        sessionDuration: String?,
        isActive: Bool?,
        defaultNetworkId: String?,
        defaultNetworkName: String?,
        disconnectedAt: Date?
    ) {
        self.presenceId = presenceId
        self.userId = userId
        self.sessionId = sessionId
        self.isAnonymous = isAnonymous
        self.email = email
        self.firstName = firstName
        self.lastName = lastName
        self.avatarUrl = avatarUrl
        self.status = status
        self.lastSeen = lastSeen
        self.connectedAt = connectedAt
        self.currentPage = currentPage
        self.deviceType = deviceType
        self.clientPlatform = clientPlatform
        self.sessionDuration = sessionDuration
        self.isActive = isActive
        self.defaultNetworkId = defaultNetworkId
        self.defaultNetworkName = defaultNetworkName
        self.disconnectedAt = disconnectedAt
    }
}

struct PresenceStatsRow: Decodable {
    let totalOnline: Int?
    let totalAway: Int?
    let totalActive: Int?
    let iosCount: Int?
    let androidCount: Int?
}

struct PresenceHistoryHour: Decodable, Identifiable {
    let hourLabel: String?
    let onlineCount: Int?
    let activeCount: Int?
    let peakCount: Int?

    var id: String { hourLabel ?? UUID().uuidString }
}

enum OnlineUsersViewMode: String, CaseIterable {
    case online
    case history

    var title: String {
        switch self {
        case .online: return "En ligne"
        case .history: return "Historique"
        }
    }
}

enum OnlineUsersUserFilter: String, CaseIterable {
    case all
    case members
    case anonymous

    var title: String {
        switch self {
        case .all: return "Tous"
        case .members: return "Membres"
        case .anonymous: return "Anonymes"
        }
    }
}

enum OnlineUsersFormatting {
    static func networkId(from page: String?) -> String? {
        guard let page, !page.isEmpty else { return nil }
        let pattern = #"/network/([^/]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let range = NSRange(page.startIndex..<page.endIndex, in: page)
        guard let match = regex.firstMatch(in: page, range: range),
              match.numberOfRanges > 1,
              let idRange = Range(match.range(at: 1), in: page) else { return nil }
        return String(page[idRange])
    }

    static func pageLabel(_ page: String?) -> String {
        guard let page, !page.isEmpty else { return "—" }
        switch page {
        case "/app/home": return "Accueil"
        case "/app/trips": return "Mes trajets"
        case "/app/alerts": return "Info trafic"
        case "/app/profile": return "Profil"
        case "/app/admin": return "Administration"
        case "/app/menu": return "Menu"
        case "/app/timetable": return "Horaires"
        case "/app/map": return "Plan interactif"
        case "/app/itinerary": return "Itinéraire"
        case "/app/auth": return "Connexion"
        case let path where path.hasPrefix("/app/admin/"):
            let slug = path.replacingOccurrences(of: "/app/admin/", with: "")
            if let dest = AdminDestination(rawValue: slug) { return "Admin · \(dest.title)" }
            return "Administration"
        default:
            if page.hasPrefix("/app/network/") && page.hasSuffix("/lines") { return "Lignes réseau" }
            if page.hasPrefix("/app/timetable/") { return "Horaires ligne" }
            if page.hasPrefix("/app/stop/") { return "Prochains départs" }
            if page.hasPrefix("/app/route-map/") { return "Carte ligne" }
            if page.hasPrefix("/") { return page }
            return "/\(page)"
        }
    }

    static func deviceLabel(_ device: String?) -> String {
        switch device?.lowercased() {
        case "desktop": return "Ordinateur"
        case "mobile": return "Mobile"
        case "tablet": return "Tablette"
        default: return device ?? "Inconnu"
        }
    }

    static func platformLabel(clientPlatform: String?, deviceType: String?) -> String {
        switch clientPlatform?.lowercased() {
        case "ios": return "iOS"
        case "android": return "Android"
        default: return deviceLabel(deviceType)
        }
    }

    static func deviceSymbol(_ device: String?) -> String {
        switch device?.lowercased() {
        case "desktop": return "desktopcomputer"
        case "mobile": return "iphone"
        case "tablet": return "ipad"
        default: return "questionmark.circle"
        }
    }

    static func platformSymbol(clientPlatform: String?, deviceType: String?) -> String {
        switch clientPlatform?.lowercased() {
        case "ios": return "apple.logo"
        case "android": return "smartphone"
        default: return deviceSymbol(deviceType)
        }
    }

    static func statusLabel(status: String?, isActive: Bool?) -> String {
        if status == "offline" { return "Hors ligne" }
        if isActive == true { return "Actif" }
        if status != "offline" { return "Inactif" }
        return "Hors ligne"
    }

    static func formatDuration(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "—" }
        let parts = raw.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return raw }
        let hours = parts[0]
        let minutes = parts[1]
        if hours >= 24 {
            let days = hours / 24
            let rem = hours % 24
            return "\(days)j \(rem)h"
        }
        if hours > 0 { return "\(hours)h \(minutes)min" }
        return "\(minutes) min"
    }

    static func relativeTime(since date: Date?, now: Date = Date()) -> String {
        guard let date else { return "—" }
        let seconds = Int(now.timeIntervalSince(date))
        if seconds < 60 { return "À l'instant" }
        if seconds < 3600 { return "Il y a \(seconds / 60) min" }
        if seconds < 86400 { return "Il y a \(seconds / 3600) h" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}

// MARK: - API (suivi natif iOS / Android uniquement)

enum AdminOnlineUsersAPI {
    /// Voir `supabase/migrations/20260525_tum_native_app_tracking.sql`
    private static let listRPC = "tum_native_track_list_active"
    private static let statsRPC = "tum_native_track_stats"
    private static let chartRPC = "tum_native_track_chart_24h"
    private static let logRPC = "tum_native_track_log_by_day"

    private static let chunkSize = 100
    private static let maxPages = 20
    private static let tableName = "native_app_tracking"
    private static let logTableName = "native_app_tracking_log"

    static func loadStats() async -> PresenceStatsRow? {
        await rpcStats()
    }

    static func loadHistory24h() async -> [PresenceHistoryHour] {
        await rpcChart() ?? []
    }

    static func loadOnlineUsers(activeOnly: Bool = true) async throws -> [OnlineUserRow] {
        let rows = try await loadListActive()
        return activeOnly ? filterActiveUsers(rows) : rows
    }

    static func loadSessions(for date: Date) async throws -> [OnlineUserRow] {
        try await loadLogByDay(for: date)
    }

    // MARK: RPC

    private static func loadListActive() async throws -> [OnlineUserRow] {
        var all: [OnlineUserRow] = []
        var offset = 0

        for _ in 0..<maxPages {
            let chunk: [OnlineUserRow] = try await SupabaseService.shared.rpc(
                listRPC,
                params: [
                    "p_limit": chunkSize,
                    "p_offset": offset,
                    "p_platform": NSNull(),
                ]
            )
            if chunk.isEmpty { break }
            all.append(contentsOf: chunk)
            offset += chunk.count
            if chunk.count < chunkSize { break }
        }

        return all
    }

    private static func rpcStats() async -> PresenceStatsRow? {
        let rows: [PresenceStatsRow]? = try? await SupabaseService.shared.rpc(statsRPC, params: [:])
        return rows?.first
    }

    private static func rpcChart() async -> [PresenceHistoryHour]? {
        try? await SupabaseService.shared.rpc(chartRPC, params: [:])
    }

    private static func loadLogByDay(for date: Date) async throws -> [OnlineUserRow] {
        let dateStr = DateFormatter.shortDate.string(from: date)
        var all: [OnlineUserRow] = []
        var offset = 0

        for _ in 0..<maxPages {
            let chunk: [OnlineUserRow] = try await SupabaseService.shared.rpc(
                logRPC,
                params: [
                    "p_date": dateStr,
                    "p_limit": chunkSize,
                    "p_offset": offset,
                ]
            )
            if chunk.isEmpty { break }
            all.append(contentsOf: chunk)
            offset += chunk.count
            if chunk.count < chunkSize { break }
        }

        return all
    }

    // MARK: Repli REST (table native_app_tracking)

    private static func loadListDirect(activeOnly: Bool) async throws -> [OnlineUserRow] {
        let minutes = 3
        let threshold = isoTimestamp(Date().addingTimeInterval(-Double(minutes * 60)))
        let query = [
            "and": "(status.eq.online,last_ping_at.gte.\(threshold))",
        ]

        var all: [OnlineUserRow] = []
        var offset = 0

        for _ in 0..<maxPages {
            let rows: [NativeTrackingDBRow] = try await SupabaseService.shared.fetch(
                from: tableName,
                query: query,
                select: "id,user_id,guest_token,is_guest,platform,status,last_ping_at,session_started_at,current_screen",
                order: "last_ping_at.desc",
                limit: chunkSize,
                offset: offset
            )
            if rows.isEmpty { break }

            let userIds = Array(Set(rows.compactMap(\.userId).filter { !$0.isEmpty }))
            let usersMap = try await fetchUsersMap(ids: userIds)
            let prefsMap = try await fetchPrefsMap(ids: userIds)
            let networkIds = Array(Set(prefsMap.values.compactMap { $0 }))
            let networksMap = try await fetchNetworksMap(ids: networkIds)

            all.append(contentsOf: rows.map { row in
                mapTrackingRow(row, usersMap: usersMap, prefsMap: prefsMap, networksMap: networksMap)
            })

            offset += rows.count
            if rows.count < chunkSize { break }
        }

        if activeOnly { return filterActiveUsers(all) }
        return all
    }

    private static func loadStatsDirect() async -> PresenceStatsRow? {
        let presenceCutoff = isoTimestamp(Date().addingTimeInterval(-3 * 60))
        let recent = [
            "and": "(status.neq.offline,last_ping_at.gte.\(presenceCutoff))",
        ]

        do {
            async let totalOnline = SupabaseService.shared.count(
                from: tableName,
                query: recent.merging(["status": "eq.online"]) { $1 }
            )
            async let totalAway = SupabaseService.shared.count(
                from: tableName,
                query: recent.merging(["status": "eq.away"]) { $1 }
            )
            async let totalActive = SupabaseService.shared.count(
                from: tableName,
                query: ["last_ping_at": "gte.\(presenceCutoff)", "status": "neq.offline"]
            )
            async let iosCount = SupabaseService.shared.count(
                from: tableName,
                query: recent.merging(["platform": "eq.ios"]) { $1 }
            )
            async let androidCount = SupabaseService.shared.count(
                from: tableName,
                query: recent.merging(["platform": "eq.android"]) { $1 }
            )

            return PresenceStatsRow(
                totalOnline: try await totalOnline,
                totalAway: try await totalAway,
                totalActive: try await totalActive,
                iosCount: try await iosCount,
                androidCount: try await androidCount
            )
        } catch {
            return nil
        }
    }

    private static func loadChartDirect() async throws -> [PresenceHistoryHour] {
        let since = isoTimestamp(Date().addingTimeInterval(-23 * 3600))
        let rows: [NativeTrackingHourlyDBRow] = try await SupabaseService.shared.fetch(
            from: "native_app_tracking_hourly",
            query: ["hour_bucket": "gte.\(since)"],
            select: "hour_bucket,ios_count,android_count,active_count,peak_count",
            order: "hour_bucket.asc",
            limit: 24
        )

        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(identifier: "Europe/Paris")
        formatter.dateFormat = "HH:00"

        return rows.map { row in
            PresenceHistoryHour(
                hourLabel: row.hourBucket.map { formatter.string(from: $0) },
                onlineCount: (row.iosCount ?? 0) + (row.androidCount ?? 0),
                activeCount: row.activeCount,
                peakCount: row.peakCount
            )
        }
    }

    private static func loadLogDirect(for date: Date) async throws -> [OnlineUserRow] {
        let (dayStart, dayEnd) = parisDayBounds(for: date)
        let query = [
            "and": "(session_started_at.gte.\(isoTimestamp(dayStart)),session_started_at.lt.\(isoTimestamp(dayEnd)))",
        ]

        var all: [OnlineUserRow] = []
        var offset = 0

        for _ in 0..<maxPages {
            let rows: [NativeTrackingLogDBRow] = try await SupabaseService.shared.fetch(
                from: logTableName,
                query: query,
                select: "id,user_id,guest_token,is_guest,platform,email,first_name,last_name,avatar_url,current_screen,session_started_at,session_ended_at,last_ping_at,session_duration",
                order: "session_started_at.desc",
                limit: chunkSize,
                offset: offset
            )
            if rows.isEmpty { break }
            all.append(contentsOf: rows.map(\.asOnlineUserRow))
            offset += rows.count
            if rows.count < chunkSize { break }
        }

        return all
    }

    // MARK: Helpers

    private static func fetchUsersMap(ids: [String]) async throws -> [String: PresenceUserDBRow] {
        guard !ids.isEmpty else { return [:] }
        var map: [String: PresenceUserDBRow] = [:]
        for chunk in ids.chunked(into: 40) {
            let list = chunk.joined(separator: ",")
            let rows: [PresenceUserDBRow] = try await SupabaseService.shared.fetch(
                from: "users",
                query: ["id": "in.(\(list))"],
                select: "id,email,first_name,last_name,avatar_url"
            )
            for row in rows { map[row.id] = row }
        }
        return map
    }

    private static func fetchPrefsMap(ids: [String]) async throws -> [String: String] {
        guard !ids.isEmpty else { return [:] }
        var map: [String: String] = [:]
        for chunk in ids.chunked(into: 40) {
            let list = chunk.joined(separator: ",")
            let rows: [PresencePrefDBRow] = try await SupabaseService.shared.fetch(
                from: "user_preferences",
                query: ["user_id": "in.(\(list))"],
                select: "user_id,default_network_id"
            )
            for row in rows {
                if let networkId = row.defaultNetworkId {
                    map[row.userId] = networkId
                }
            }
        }
        return map
    }

    private static func fetchNetworksMap(ids: [String]) async throws -> [String: String] {
        guard !ids.isEmpty else { return [:] }
        var map: [String: String] = [:]
        for chunk in ids.chunked(into: 40) {
            let list = chunk.joined(separator: ",")
            let rows: [NetworkNameDBRow] = try await SupabaseService.shared.fetch(
                from: "networks",
                query: ["network_id": "in.(\(list))"],
                select: "network_id,network_name"
            )
            for row in rows {
                map[row.networkId] = row.networkName ?? row.networkId
            }
        }
        return map
    }

    private static func mapTrackingRow(
        _ row: NativeTrackingDBRow,
        usersMap: [String: PresenceUserDBRow],
        prefsMap: [String: String],
        networksMap: [String: String]
    ) -> OnlineUserRow {
        let user = row.userId.flatMap { usersMap[$0] }
        let networkId = row.userId.flatMap { prefsMap[$0] }
        let networkName = networkId.flatMap { networksMap[$0] }
        let active = isUserActive(lastSeen: row.lastPingAt)

        return OnlineUserRow(
            presenceId: row.id,
            userId: row.userId,
            sessionId: row.guestToken,
            isAnonymous: row.isGuest,
            email: user?.email ?? (row.isGuest == true ? "Invité" : nil),
            firstName: user?.firstName ?? (row.isGuest == true ? "Visiteur" : nil),
            lastName: user?.lastName,
            avatarUrl: user?.avatarUrl,
            status: row.status,
            lastSeen: row.lastPingAt,
            connectedAt: row.sessionStartedAt,
            currentPage: row.currentScreen,
            deviceType: row.platform,
            clientPlatform: row.platform,
            sessionDuration: sessionDuration(
                connectedAt: row.sessionStartedAt,
                lastSeen: row.lastPingAt,
                isActive: active
            ),
            isActive: active,
            defaultNetworkId: networkId,
            defaultNetworkName: networkName,
            disconnectedAt: nil
        )
    }

    private static func filterActiveUsers(_ rows: [OnlineUserRow]) -> [OnlineUserRow] {
        let now = Date()
        return rows.filter { row in
            guard row.status == "online", let lastSeen = row.lastSeen else { return false }
            return now.timeIntervalSince(lastSeen) < 3 * 60
        }
    }

    private static func isUserActive(lastSeen: Date?) -> Bool {
        guard let lastSeen else { return false }
        return Date().timeIntervalSince(lastSeen) < 3 * 60
    }

    private static func sessionDuration(connectedAt: Date?, lastSeen: Date?, isActive: Bool) -> String? {
        guard let connectedAt else { return nil }
        let end = isActive ? Date() : (lastSeen ?? Date())
        let seconds = max(0, Int(end.timeIntervalSince(connectedAt)))
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let secs = seconds % 60
        return String(format: "%d:%02d:%02d", hours, minutes, secs)
    }

    private static func isoTimestamp(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    private static func parisDayBounds(for date: Date) -> (start: Date, end: Date) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris") ?? .current
        let start = calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
        return (start, end)
    }

    private static func shouldFallback(from error: Error) -> Bool {
        let message = error.localizedDescription.lowercased()
        return message.contains("57014")
            || message.contains("statement timeout")
            || message.contains("timeout")
            || message.contains("42883")
            || message.contains("does not exist")
            || message.contains("pgrst202")
            || message.contains("404")
    }
}

// MARK: - Lignes DB (repli REST)

private struct NativeTrackingDBRow: Decodable {
    let id: String
    let userId: String?
    let guestToken: String?
    let isGuest: Bool?
    let platform: String?
    let status: String?
    let lastPingAt: Date?
    let sessionStartedAt: Date?
    let currentScreen: String?
}

private struct NativeTrackingHourlyDBRow: Decodable {
    let hourBucket: Date?
    let iosCount: Int?
    let androidCount: Int?
    let activeCount: Int?
    let peakCount: Int?
}

private struct NativeTrackingLogDBRow: Decodable {
    let id: String
    let userId: String?
    let guestToken: String?
    let isGuest: Bool?
    let platform: String?
    let email: String?
    let firstName: String?
    let lastName: String?
    let avatarUrl: String?
    let currentScreen: String?
    let sessionStartedAt: Date?
    let sessionEndedAt: Date?
    let lastPingAt: Date?
    let sessionDuration: String?

    var asOnlineUserRow: OnlineUserRow {
        OnlineUserRow(
            presenceId: id,
            userId: userId,
            sessionId: guestToken,
            isAnonymous: isGuest,
            email: email,
            firstName: firstName,
            lastName: lastName,
            avatarUrl: avatarUrl,
            status: "offline",
            lastSeen: lastPingAt,
            connectedAt: sessionStartedAt,
            currentPage: currentScreen,
            deviceType: platform,
            clientPlatform: platform,
            sessionDuration: sessionDuration,
            isActive: false,
            defaultNetworkId: nil,
            defaultNetworkName: nil,
            disconnectedAt: sessionEndedAt
        )
    }
}

private struct PresenceUserDBRow: Decodable {
    let id: String
    let email: String?
    let firstName: String?
    let lastName: String?
    let avatarUrl: String?
}

private struct PresencePrefDBRow: Decodable {
    let userId: String
    let defaultNetworkId: String?
}

private struct NetworkNameDBRow: Decodable {
    let networkId: String
    let networkName: String?
}

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return isEmpty ? [] : [self] }
        var chunks: [[Element]] = []
        chunks.reserveCapacity((count / size) + 1)
        var index = startIndex
        while index < endIndex {
            let end = self.index(index, offsetBy: size, limitedBy: endIndex) ?? endIndex
            chunks.append(Array(self[index..<end]))
            index = end
        }
        return chunks
    }
}
