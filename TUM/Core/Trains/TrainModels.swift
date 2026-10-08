import Foundation
import SwiftUI

// MARK: - Modeles de donnees SNCF (miroir des JSON generes par scripts/sncf/)

/// Index global des lignes : `sncf_lines.json`
struct SncfLinesIndex: Decodable {
    let generatedAt: String?
    let source: String?
    let totalLines: Int?
    let regions: [String]
    let byRegion: [String: [SncfLineInfo]]
}

/// Entree compacte d'une ligne (dans l'index et dans l'index gares).
struct SncfLineInfo: Decodable, Hashable, Identifiable {
    let h: String          // hash (= id de fichier lines/<h>.json)
    let sn: String         // route_short_name
    let ln: String         // route_long_name
    let type: String       // "TER", "TGV INOUI", ...
    let color: String      // hex sans #
    let textColor: String  // hex sans #
    let region: String?
    let stopsCount: Int?
    let tripsCount: Int?
    let firstStop: String?
    let lastStop: String?

    var id: String { h }

    enum CodingKeys: String, CodingKey {
        case h, sn, ln, type, color, textColor, region, stopsCount, tripsCount, firstStop, lastStop
    }
}

/// Index des gares : `sncf_stations.json`
struct SncfStationsIndex: Decodable {
    let generatedAt: String?
    let names: [String]
    let stations: [String: SncfStationEntry]
}

struct SncfStationEntry: Decodable {
    let name: String
    let lines: [SncfLineInfo]
}

/// Detail d'une ligne : `lines/<hash>.json`
struct SncfLineDetail: Decodable {
    let id: String
    let shortName: String
    let longName: String
    let type: String
    let color: String
    let textColor: String
    let region: String?
    let trips: [SncfTrip]
}

struct SncfTrip: Decodable {
    let id: String
    let headsign: String
    let dir: Int
    let dates: [String]      // YYYYMMDD
    let stops: [SncfStop]
}

struct SncfStop: Decodable, Hashable {
    let n: String            // nom de l'arret
    let a: String?           // arrivee HH:MM (peut depasser 24h)
    let d: String?           // depart HH:MM
}

// MARK: - Modeles d'affichage (resultats calcules)

/// Un depart depuis une gare (onglet "Departs").
struct TrainDeparture: Identifiable, Hashable {
    let id = UUID()
    let time: String          // HH:MM normalise (0-23)
    let lineName: String      // route_short_name
    let lineColor: String
    let lineTextColor: String
    let lineType: String
    let lineHash: String
    let terminus: String
    let headsign: String
    let tripId: String
    let stops: [SncfStop]     // arrets a partir de cette gare (inclus)
    let prevStops: [SncfStop] // arrets avant cette gare

    static func == (lhs: TrainDeparture, rhs: TrainDeparture) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Un trajet direct ou une jambe d'itineraire.
struct TrainLeg: Identifiable, Hashable {
    let id = UUID()
    let departure: String
    let arrival: String
    let duration: String
    let lineName: String
    let lineColor: String
    let lineTextColor: String
    let lineType: String
    let lineHash: String
    let from: String
    let to: String
    let stopsCount: Int
    let stops: [SncfStop]
    let tripId: String
    let headsign: String

    static func == (lhs: TrainLeg, rhs: TrainLeg) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Resultat d'itineraire : direct (1 jambe) ou avec correspondance (2 jambes).
struct TrainItineraryResult: Identifiable, Hashable {
    let id = UUID()
    let kind: Kind
    let departure: String
    let arrival: String
    let duration: String
    let transferStation: String?
    let legs: [TrainLeg]

    enum Kind { case direct, transfer }

    static func == (lhs: TrainItineraryResult, rhs: TrainItineraryResult) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// Arrêts intermédiaires sur un trajet sans changement de train.
    var intermediateStopCount: Int {
        guard kind == .direct, let leg = legs.first else { return 0 }
        return max(0, leg.stops.count - 2)
    }

    /// Train sans changement et sans arrêt intermédiaire.
    var isNonStopDirect: Bool {
        kind == .direct && intermediateStopCount == 0
    }

    /// Direct = 1 train, aucun arrêt entre A et B.
    var isDirectRoute: Bool {
        isNonStopDirect
    }

    /// Libellé sous la ligne : Direct (A→B sans arrêt), X arrêts, ou via gare de corresp.
    var routeLabel: String {
        if let transfer = transferStation {
            return "via \(transfer)"
        }
        let n = intermediateStopCount
        if n == 0 { return "Direct" }
        return n == 1 ? "1 arrêt" : "\(n) arrêts"
    }
}

/// Une gare proposee par l'autocomplete.
struct TrainStationSuggestion: Identifiable, Hashable {
    let id = UUID()
    let name: String
    let lines: [SncfLineInfo]
}

// MARK: - Config visuel par type de train (miroir de TRAIN_TYPE_CONFIG cote web)

enum TrainTypeStyle {
    static func color(for type: String) -> Color {
        switch type {
        case "TER": return trainHexColor("0749FF")
        case "Car TER": return trainHexColor("006600")
        case "Intercités", "Intercites": return trainHexColor("BF005F")
        case "TGV INOUI": return trainHexColor("9B2D86")
        case "Navette", "RER", "Transilien": return trainHexColor("666666")
        default: return trainHexColor("333333")
        }
    }
}

/// Couleur depuis un hex "RRGGBB", avec fallback gris si invalide.
/// (Reutilise l'init failable `Color(hex:)` defini dans Models.swift.)
func trainHexColor(_ hex: String, fallback: Color = Color(.sRGB, white: 0.4, opacity: 1)) -> Color {
    Color(hex: hex) ?? fallback
}
