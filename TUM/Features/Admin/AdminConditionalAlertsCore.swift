import Foundation
import SwiftUI

// MARK: - Modèles

struct ConditionalAlert: Decodable, Identifiable, Hashable {
    let id: String
    let networkId: String
    let nom: String
    let description: String
    let icon: String
    let color: String
    let dateDebut: Date?
    let dateFin: Date?
    let etat: Int?
    let createdAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, nom, description, icon, color, etat
        case networkId, dateDebut, dateFin, createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        networkId = try container.decode(String.self, forKey: .networkId)
        nom = try container.decode(String.self, forKey: .nom)
        description = try container.decode(String.self, forKey: .description)
        icon = try container.decode(String.self, forKey: .icon)
        color = try container.decode(String.self, forKey: .color)
        etat = try container.decodeIfPresent(Int.self, forKey: .etat)
        dateDebut = ConditionalAlertFormatting.decodeDate(from: container, forKey: .dateDebut)
        dateFin = ConditionalAlertFormatting.decodeDate(from: container, forKey: .dateFin)
        createdAt = ConditionalAlertFormatting.decodeDate(from: container, forKey: .createdAt)
    }

    var isEnabled: Bool { (etat ?? 0) == 1 }
    var title: String { nom }
    var alertColor: Color { Color(hex: color) ?? .red }

    enum PeriodStatus {
        case upcoming, active, expired, disabled

        var label: String {
            switch self {
            case .upcoming: return "À venir"
            case .active: return "En cours"
            case .expired: return "Expirée"
            case .disabled: return "Inactive"
            }
        }

        var color: Color {
            switch self {
            case .upcoming: return .blue
            case .active: return .green
            case .expired: return .secondary
            case .disabled: return .orange
            }
        }
    }

    func periodStatus(now: Date = Date()) -> PeriodStatus {
        guard isEnabled else { return .disabled }
        guard let start = dateDebut, let end = dateFin else { return .disabled }
        if now < start { return .upcoming }
        if now > end { return .expired }
        return .active
    }
}

struct ConditionalAlertStats: Decodable {
    let total: Int64?
    let actives: Int64?
    let inactives: Int64?
    let enCours: Int64?
    let aVenir: Int64?
    let expirees: Int64?

    var totalCount: Int { Int(total ?? 0) }
    var activeCount: Int { Int(actives ?? 0) }
    var runningCount: Int { Int(enCours ?? 0) }
    var upcomingCount: Int { Int(aVenir ?? 0) }
    var expiredCount: Int { Int(expirees ?? 0) }
}

struct ConditionalAlertForm: Equatable {
    var networkIds: Set<String> = []
    var nom = ""
    var description = ""
    var icon = "FaExclamationTriangle"
    var color = "#EF4444"
    var dateDebut = Date()
    var dateFin = Calendar.current.date(byAdding: .day, value: 7, to: Date()) ?? Date()
    var etat = 1

    init() {}

    init(alert: ConditionalAlert) {
        networkIds = [alert.networkId]
        nom = alert.nom
        description = alert.description
        icon = alert.icon
        color = alert.color
        dateDebut = alert.dateDebut ?? Date()
        dateFin = alert.dateFin ?? Date()
        etat = alert.etat ?? 1
    }

    var isValid: Bool {
        !networkIds.isEmpty
            && !nom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && dateFin > dateDebut
    }
}

enum ConditionalAlertIcon: String, CaseIterable, Identifiable {
    case exclamation = "FaExclamationTriangle"
    case snow = "FaSnowflake"
    case rain = "FaCloudRain"
    case sun = "FaSun"
    case wind = "FaWind"
    case info = "FaInfoCircle"
    case ban = "FaBan"
    case tools = "FaTools"
    case ambulance = "FaAmbulance"
    case fire = "FaFire"
    case bolt = "FaBolt"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .exclamation: return "Alerte générale"
        case .snow: return "Neige"
        case .rain: return "Pluie"
        case .sun: return "Canicule"
        case .wind: return "Vent"
        case .info: return "Information"
        case .ban: return "Interdiction"
        case .tools: return "Travaux"
        case .ambulance: return "Urgence"
        case .fire: return "Danger"
        case .bolt: return "Alerte rapide"
        }
    }

    var systemImage: String {
        switch self {
        case .exclamation: return "exclamationmark.triangle.fill"
        case .snow: return "snowflake"
        case .rain: return "cloud.rain.fill"
        case .sun: return "sun.max.fill"
        case .wind: return "wind"
        case .info: return "info.circle.fill"
        case .ban: return "nosign"
        case .tools: return "wrench.and.screwdriver.fill"
        case .ambulance: return "cross.case.fill"
        case .fire: return "flame.fill"
        case .bolt: return "bolt.fill"
        }
    }
}

enum ConditionalAlertColorOption: String, CaseIterable, Identifiable {
    case red = "#EF4444"
    case orange = "#F59E0B"
    case yellow = "#FBBF24"
    case green = "#10B981"
    case blue = "#3B82F6"
    case purple = "#8B5CF6"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .red: return "Rouge"
        case .orange: return "Orange"
        case .yellow: return "Jaune"
        case .green: return "Vert"
        case .blue: return "Bleu"
        case .purple: return "Violet"
        }
    }
    var color: Color { Color(hex: rawValue) ?? .gray }
}

// MARK: - Payloads

private struct ConditionalAlertInsertPayload: Encodable {
    let networkId: String
    let nom: String
    let description: String
    let icon: String
    let color: String
    let dateDebut: String
    let dateFin: String
    let etat: Int
    let createdBy: String?

    enum CodingKeys: String, CodingKey {
        case networkId = "network_id"
        case nom, description, icon, color, etat
        case dateDebut = "date_debut"
        case dateFin = "date_fin"
        case createdBy = "created_by"
    }
}

private struct ConditionalAlertUpdatePayload: Encodable {
    let networkId: String
    let nom: String
    let description: String
    let icon: String
    let color: String
    let dateDebut: String
    let dateFin: String
    let etat: Int

    enum CodingKeys: String, CodingKey {
        case networkId = "network_id"
        case nom, description, icon, color, etat
        case dateDebut = "date_debut"
        case dateFin = "date_fin"
    }
}

private struct ConditionalAlertEtatPatch: Encodable {
    let etat: Int
}

// MARK: - Helpers

enum ConditionalAlertFormatting {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    static func date(_ value: Date?) -> String {
        guard let value else { return "—" }
        return formatter.string(from: value)
    }

    static func iso8601(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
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
        return nil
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

    static func icon(for name: String) -> ConditionalAlertIcon {
        ConditionalAlertIcon(rawValue: name) ?? .exclamation
    }
}

// MARK: - API

enum AdminConditionalAlertsAPI {
    static func loadAlerts(networkId: String?, etat: String?) async throws -> [ConditionalAlert] {
        var query: [String: String] = [:]
        if let networkId, !networkId.isEmpty {
            query["network_id"] = "eq.\(networkId)"
        }
        if let etat, !etat.isEmpty {
            query["etat"] = "eq.\(etat)"
        }
        return try await SupabaseService.shared.fetch(
            from: "alertes_conditionnelles",
            query: query,
            select: "id,network_id,nom,description,icon,color,date_debut,date_fin,etat,created_at",
            order: "created_at.desc"
        )
    }

    static func loadStats() async throws -> ConditionalAlertStats {
        let rows: [ConditionalAlertStats] = try await SupabaseService.shared.rpc(
            "get_alertes_conditionnelles_stats",
            params: [:] as [String: Any]
        )
        return rows.first ?? ConditionalAlertStats(
            total: 0, actives: 0, inactives: 0, enCours: 0, aVenir: 0, expirees: 0
        )
    }

    static func loadNetworks() async throws -> [BusNetwork] {
        try await SupabaseService.shared.fetch(
            from: "networks",
            select: "network_id,network_name,network_description,region",
            order: "network_name"
        )
    }

    static func createAlerts(form: ConditionalAlertForm, createdBy: String?) async throws {
        let payload = (
            nom: form.nom.trimmingCharacters(in: .whitespacesAndNewlines),
            description: form.description.trimmingCharacters(in: .whitespacesAndNewlines),
            icon: form.icon,
            color: form.color,
            dateDebut: ConditionalAlertFormatting.iso8601(form.dateDebut),
            dateFin: ConditionalAlertFormatting.iso8601(form.dateFin),
            etat: form.etat
        )
        for networkId in form.networkIds.sorted() {
            try await SupabaseService.shared.insert(
                into: "alertes_conditionnelles",
                values: ConditionalAlertInsertPayload(
                    networkId: networkId,
                    nom: payload.nom,
                    description: payload.description,
                    icon: payload.icon,
                    color: payload.color,
                    dateDebut: payload.dateDebut,
                    dateFin: payload.dateFin,
                    etat: payload.etat,
                    createdBy: createdBy
                )
            )
        }
    }

    static func updateAlert(id: String, form: ConditionalAlertForm) async throws {
        guard let networkId = form.networkIds.first else { return }
        try await SupabaseService.shared.update(
            from: "alertes_conditionnelles",
            query: ["id": "eq.\(id)"],
            values: ConditionalAlertUpdatePayload(
                networkId: networkId,
                nom: form.nom.trimmingCharacters(in: .whitespacesAndNewlines),
                description: form.description.trimmingCharacters(in: .whitespacesAndNewlines),
                icon: form.icon,
                color: form.color,
                dateDebut: ConditionalAlertFormatting.iso8601(form.dateDebut),
                dateFin: ConditionalAlertFormatting.iso8601(form.dateFin),
                etat: form.etat
            )
        )
    }

    static func deleteAlert(id: String) async throws {
        try await SupabaseService.shared.delete(
            from: "alertes_conditionnelles",
            query: ["id": "eq.\(id)"]
        )
    }

    static func toggleEtat(id: String, currentEtat: Int) async throws {
        let newEtat = currentEtat == 1 ? 0 : 1
        try await SupabaseService.shared.update(
            from: "alertes_conditionnelles",
            query: ["id": "eq.\(id)"],
            values: ConditionalAlertEtatPatch(etat: newEtat)
        )
    }
}

// MARK: - Service utilisateur

enum ConditionalAlertsService {
    private static let select = """
    id,network_id,nom,description,icon,color,date_debut,date_fin,etat,created_at
    """

    static func loadActive(networkId: String) async throws -> [ConditionalAlert] {
        let trimmedId = networkId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedId.isEmpty else { return [] }

        if let rpcAlerts = try? await loadViaRPC(networkId: trimmedId) {
            let scoped = rpcAlerts.filter { alert in
                SupabaseService.networkIdsMatch(alert.networkId, trimmedId)
            }
            if !scoped.isEmpty {
                return scoped
            }
        }
        return try await loadViaREST(networkId: trimmedId)
    }

    private static func loadViaRPC(networkId: String) async throws -> [ConditionalAlert] {
        try await SupabaseService.shared.rpc(
            "get_alertes_conditionnelles_actives",
            params: ["p_network_id": networkId]
        )
    }

    private static func loadViaREST(networkId: String) async throws -> [ConditionalAlert] {
        let now = ConditionalAlertFormatting.iso8601(Date())
        let canonical = SupabaseService.normalizedNetworkId(networkId)
        let rows: [ConditionalAlert] = try await SupabaseService.shared.fetch(
            from: "alertes_conditionnelles",
            query: [
                "network_id": "eq.\(canonical)",
                "etat": "eq.1",
                "date_debut": "lte.\(now)",
                "date_fin": "gte.\(now)"
            ],
            select: select,
            order: "created_at.desc"
        )
        return rows.filter { SupabaseService.networkIdsMatch($0.networkId, networkId) }
    }
}
