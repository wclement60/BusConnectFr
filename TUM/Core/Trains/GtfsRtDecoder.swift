import Foundation

/// Decodeur minimal du format GTFS-Realtime (protobuf), limite aux champs utiles :
/// FeedMessage -> FeedEntity { TripUpdate, Alert }.
/// Evite toute dependance externe (pas de SwiftProtobuf / protoc).
enum GtfsRtDecoder {

    struct Feed { var entities: [Entity] = [] }

    struct Entity {
        var tripUpdate: TripUpdate?
        var alert: Alert?
    }

    struct TripUpdate {
        var tripId: String?
        var scheduleRelationship: Int?   // TripDescriptor.schedule_relationship (3 = CANCELED)
        var stopTimeUpdates: [StopTimeUpdate] = []
    }

    struct StopTimeUpdate {
        var arrivalDelay: Int?
        var departureDelay: Int?
        var stopId: String?
        var skipped: Bool = false        // schedule_relationship == 1 (SKIPPED)
    }

    struct Alert {
        var headerText: String?
        var informedTripIds: [String] = []
    }

    // MARK: API

    static func decode(_ data: Data) throws -> Feed {
        var reader = ProtoReader(data)
        var feed = Feed()
        while let field = try reader.next() {
            switch field.number {
            case 2 where field.wireType == 2:  // FeedEntity (repeated)
                if let bytes = field.lengthDelimited {
                    feed.entities.append(try parseEntity(bytes))
                }
            default:
                break
            }
        }
        return feed
    }

    // MARK: Parsers

    private static func parseEntity(_ data: Data) throws -> Entity {
        var reader = ProtoReader(data)
        var entity = Entity()
        while let field = try reader.next() {
            switch (field.number, field.wireType) {
            case (3, 2): // trip_update
                if let bytes = field.lengthDelimited { entity.tripUpdate = try parseTripUpdate(bytes) }
            case (5, 2): // alert
                if let bytes = field.lengthDelimited { entity.alert = try parseAlert(bytes) }
            default: break
            }
        }
        return entity
    }

    private static func parseTripUpdate(_ data: Data) throws -> TripUpdate {
        var reader = ProtoReader(data)
        var tu = TripUpdate()
        while let field = try reader.next() {
            switch (field.number, field.wireType) {
            case (1, 2): // trip (TripDescriptor)
                if let bytes = field.lengthDelimited {
                    let (id, rel) = try parseTripDescriptor(bytes)
                    tu.tripId = id
                    tu.scheduleRelationship = rel
                }
            case (2, 2): // stop_time_update (repeated)
                if let bytes = field.lengthDelimited {
                    tu.stopTimeUpdates.append(try parseStopTimeUpdate(bytes))
                }
            default: break
            }
        }
        return tu
    }

    private static func parseTripDescriptor(_ data: Data) throws -> (String?, Int?) {
        var reader = ProtoReader(data)
        var tripId: String?
        var rel: Int?
        while let field = try reader.next() {
            switch (field.number, field.wireType) {
            case (1, 2): tripId = field.string
            case (4, 0): rel = field.varint.map { Int(Int64(bitPattern: $0)) }
            default: break
            }
        }
        return (tripId, rel)
    }

    private static func parseStopTimeUpdate(_ data: Data) throws -> StopTimeUpdate {
        var reader = ProtoReader(data)
        var stu = StopTimeUpdate()
        while let field = try reader.next() {
            switch (field.number, field.wireType) {
            case (2, 2): // arrival (StopTimeEvent)
                if let bytes = field.lengthDelimited { stu.arrivalDelay = try parseStopTimeEventDelay(bytes) }
            case (3, 2): // departure (StopTimeEvent)
                if let bytes = field.lengthDelimited { stu.departureDelay = try parseStopTimeEventDelay(bytes) }
            case (4, 2): // stop_id
                stu.stopId = field.string
            case (5, 0): // schedule_relationship
                if let v = field.varint { stu.skipped = Int(v) == 1 }
            default: break
            }
        }
        return stu
    }

    private static func parseStopTimeEventDelay(_ data: Data) throws -> Int? {
        var reader = ProtoReader(data)
        var delay: Int?
        while let field = try reader.next() {
            if field.number == 1, field.wireType == 0, let v = field.varint {
                delay = Int(Int32(truncatingIfNeeded: v))
            }
        }
        return delay
    }

    private static func parseAlert(_ data: Data) throws -> Alert {
        var reader = ProtoReader(data)
        var alert = Alert()
        while let field = try reader.next() {
            switch (field.number, field.wireType) {
            case (5, 2): // informed_entity (EntitySelector)
                if let bytes = field.lengthDelimited, let tripId = try parseEntitySelectorTripId(bytes) {
                    alert.informedTripIds.append(tripId)
                }
            case (10, 2): // header_text (TranslatedString)
                if let bytes = field.lengthDelimited { alert.headerText = try parseTranslatedString(bytes) }
            default: break
            }
        }
        return alert
    }

    private static func parseEntitySelectorTripId(_ data: Data) throws -> String? {
        var reader = ProtoReader(data)
        while let field = try reader.next() {
            if field.number == 4, field.wireType == 2, let bytes = field.lengthDelimited {
                let (id, _) = try parseTripDescriptor(bytes)
                return id
            }
        }
        return nil
    }

    /// Prefere la traduction FR, sinon la premiere.
    private static func parseTranslatedString(_ data: Data) throws -> String? {
        var reader = ProtoReader(data)
        var first: String?
        var french: String?
        while let field = try reader.next() {
            if field.number == 1, field.wireType == 2, let bytes = field.lengthDelimited {
                let (text, lang) = try parseTranslation(bytes)
                if first == nil { first = text }
                if lang == "fr" { french = text }
            }
        }
        return french ?? first
    }

    private static func parseTranslation(_ data: Data) throws -> (String?, String?) {
        var reader = ProtoReader(data)
        var text: String?
        var lang: String?
        while let field = try reader.next() {
            switch (field.number, field.wireType) {
            case (1, 2): text = field.string
            case (2, 2): lang = field.string
            default: break
            }
        }
        return (text, lang)
    }
}

// MARK: - Lecteur de format protobuf (wire format)

struct ProtoReader {
    private let data: [UInt8]
    private var index = 0

    init(_ data: Data) { self.data = [UInt8](data) }

    struct Field {
        let number: Int
        let wireType: Int
        var varint: UInt64?
        var lengthDelimited: Data?
        var string: String? {
            guard let d = lengthDelimited else { return nil }
            return String(data: d, encoding: .utf8)
        }
    }

    enum ProtoError: Error { case truncated }

    mutating func next() throws -> Field? {
        if index >= data.count { return nil }
        let key = try readVarint()
        let number = Int(key >> 3)
        let wireType = Int(key & 0x7)
        switch wireType {
        case 0:
            let v = try readVarint()
            return Field(number: number, wireType: wireType, varint: v, lengthDelimited: nil)
        case 1:
            try skip(8)
            return Field(number: number, wireType: wireType, varint: nil, lengthDelimited: nil)
        case 2:
            let len = Int(try readVarint())
            guard index + len <= data.count else { throw ProtoError.truncated }
            let bytes = Data(data[index..<index + len])
            index += len
            return Field(number: number, wireType: wireType, varint: nil, lengthDelimited: bytes)
        case 5:
            try skip(4)
            return Field(number: number, wireType: wireType, varint: nil, lengthDelimited: nil)
        default:
            // Wire type inconnu : on arrete proprement.
            return nil
        }
    }

    private mutating func readVarint() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            guard index < data.count else { throw ProtoError.truncated }
            let byte = data[index]
            index += 1
            result |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { break }
            shift += 7
            if shift >= 64 { throw ProtoError.truncated }
        }
        return result
    }

    private mutating func skip(_ n: Int) throws {
        guard index + n <= data.count else { throw ProtoError.truncated }
        index += n
    }
}
