import Foundation
// MODEL
// PARSERS
enum SupabaseService {
    // SIRI_TYPES
    // LEGACY
}
enum Unavailable: Error { case registry }
enum GTFSAppSource {
    static var resolveCalls = [String]()
    static func resolve(networkId: String) async throws -> Bool {
        resolveCalls.append(networkId)
        if networkId == "unknown" { throw Unavailable.registry }
        return networkId != "legacy"
    }
}
enum VehicleRealtimeService {
    enum Source { case gtfsRT, siriVM }
    struct Endpoint { let type: Source }
    static var source: Source = .gtfsRT
    static var transportCalls = 0
    static var configCalls = 0
    static func fetchConfig(networkId: String) async -> Int? { configCalls += 1; return 1 }
    static func resolveEndpoint(config: Int, subnetworkName: String?) -> Endpoint? { Endpoint(type:source) }
    static func fetchGtfsRT(endpoint: Endpoint, preserveIdentifiers: Bool) async -> [ActiveVehiclePosition] {
        transportCalls += 1
        let entities = ["a", "b"].map { namespace in
            ["vehicle": ["trip":["trip_id":"\(namespace):007", "route_id":"\(namespace):001"],
                         "vehicle":["id":"\(namespace):V"],"stop_id":"\(namespace):S",
                         "current_stop_sequence":0,"position":["latitude":48.0,"longitude":2.0]]] as [String:Any]
        }
        return parseGtfsRtJson(payload:["entity":entities], preserveIdentifiers:preserveIdentifiers)
    }
    static func fetchSiriVM(endpoint: Endpoint, preserveIdentifiers: Bool) async -> [ActiveVehiclePosition] {
        transportCalls += 1
        let activities = ["a","b"].map { namespace in
            "<VehicleActivity><VehicleRef>\(namespace):V</VehicleRef><LineRef>\(namespace):001</LineRef><DatedVehicleJourneyRef>\(namespace):007</DatedVehicleJourneyRef><StopPointRef>\(namespace):S</StopPointRef><Latitude>48</Latitude><Longitude>2</Longitude></VehicleActivity>"
        }.joined()
        return SIRIVehicleParser.parse(xml:"<Siri>\(activities)</Siri>",preserveIdentifiers:preserveIdentifiers)
    }
    // VEHICLE_METHODS
}
@main struct Tests {
    static func main() async {
        var checks = 0
        func check(_ value: Bool,_ message: String) { precondition(value,message); checks += 1 }
        for source in [VehicleRealtimeService.Source.gtfsRT, .siriVM] {
            VehicleRealtimeService.source = source
            for network in ["star", "cityway", "idfm"] {
                let rows = await VehicleRealtimeService.fetchVehiclePositions(networkId:network)
                check(rows.compactMap(\.tripId) == ["a:007","b:007"], "Published source preserves raw distinct trip IDs")
                check(rows.compactMap(\.routeId) == ["a:001","b:001"] && rows.compactMap(\.stopId) == ["a:S","b:S"], "Published route/stop namespaces survive all provider names")
                check(rows.compactMap(\.vehicleId) == ["a:V","b:V"], "Vehicle identity does not collapse across agencies")
            }
            let legacy = await VehicleRealtimeService.fetchVehiclePositions(networkId:"legacy")
            check(legacy.compactMap(\.tripId) == ["007","007"], "Legacy normalization remains unchanged")
            let explicit = await VehicleRealtimeService.fetchVehiclePositions(networkId:"legacy",strictIdentifiers:true)
            check(explicit.compactMap(\.tripId) == ["a:007","b:007"], "Explicit strict legacy caller still supported")
            let transportCount = VehicleRealtimeService.transportCalls, configCount = VehicleRealtimeService.configCalls
            let missing = await VehicleRealtimeService.fetchVehiclePositions(networkId:"unknown")
            check(missing.isEmpty && VehicleRealtimeService.transportCalls == transportCount && VehicleRealtimeService.configCalls == configCount, "Unknown source fails closed before provider/config access")
        }
        print("PASS \(checks) GTFS vehicle identity checks")
    }
}
