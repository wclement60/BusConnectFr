import Foundation
import SwiftUI

// MARK: - Modèles

struct InfoModal: Decodable, Identifiable, Hashable {
    let id: String
    let networkId: String?
    let title: String?
    let description: String
    let modalColor: String
    let iconType: String
    let displayFrequency: String
    let startDate: Date?
    let endDate: Date?
    let isActive: Bool?
    let createdAt: Date?

    /// Clés camelCase : `JSONDecoder.supabase` applique déjà `convertFromSnakeCase`.
    enum CodingKeys: String, CodingKey {
        case id, title, description
        case networkId, modalColor, iconType, displayFrequency
        case startDate, endDate, isActive, createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        let rawNetworkId = try container.decodeIfPresent(String.self, forKey: .networkId)
        networkId = InfoModalNetworkTargeting.normalizedStoredNetworkId(rawNetworkId)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        description = try container.decode(String.self, forKey: .description)
        let rawColor = try container.decodeIfPresent(String.self, forKey: .modalColor) ?? "blue"
        modalColor = InfoModalColorOption.resolve(rawColor).rawValue
        iconType = try container.decodeIfPresent(String.self, forKey: .iconType) ?? "info"
        let rawFrequency = try container.decodeIfPresent(String.self, forKey: .displayFrequency) ?? "once"
        displayFrequency = InfoModalDisplayFrequency.resolve(rawFrequency).rawValue
        isActive = try container.decodeIfPresent(Bool.self, forKey: .isActive)
        startDate = InfoModalFormatting.decodeDate(from: container, forKey: .startDate)
        endDate = InfoModalFormatting.decodeDate(from: container, forKey: .endDate)
        createdAt = InfoModalFormatting.decodeDate(from: container, forKey: .createdAt)
    }
}

struct InfoModalViewRecord: Decodable {
    let id: String
    let modalId: String
    let userId: String
    let viewCount: Int
    let lastViewedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, modalId, userId, viewCount, lastViewedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        modalId = try container.decode(String.self, forKey: .modalId)
        userId = try container.decode(String.self, forKey: .userId)
        viewCount = try container.decodeIfPresent(Int.self, forKey: .viewCount) ?? 1
        lastViewedAt = InfoModalFormatting.decodeDate(from: container, forKey: .lastViewedAt)
    }
}

struct InfoModalStats {
    let totalViews: Int
    let uniqueUsers: Int
}

struct InfoModalForm: Equatable {
    var networkIds: Set<String> = []
    var title = ""
    var description = ""
    var modalColor = "blue"
    var iconType = "info"
    var displayFrequency = "once"
    var startDate = Date()
    var endDate: Date?
    var isActive = true

    init() {}

    init(modal: InfoModal) {
        if let networkId = modal.networkId, !networkId.isEmpty {
            networkIds = [networkId]
        }
        title = modal.title ?? ""
        description = modal.description
        modalColor = modal.modalColor
        iconType = modal.iconType
        displayFrequency = modal.displayFrequency
        startDate = modal.startDate ?? Date()
        endDate = modal.endDate
        isActive = modal.isActive ?? true
    }

    var isValid: Bool {
        !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Vide = modal affiché sur tous les réseaux (comme bus-connect).
    var targetsAllNetworks: Bool {
        networkIds.isEmpty
    }
}

// MARK: - Ciblage réseau

enum InfoModalNetworkTargeting {
    /// `nil` en base = tous les réseaux.
    static func normalizedStoredNetworkId(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased() == "all" { return nil }
        return SupabaseService.normalizedNetworkId(trimmed)
    }

    static func targetsAllNetworks(_ modal: InfoModal) -> Bool {
        modal.networkId == nil
    }

    static func displayLabel(networkId: String?, networkName: String?) -> String {
        if targetsAllNetworks(networkId: networkId) {
            return "Tous les réseaux"
        }
        if let networkName, !networkName.isEmpty { return networkName }
        if let networkId, !networkId.isEmpty { return networkId }
        return "Réseau inconnu"
    }

    static func targetsAllNetworks(networkId: String?) -> Bool {
        normalizedStoredNetworkId(networkId) == nil
    }

    /// Modal global (`network_id` null) ou réseau correspondant au réseau courant.
    static func matches(modal: InfoModal, currentNetworkId: String) -> Bool {
        guard let target = modal.networkId else { return true }
        let current = normalizedStoredNetworkId(currentNetworkId) ?? ""
        guard !current.isEmpty else { return false }
        return SupabaseService.networkIdsMatch(target, current)
    }
}

enum InfoModalDisplayFrequency: String, CaseIterable, Identifiable {
    case once, twice, unlimited, daily, weekly

    var id: String { rawValue }

    var label: String {
        switch self {
        case .once: return "1 seule fois"
        case .twice: return "2 fois"
        case .unlimited: return "Illimité"
        case .daily: return "1 fois par jour"
        case .weekly: return "1 fois par semaine"
        }
    }

    static func resolve(_ raw: String?) -> InfoModalDisplayFrequency {
        guard let raw else { return .once }
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return InfoModalDisplayFrequency(rawValue: key) ?? .once
    }
}

/// État de vue fusionné (BDD + cache local), comme bus-connect.
private struct InfoModalViewTracking {
    let viewCount: Int
    let lastViewedAt: Date?

    static func merged(
        db: InfoModalViewRecord?,
        guestCount: Int,
        guestLastViewed: Date?,
        sessionCount: Int = 0,
        sessionLastViewed: Date? = nil
    ) -> InfoModalViewTracking {
        let dbCount = db?.viewCount ?? 0
        let count = max(dbCount, guestCount, sessionCount)
        let lastViewed: Date? = {
            let dates = [db?.lastViewedAt, guestLastViewed, sessionLastViewed].compactMap { $0 }
            return dates.max()
        }()
        return InfoModalViewTracking(viewCount: count, lastViewedAt: lastViewed)
    }
}

enum InfoModalColorOption: String, CaseIterable, Identifiable {
    case blue, red, yellow, green, purple, orange, pink, indigo

    var id: String { rawValue }

    var label: String {
        switch self {
        case .blue: return "Bleu"
        case .red: return "Rouge"
        case .yellow: return "Jaune"
        case .green: return "Vert"
        case .purple: return "Violet"
        case .orange: return "Orange"
        case .pink: return "Rose"
        case .indigo: return "Indigo"
        }
    }

    /// Dégradés alignés sur `InfoModal.js` (Tailwind bus-connect).
    var gradientStart: Color {
        switch self {
        case .blue: return Color(red: 0.145, green: 0.388, blue: 0.922)
        case .red: return Color(red: 0.863, green: 0.149, blue: 0.149)
        case .yellow: return Color(red: 0.918, green: 0.702, blue: 0.031)
        case .green: return Color(red: 0.086, green: 0.639, blue: 0.290)
        case .purple: return Color(red: 0.576, green: 0.200, blue: 0.918)
        case .orange: return Color(red: 0.918, green: 0.345, blue: 0.047)
        case .pink: return Color(red: 0.859, green: 0.149, blue: 0.467)
        case .indigo: return Color(red: 0.310, green: 0.275, blue: 0.898)
        }
    }

    var gradientEnd: Color {
        switch self {
        case .blue: return Color(red: 0.024, green: 0.714, blue: 0.831)
        case .red: return Color(red: 0.925, green: 0.282, blue: 0.600)
        case .yellow: return Color(red: 0.984, green: 0.573, blue: 0.235)
        case .green: return Color(red: 0.063, green: 0.725, blue: 0.506)
        case .purple: return Color(red: 0.925, green: 0.282, blue: 0.600)
        case .orange: return Color(red: 0.937, green: 0.267, blue: 0.267)
        case .pink: return Color(red: 0.957, green: 0.247, blue: 0.369)
        case .indigo: return Color(red: 0.231, green: 0.510, blue: 0.965)
        }
    }

    var gradient: LinearGradient {
        LinearGradient(
            colors: [gradientStart, gradientEnd],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    /// `text-*-600` du bouton « Compris ! » React.
    var buttonTextColor: Color {
        switch self {
        case .blue: return Color(red: 0.145, green: 0.388, blue: 0.922)
        case .red: return Color(red: 0.863, green: 0.149, blue: 0.149)
        case .yellow: return Color(red: 0.792, green: 0.541, blue: 0.016)
        case .green: return Color(red: 0.086, green: 0.639, blue: 0.290)
        case .purple: return Color(red: 0.576, green: 0.200, blue: 0.918)
        case .orange: return Color(red: 0.918, green: 0.345, blue: 0.047)
        case .pink: return Color(red: 0.859, green: 0.149, blue: 0.467)
        case .indigo: return Color(red: 0.310, green: 0.275, blue: 0.898)
        }
    }

    var accent: Color { buttonTextColor }

    /// Résout la couleur en base (`blue`, `red`, variantes…) vers l’option connue.
    static func resolve(_ raw: String?) -> InfoModalColorOption {
        guard let raw else { return .blue }
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let match = InfoModalColorOption(rawValue: key) { return match }
        switch key {
        case "bleu": return .blue
        case "rouge": return .red
        case "jaune", "yellow-500": return .yellow
        case "vert", "emerald", "emerald-500", "green-500", "green-600": return .green
        case "violet": return .purple
        case "orange": return .orange
        case "rose": return .pink
        case "indigo": return .indigo
        case "#10b981", "#16a34a", "10b981", "16a34a": return .green
        case "#3b82f6", "3b82f6": return .blue
        case "#ef4444", "ef4444": return .red
        case "#fbbf24", "fbbf24": return .yellow
        case "#8b5cf6", "8b5cf6": return .purple
        case "#f97316", "f97316": return .orange
        case "#ec4899", "ec4899": return .pink
        case "#6366f1", "6366f1": return .indigo
        default: return .blue
        }
    }
}

/// Style appliqué à la carte (dégradé + bouton), aligné sur `InfoModal.js`.
struct InfoModalColorStyle {
    let option: InfoModalColorOption

    var gradient: LinearGradient { option.gradient }
    var buttonTextColor: Color { option.buttonTextColor }

    static func resolve(_ raw: String?) -> InfoModalColorStyle {
        InfoModalColorStyle(option: InfoModalColorOption.resolve(raw))
    }
}

enum InfoModalIconType: String, CaseIterable, Identifiable {
    case info, warning, announcement, alert, speaker

    var id: String { rawValue }

    var label: String {
        switch self {
        case .info: return "Information"
        case .warning: return "Avertissement"
        case .announcement: return "Annonce"
        case .alert: return "Alerte"
        case .speaker: return "Haut-parleur"
        }
    }

    var systemImage: String {
        switch self {
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .announcement: return "megaphone.fill"
        case .alert: return "exclamationmark.octagon.fill"
        case .speaker: return "speaker.wave.2.fill"
        }
    }

    static func resolve(_ raw: String?) -> InfoModalIconType {
        guard let raw else { return .info }
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return InfoModalIconType(rawValue: key) ?? .info
    }
}

// MARK: - Formatting

enum InfoModalFormatting {
    private static let displayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateStyle = .short
        f.timeStyle = .none
        return f
    }()

    static func date(_ value: Date?) -> String {
        guard let value else { return "—" }
        return displayFormatter.string(from: value)
    }

    static func iso8601(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    static func dateOnlyISO(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    static func parseDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: trimmed) { return date }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: trimmed) { return date }
        let normalized = trimmed.replacingOccurrences(of: " ", with: "T")
        if let date = iso.date(from: normalized) { return date }
        let dayOnly = DateFormatter()
        dayOnly.locale = Locale(identifier: "en_US_POSIX")
        dayOnly.dateFormat = "yyyy-MM-dd"
        return dayOnly.date(from: trimmed)
    }

    static func decodeDate<K: CodingKey>(
        from container: KeyedDecodingContainer<K>,
        forKey key: K
    ) -> Date? {
        if let raw = try? container.decodeIfPresent(String.self, forKey: key) {
            return parseDate(raw)
        }
        if let date = try? container.decodeIfPresent(Date.self, forKey: key) {
            return date
        }
        return nil
    }

    static func frequencyLabel(_ value: String) -> String {
        InfoModalDisplayFrequency(rawValue: value)?.label ?? value
    }
}

// MARK: - Payloads

private struct InfoModalInsertPayload: Encodable {
    let networkId: String?
    let title: String?
    let description: String
    let modalColor: String
    let iconType: String
    let displayFrequency: String
    let startDate: String
    let endDate: String?
    let isActive: Bool
    let createdBy: String?
    let updatedBy: String?

    enum CodingKeys: String, CodingKey {
        case title, description
        case networkId = "network_id"
        case modalColor = "modal_color"
        case iconType = "icon_type"
        case displayFrequency = "display_frequency"
        case startDate = "start_date"
        case endDate = "end_date"
        case isActive = "is_active"
        case createdBy = "created_by"
        case updatedBy = "updated_by"
    }
}

private struct InfoModalUpdatePayload: Encodable {
    let networkId: String?
    let title: String?
    let description: String
    let modalColor: String
    let iconType: String
    let displayFrequency: String
    let startDate: String
    let endDate: String?
    let isActive: Bool
    let updatedBy: String?

    enum CodingKeys: String, CodingKey {
        case title, description
        case networkId = "network_id"
        case modalColor = "modal_color"
        case iconType = "icon_type"
        case displayFrequency = "display_frequency"
        case startDate = "start_date"
        case endDate = "end_date"
        case isActive = "is_active"
        case updatedBy = "updated_by"
    }
}

private struct InfoModalActivePatch: Encodable {
    let isActive: Bool
    let updatedBy: String?

    enum CodingKeys: String, CodingKey {
        case isActive = "is_active"
        case updatedBy = "updated_by"
    }
}

private struct InfoModalViewInsertPayload: Encodable {
    let modalId: String
    let userId: String
    let viewCount: Int
    let firstViewedAt: String
    let lastViewedAt: String

    enum CodingKeys: String, CodingKey {
        case userId = "user_id"
        case modalId = "modal_id"
        case viewCount = "view_count"
        case firstViewedAt = "first_viewed_at"
        case lastViewedAt = "last_viewed_at"
    }
}

private struct InfoModalViewUpdatePayload: Encodable {
    let viewCount: Int
    let lastViewedAt: String

    enum CodingKeys: String, CodingKey {
        case viewCount = "view_count"
        case lastViewedAt = "last_viewed_at"
    }
}

// MARK: - Admin API

enum AdminInfoModalsAPI {
    private static let select = """
    id,network_id,title,description,modal_color,icon_type,display_frequency,start_date,end_date,is_active,created_at
    """

    static func loadModals() async throws -> [InfoModal] {
        try await SupabaseService.shared.fetch(
            from: "info_modals",
            select: select,
            order: "created_at.desc"
        )
    }

    static func loadNetworks() async throws -> [BusNetwork] {
        try await SupabaseService.shared.fetch(
            from: "networks",
            select: "network_id,network_name,network_description,region",
            order: "network_name"
        )
    }

    static func loadStats(modalId: String) async throws -> InfoModalStats {
        let rows: [InfoModalViewRecord] = try await SupabaseService.shared.fetch(
            from: "info_modal_views",
            query: ["modal_id": "eq.\(modalId)"],
            select: "id,modal_id,user_id,view_count,last_viewed_at"
        )
        let total = rows.reduce(0) { $0 + $1.viewCount }
        let unique = Set(rows.map(\.userId)).count
        return InfoModalStats(totalViews: total, uniqueUsers: unique)
    }

    static func createModals(form: InfoModalForm, userId: String?) async throws {
        let payload = formPayload(form: form)
        if form.networkIds.isEmpty {
            try await SupabaseService.shared.insert(
                into: "info_modals",
                values: InfoModalInsertPayload(
                    networkId: nil,
                    title: payload.title,
                    description: payload.description,
                    modalColor: payload.modalColor,
                    iconType: payload.iconType,
                    displayFrequency: payload.displayFrequency,
                    startDate: payload.startDate,
                    endDate: payload.endDate,
                    isActive: payload.isActive,
                    createdBy: userId,
                    updatedBy: userId
                )
            )
            return
        }
        for networkId in form.networkIds.sorted() {
            let storedNetworkId = SupabaseService.normalizedNetworkId(networkId)
            try await SupabaseService.shared.insert(
                into: "info_modals",
                values: InfoModalInsertPayload(
                    networkId: storedNetworkId,
                    title: payload.title,
                    description: payload.description,
                    modalColor: payload.modalColor,
                    iconType: payload.iconType,
                    displayFrequency: payload.displayFrequency,
                    startDate: payload.startDate,
                    endDate: payload.endDate,
                    isActive: payload.isActive,
                    createdBy: userId,
                    updatedBy: userId
                )
            )
        }
    }

    static func updateModal(id: String, form: InfoModalForm, userId: String?) async throws {
        let payload = formPayload(form: form)
        let networkId: String? = form.targetsAllNetworks
            ? nil
            : form.networkIds.first.map { SupabaseService.normalizedNetworkId($0) }
        try await SupabaseService.shared.update(
            from: "info_modals",
            query: ["id": "eq.\(id)"],
            values: InfoModalUpdatePayload(
                networkId: networkId,
                title: payload.title,
                description: payload.description,
                modalColor: payload.modalColor,
                iconType: payload.iconType,
                displayFrequency: payload.displayFrequency,
                startDate: payload.startDate,
                endDate: payload.endDate,
                isActive: payload.isActive,
                updatedBy: userId
            )
        )
    }

    static func deleteModal(id: String) async throws {
        try await SupabaseService.shared.delete(
            from: "info_modals",
            query: ["id": "eq.\(id)"]
        )
    }

    static func toggleActive(id: String, isActive: Bool, userId: String?) async throws {
        try await SupabaseService.shared.update(
            from: "info_modals",
            query: ["id": "eq.\(id)"],
            values: InfoModalActivePatch(isActive: isActive, updatedBy: userId)
        )
    }

    private static func formPayload(form: InfoModalForm) -> (
        title: String?, description: String, modalColor: String, iconType: String,
        displayFrequency: String, startDate: String, endDate: String?, isActive: Bool
    ) {
        let title = form.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return (
            title: title.isEmpty ? nil : title,
            description: form.description.trimmingCharacters(in: .whitespacesAndNewlines),
            modalColor: form.modalColor,
            iconType: form.iconType,
            displayFrequency: form.displayFrequency,
            startDate: InfoModalFormatting.iso8601(form.startDate),
            endDate: form.endDate.map { InfoModalFormatting.iso8601($0) },
            isActive: form.isActive
        )
    }
}

// MARK: - Service utilisateur

enum InfoModalsService {
    private static let modalsSelect = """
    id,network_id,title,description,modal_color,icon_type,display_frequency,start_date,end_date,is_active,created_at
    """
    /// Même clé que bus-connect pour partager l’ID anonyme et les vues locales.
    private static let anonymousIdKey = "anonymous_user_id"
    private static let guestViewsKey = "infoModals_guest_views"

    /// Format identique au localStorage React (`count` + `lastViewed` ISO).
    private struct GuestViewStorage: Codable {
        var count: Int
        var lastViewed: String

        var lastViewedDate: Date? {
            InfoModalFormatting.parseDate(lastViewed)
        }

        init(count: Int, lastViewed: String) {
            self.count = count
            self.lastViewed = lastViewed
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            count = try c.decodeIfPresent(Int.self, forKey: .count)
                ?? c.decodeIfPresent(Int.self, forKey: .viewCount)
                ?? 0
            lastViewed = try c.decodeIfPresent(String.self, forKey: .lastViewed)
                ?? c.decodeIfPresent(String.self, forKey: .lastViewedAt)
                ?? ""
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(count, forKey: .count)
            try c.encode(lastViewed, forKey: .lastViewed)
        }

        private enum CodingKeys: String, CodingKey {
            case count, lastViewed, viewCount, lastViewedAt
        }
    }

    /// Cache mémoire (évite une réaffichage si `loadModals` relance avant la fin de `recordView`).
    @MainActor private static var inMemoryGuestViews: [String: GuestViewStorage] = [:]

    static func modalsToDisplay(networkId: String) async -> [InfoModal] {
        do {
            let now = InfoModalFormatting.iso8601(Date())
            let trimmedNetworkId = networkId.trimmingCharacters(in: .whitespacesAndNewlines)
            var query: [String: String] = [
                "is_active": "eq.true",
                "start_date": "lte.\(now)"
            ]
            if trimmedNetworkId.isEmpty {
                query["network_id"] = "is.null"
            } else {
                let canonical = SupabaseService.normalizedNetworkId(trimmedNetworkId)
                // Même filtre PostgREST que bus-connect : global + réseau courant uniquement.
                query["and"] = "(or(end_date.is.null,end_date.gte.\(now)),or(network_id.is.null,network_id.eq.\(canonical)))"
            }
            let modals: [InfoModal] = try await SupabaseService.shared.fetch(
                from: "info_modals",
                query: query,
                select: modalsSelect,
                order: "created_at.asc"
            )
            let scoped = modals.filter { modal in
                if trimmedNetworkId.isEmpty {
                    return InfoModalNetworkTargeting.targetsAllNetworks(modal)
                }
                return InfoModalNetworkTargeting.matches(modal: modal, currentNetworkId: trimmedNetworkId)
            }
            return await filterByFrequency(modals: scoped)
        } catch {
            print("⚠️ Modals info:", error.localizedDescription)
            return []
        }
    }

    static func recordView(modalId: String) async {
        let userId = await currentTrackingUserId()
        await MainActor.run {
            recordGuestViewLocally(modalId: modalId)
        }
        await recordViewInDatabase(modalId: modalId, userId: userId)
    }

    private static func filterByFrequency(modals: [InfoModal]) async -> [InfoModal] {
        guard !modals.isEmpty else { return [] }
        let userId = await currentTrackingUserId()
        let modalIds = modals.map(\.id)
        let views = (try? await loadViews(modalIds: modalIds, userId: userId)) ?? []
        var viewsMap: [String: InfoModalViewRecord] = [:]
        for view in views {
            viewsMap[view.modalId] = view
        }
        let (guestViews, memoryViews) = await MainActor.run {
            (loadGuestViews(), inMemoryGuestViews)
        }

        return modals.filter { modal in
            let guest = guestViews[modal.id]
            let memory = memoryViews[modal.id]
            let tracking = InfoModalViewTracking.merged(
                db: viewsMap[modal.id],
                guestCount: guest?.count ?? 0,
                guestLastViewed: guest?.lastViewedDate,
                sessionCount: memory?.count ?? 0,
                sessionLastViewed: memory?.lastViewedDate
            )
            return shouldShow(modal: modal, tracking: tracking)
        }
    }

    /// Même règles que `infoModalsService.js` (once / twice / daily / weekly).
    private static func shouldShow(modal: InfoModal, tracking: InfoModalViewTracking) -> Bool {
        let frequency = InfoModalDisplayFrequency.resolve(modal.displayFrequency)

        if tracking.viewCount == 0 {
            return true
        }

        switch frequency {
        case .once:
            return tracking.viewCount < 1
        case .twice:
            return tracking.viewCount < 2
        case .unlimited:
            return true
        case .daily, .weekly:
            guard let lastViewed = tracking.lastViewedAt else { return true }
            let elapsed = abs(Date().timeIntervalSince(lastViewed))
            let diffDays = Int(ceil(elapsed / 86_400))
            let required = frequency == .daily ? 1 : 7
            return diffDays >= required
        }
    }

    private static func loadViews(modalIds: [String], userId: String) async throws -> [InfoModalViewRecord] {
        guard !modalIds.isEmpty else { return [] }
        let joined = modalIds.joined(separator: ",")
        return try await SupabaseService.shared.fetch(
            from: "info_modal_views",
            query: [
                "modal_id": "in.(\(joined))",
                "user_id": "eq.\(userId)"
            ],
            select: "id,modal_id,user_id,view_count,last_viewed_at"
        )
    }

    @MainActor
    private static func currentTrackingUserId() async -> String {
        if let id = AuthStore.shared.currentUser?.id {
            return id
        }
        if let stored = UserDefaults.standard.string(forKey: anonymousIdKey) {
            return stored
        }
        let generated = "anon_\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(8))"
        UserDefaults.standard.set(generated, forKey: anonymousIdKey)
        return generated
    }

    @MainActor
    private static func loadGuestViews() -> [String: GuestViewStorage] {
        guard let raw = UserDefaults.standard.string(forKey: guestViewsKey),
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String: GuestViewStorage].self, from: data) else {
            // Compat : ancien format encodé en Data
            if let data = UserDefaults.standard.data(forKey: guestViewsKey),
               let legacy = try? JSONDecoder().decode([String: GuestViewStorage].self, from: data) {
                return legacy
            }
            return [:]
        }
        return decoded
    }

    @MainActor
    private static func saveGuestViews(_ guestViews: [String: GuestViewStorage]) {
        guard let data = try? JSONEncoder().encode(guestViews),
              let json = String(data: data, encoding: .utf8) else { return }
        UserDefaults.standard.set(json, forKey: guestViewsKey)
    }

    @MainActor
    private static func recordGuestViewLocally(modalId: String) {
        var guestViews = loadGuestViews()
        let now = InfoModalFormatting.iso8601(Date())
        let entry: GuestViewStorage
        if var existing = guestViews[modalId] {
            existing.count += 1
            existing.lastViewed = now
            entry = existing
            guestViews[modalId] = existing
        } else {
            entry = GuestViewStorage(count: 1, lastViewed: now)
            guestViews[modalId] = entry
        }
        inMemoryGuestViews[modalId] = entry
        saveGuestViews(guestViews)
    }

    private static func recordViewInDatabase(modalId: String, userId: String) async {
        let now = InfoModalFormatting.iso8601(Date())
        do {
            let existing: [InfoModalViewRecord] = try await SupabaseService.shared.fetch(
                from: "info_modal_views",
                query: [
                    "modal_id": "eq.\(modalId)",
                    "user_id": "eq.\(userId)"
                ],
                select: "id,modal_id,user_id,view_count,last_viewed_at"
            )
            if let row = existing.first {
                try await SupabaseService.shared.update(
                    from: "info_modal_views",
                    query: ["id": "eq.\(row.id)"],
                    values: InfoModalViewUpdatePayload(
                        viewCount: row.viewCount + 1,
                        lastViewedAt: now
                    )
                )
            } else {
                try await SupabaseService.shared.insert(
                    into: "info_modal_views",
                    values: InfoModalViewInsertPayload(
                        modalId: modalId,
                        userId: userId,
                        viewCount: 1,
                        firstViewedAt: now,
                        lastViewedAt: now
                    )
                )
            }
        } catch {
            // Fallback local déjà enregistré pour les invités.
        }
    }
}
