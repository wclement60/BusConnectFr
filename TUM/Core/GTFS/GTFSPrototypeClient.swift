import Foundation

// Transport for the GTFS API. The caller must explicitly supply a server URL.
// The app adapter controls which networks/build configurations use this source.
// User accounts and saved favorites
// remain the responsibility of the existing application services.

enum GTFSPrototypeError: Error, Equatable {
    case invalidBaseURL
    case invalidParameter(String)
    case invalidHTTPResponse
    case http(status: Int, code: String?, message: String?)
    case responseTooLarge(maximumBytes: Int)
    case invalidJSON
    case unsupportedSchema(Int)
    case networkMismatch(expected: String, actual: String)
    case versionMismatch(expected: String, actual: String)
    case missingVersion
}

struct GTFSPublishedNetworks: Codable, Sendable {
    let schemaVersion: Int
    let networks: [GTFSPublishedNetwork]
    let managedNetworkIds: [String]
}

struct GTFSPublishedNetwork: Codable, Sendable {
    let networkId: String
    let name: String
    let version: String
    let generatedAt: String
    let timezone: String
    let counts: [String: Int]
    let serviceStart: String?
    let serviceEnd: String?
}

struct GTFSPrototypeManifest: Decodable, Sendable {
    let schemaVersion: Int
    let version: String
    let networkId: String
    let generatedAt: String
    let timezone: String
    let counts: [String: Int]
    let serviceStart: String?
    let serviceEnd: String?
}

struct GTFSPrototypeList<Item: Decodable & Sendable>: Decodable, Sendable {
    let networkId: String
    let version: String
    let generatedAt: String?
    let items: [Item]
    let hasMore: Bool?
}

struct GTFSPrototypeStopRoutes: Decodable, Sendable {
    let stopId: String
    let routes: [GTFSPrototypeRoute]
    enum CodingKeys: String, CodingKey {
        case stopId = "stop_id", routes
    }
}

struct GTFSPrototypeStopBounds: Decodable, Sendable {
    let networkId: String
    let version: String
    let count: Int
    let minLat: Double?
    let maxLat: Double?
    let minLon: Double?
    let maxLon: Double?
    let centerLat: Double?
    let centerLon: Double?
}

struct GTFSPrototypeAgency: Decodable, Sendable {
    let agencyId: String
    let agencyName: String?

    enum CodingKeys: String, CodingKey {
        case agencyId = "agency_id", agencyName = "agency_name"
    }
}

struct GTFSPrototypeRoute: Decodable, Sendable {
    let routeId: String
    let agencyId: String?
    let routeShortName: String?
    let routeLongName: String?
    let routeDisplayName: String?
    let routeDesc: String?
    let routeColor: String?
    let routeTextColor: String?
    let routeType: Int?
    let routeSortOrder: Int?

    enum CodingKeys: String, CodingKey {
        case routeId = "route_id", agencyId = "agency_id"
        case routeShortName = "route_short_name", routeLongName = "route_long_name"
        case routeDisplayName = "route_display_name"
        case routeDesc = "route_desc", routeSortOrder = "route_sort_order"
        case routeColor = "route_color", routeTextColor = "route_text_color", routeType = "route_type"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        routeId = try c.decode(String.self, forKey: .routeId)
        agencyId = try c.decodeIfPresent(String.self, forKey: .agencyId)
        routeShortName = try c.decodeIfPresent(String.self, forKey: .routeShortName)
        routeLongName = try c.decodeIfPresent(String.self, forKey: .routeLongName)
        routeDisplayName = try c.decodeIfPresent(String.self, forKey: .routeDisplayName)
        routeDesc = try c.decodeIfPresent(String.self, forKey: .routeDesc)
        routeColor = try c.decodeIfPresent(String.self, forKey: .routeColor)
        routeTextColor = try c.decodeIfPresent(String.self, forKey: .routeTextColor)
        routeType = try c.gtfsInteger(forKey: .routeType)
        routeSortOrder = try c.gtfsInteger(forKey: .routeSortOrder)
    }
}

struct GTFSPrototypeStop: Decodable, Sendable {
    let stopId: String
    let stopName: String?
    let stopCode: String?
    let stopDesc: String?
    let stopCity: String?
    let stopSequence: Int?
    let stopLat: Double?
    let stopLon: Double?
    let parentStation: String?
    let locationType: Int?

    enum CodingKeys: String, CodingKey {
        case stopId = "stop_id", stopName = "stop_name", stopCode = "stop_code"
        case stopDesc = "stop_desc", stopSequence = "stop_sequence"
        case stopCity = "stop_city"
        case stopLat = "stop_lat", stopLon = "stop_lon"
        case parentStation = "parent_station", locationType = "location_type"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        stopId = try c.decode(String.self, forKey: .stopId)
        stopName = try c.decodeIfPresent(String.self, forKey: .stopName)
        stopCode = try c.decodeIfPresent(String.self, forKey: .stopCode)
        stopDesc = try c.decodeIfPresent(String.self, forKey: .stopDesc)
        stopCity = try c.decodeIfPresent(String.self, forKey: .stopCity)
        stopSequence = try c.gtfsInteger(forKey: .stopSequence)
        stopLat = try c.gtfsDouble(forKey: .stopLat)
        stopLon = try c.gtfsDouble(forKey: .stopLon)
        parentStation = try c.decodeIfPresent(String.self, forKey: .parentStation)
        locationType = try c.gtfsInteger(forKey: .locationType)
    }
}

struct GTFSPrototypeTrip: Decodable, Sendable {
    let tripId: String
    let routeId: String
    let serviceId: String
    let tripHeadsign: String?
    /// Presentation only: an explicit empty value suppresses an unusable raw mission code.
    let tripDisplayHeadsign: String?
    var displayHeadsign: String? { tripDisplayHeadsign ?? tripHeadsign }
    /// Accept both saved legacy mission text and the new destination label.
    /// This only narrows already exact route/day/stop/clock candidates; callers
    /// must still reject more than one matching trip identifier.
    func matchesHeadsign(_ headsign: String) -> Bool {
        func normalize(_ value: String) -> String {
            value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        let wanted = normalize(headsign)
        guard !wanted.isEmpty else { return false }
        return [tripHeadsign, tripDisplayHeadsign].compactMap { $0 }.contains { normalize($0) == wanted }
    }

    let tripShortName: String?
    let directionId: Int?
    let shapeId: String?
    let firstDepartureTime: String?
    let lastArrivalTime: String?

    enum CodingKeys: String, CodingKey {
        case tripId = "trip_id", routeId = "route_id", serviceId = "service_id"
        case tripShortName = "trip_short_name"
        case tripDisplayHeadsign = "trip_display_headsign"
        case tripHeadsign = "trip_headsign", directionId = "direction_id", shapeId = "shape_id"
        case firstDepartureTime = "first_departure_time", lastArrivalTime = "last_arrival_time"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tripId = try c.decode(String.self, forKey: .tripId)
        routeId = try c.decode(String.self, forKey: .routeId)
        serviceId = try c.decode(String.self, forKey: .serviceId)
        tripShortName = try c.decodeIfPresent(String.self, forKey: .tripShortName)
        tripHeadsign = try c.decodeIfPresent(String.self, forKey: .tripHeadsign)
        tripDisplayHeadsign = try c.decodeIfPresent(String.self, forKey: .tripDisplayHeadsign)
        directionId = try c.gtfsInteger(forKey: .directionId)
        shapeId = try c.decodeIfPresent(String.self, forKey: .shapeId)
        firstDepartureTime = try c.decodeIfPresent(String.self, forKey: .firstDepartureTime)
        lastArrivalTime = try c.decodeIfPresent(String.self, forKey: .lastArrivalTime)
    }
}

struct GTFSPrototypeStopTime: Decodable, Sendable {
    let tripId: String?
    let stopId: String
    let arrivalTime: String?
    let departureTime: String?
    let stopSequence: Int?
    let stopName: String?
    let stopDesc: String?
    let stopCity: String?
    let stopLat: Double?
    let stopLon: Double?

    enum CodingKeys: String, CodingKey {
        case tripId = "trip_id", stopId = "stop_id", arrivalTime = "arrival_time"
        case departureTime = "departure_time", stopSequence = "stop_sequence"
        case stopName = "stop_name", stopDesc = "stop_desc", stopLat = "stop_lat", stopLon = "stop_lon"
        case stopCity = "stop_city"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tripId = try c.decodeIfPresent(String.self, forKey: .tripId)
        stopId = try c.decode(String.self, forKey: .stopId)
        arrivalTime = try c.decodeIfPresent(String.self, forKey: .arrivalTime)
        departureTime = try c.decodeIfPresent(String.self, forKey: .departureTime)
        stopSequence = try c.gtfsInteger(forKey: .stopSequence)
        stopName = try c.decodeIfPresent(String.self, forKey: .stopName)
        stopDesc = try c.decodeIfPresent(String.self, forKey: .stopDesc)
        stopCity = try c.decodeIfPresent(String.self, forKey: .stopCity)
        stopLat = try c.gtfsDouble(forKey: .stopLat)
        stopLon = try c.gtfsDouble(forKey: .stopLon)
    }
}

struct GTFSPrototypeDeparture: Decodable, Sendable {
    let tripId: String
    let routeId: String
    let stopId: String
    let serviceId: String?
    let serviceDate: String?
    // GTFS hours may exceed 24. Never parse these as wall-clock Date values.
    let departureTime: String
    let arrivalTime: String?
    let stopSequence: Int?
    let tripHeadsign: String?
    /// Presentation only: an explicit empty value suppresses an unusable raw mission code.
    let tripDisplayHeadsign: String?
    var displayHeadsign: String? { tripDisplayHeadsign ?? tripHeadsign }
    let directionId: Int?
    let routeShortName: String?
    let routeLongName: String?
    let routeColor: String?
    let routeType: Int?
    let stopName: String?

    enum CodingKeys: String, CodingKey {
        case tripId = "trip_id", routeId = "route_id", stopId = "stop_id"
        case serviceId = "service_id", serviceDate = "service_date"
        case departureTime = "departure_time", arrivalTime = "arrival_time", stopSequence = "stop_sequence"
        case tripDisplayHeadsign = "trip_display_headsign"
        case tripHeadsign = "trip_headsign", directionId = "direction_id"
        case routeShortName = "route_short_name", routeLongName = "route_long_name"
        case routeColor = "route_color", routeType = "route_type", stopName = "stop_name"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tripId = try c.decode(String.self, forKey: .tripId)
        routeId = try c.decode(String.self, forKey: .routeId)
        stopId = try c.decode(String.self, forKey: .stopId)
        serviceId = try c.decodeIfPresent(String.self, forKey: .serviceId)
        serviceDate = try c.decodeIfPresent(String.self, forKey: .serviceDate)
        departureTime = try c.decode(String.self, forKey: .departureTime)
        arrivalTime = try c.decodeIfPresent(String.self, forKey: .arrivalTime)
        stopSequence = try c.gtfsInteger(forKey: .stopSequence)
        tripHeadsign = try c.decodeIfPresent(String.self, forKey: .tripHeadsign)
        tripDisplayHeadsign = try c.decodeIfPresent(String.self, forKey: .tripDisplayHeadsign)
        directionId = try c.gtfsInteger(forKey: .directionId)
        routeShortName = try c.decodeIfPresent(String.self, forKey: .routeShortName)
        routeLongName = try c.decodeIfPresent(String.self, forKey: .routeLongName)
        routeColor = try c.decodeIfPresent(String.self, forKey: .routeColor)
        routeType = try c.gtfsInteger(forKey: .routeType)
        stopName = try c.decodeIfPresent(String.self, forKey: .stopName)
    }
}

struct GTFSPrototypeTripDetails: Decodable, Sendable {
    let networkId: String
    let version: String
    let generatedAt: String?
    let trip: GTFSPrototypeTrip
    let stopTimes: [GTFSPrototypeStopTime]
}

struct GTFSRouteShapeIndex: Decodable, Sendable {
    let routeId: String
    let shapeId: String
    enum CodingKeys: String, CodingKey { case routeId = "route_id", shapeId = "shape_id" }
}
struct GTFSStopRouteIndex: Decodable, Sendable {
    let stopId: String
    let routeId: String
    enum CodingKeys: String, CodingKey { case stopId = "stop_id", routeId = "route_id" }
}

struct GTFSPrototypeDirection: Decodable, Sendable {
    let directionId: Int
    let terminusNames: [String]
    let displayTerminusNames: [String]?
    var displayedTermini: [String] { displayTerminusNames ?? terminusNames }

    enum CodingKeys: String, CodingKey {
        case directionId = "direction_id", terminusNames = "terminus_names"
        case displayTerminusNames = "display_terminus_names"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let direction = try c.gtfsInteger(forKey: .directionId), (0...1).contains(direction) else {
            throw DecodingError.dataCorruptedError(forKey: .directionId, in: c, debugDescription: "Invalid direction")
        }
        directionId = direction
        terminusNames = try c.decode([String].self, forKey: .terminusNames)
        displayTerminusNames = try c.decodeIfPresent([String].self, forKey: .displayTerminusNames)
    }
}

struct GTFSPrototypeShapePoint: Decodable, Sendable {
    let shapeId: String
    let latitude: Double
    let longitude: Double
    let sequence: Int

    enum CodingKeys: String, CodingKey {
        case shapeId = "shape_id", latitude = "shape_pt_lat", longitude = "shape_pt_lon", sequence = "shape_pt_sequence"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        shapeId = try c.decode(String.self, forKey: .shapeId)
        guard let lat = try c.gtfsDouble(forKey: .latitude), (-90...90).contains(lat),
              let lon = try c.gtfsDouble(forKey: .longitude), (-180...180).contains(lon),
              let sequence = try c.gtfsInteger(forKey: .sequence), sequence >= 0 else {
            throw DecodingError.dataCorruptedError(forKey: .latitude, in: c, debugDescription: "Invalid shape point")
        }
        latitude = lat
        longitude = lon
        self.sequence = sequence
    }
}

struct GTFSItinerarySegment: Decodable, Sendable {
    let tripId: String
    let routeId: String
    let serviceDate: String
    let fromStopId: String
    let toStopId: String
    let departureTime: String
    let arrivalTime: String
    let fromSequence: Int
    let toSequence: Int
    enum CodingKeys: String, CodingKey {
        case tripId = "trip_id", routeId = "route_id", serviceDate = "service_date"
        case fromStopId = "from_stop_id", toStopId = "to_stop_id"
        case departureTime = "departure_time", arrivalTime = "arrival_time"
        case fromSequence = "from_sequence", toSequence = "to_sequence"
    }
}
struct GTFSItineraryTransfer: Decodable, Sendable {
    let fromStopId: String
    let toStopId: String
    let walkSeconds: Int
    enum CodingKeys: String, CodingKey {
        case fromStopId = "from_stop_id", toStopId = "to_stop_id", walkSeconds = "walk_seconds"
    }
}
struct GTFSItinerary: Decodable, Sendable {
    let segments: [GTFSItinerarySegment]
    let transfers: [GTFSItineraryTransfer]
}
struct GTFSItineraryResponse: Decodable, Sendable {
    let networkId: String
    let version: String
    let generatedAt: String
    let windowSeconds: Int
    let items: [GTFSItinerary]
}

/// All list endpoints are paginated. To load a complete collection, the caller
/// must advance `offset` while `hasMore == true`, keeping the same `version`
/// (obtained from `manifest`) for every page. No list is silently aggregated.
actor GTFSPrototypeClient {
    static let maximumResponseBytes = 8 * 1024 * 1024
    private let baseURL: URL
    private let session: URLSession
    private let requestTimeout: TimeInterval
    private struct PendingRequest {
        let id: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<Data, Error>]
    }
    private var pendingRequests: [URL: PendingRequest] = [:]

    init(baseURL: URL, session: URLSession? = nil, requestTimeout: TimeInterval = 20) throws {
        guard let c = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              ["http", "https"].contains(c.scheme?.lowercased() ?? ""),
              c.host?.isEmpty == false, c.user == nil, c.password == nil,
              c.query == nil, c.fragment == nil else { throw GTFSPrototypeError.invalidBaseURL }
        guard requestTimeout.isFinite, requestTimeout > 0, requestTimeout <= 60 else {
            throw GTFSPrototypeError.invalidParameter("requestTimeout")
        }
        self.baseURL = baseURL
        self.requestTimeout = requestTimeout
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = requestTimeout
            configuration.timeoutIntervalForResource = 60
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: configuration)
        }
    }

    func networks() async throws -> GTFSPublishedNetworks {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        let root = components.percentEncodedPath.hasSuffix("/") ? String(components.percentEncodedPath.dropLast()) : components.percentEncodedPath
        components.percentEncodedPath = root + "/v1/networks"
        // IDFM static migration is advertised only to compatible app/widget versions.
        components.queryItems = [URLQueryItem(name: "idfm_static", value: "1")]
        guard let url = components.url else { throw GTFSPrototypeError.invalidBaseURL }
        let result: GTFSPublishedNetworks = try await fetch(url: url)
        guard result.schemaVersion == 1 else { throw GTFSPrototypeError.unsupportedSchema(result.schemaVersion) }
        let ids = result.networks.map(\.networkId)
        guard Set(ids).count == ids.count, ids.allSatisfy({ !$0.isEmpty }),
              result.networks.allSatisfy({ !$0.version.isEmpty && TimeZone(identifier: $0.timezone) != nil }),
              Set(ids).isSubset(of: Set(result.managedNetworkIds)) else { throw GTFSPrototypeError.invalidJSON }
        return result
    }

    func manifest(networkId: String, version: String? = nil) async throws -> GTFSPrototypeManifest {
        let result: GTFSPrototypeManifest = try await get(networkId: networkId, path: ["manifest"], version: version)
        try validate(networkId: result.networkId, version: result.version, expectedNetwork: networkId, pinnedVersion: version)
        guard result.schemaVersion == 1 else { throw GTFSPrototypeError.unsupportedSchema(result.schemaVersion) }
        return result
    }

    func routes(networkId: String, limit: Int = 100, offset: Int = 0,
                version: String? = nil) async throws -> GTFSPrototypeList<GTFSPrototypeRoute> {
        try validatePagination(limit: limit, offset: offset)
        let items = [URLQueryItem(name: "limit", value: String(limit)), URLQueryItem(name: "offset", value: String(offset))]
        return try await list(networkId: networkId, path: ["routes"], query: items, version: version)
    }

    func agencies(networkId: String, limit: Int = 100, offset: Int = 0,
                  version: String? = nil) async throws -> GTFSPrototypeList<GTFSPrototypeAgency> {
        try validatePagination(limit: limit, offset: offset)
        let items = [URLQueryItem(name: "limit", value: String(limit)), URLQueryItem(name: "offset", value: String(offset))]
        return try await list(networkId: networkId, path: ["agencies"], query: items, version: version)
    }

    func stops(networkId: String, query: String? = nil, limit: Int = 100, offset: Int = 0,
               version: String? = nil) async throws -> GTFSPrototypeList<GTFSPrototypeStop> {
        try validatePagination(limit: limit, offset: offset)
        var items = [URLQueryItem(name: "limit", value: String(limit)), URLQueryItem(name: "offset", value: String(offset))]
        if let query { items.append(URLQueryItem(name: "query", value: query)) }
        return try await list(networkId: networkId, path: ["stops"], query: items, version: version)
    }

    func departures(networkId: String, stopId: String, serviceDate: String, from: String = "00:00:00",
                    limit: Int = 100, offset: Int = 0,
                    version: String? = nil) async throws -> GTFSPrototypeList<GTFSPrototypeDeparture> {
        guard !stopId.isEmpty else { throw GTFSPrototypeError.invalidParameter("stopId") }
        try validatePagination(limit: limit, offset: offset)
        try validateServiceDate(serviceDate)
        let items = [URLQueryItem(name: "stop_id", value: stopId), URLQueryItem(name: "service_date", value: serviceDate),
                     URLQueryItem(name: "from", value: from), URLQueryItem(name: "limit", value: String(limit)),
                     URLQueryItem(name: "offset", value: String(offset))]
        return try await list(networkId: networkId, path: ["departures"], query: items, version: version)
    }

    func trips(networkId: String, routeId: String, serviceDate: String, directionId: Int? = nil,
               limit: Int = 100, offset: Int = 0,
               version: String? = nil) async throws -> GTFSPrototypeList<GTFSPrototypeTrip> {
        guard !routeId.isEmpty else { throw GTFSPrototypeError.invalidParameter("routeId") }
        try validatePagination(limit: limit, offset: offset)
        if let directionId, directionId != 0 && directionId != 1 {
            throw GTFSPrototypeError.invalidParameter("directionId (0 or 1)")
        }
        try validateServiceDate(serviceDate)
        var items = [URLQueryItem(name: "route_id", value: routeId), URLQueryItem(name: "service_date", value: serviceDate),
                     URLQueryItem(name: "limit", value: String(limit)), URLQueryItem(name: "offset", value: String(offset))]
        if let directionId { items.append(URLQueryItem(name: "direction_id", value: String(directionId))) }
        return try await list(networkId: networkId, path: ["trips"], query: items, version: version)
    }

    func tripDetails(networkId: String, tripId: String, version: String? = nil) async throws -> GTFSPrototypeTripDetails {
        guard !tripId.isEmpty else { throw GTFSPrototypeError.invalidParameter("tripId") }
        // A query preserves every GTFS ID, including literal "." and "..";
        // URL path normalization can collapse even percent-encoded dot segments.
        let result: GTFSPrototypeTripDetails = try await get(
            networkId: networkId, path: ["trip"],
            query: [URLQueryItem(name: "trip_id", value: tripId)], version: version
        )
        try validate(networkId: result.networkId, version: result.version, expectedNetwork: networkId, pinnedVersion: version)
        guard result.trip.tripId == tripId else { throw GTFSPrototypeError.invalidJSON }
        return result
    }

    func directions(networkId: String, routeId: String, limit: Int = 100, offset: Int = 0,
                    version: String? = nil) async throws -> GTFSPrototypeList<GTFSPrototypeDirection> {
        try await routeCollection(networkId: networkId, routeId: routeId, endpoint: "directions", limit: limit, offset: offset, version: version)
    }

    func routeStops(networkId: String, routeId: String, limit: Int = 100, offset: Int = 0,
                    version: String? = nil) async throws -> GTFSPrototypeList<GTFSPrototypeStop> {
        try await routeCollection(networkId: networkId, routeId: routeId, endpoint: "route-stops", limit: limit, offset: offset, version: version)
    }

    func routeShapes(networkId: String, routeId: String, limit: Int = 100, offset: Int = 0,
                     version: String? = nil) async throws -> GTFSPrototypeList<GTFSPrototypeShapePoint> {
        try await routeCollection(networkId: networkId, routeId: routeId, endpoint: "route-shapes", limit: limit, offset: offset, version: version)
    }

    func shape(networkId: String, shapeId: String, limit: Int = 100, offset: Int = 0,
               version: String? = nil) async throws -> GTFSPrototypeList<GTFSPrototypeShapePoint> {
        guard !shapeId.isEmpty else { throw GTFSPrototypeError.invalidParameter("shapeId") }
        try validatePagination(limit: limit, offset: offset)
        return try await list(networkId: networkId, path: ["shape"], query: [
            URLQueryItem(name: "shape_id", value: shapeId), URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "offset", value: String(offset))
        ], version: version)
    }

    func stopRoutes(networkId: String, stopId: String, limit: Int = 100, offset: Int = 0,
                    version: String? = nil) async throws -> GTFSPrototypeList<GTFSPrototypeRoute> {
        guard !stopId.isEmpty else { throw GTFSPrototypeError.invalidParameter("stopId") }
        try validatePagination(limit: limit, offset: offset)
        return try await list(networkId: networkId, path: ["stop-routes"], query: [
            URLQueryItem(name: "stop_id", value: stopId), URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "offset", value: String(offset))
        ], version: version)
    }

    /// Pagination advances by the sum of route counts, not by the number of
    /// stop groups. Empty groups explicitly represent stops without connections.
    func stopRoutesBatch(networkId: String, stopIds: [String], limit: Int = 1000, offset: Int = 0,
                         version: String) async throws -> GTFSPrototypeList<GTFSPrototypeStopRoutes> {
        try validatePagination(limit: limit, offset: offset)
        guard !stopIds.isEmpty, stopIds.count <= 100,
              stopIds.allSatisfy({ !$0.isEmpty && $0.utf16.count <= 1024 }) else {
            throw GTFSPrototypeError.invalidParameter("stopIds")
        }
        let ids = Set(stopIds).sorted()
        var query = ids.map { URLQueryItem(name: "stop_id", value: $0) }
        query += [URLQueryItem(name: "limit", value: String(limit)), URLQueryItem(name: "offset", value: String(offset))]
        let result: GTFSPrototypeList<GTFSPrototypeStopRoutes> = try await list(
            networkId: networkId, path: ["stop-routes-batch"], query: query, version: version)
        guard result.hasMore != nil, result.items.count == ids.count,
              Set(result.items.map(\.stopId)) == Set(ids),
              result.items.reduce(0, { $0 + $1.routes.count }) <= limit,
              result.items.allSatisfy({ Set($0.routes.map(\.routeId)).count == $0.routes.count }) else {
            throw GTFSPrototypeError.invalidJSON
        }
        return result
    }

    func stopBounds(networkId: String, version: String) async throws -> GTFSPrototypeStopBounds {
        let result: GTFSPrototypeStopBounds = try await get(networkId: networkId, path: ["stop-bounds"], version: version)
        try validate(networkId: result.networkId, version: result.version, expectedNetwork: networkId, pinnedVersion: version)
        guard result.count >= 0 else { throw GTFSPrototypeError.invalidJSON }
        let coordinates = [result.minLat, result.maxLat, result.minLon, result.maxLon, result.centerLat, result.centerLon]
        if result.count == 0 {
            guard coordinates.allSatisfy({ $0 == nil }) else { throw GTFSPrototypeError.invalidJSON }
        } else {
            guard let minLat = result.minLat, let maxLat = result.maxLat,
                  let minLon = result.minLon, let maxLon = result.maxLon,
                  let centerLat = result.centerLat, let centerLon = result.centerLon,
                  coordinates.allSatisfy({ $0?.isFinite == true }),
                  (-90...90).contains(minLat), (-90...90).contains(maxLat), minLat <= maxLat,
                  (-180...180).contains(minLon), (-180...180).contains(maxLon), minLon <= maxLon,
                  (minLat - 0.0000001...maxLat + 0.0000001).contains(centerLat),
                  (minLon - 0.0000001...maxLon + 0.0000001).contains(centerLon) else {
                throw GTFSPrototypeError.invalidJSON
            }
        }
        return result
    }

    /// Search suggestions are intentionally bounded; loading a stop catalogue
    /// remains a separate operation for workflows needing exhaustive coverage.
    func stopSearch(networkId: String, query: String, mode: String = "map", limit: Int = 200,
                    offset: Int = 0, version: String) async throws -> GTFSPrototypeList<GTFSPrototypeStop> {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf16.count <= 256, ["map", "name"].contains(mode),
              (1...200).contains(limit) else { throw GTFSPrototypeError.invalidParameter("stopSearch") }
        try validatePagination(limit: limit, offset: offset)
        let result: GTFSPrototypeList<GTFSPrototypeStop> = try await list(
            networkId: networkId, path: ["stop-search"], query: [
                URLQueryItem(name: "query", value: text), URLQueryItem(name: "mode", value: mode),
                URLQueryItem(name: "limit", value: String(limit)), URLQueryItem(name: "offset", value: String(offset))
            ], version: version)
        guard result.hasMore != nil, result.items.count <= limit,
              Set(result.items.map(\.stopId)).count == result.items.count else { throw GTFSPrototypeError.invalidJSON }
        return result
    }

    func itineraries(networkId: String, originStopIds: [String], destinationStopIds: [String],
                     serviceDate: String, from: String, maxTransfers: Int = 2, limit: Int = 20,
                     version: String) async throws -> GTFSItineraryResponse {
        guard !originStopIds.isEmpty, !destinationStopIds.isEmpty,
              originStopIds.count <= 40, destinationStopIds.count <= 40,
              (originStopIds + destinationStopIds).allSatisfy({ !$0.isEmpty && $0.count <= 1024 }),
              (0...2).contains(maxTransfers), (1...20).contains(limit) else {
            throw GTFSPrototypeError.invalidParameter("itinerary")
        }
        try validateServiceDate(serviceDate)
        var query = originStopIds.map { URLQueryItem(name: "origin_stop_id", value: $0) }
        query += destinationStopIds.map { URLQueryItem(name: "destination_stop_id", value: $0) }
        query += [URLQueryItem(name: "service_date", value: serviceDate), URLQueryItem(name: "from", value: from),
                  URLQueryItem(name: "max_transfers", value: String(maxTransfers)), URLQueryItem(name: "limit", value: String(limit))]
        let result: GTFSItineraryResponse = try await get(networkId: networkId, path: ["itineraries"], query: query, version: version)
        try validate(networkId: result.networkId, version: result.version, expectedNetwork: networkId, pinnedVersion: version)
        guard result.items.count <= limit, result.windowSeconds == 21600,
              result.items.allSatisfy({ item in
                  (1...(maxTransfers + 1)).contains(item.segments.count) && item.transfers.count == item.segments.count - 1
                    && item.segments.allSatisfy({ row in
                        !row.tripId.isEmpty && !row.routeId.isEmpty && !row.fromStopId.isEmpty && !row.toStopId.isEmpty
                          && row.serviceDate == serviceDate && row.fromSequence >= 0 && row.toSequence > row.fromSequence
                    }) && item.transfers.allSatisfy({ $0.walkSeconds >= 0 })
              }) else { throw GTFSPrototypeError.invalidJSON }
        return result
    }

    func routeShapeIndex(networkId: String, offset: Int, version: String) async throws -> GTFSPrototypeList<GTFSRouteShapeIndex> {
        try await list(networkId: networkId, path: ["route-shape-index"], query: [URLQueryItem(name: "limit", value: "1000"), URLQueryItem(name: "offset", value: String(offset))], version: version)
    }
    func stopRouteIndex(networkId: String, offset: Int, version: String) async throws -> GTFSPrototypeList<GTFSStopRouteIndex> {
        try await list(networkId: networkId, path: ["stop-route-index"], query: [URLQueryItem(name: "limit", value: "1000"), URLQueryItem(name: "offset", value: String(offset))], version: version)
    }
    func shapes(networkId: String, offset: Int, version: String) async throws -> GTFSPrototypeList<GTFSPrototypeShapePoint> {
        try await list(networkId: networkId, path: ["shapes"], query: [URLQueryItem(name: "limit", value: "1000"), URLQueryItem(name: "offset", value: String(offset))], version: version)
    }

    private func routeCollection<Item: Decodable & Sendable>(networkId: String, routeId: String, endpoint: String,
                                                            limit: Int, offset: Int, version: String?) async throws -> GTFSPrototypeList<Item> {
        guard !routeId.isEmpty else { throw GTFSPrototypeError.invalidParameter("routeId") }
        try validatePagination(limit: limit, offset: offset)
        return try await list(networkId: networkId, path: [endpoint], query: [
            URLQueryItem(name: "route_id", value: routeId), URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "offset", value: String(offset))
        ], version: version)
    }

    private func list<Item: Decodable & Sendable>(networkId: String, path: [String], query: [URLQueryItem] = [],
                                                version: String?) async throws -> GTFSPrototypeList<Item> {
        let result: GTFSPrototypeList<Item> = try await get(networkId: networkId, path: path, query: query, version: version)
        try validate(networkId: result.networkId, version: result.version, expectedNetwork: networkId, pinnedVersion: version)
        return result
    }

    private func get<Value: Decodable & Sendable>(networkId: String, path: [String], query: [URLQueryItem] = [],
                                                 version: String?) async throws -> Value {
        try Task.checkCancellation()
        guard !networkId.isEmpty, version?.isEmpty != true else { throw GTFSPrototypeError.invalidParameter("networkId or version") }
        var c = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        let root = c.percentEncodedPath.hasSuffix("/") ? String(c.percentEncodedPath.dropLast()) : c.percentEncodedPath
        let segments = ["v1", "networks", networkId] + path
        c.percentEncodedPath = root + "/" + segments.map(Self.encodePathSegment).joined(separator: "/")
        var items = query
        if let version { items.append(URLQueryItem(name: "version", value: version)) }
        if !items.isEmpty {
            c.queryItems = items
            // URLSearchParams on the Node server treats an unescaped '+' as a
            // space, whereas URLComponents leaves it literal by default.
            c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = c.url else { throw GTFSPrototypeError.invalidBaseURL }
        return try await fetch(url: url)
    }

    private func fetch<Value: Decodable & Sendable>(url: URL) async throws -> Value {
        let data = try await sharedResponse(url: url)
        try Task.checkCancellation()
        do { return try JSONDecoder().decode(Value.self, from: data) }
        catch { throw GTFSPrototypeError.invalidJSON }
    }

    /// A map, favorite and timeline may ask for the same immutable page at once.
    /// Share only the in-flight HTTP work, preserving independent cancellation.
    /// Successful values remain the responsibility of the versioned app caches.
    private func sharedResponse(url: URL) async throws -> Data {
        let waiterID = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if pendingRequests[url] != nil {
                    pendingRequests[url]?.waiters[waiterID] = continuation
                    return
                }
                let requestID = UUID()
                let task = Task {
                    let result: Result<Data, Error>
                    do { result = .success(try await Self.download(url: url, session: session, timeout: requestTimeout)) }
                    catch { result = .failure(error) }
                    finishResponse(url: url, requestID: requestID, result: result)
                }
                pendingRequests[url] = PendingRequest(id: requestID, task: task, waiters: [waiterID: continuation])
            }
        } onCancel: {
            Task { await self.cancelResponse(url: url, waiterID: waiterID) }
        }
    }

    private func cancelResponse(url: URL, waiterID: UUID) {
        guard let continuation = pendingRequests[url]?.waiters.removeValue(forKey: waiterID) else { return }
        if pendingRequests[url]?.waiters.isEmpty == true {
            pendingRequests.removeValue(forKey: url)?.task.cancel()
        }
        continuation.resume(throwing: CancellationError())
    }

    private func finishResponse(url: URL, requestID: UUID, result: Result<Data, Error>) {
        guard pendingRequests[url]?.id == requestID,
              let pending = pendingRequests.removeValue(forKey: url) else { return }
        for continuation in pending.waiters.values { continuation.resume(with: result) }
    }

    private static func download(url: URL, session: URLSession, timeout: TimeInterval) async throws -> Data {
        try Task.checkCancellation()
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            bytes.task.cancel()
            throw GTFSPrototypeError.invalidHTTPResponse
        }
        guard response.expectedContentLength <= Self.maximumResponseBytes else {
            bytes.task.cancel()
            throw GTFSPrototypeError.responseTooLarge(maximumBytes: Self.maximumResponseBytes)
        }
        var data = Data()
        do {
            for try await byte in bytes {
                guard data.count < Self.maximumResponseBytes else {
                    throw GTFSPrototypeError.responseTooLarge(maximumBytes: Self.maximumResponseBytes)
                }
                data.append(byte)
            }
            try Task.checkCancellation()
        } catch {
            bytes.task.cancel()
            throw error
        }
        let decoder = JSONDecoder()
        guard (200..<300).contains(http.statusCode) else {
            let body = try? decoder.decode(ServerError.self, from: data)
            throw GTFSPrototypeError.http(status: http.statusCode, code: body?.error.code, message: body?.error.message)
        }
        return data
    }

    private func validate(networkId: String, version: String, expectedNetwork: String, pinnedVersion: String?) throws {
        guard networkId == expectedNetwork else {
            throw GTFSPrototypeError.networkMismatch(expected: expectedNetwork, actual: networkId)
        }
        guard !version.isEmpty else { throw GTFSPrototypeError.missingVersion }
        if let pinnedVersion, version != pinnedVersion {
            throw GTFSPrototypeError.versionMismatch(expected: pinnedVersion, actual: version)
        }
    }

    private func validatePagination(limit: Int, offset: Int) throws {
        guard (1...1000).contains(limit), (0...10_000_000).contains(offset) else {
            throw GTFSPrototypeError.invalidParameter("pagination")
        }
    }

    private func validateServiceDate(_ date: String) throws {
        // Keep the service day as a literal. Server validates the civil date.
        guard date.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else {
            throw GTFSPrototypeError.invalidParameter("serviceDate (YYYY-MM-DD)")
        }
    }

    private static func encodePathSegment(_ segment: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_~")
        // In particular '/' and '%' stay inside one segment, even in GTFS IDs.
        return segment.addingPercentEncoding(withAllowedCharacters: allowed)!
    }

    private struct ServerError: Decodable {
        struct Detail: Decodable { let code: String?; let message: String? }
        let error: Detail
    }
}

private extension KeyedDecodingContainer {
    func gtfsInteger(forKey key: Key) throws -> Int? {
        guard contains(key), try !decodeNil(forKey: key) else { return nil }
        if let value = try? decode(Int.self, forKey: key) { return value }
        let text = try decode(String.self, forKey: key)
        if text.isEmpty { return nil }
        guard let value = Int(text) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "Invalid GTFS integer")
        }
        return value
    }

    func gtfsDouble(forKey key: Key) throws -> Double? {
        guard contains(key), try !decodeNil(forKey: key) else { return nil }
        if let value = try? decode(Double.self, forKey: key), value.isFinite { return value }
        let text = try decode(String.self, forKey: key)
        if text.isEmpty { return nil }
        guard let value = Double(text), value.isFinite else {
            throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "Invalid GTFS decimal")
        }
        return value
    }
}
