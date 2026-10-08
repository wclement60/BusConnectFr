import Foundation

@main
struct GTFSStopCityRegressionTests {
    static func main() throws {
        var checks = 0
        func check(_ condition: Bool, _ message: String) {
            checks += 1
            precondition(condition, message)
        }
        func stop(_ id: String, _ name: String, city: String? = nil,
                  desc: String? = nil, published: Bool = true) -> StopTimeEntry {
            StopTimeEntry(stopId: id, arrivalTime: "10:00:00", departureTime: "10:00:00", stopSequence: 1,
                stops: StopInfo(stopId: id, stopName: name, city: city, stopDesc: desc,
                    stopLat: 48.8, stopLon: 2.3, stopDescIsCity: published ? false : nil))
        }
        func map(_ id: String, _ name: String, city: String? = nil,
                 published: Bool = true) -> MapStopItem {
            MapStopItem(stopId: id, stopName: name, city: city, stopLat: 48.8, stopLon: 2.3,
                        stopSequence: 1, cityIsExplicit: published ? true : nil)
        }

        let published = [stop("1", "Gare", city: " Paris "),
                         stop("2", "Pont de Neuilly - Avenue", desc: "Quai direction est"),
                         stop("3", "Vincennes", city: "Vincennes")]
        check(TimetableStopCity.directCity(for: published[0]) == "Paris", "Explicit city is trimmed")
        check(TimetableStopCity.directCity(for: published[1]) == nil, "Stop name and platform description cannot invent a published city")
        check(TimetableStopCity.directCity(for: published[2]) == "Vincennes", "A real municipality equal to the stop name remains valid")
        check(TimetableStopCity.propagated(for: published) == [0: "Paris", 2: "Vincennes"], "Published timelines retain gaps between distinct cities")
        check(TimetableStopCity.label(for: published[1], at: 1, in: published) == nil, "Timeline label cannot borrow the preceding city")
        check(TimetableStopCity.directCity(for: stop("blank", "Paris - Quai", city: " \n", desc: "Rennes")) == nil, "Blank city cannot activate name or description fallback")
        check(TimetableStopCity.propagated(for: [published[0], stop("legacy", "Gare", published: false)]).count == 1,
              "Published city cannot leak into a following legacy gap")
        check(TimetableStopCity.propagated(for: [stop("legacy", "Gare", city: "Rennes", published: false), published[1], stop("gap", "Gare", published: false)]) == [0: "Rennes"],
              "A published unknown city resets legacy propagation")

        let legacy = [stop("l1", "Gare", desc: "Rennes", published: false),
                      stop("l2", "République", published: false),
                      stop("l3", "Vannes - Mairie", published: false)]
        check(TimetableStopCity.directCity(for: legacy[0]) == "Rennes", "Legacy descriptions retain their existing interpretation")
        check(TimetableStopCity.directCity(for: legacy[2]) == "Vannes", "Legacy stop-prefix interpretation remains")
        check(TimetableStopCity.propagated(for: legacy) == [0: "Rennes", 1: "Rennes", 2: "Vannes"], "Legacy propagation is unchanged")

        let mapped = [map("1", "Gare", city: "Paris"), map("2", "Pont de Neuilly - Avenue"), map("3", "Vincennes", city: "Vincennes")]
        check(TimetableStopCity.propagated(for: mapped) == [0: "Paris", 2: "Vincennes"], "Published map preserves city gaps")
        check(TimetableStopCity.directCity(for: mapped[1]) == nil, "Map stop names do not invent a municipality")
        check(TimetableStopCity.directCity(for: mapped[2]) == "Vincennes", "Map city may equal the stop name")
        check(TimetableStopCity.directCity(for: map("blank", "Paris - Quai", city: " \n")) == nil, "Map blank explicit city remains unknown")
        check(TimetableStopCity.label(for: mapped[1], in: mapped) == nil, "Map label cannot borrow a city")
        check(TimetableStopCity.label(for: mapped[1], stopTimes: published, tripStops: mapped) == nil, "Timeline and map lookup preserve unknown municipality")
        check(TimetableStopCity.label(for: mapped[2], stopTimes: published, tripStops: mapped) == "Vincennes", "Combined lookup retains explicit municipality")
        check(TimetableStopCity.label(for: map("absent", "Paris - Quai"), in: mapped) == nil, "Unlisted published map stop has no inferred city")
        check(TimetableStopCity.propagated(for: [map("a", "Gare", city: "Paris"), map("b", "Quai", published: false)]) == [0: "Paris"],
              "Published map city cannot leak into a following legacy gap")
        let legacyMap = [map("a", "Rennes - Gare", published: false), map("b", "Quai", published: false)]
        check(TimetableStopCity.propagated(for: legacyMap) == [0: "Rennes", 1: "Rennes"], "Legacy map inference and propagation remain intact")

        check(TimetableStopCity.displayStopName("Paris - Gare", city: nil) == "Paris - Gare", "Unknown municipality never strips the producer stop name")
        check(TimetableStopCity.displayStopName("Vincennes - Mairie", city: "Vincennes") == "Mairie", "Known exact city prefix can still be removed for display")
        let unknownSearch = InteractivePlanSearchResult.parsedDisplay(stopName: "Pont de Neuilly - Avenue", city: nil, allowNameInference: false)
        check(unknownSearch.name == "Pont de Neuilly - Avenue" && unknownSearch.city == nil, "Published search and stop footer never infer a municipality from the stop name")
        let knownSearch = InteractivePlanSearchResult.parsedDisplay(stopName: "Vincennes - Mairie", city: "Vincennes", allowNameInference: false)
        check(knownSearch.name == "Mairie" && knownSearch.city == "Vincennes", "Published search preserves its explicit city and normal display")
        let sameName = InteractivePlanSearchResult.parsedDisplay(stopName: "Vincennes", city: "Vincennes", allowNameInference: false)
        check(sameName.city == "Vincennes", "A city equal to the stop name stays explicit in search")
        let oldStopJSON = #"{"stopId":"old","networkId":"OLD","stopName":"Gare","stopLat":48.8,"stopLon":2.3}"#
        let oldStop = try JSONDecoder().decode(BusStop.self, from: Data(oldStopJSON.utf8))
        let oldMapStop = try JSONDecoder().decode(NetworkMapStop.self, from: Data(oldStopJSON.utf8))
        check(oldStop.city == nil && oldMapStop.city == nil, "Existing cached/SQL stop models decode without the new city field")
        let explicitJSON = oldStopJSON.dropLast() + #", "city":"Paris"}"#
        let decodedStop = try JSONDecoder().decode(BusStop.self, from: Data(explicitJSON.utf8))
        let decodedMap = try JSONDecoder().decode(NetworkMapStop.self, from: Data(explicitJSON.utf8))
        check(decodedStop.city == "Paris" && decodedMap.city == "Paris", "Optional city survives model decoding")
        let vehicleRows = [VehicleStopRow(sequence: 0, stopId: "IDFM:stop", stopName: "Pont de Neuilly - Avenue", stopDesc: nil,
                                          city: nil, lat: 48.8, lon: 2.3, scheduledTime: "10:00:00")]
        var vehicleMap = VehicleCityHarness(selectedVehicle: nil)
        check(vehicleMap.mapStopsFromVehicleRows(vehicleRows).first?.cityIsExplicit == nil, "An absent selected vehicle preserves unknown city provenance")
        vehicleMap.selectedVehicle = .init(vehicle: .init(networkId: nil))
        check(vehicleMap.mapStopsFromVehicleRows(vehicleRows).first?.cityIsExplicit == nil, "An unknown vehicle network must not be forced into a source")
        vehicleMap.selectedVehicle = .init(vehicle: .init(networkId: "IDFM"))
        let publishedVehicleMap = vehicleMap.mapStopsFromVehicleRows(vehicleRows)
        check(publishedVehicleMap.first?.cityIsExplicit == true && TimetableStopCity.directCity(for: publishedVehicleMap[0]) == nil,
              "Published vehicle map forbids city inference even when the vehicle has no municipality")
        vehicleMap.selectedVehicle = .init(vehicle: .init(networkId: "LEGACY"))
        check(vehicleMap.mapStopsFromVehicleRows(vehicleRows).first?.cityIsExplicit == false, "A known legacy vehicle retains legacy city behavior")
        print("GTFSStopCityRegressionTests: \(checks) checks passed")
    }
}
