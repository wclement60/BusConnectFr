import Foundation

struct MSPublicNetworkItem: Identifiable, Hashable {
    let networkId: String
    let networkName: String
    let region: String
    let agencyName: String
    let networkType: String?
    var entry: MouvementSocialEntry

    var id: String { networkId }

    var logoURL: URL? {
        BusNetwork.logoURL(for: networkId)
    }

    var hasExpandableContent: Bool {
        !entry.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || entry.id != nil
    }
}

private struct MSPublicAgencyRow: Decodable {
    let networkId: String
    let agencyName: String?
    let networkType: String?
}

enum MouvementSocialService {
    private static let eventSelect = """
    id,slug,page_title,page_date,message_title,message_content,status,display_order,\
    navbar_gradient_from,navbar_gradient_to,navbar_gradient_dark_from,navbar_gradient_dark_to,\
    navbar_title,navbar_content,updated_at
    """

    static func loadActiveEvents() async throws -> [MouvementSocialEvent] {
        let events: [MouvementSocialEvent] = try await SupabaseService.shared.fetch(
            from: "mouvement_social_events",
            query: ["status": "eq.active"],
            select: eventSelect,
            order: "display_order.asc"
        )
        return events
    }

    static func loadEvent(slug: String) async throws -> MouvementSocialEvent? {
        let events: [MouvementSocialEvent] = try await SupabaseService.shared.fetch(
            from: "mouvement_social_events",
            query: [
                "slug": "eq.\(slug)",
                "status": "eq.active"
            ],
            select: eventSelect,
            limit: 1
        )
        return events.first
    }

    static func loadNetworks(eventId: String) async throws -> [MSPublicNetworkItem] {
        async let networksTask: [BusNetwork] = SupabaseService.shared.fetch(
            from: "networks",
            select: "network_id,network_name,network_description,region,logo_url",
            order: "region.asc,network_name.asc"
        )
        async let agenciesTask: [MSPublicAgencyRow] = SupabaseService.shared.fetch(
            from: "agency",
            select: "network_id,agency_name,network_type"
        )
        async let msTask: [MouvementSocialRow] = SupabaseService.shared.fetch(
            from: "mouvement_social",
            query: ["event_id": "eq.\(eventId)"],
            select: "id,network_id,status,message,event_id,updated_at"
        )

        let loadedNetworks = try await networksTask
        let networks = loadedNetworks.map { network in
            IDFMTransportSource.matches(network.networkId)
                ? IDFMTransportSource.configuredNetwork(from: network) : network
        }
        RemoteLogoRegistry.register(networks: networks)
        let agencies = try await agenciesTask
        let msRows = try await msTask
        let msByNetwork = Dictionary(uniqueKeysWithValues: msRows.map { ($0.networkId, $0) })

        return networks.map { network in
            let agency = agencies.first { $0.networkId == network.networkId }
            let ms = msByNetwork[network.networkId]
            let status = MouvementSocialStatus(rawValue: ms?.status ?? "") ?? .enAttente
            let message = ms?.message ?? "Informations en cours de mise à jour - Détails communiqués 48h avant"
            return MSPublicNetworkItem(
                networkId: network.networkId,
                networkName: network.networkName,
                region: network.region ?? "Autres",
                agencyName: agency?.agencyName ?? (IDFMTransportSource.matches(network.networkId)
                    ? network.agencyName : "Agence non spécifiée"),
                networkType: agency?.networkType ?? network.networkType,
                entry: MouvementSocialEntry(id: ms?.id, status: status, message: message)
            )
        }
    }

    static func loadAttachments(mouvementSocialId: Int) async throws -> [MouvementSocialAttachment] {
        try await AdminMouvementSocialAPI.loadAttachments(mouvementSocialId: mouvementSocialId)
    }
}
