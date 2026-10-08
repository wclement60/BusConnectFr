import Foundation

// MARK: - Modèles

struct SurveyResponse: Decodable, Identifiable, Hashable {
    let id: String
    let gender: String
    let age: Int
    let email: String?
    let networkId: String?
    let apprecieApplication: String
    let trouverTrajet: String
    let suivreBus: String
    let gestionFavoris: String
    let avis: String
    let commentConnu: String?
    let createdAt: Date?
}

struct SurveyStats {
    var total = 0
    var byGender: [String: Int] = [:]
    var byAge: [String: Int] = [:]
    var byNetwork: [String: Int] = [:]
    var apprecieApplication: [String: Int] = [:]
    var trouverTrajet: [String: Int] = [:]
    var suivreBus: [String: Int] = [:]
    var gestionFavoris: [String: Int] = [:]

    static func compute(from responses: [SurveyResponse], networkNames: [String: String]) -> SurveyStats {
        var stats = SurveyStats()
        stats.total = responses.count
        for response in responses {
            stats.byGender[response.gender, default: 0] += 1
            let ageGroup = SurveyFormatting.ageGroup(for: response.age)
            stats.byAge[ageGroup, default: 0] += 1
            let network = response.networkId.flatMap { networkNames[$0] ?? $0 } ?? "Non spécifié"
            stats.byNetwork[network, default: 0] += 1
            stats.apprecieApplication[response.apprecieApplication, default: 0] += 1
            stats.trouverTrajet[response.trouverTrajet, default: 0] += 1
            stats.suivreBus[response.suivreBus, default: 0] += 1
            stats.gestionFavoris[response.gestionFavoris, default: 0] += 1
        }
        return stats
    }
}

enum SurveyFormatting {
    static let satisfactionOrder = [
        "pas_du_tout_satisfait",
        "plutot_pas_satisfait",
        "plutot_satisfait",
        "tout_a_fait_satisfait",
    ]

    static func satisfactionLabel(_ key: String) -> String {
        switch key {
        case "pas_du_tout_satisfait": return "Pas du tout satisfait"
        case "plutot_pas_satisfait": return "Plutôt pas satisfait"
        case "plutot_satisfait": return "Plutôt satisfait"
        case "tout_a_fait_satisfait": return "Tout à fait satisfait"
        default: return key
        }
    }

    static func ageGroup(for age: Int) -> String {
        switch age {
        case ..<18: return "Moins de 18 ans"
        case 18..<25: return "18-24 ans"
        case 25..<35: return "25-34 ans"
        case 35..<45: return "35-44 ans"
        case 45..<55: return "45-54 ans"
        case 55..<65: return "55-64 ans"
        default: return "65 ans et plus"
        }
    }

    static func isNegativeResponse(_ response: SurveyResponse) -> Bool {
        let negative = Set(["pas_du_tout_satisfait", "plutot_pas_satisfait"])
        return negative.contains(response.apprecieApplication)
            || negative.contains(response.trouverTrajet)
            || negative.contains(response.suivreBus)
            || negative.contains(response.gestionFavoris)
    }

    static func isPositiveResponse(_ response: SurveyResponse) -> Bool {
        let positive = Set(["plutot_satisfait", "tout_a_fait_satisfait"])
        return positive.contains(response.apprecieApplication)
            && positive.contains(response.trouverTrajet)
            && positive.contains(response.suivreBus)
            && positive.contains(response.gestionFavoris)
    }
}

// MARK: - API

enum AdminSurveyAPI {
    static let pageSize = 20

    static func loadResponses() async throws -> [SurveyResponse] {
        try await SupabaseService.shared.fetch(
            from: "survey_responses",
            select: """
            id,gender,age,email,network_id,apprecie_application,trouver_trajet,\
            suivre_bus,gestion_favoris,avis,comment_connu,created_at
            """,
            order: "created_at.desc"
        )
    }

    static func loadNetworkNames() async throws -> [String: String] {
        struct Row: Decodable {
            let networkId: String
            let networkName: String
        }
        let rows: [Row] = try await SupabaseService.shared.fetch(
            from: "networks",
            select: "network_id,network_name"
        )
        return Dictionary(uniqueKeysWithValues: rows.map { ($0.networkId, $0.networkName) })
    }

    static func isSuperAdmin(userId: String) async -> Bool {
        struct Row: Decodable { let roleName: String }
        let rows: [Row] = (try? await SupabaseService.shared.rpc(
            "get_user_roles",
            params: ["user_uuid": userId]
        )) ?? []
        return rows.contains { $0.roleName == "super_admin" }
    }

    static func deleteResponse(id: String) async throws {
        do {
            try await SupabaseService.shared.delete(
                from: "survey_responses",
                query: ["id": "eq.\(id)"]
            )
        } catch {
            _ = try await SupabaseService.shared.rpcBool(
                "admin_delete_survey_response",
                params: ["response_id": id]
            )
        }
    }
}
