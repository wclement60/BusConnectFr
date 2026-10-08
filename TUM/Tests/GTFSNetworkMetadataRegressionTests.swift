import Foundation

enum Config { static let gtfsServiceURL: String? = "https://test.invalid" }
enum Failure: Error { case offline }
enum GTFSAppDataError: Error { case inconsistentData }

struct BusNetwork: Decodable {
    let networkId: String
    let networkName: String
    var agencyName = "Inconnu"
    var networkType: String?
    var logoURL: URL? { nil }
}
struct Agency: Decodable {
    let agencyId: String
    let networkId: String
    let agencyName: String
    let networkType: String?
}

final class GTFSNetworkSelection {
    static let shared = GTFSNetworkSelection()
    let networkIds: Set<String> = ["STAR", "Future:Network"]
}
actor GTFSNetworkRegistry {
    static let shared = GTFSNetworkRegistry()
    private var offline = false
    private(set) var reads = 0
    func setOffline(_ value: Bool) { offline = value; reads = 0 }
    func refresh() throws {
        reads += 1
        if offline { throw Failure.offline }
    }
}
enum GTFSAppSource {
    static func isEnabled(networkId: String) -> Bool { GTFSNetworkSelection.shared.networkIds.contains(networkId) }
    static func resolve(networkId: String) async throws -> Bool {
        try await GTFSNetworkRegistry.shared.refresh()
        return GTFSNetworkSelection.shared.networkIds.contains(networkId)
    }
    static func includingNetworks(in value: [BusNetwork]) async throws -> [BusNetwork] { value }
}
enum IDFMTransportSource {
    static func matches(_ networkId: String) -> Bool { networkId == "IDFM" }
    static func includingNetwork(in value: [BusNetwork]) -> [BusNetwork] { value }
}
enum RemoteLogoRegistry { static func register(networks: [BusNetwork]) {} }
enum LogoFileLoader { static func prefetchRemoteLogos(_ urls: [URL]) async {} }

actor SupabaseService {
    static let shared = SupabaseService()
    static func normalizedNetworkId(_ value: String) -> String { value }
    let networkRows = [
        BusNetwork(networkId: "STAR", networkName: "STAR"),
        BusNetwork(networkId: "Future:Network", networkName: "Nouveau réseau"),
        BusNetwork(networkId: "Legacy", networkName: "Ancien réseau"),
    ]
    let agencyRows = [
        Agency(agencyId: "001", networkId: "STAR", agencyName: "Rennes Métropole administré", networkType: "Urbain"),
        Agency(agencyId: "002", networkId: "STAR", agencyName: "Second opérateur STAR", networkType: "Second"),
        Agency(agencyId: "001", networkId: "Future:Network", agencyName: "Opérateur du futur réseau", networkType: "Multimodal"),
        Agency(agencyId: "001", networkId: "Legacy", agencyName: "Opérateur historique", networkType: "Interurbain"),
    ]

    // ACTUAL_LEGACY_BOUNDARY

    func fetch<T: Decodable>(from table: String, query: [String: String] = [:], select: String = "*", order: String? = nil) async throws -> [T] {
        let effective = try await legacyGTFSQuery(table: table, query: query)
        if table == "networks" { return networkRows as! [T] }
        guard table == "agency" else { fatalError("Unexpected test table") }
        if select == "schedule_source" { return [CitywayScheduleMapStore.AgencySourceRow(scheduleSource: "cityway")] as! [T] }
        return agencyRows.filter { row in
            if let exact = effective["network_id"], exact.hasPrefix("eq."), String(exact.dropFirst(3)) != row.networkId { return false }
            // Model the PostgREST exclusion so the previous source guard would
            // reproduce the lost subtitle, instead of bypassing query behavior.
            if let conjunction = effective["and"], conjunction.contains("network_id.not.in."), conjunction.contains("\"\(row.networkId)\"") { return false }
            return true
        } as! [T]
    }
}

@MainActor final class Home {
    // ACTUAL_HOME_FETCH
}

enum CitywayScheduleMapStore {
    struct AgencySourceRow: Decodable { let scheduleSource: String? }
    static var sourceCache: [String: Bool] = [:]
    // ACTUAL_CITYWAY_SOURCE
}

@main struct MetadataTests {
    static var checks = 0
    static func check(_ value: Bool, _ message: String) {
        checks += 1
        guard value else {
            FileHandle.standardError.write(Data(("FAIL: " + message + "\n").utf8))
            exit(1)
        }
    }

    static func main() async throws {
        let home = Home()
        let networks = try await home.fetchNetworksWithAgency()
        check(networks[0].agencyName == "Rennes Métropole administré", "configured STAR subtitle survives migration")
        check(networks[0].networkType == "Urbain", "configured STAR provider metadata survives migration")
        check(networks[1].agencyName == "Opérateur du futur réseau" && networks[1].networkType == "Multimodal", "future migrated network is enriched generically")
        check(networks[2].agencyName == "Opérateur historique" && networks[2].networkType == "Interurbain", "legacy network metadata unchanged")
        check(networks.map(\.networkId) == ["STAR", "Future:Network", "Legacy"], "favorite network IDs and ordering remain unchanged")
        check(networks[0].agencyName != "Second opérateur STAR", "existing first-agency selection remains stable with multiple agencies")

        CitywayScheduleMapStore.sourceCache = ["STAR": true, "Future:Network": true, "Legacy": true]
        check(await CitywayScheduleMapStore.usesCitywaySchedule(networkId: "STAR") == false,
              "cached Cityway preference cannot override a migrated STAR timetable")
        check(await CitywayScheduleMapStore.usesCitywaySchedule(networkId: "Future:Network") == false,
              "cached Cityway preference cannot override a future network migration")
        check(await CitywayScheduleMapStore.usesCitywaySchedule(networkId: "Legacy"), "legacy cached Cityway preference remains available")
        CitywayScheduleMapStore.sourceCache = [:]
        check(await CitywayScheduleMapStore.usesCitywaySchedule(networkId: "Legacy"), "legacy configured Cityway preference remains available")
        check(await CitywayScheduleMapStore.usesCitywaySchedule(networkId: "IDFM"), "IDFM source retains its existing selection")

        let service = SupabaseService.shared
        for table in ["routes", "stops", "trips", "stop_times", "calendar", "calendar_dates", "shapes"] {
            let broad = try await service.legacyGTFSQuery(table: table, query: [:])
            check(broad["and"]?.contains("network_id.not.in.") == true
                && broad["and"]?.contains("\"STAR\"") == true
                && broad["and"]?.contains("\"Future:Network\"") == true,
                "\(table): broad legacy reads still exclude migrated networks")
            for network in ["STAR", "Future:Network"] {
                do {
                    _ = try await service.legacyGTFSQuery(table: table, query: ["network_id": "eq.\(network)"])
                    check(false, "\(table): direct migrated legacy query must reject")
                } catch GTFSAppDataError.inconsistentData { checks += 1 }
            }
            let legacy = ["network_id": "eq.Legacy", "route_id": "eq.001"]
            check(try await service.legacyGTFSQuery(table: table, query: legacy) == legacy,
                  "\(table): non-migrated timetable remains accessible")
        }

        let existingFilter = ["and": "(route_type.eq.3)"]
        let combined = try await service.legacyGTFSQuery(table: "routes", query: existingFilter)
        check(combined["and"]?.contains("and(route_type.eq.3)") == true, "existing timetable filters are preserved")

        await GTFSNetworkRegistry.shared.setOffline(true)
        let metadata: [Agency] = try await service.fetch(from: "agency", query: ["network_id": "eq.STAR"])
        check(metadata.count == 2 && metadata.first?.agencyName == "Rennes Métropole administré",
              "direct metadata remains readable while the published registry is offline")
        let allMetadata: [Agency] = try await service.fetch(from: "agency")
        check(allMetadata.count == 4, "all-network metadata remains readable during registry outage")
        check(await GTFSNetworkRegistry.shared.reads == 0, "metadata reads do not add registry requests")
        for table in ["networks", "favorite_networks", "cancelled_trips", "delayed_trips", "manual_stop_suppressions"] {
            let query = ["network_id": "eq.STAR"]
            check(try await service.legacyGTFSQuery(table: table, query: query) == query,
                  "\(table) remains outside the legacy timetable restriction")
        }
        print("GTFS network metadata: \(checks) checks PASS")
    }
}
