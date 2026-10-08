import Foundation

struct FavoriteStop: Identifiable, Codable, Hashable {
    let id: String
    let stopId: String
    let networkId: String
    let stopName: String
    var city: String?
    var networkName: String?   // nom lisible du réseau, optionnel pour compat ascendante
    let addedAt: Date

    static func stableId(networkId: String, stopId: String) -> String {
        "\(networkId)-\(stopId)"
    }

    var stableId: String { Self.stableId(networkId: networkId, stopId: stopId) }

    init(id: String, stopId: String, networkId: String, stopName: String,
         city: String? = nil, networkName: String? = nil, addedAt: Date) {
        self.id = id
        self.stopId = stopId
        self.networkId = networkId
        self.stopName = stopName
        self.city = city
        self.networkName = networkName
        self.addedAt = addedAt
    }

    func normalized() -> FavoriteStop {
        FavoriteStop(
            id: stableId,
            stopId: stopId,
            networkId: networkId,
            stopName: stopName,
            city: city,
            networkName: networkName,
            addedAt: addedAt
        )
    }
}
