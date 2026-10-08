import Foundation
import SwiftUI

// MARK: - Modèles (VehicleAdmin.js)

enum AdminVehicleSortOrder: String, CaseIterable, Identifiable {
    case newest
    case oldest
    case idAsc = "id_asc"
    case idDesc = "id_desc"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .newest: return "Plus récents"
        case .oldest: return "Plus anciens"
        case .idAsc: return "ID (A → Z)"
        case .idDesc: return "ID (Z → A)"
        }
    }
}

enum AdminVehicleType: String, CaseIterable, Identifiable {
    case bus
    case navette
    case metro
    case tram
    case bateau
    case trolleybus

    var id: String { rawValue }

    var label: String {
        switch self {
        case .bus: return "Bus"
        case .navette: return "Navette"
        case .metro: return "Métro"
        case .tram: return "Tramway"
        case .bateau: return "Bateau"
        case .trolleybus: return "Trolleybus"
        }
    }

    var systemImage: String {
        switch self {
        case .bus, .trolleybus: return "bus.fill"
        case .navette: return "van.fill"
        case .metro: return "tram.fill"
        case .tram: return "tram.fill.tunnel"
        case .bateau: return "ferry.fill"
        }
    }
}

struct AdminVehicleNetworkInfo: Identifiable, Hashable {
    let networkId: String
    let networkName: String
    let region: String?
    let networkType: String?

    var id: String { networkId }
}

struct AdminVehicleRecord: Identifiable, Hashable {
    let rowId: String
    let vehicleId: String
    let networkId: String
    let brand: String
    let model: String
    let vehicleType: String
    let createdAt: String?
    var associatedNetworks: [AdminVehicleNetworkInfo]

    var id: String { rowId }
}

struct AdminVehicleFormState: Equatable {
    var rowId: String?
    var vehicleId: String = ""
    var networkId: String = ""
    var brand: String = ""
    var model: String = ""
    var vehicleType: AdminVehicleType = .bus
    var isEdit = false
}

// MARK: - API

enum AdminVehiclesAPI {
    /// Décodage via `JSONDecoder.supabase` (`.convertFromSnakeCase`) — pas de CodingKeys snake_case.
    private struct VehicleRow: Decodable {
        let id: String
        let vehicleId: String
        let networkId: String
        let brand: String?
        let model: String?
        let vehicleType: String?
        let createdAt: String?
    }

    private struct NetworkRow: Decodable {
        let networkId: String
        let networkName: String
        let region: String?
        let logoUrl: String?
    }

    private struct AgencyRow: Decodable {
        let networkId: String
        let networkType: String?
    }

    private struct VehicleLinkRow: Decodable {
        let vehicleId: String
        let networkId: String
    }

    private struct InsertBody: Encodable {
        let vehicle_id: String
        let network_id: String
        let brand: String
        let model: String
        let vehicle_type: String
    }

    private struct UpdateBody: Encodable {
        let vehicle_id: String?
        let network_id: String?
        let brand: String?
        let model: String?
        let vehicle_type: String?

        enum CodingKeys: String, CodingKey {
            case vehicle_id, network_id, brand, model, vehicle_type
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(vehicle_id, forKey: .vehicle_id)
            try container.encodeIfPresent(network_id, forKey: .network_id)
            try container.encodeIfPresent(brand, forKey: .brand)
            try container.encodeIfPresent(model, forKey: .model)
            try container.encodeIfPresent(vehicle_type, forKey: .vehicle_type)
        }
    }

    static func loadNetworks() async throws -> [AdminVehicleNetworkInfo] {
        let networks: [NetworkRow]
        do {
            networks = try await SupabaseService.shared.fetch(
                from: "networks",
                select: "network_id,network_name,region,logo_url",
                order: "network_name"
            )
        } catch {
            networks = try await SupabaseService.shared.fetch(
                from: "networks",
                select: "network_id,network_name,region",
                order: "network_name"
            )
        }

        let agencies: [AgencyRow] = (try? await SupabaseService.shared.fetch(
            from: "agency",
            select: "network_id,network_type"
        )) ?? []

        let typeByNetwork = Dictionary(
            agencies.map { ($0.networkId, $0.networkType) },
            uniquingKeysWith: { first, _ in first }
        )

        for row in networks {
            if let remote = BusNetwork.remoteLogoURL(from: row.logoUrl) {
                RemoteLogoRegistry.register(networkId: row.networkId, url: remote)
            }
        }

        return networks.map {
            AdminVehicleNetworkInfo(
                networkId: $0.networkId,
                networkName: $0.networkName,
                region: $0.region,
                networkType: typeByNetwork[$0.networkId] ?? nil
            )
        }
    }

    static func regions(from networks: [AdminVehicleNetworkInfo]) -> [String] {
        let grouped = Dictionary(grouping: networks) { $0.region ?? "Autres" }
        return grouped.keys.sorted { a, b in
            if a == "Autres" { return false }
            if b == "Autres" { return true }
            return a.localizedCaseInsensitiveCompare(b) == .orderedAscending
        }
    }

    static func networks(in region: String, from all: [AdminVehicleNetworkInfo]) -> [AdminVehicleNetworkInfo] {
        all.filter { ($0.region ?? "Autres") == region }
    }

    static func vehicleCount(networkId: String) async -> Int {
        (try? await SupabaseService.shared.count(
            from: "vehicle_details",
            query: ["network_id": "eq.\(networkId)"],
            selectColumn: "id"
        )) ?? 0
    }

    static func vehicleCounts(for networkIds: [String]) async -> [String: Int] {
        guard !networkIds.isEmpty else { return [:] }
        var result: [String: Int] = [:]
        await withTaskGroup(of: (String, Int).self) { group in
            for id in networkIds {
                group.addTask {
                    (id, await vehicleCount(networkId: id))
                }
            }
            for await pair in group {
                result[pair.0] = pair.1
            }
        }
        return result
    }

    static let pageSize = 20

    static func fetchVehicles(
        networkId: String,
        search: String,
        sort: AdminVehicleSortOrder,
        allNetworks: [AdminVehicleNetworkInfo],
        page: Int,
        pageSize: Int = pageSize
    ) async throws -> (records: [AdminVehicleRecord], total: Int) {
        var query: [String: String] = ["network_id": "eq.\(networkId)"]
        let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            query["or"] = "(vehicle_id.ilike.%\(trimmed)%,brand.ilike.%\(trimmed)%,model.ilike.%\(trimmed)%)"
        }

        let order: String
        switch sort {
        case .newest: order = "created_at.desc"
        case .oldest: order = "created_at.asc"
        case .idAsc: order = "vehicle_id.asc"
        case .idDesc: order = "vehicle_id.desc"
        }

        let safePage = max(1, page)
        let offset = (safePage - 1) * pageSize

        let (rows, total): ([VehicleRow], Int) = try await SupabaseService.shared.fetchWithTotalCount(
            from: "vehicle_details",
            query: query,
            select: "id,vehicle_id,network_id,brand,model,vehicle_type,created_at",
            order: order,
            offset: offset,
            limit: pageSize
        )

        let networkById = Dictionary(uniqueKeysWithValues: allNetworks.map { ($0.networkId, $0) })

        let uniqueVehicleIds = Array(Set(rows.map(\.vehicleId)))
        var networkIdsByVehicle: [String: [String]] = [:]
        if !uniqueVehicleIds.isEmpty {
            let list = uniqueVehicleIds.joined(separator: ",")
            let links: [VehicleLinkRow] = (try? await SupabaseService.shared.fetch(
                from: "vehicle_details",
                query: ["vehicle_id": "in.(\(list))"],
                select: "vehicle_id,network_id"
            )) ?? []
            for link in links {
                networkIdsByVehicle[link.vehicleId, default: []].append(link.networkId)
            }
        }

        let records = rows.map { row -> AdminVehicleRecord in
            let linkedIds = networkIdsByVehicle[row.vehicleId] ?? [row.networkId]
            let associated = linkedIds.compactMap { networkById[$0] }
            return AdminVehicleRecord(
                rowId: row.id,
                vehicleId: row.vehicleId,
                networkId: row.networkId,
                brand: row.brand ?? "",
                model: row.model ?? "",
                vehicleType: row.vehicleType ?? "bus",
                createdAt: row.createdAt,
                associatedNetworks: associated.isEmpty
                    ? (networkById[row.networkId].map { [$0] } ?? [])
                    : associated
            )
        }
        return (records, total)
    }

    private static func insertVehicles(_ items: [InsertBody]) async throws {
        try await SupabaseService.shared.insert(into: "vehicle_details", values: items)
    }

    private static func updateVehicle(rowId: String, body: UpdateBody) async throws {
        try await SupabaseService.shared.update(
            from: "vehicle_details",
            query: ["id": "eq.\(rowId)"],
            values: body
        )
    }

    static func deleteVehicle(rowId: String) async throws {
        try await SupabaseService.shared.delete(from: "vehicle_details", query: ["id": "eq.\(rowId)"])
    }

    static func deleteVehicles(rowIds: [String]) async throws {
        guard !rowIds.isEmpty else { return }
        let list = rowIds.joined(separator: ",")
        try await SupabaseService.shared.delete(from: "vehicle_details", query: ["id": "in.(\(list))"])
    }

    static func bulkUpdate(rowIds: [String], brand: String?, model: String?, vehicleType: String?) async throws {
        guard !rowIds.isEmpty else { return }
        let body = UpdateBody(
            vehicle_id: nil,
            network_id: nil,
            brand: brand.flatMap { $0.isEmpty ? nil : $0 },
            model: model.flatMap { $0.isEmpty ? nil : $0 },
            vehicle_type: vehicleType.flatMap { $0.isEmpty ? nil : $0 }
        )
        let list = rowIds.joined(separator: ",")
        try await SupabaseService.shared.update(from: "vehicle_details", query: ["id": "in.(\(list))"], values: body)
    }

    static func saveSingle(form: AdminVehicleFormState) async throws {
        let brand = form.brand.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = form.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let vehicleId = form.vehicleId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !vehicleId.isEmpty, !form.networkId.isEmpty else {
            throw AdminVehiclesError.missingFields
        }
        if form.isEdit, let rowId = form.rowId {
            try await updateVehicle(
                rowId: rowId,
                body: UpdateBody(
                    vehicle_id: vehicleId,
                    network_id: form.networkId,
                    brand: brand,
                    model: model,
                    vehicle_type: form.vehicleType.rawValue
                )
            )
        } else {
            try await insertVehicles([
                makeInsertBody(vehicleId: vehicleId, networkId: form.networkId, brand: brand, model: model, type: form.vehicleType)
            ])
        }
    }

    static func insertMultiple(
        vehicleIds: [String],
        networkIds: [String],
        brand: String,
        model: String,
        type: AdminVehicleType
    ) async throws {
        guard !vehicleIds.isEmpty, !networkIds.isEmpty else {
            throw AdminVehiclesError.missingFields
        }
        let items = networkIds.flatMap { networkId in
            vehicleIds.map { vid in
                makeInsertBody(vehicleId: vid, networkId: networkId, brand: brand, model: model, type: type)
            }
        }
        try await insertVehicles(items)
    }

    private static func makeInsertBody(vehicleId: String, networkId: String, brand: String, model: String, type: AdminVehicleType) -> InsertBody {
        InsertBody(
            vehicle_id: vehicleId,
            network_id: networkId,
            brand: brand,
            model: model,
            vehicle_type: type.rawValue
        )
    }

    static func parseMultipleIds(_ text: String) -> [String] {
        let ids = text
            .split(whereSeparator: { $0.isNewline || $0 == "," || $0.isWhitespace })
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return Array(Set(ids))
    }
}

enum AdminVehiclesError: LocalizedError {
    case missingFields

    var errorDescription: String? {
        switch self {
        case .missingFields: return "Veuillez remplir les champs obligatoires."
        }
    }
}
