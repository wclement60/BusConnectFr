import Foundation
import SwiftUI

// MARK: - Statut ligne (routes.etat)

enum AdminRouteEtat: Int, CaseIterable, Identifiable {
    case inactive = 0
    case active = 1
    case invisible = 2

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .inactive: return "Inactive"
        case .active: return "Active"
        case .invisible: return "Invisible"
        }
    }

    var color: Color {
        switch self {
        case .inactive: return .red
        case .active: return .green
        case .invisible: return .secondary
        }
    }
}

enum AdminRouteTypeLabel {
    static func label(for type: Int) -> String {
        switch type {
        case 0: return "Tramway"
        case 1: return "Métro"
        case 2: return "Train"
        case 3: return "Bus"
        case 4: return "Ferry"
        case 5, 7: return "Funiculaire"
        case 6: return "Téléphérique"
        default: return "Autre"
        }
    }
}

struct AdminRouteEditForm: Equatable {
    var shortName: String = ""
    var longName: String = ""
    var routeColor: String = ""
    var routeTextColor: String = ""
    var etat: Int = 1

    init() {}

    init(route: BusRoute) {
        shortName = route.routeShortName ?? ""
        longName = route.routeLongName ?? ""
        routeColor = route.routeColor ?? ""
        routeTextColor = route.routeTextColor ?? ""
        etat = route.etat ?? 1
    }

    var updatePayload: AdminRouteUpdatePayload {
        AdminRouteUpdatePayload(
            routeShortName: shortName.trimmingCharacters(in: .whitespacesAndNewlines),
            routeLongName: longName.trimmingCharacters(in: .whitespacesAndNewlines),
            routeColor: routeColor.replacingOccurrences(of: "#", with: "").uppercased(),
            routeTextColor: routeTextColor.replacingOccurrences(of: "#", with: "").uppercased(),
            etat: etat
        )
    }
}

struct AdminRouteUpdatePayload: Encodable {
    let routeShortName: String
    let routeLongName: String
    let routeColor: String
    let routeTextColor: String
    let etat: Int

    enum CodingKeys: String, CodingKey {
        case routeShortName = "route_short_name"
        case routeLongName = "route_long_name"
        case routeColor = "route_color"
        case routeTextColor = "route_text_color"
        case etat
    }
}

struct DeleteRouteCascadeResponse: Decodable {
    let success: Bool?
    let error: String?
    let message: String?
    let deletedTrips: Int?
    let deletedStopTimes: Int?
}

enum AdminLinesManagementAPI {
    static func loadNetworks() async throws -> [BusNetwork] {
        try await SupabaseService.shared.fetch(
            from: "networks",
            select: "network_id,network_name,network_description,region",
            order: "network_name"
        )
    }

    static func loadRoutes(networkId: String) async throws -> [BusRoute] {
        if try await GTFSAppSource.resolve(networkId: networkId) { return try await GTFSAppDataService.shared.routes(networkId: networkId) }
        let rows: [BusRoute] = try await SupabaseService.shared.fetch(
            from: "routes",
            query: ["network_id": "eq.\(networkId)"],
            select: "route_id,network_id,route_short_name,route_long_name,route_desc,route_type,route_color,route_text_color,etat,display_order,route_sort_order",
            order: "route_short_name"
        )
        return rows.sorted { a, b in
            let etatA = a.etat ?? 1
            let etatB = b.etat ?? 1
            if etatA != etatB {
                if etatA == 1 { return true }
                if etatB == 1 { return false }
                return etatA < etatB
            }
            return (a.routeShortName ?? "").localizedCaseInsensitiveCompare(b.routeShortName ?? "") == .orderedAscending
        }
    }

    static func updateRoute(networkId: String, routeId: String, payload: AdminRouteUpdatePayload) async throws {
        if try await GTFSAppSource.resolve(networkId: networkId) { throw GTFSAppDataError.importedDataReadOnly }
        try await SupabaseService.shared.update(
            from: "routes",
            query: [
                "network_id": "eq.\(networkId)",
                "route_id": "eq.\(pgFilterValue(routeId))"
            ],
            values: payload
        )
    }

    static func updateRouteStatus(networkId: String, routeId: String, etat: Int) async throws {
        if try await GTFSAppSource.resolve(networkId: networkId) { throw GTFSAppDataError.importedDataReadOnly }
        struct Body: Encodable { let etat: Int }
        try await SupabaseService.shared.update(
            from: "routes",
            query: [
                "network_id": "eq.\(networkId)",
                "route_id": "eq.\(pgFilterValue(routeId))"
            ],
            values: Body(etat: etat)
        )
    }

    static func deleteRoute(networkId: String, routeId: String) async throws -> DeleteRouteCascadeResponse {
        if try await GTFSAppSource.resolve(networkId: networkId) { throw GTFSAppDataError.importedDataReadOnly }
        return try await SupabaseService.shared.rpcOne(
            "delete_route_cascade",
            params: [
                "p_network_id": networkId,
                "p_route_id": routeId
            ]
        )
    }

    static func deleteRoutes(networkId: String, routeIds: [String]) async throws -> Int {
        var deleted = 0
        for routeId in routeIds {
            let result = try await deleteRoute(networkId: networkId, routeId: routeId)
            if result.success == true { deleted += 1 }
        }
        return deleted
    }

    private static func pgFilterValue(_ value: String) -> String {
        value.replacingOccurrences(of: ",", with: "%2C")
    }
}
