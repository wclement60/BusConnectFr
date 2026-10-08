import Foundation

struct BusRoute { let routeType: Int; let routeDesc: String? }
enum LocalLogoResolver {
    static func networkLogoURL(for id: String) -> URL? { URL(fileURLWithPath: "/local/\(id).png") }
    static func regionLogoURL(for name: String) -> URL? { nil }
}
enum RemoteLogoRegistry {
    static var logos: [String: URL] = [:]
    static func register(networkId: String, url: URL?) { logos[networkId] = url }
    static func register(networks: [BusNetwork]) {
        for network in networks {
            if let url = BusNetwork.remoteLogoURL(from: network.logoUrl) { logos[network.networkId] = url }
        }
    }
    static func url(for id: String) -> URL? { logos[id] }
}
// EXTRACTED_NETWORK
// EXTRACTED_SOURCE
// EXTRACTED_CATEGORY

enum MouvementSocialStatus: String { case enAttente = "en_attente", perturbations, aucunePerturbation = "aucune_perturbation" }
// EXTRACTED_SOCIAL_MODELS
// EXTRACTED_PUBLIC_ITEM
// EXTRACTED_PUBLIC_AGENCY
enum PublicSubject {
    // EXTRACTED_PUBLIC_LOAD
}
enum AdminSubject {
    // EXTRACTED_ADMIN_LOAD
}
struct NetworkBannerAlert: Decodable {
    let id: Int
    let networkId: String?
    let nom: String?
    let etat: Int?
}
enum AlertSubject {
    // EXTRACTED_ALERT_LOAD
}
actor SupabaseService {
    static let shared = SupabaseService()
    var includeIDFM = true
    var requests: [(table: String, query: [String: String], select: String?)] = []
    func configure(includeIDFM: Bool) { self.includeIDFM = includeIDFM; requests = [] }
    static func normalizedNetworkId(_ id: String) -> String { id.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
    static func networkIdsMatch(_ left: String?, _ right: String) -> Bool {
        left.map { normalizedNetworkId($0) == normalizedNetworkId(right) } ?? false
    }
    func fetch<T: Decodable>(from: String, query: [String: String] = [:], select: String? = nil, order: String? = nil) async throws -> [T] {
        requests.append((from, query, select))
        let body: String
        switch from {
        case "networks":
            precondition(select?.contains("logo_url") == true, "Social pages must fetch administered remote logos")
            body = includeIDFM
                ? #"[{"networkId":"IDFM","networkName":"IDFM administré","networkDescription":"Description administrée","region":"Région administrée","logoUrl":"https://example.com/logo-admin.png"},{"networkId":"OTHER","networkName":"Autre réseau","region":"Autre région"}]"#
                : #"[{"networkId":"OTHER","networkName":"Autre réseau","region":"Autre région"}]"#
        case "agency": body = "[]"
        case "mouvement_social":
            precondition(query["event_id"] == "eq.event1")
            body = #"[{"id":42,"networkId":"IDFM","status":"perturbations","message":"Message manuel administré","eventId":"event1"}]"#
        case "alert_reseau":
            precondition(query["network_id"] == "eq.IDFM" && query["etat"] == "eq.1")
            body = #"[{"id":10,"networkId":"IDFM","nom":"Alerte manuelle","etat":1},{"id":11,"networkId":"OTHER","nom":"Autre alerte","etat":1}]"#
        default: fatalError("No GTFS or timetable query is needed for administered metadata: \(from)")
        }
        return try JSONDecoder().decode([T].self, from: Data(body.utf8))
    }
}

@main struct Tests {
    static func main() async throws {
        var checks = 0
        func require(_ condition: Bool, _ message: String) { precondition(condition, message); checks += 1 }
        let publicRows = try await PublicSubject.loadNetworks(eventId: "event1")
        let publicIDFM = publicRows.first { $0.networkId == "IDFM" }!
        require(publicRows.count == 2 && publicIDFM.networkName == "IDFM administré" && publicIDFM.region == "Région administrée",
                "The public social page preserves administered IDFM name and region")
        require(publicIDFM.agencyName == "Île-de-France Mobilités" && publicIDFM.networkType == "Multimodal",
                "IDFM does not need an agency/GTFS row to display its public network metadata")
        require(publicIDFM.logoURL?.absoluteString == "https://example.com/logo-admin.png",
                "A direct social-page launch registers and uses the remote logo without visiting Home first")
        require(publicIDFM.entry.id == 42 && publicIDFM.entry.status == .perturbations
                && publicIDFM.entry.message == "Message manuel administré",
                "IDFM keeps the manual event status/message independently of realtime availability")
        let adminRows = try await AdminSubject.loadNetworks(eventId: "event1")
        let adminIDFM = adminRows.first { $0.networkId == "IDFM" }!
        require(adminRows.count == 2 && adminIDFM.networkName == publicIDFM.networkName
                && adminIDFM.region == publicIDFM.region && adminIDFM.agencyName == publicIDFM.agencyName,
                "Admin social pages show the persisted IDFM metadata with local agency fallback")
        require(adminIDFM.entry == publicIDFM.entry, "Public and admin social pages associate the same persisted IDFM entry")
        let alerts = try await AlertSubject.loadActive(networkId: " IDFM ")
        require(alerts.count == 1 && alerts[0].id == 10, "Manual IDFM network alerts load normally and remain scoped to IDFM")

        await SupabaseService.shared.configure(includeIDFM: false)
        let missingAdmin = try await AdminSubject.loadNetworks(eventId: "event1")
        let missingPublic = try await PublicSubject.loadNetworks(eventId: "event1")
        require(missingAdmin.map(\.networkId) == ["OTHER"],
                "Never create a selectable admin network without the persisted row required by its foreign key")
        require(missingPublic.map(\.networkId) == ["OTHER"], "A social entry without a registered network is not invented into the list")
        require(IDFMTransportSource.includingNetwork(in: []).map(\.networkId) == ["IDFM"],
                "API browsing still works locally before an administrative network row exists")
        let requests = await SupabaseService.shared.requests
        require(requests.allSatisfy { ["networks", "agency", "mouvement_social"].contains($0.table) },
                "Social metadata requires no routes, stops, trips, or timetable storage")
        print("IDFM administered metadata: \(checks) regression checks passed")
    }
}
