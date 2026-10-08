import Foundation

// The runner injects the real catalogue and classifier. These fixtures keep
// networking and SwiftUI out of the catalogue's browsing/search contract.
struct BusRoute: Hashable {
    let routeId: String
    let routeShortName: String?
    let routeLongName: String?
    let routeDesc: String?
    let routeType: Int
    var agencyId: String? = nil
    var agencyName: String? = nil
    var displayName: String { routeShortName ?? routeLongName ?? routeId }
}

// EXTRACTED_CATEGORY
enum IDFMTransportSource {
    // EXTRACTED_CLASSIFICATION
}
// EXTRACTED_INDEX

@main private enum IDFMBusCatalogueGroupingRegressionTests {
    private static var checks = 0

    static func main() {
        checkAgenciesAndMissingMetadata()
        checkExactAgencyIdentities()
        checkModesFavoritesAndSearch()
        checkTransportPreviews()
        checkReplacementAndLegacy()
        checkLargeCatalogue()
        print("PASS IDFM bus catalogue: \(checks) checks (alphabetical agencies, exact identities, favorites, destination/agency search, picker compatibility)")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String,
                               file: StaticString = #file, line: UInt = #line) {
        checks += 1
        if !condition() { fatalError(message, file: file, line: line) }
    }

    private static func route(_ id: String, _ number: String?, name: String = "Gare ↔ Mairie",
                              type: Int = 3, description: String? = nil, agency: String? = "RATP",
                              agencyName: String? = nil) -> BusRoute {
        BusRoute(routeId: "IDFM:\(id)", routeShortName: number, routeLongName: name,
                 routeDesc: description, routeType: type, agencyId: agency, agencyName: agencyName)
    }

    private static func flattened(_ sections: [LinesRouteSection]) -> [BusRoute] { sections.flatMap(\.routes) }

    private static func checkAgenciesAndMissingMetadata() {
        // IDs deliberately disagree with alphabetical names: human names drive
        // presentation while the exact GTFS associations still drive identity.
        let agencyIds: [String?] = ["OP:900", "OP:700", "OP:400", "OP:800", "OP:200", "OP:100", "OP:300",
                                    "OP:300", "OP:300", "OP:300", "OP:050", nil, "", " \n\t "]
        let agencyNames: [String?] = ["Zulu", "RATP", " Étoile \n", "Bravo", "alpha", "Alpha", "RATP",
                                      nil, "Later inconsistent name", "", nil, nil, nil, nil]
        let labels: [String?] = ["39", "N31", "TàD 3209", "TVM", "39", "39", "39",
                                 "N140", "Tzen1", nil, "17", "9", "N31", "TàD"]
        let routes = agencyIds.indices.map {
            route("AGENCY:\($0)", labels[$0], agency: agencyIds[$0], agencyName: agencyNames[$0])
        }
        let index = LinesCatalogueIndex(routes: routes, isIDFM: true)
        expect(index.busGroups.map(\.id) == ["agency:OP:100", "agency:OP:200", "agency:OP:800", "agency:OP:400",
                                           "agency:OP:300", "agency:OP:700", "agency:OP:900", "agency:OP:050", "unassigned"],
               "Agencies sort by French alphabetical human names, exact IDs break ties, and missing names come last")
        expect(index.busGroups.map(\.title) == ["Alpha", "alpha", "Bravo", "Étoile", "RATP", "RATP", "Zulu",
                                               "Agence non renseignée", "Agence non renseignée"],
               "Cards display trimmed agency names rather than technical agency IDs")
        expect(index.transportCounts[.bus] == routes.count, "Every bus identity counts, including missing display labels")
        expect(index.busGroups.reduce(0) { $0 + $1.count } == routes.count, "Group counts cover the whole bus catalogue")

        var visited: [BusRoute] = []
        for group in index.busGroups {
            let actual = flattened(index.sections(search: "", selectedCategory: .bus, busGroupId: group.id))
            let expected = routes.filter { item in
                guard let agencyId = item.agencyId, !agencyId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return group.id == "unassigned"
                }
                return group.id == "agency:" + agencyId
            }
            expect(actual == expected, "Agency \(group.id) preserves its exact routes and input ordering")
            expect(actual.count == group.count, "Agency \(group.id) count describes its displayed routes")
            visited += actual
        }
        expect(Set(visited) == Set(routes) && visited.count == routes.count, "Each route is reachable exactly once across agencies")
        expect(flattened(index.sections(search: "", selectedCategory: .bus, busGroupId: "agency:OP:300")) == Array(routes[6...9]),
               "Numbered, named, Noctilien and nameless buses stay together when their GTFS agency matches")
        expect(index.sections(search: "", selectedCategory: .bus, busGroupId: "obsolete-group").isEmpty,
               "An obsolete agency does not accidentally expose an unrelated group")
        let all = flattened(index.sections(search: "", selectedCategory: .bus))
        expect(all == routes, "The default remains the complete catalogue for existing consumers")
        expect(flattened(index.sections(search: "", selectedCategory: .bus, busGroupId: "all")) == all,
               "The explicit all-buses choice is equivalent to the old ungrouped behavior")
        expect(flattened(index.sections(search: " \n ", selectedCategory: .bus, busGroupId: "agency:OP:300")) == Array(routes[6...9]),
               "Whitespace-only search still browses the selected agency")

        let initiallyMissing = route("MIXED:1", "1", agency: "OP:MIXED", agencyName: " \n ")
        let firstName = route("MIXED:2", "2", agency: "OP:MIXED", agencyName: "  Vallée de Chevreuse ")
        let differentName = route("MIXED:3", "3", agency: "OP:MIXED", agencyName: "Changed name")
        let mixed = LinesCatalogueIndex(routes: [initiallyMissing, firstName, differentName], isIDFM: true)
        expect(mixed.busGroups.count == 1 && mixed.busGroups.first?.count == 3,
               "Inconsistent or temporarily missing names cannot split one exact agency identity")
        expect(mixed.busGroups.first?.title == "Vallée de Chevreuse",
               "The first nonempty available name replaces missing metadata and remains stable afterward")
        let blank = LinesCatalogueIndex(routes: [initiallyMissing], isIDFM: true)
        expect(blank.busGroups.first?.title == "Agence non renseignée", "Blank names never expose a technical ID as a label")
    }

    private static func checkExactAgencyIdentities() {
        let agencyIds = ["all", "unassigned", "agency:RATP", "RATP", " RATP ", "Étoile", "Etoile", "etoile"]
        let routes = agencyIds.enumerated().map {
            route("EXACT:\($0.offset)", "39", agency: $0.element, agencyName: "Même opérateur")
        }
        let missing = route("EXACT:MISSING", "39", agency: nil)
        let index = LinesCatalogueIndex(routes: routes + [missing], isIDFM: true)
        expect(index.busGroups.count == agencyIds.count + 1, "Raw agency IDs remain distinct even when all human names are equal")
        expect(index.busGroups.last?.id == "unassigned", "The missing-metadata group stays last even with a real agency named unassigned")
        for (offset, agencyId) in agencyIds.enumerated() {
            let groupId = "agency:" + agencyId
            expect(index.busGroups.first { $0.id == groupId }?.title == "Même opérateur", "Human names never replace the agency's exact identity")
            expect(flattened(index.sections(search: "", selectedCategory: .bus, busGroupId: groupId)) == [routes[offset]],
                   "Exact agency group \(groupId) must not leak or merge another agency")
        }
        expect(flattened(index.sections(search: "", selectedCategory: .bus, busGroupId: "unassigned")) == [missing],
               "The fallback cannot capture a real agency with the same printed ID")
        expect(flattened(index.sections(search: "", selectedCategory: .bus, busGroupId: "all")) == routes + [missing],
               "The all-buses action is distinct from the agency whose ID is all")
        expect(index.busGroups.dropLast().map(\.id) == agencyIds.sorted().map { "agency:" + $0 },
               "Identical human names use deterministic exact-ID order")

        let accentNames = [("OP:3", "Étoile"), ("OP:1", "etoile"), ("OP:2", "Etoile")]
        let accentIndex = LinesCatalogueIndex(routes: accentNames.enumerated().map {
            route("ACCENT:\($0.offset)", "39", agency: $0.element.0, agencyName: $0.element.1)
        }, isIDFM: true)
        expect(accentIndex.busGroups.map(\.id) == ["agency:OP:1", "agency:OP:2", "agency:OP:3"],
               "Names differing only in case or accents sort by exact ID instead of visible spelling")
        let nameless = LinesCatalogueIndex(routes: [route("NO:2", "2", agency: "OP:2"),
                                                    route("NO:1", "1", agency: "OP:1")], isIDFM: true)
        expect(nameless.busGroups.count == 2 && nameless.busGroups.allSatisfy { $0.title == "Agence non renseignée" },
               "Two nameless agencies remain separate and neither technical identifier leaks into the label")
    }

    private static func checkModesFavoritesAndSearch() {
        let metro = route("METRO:39", "39", name: "Château ↔ Gare", type: 1, agency: "METRO:OP", agencyName: "Métro opérateur")
        let rer = route("C01742", "A", name: "Saint-Germain ↔ Boissy", type: 2)
        let train = route("C01737", "J", name: "Paris ↔ Mantes", type: 2)
        let tram = route("TRAM:1", "T1", type: 0)
        let bus = route("BUS:39:A", "39", name: "École de la République ↔ Gare", description: "Service urbain")
        let duplicate = route("BUS:39:B", "39", name: "Village ↔ Mairie")
        let distant = route("BUS:4001", "4001", name: "École ↔ Hôpital", agency: "IDFM:702", agencyName: "Île de France Ouest")
        let night = route("BUS:N31", "N31", name: "Gare ↔ Aéroport", agency: "IDFM:701", agencyName: "Noctilien opérateur")
        let named = route("BUS:TAD", "TàD", name: "Vexin ↔ École", agency: nil)
        let cable = route("CABLE:1", "C1", type: 6)
        let routes = [metro, rer, train, tram, bus, duplicate, distant, night, named, cable]
        let index = LinesCatalogueIndex(routes: routes, isIDFM: true)
        let favorites: Set<String> = [metro.routeId, duplicate.routeId, distant.routeId, "IDFM:REMOVED"]
        expect(index.transportCategories == [.metro, .rer, .transilien, .tram, .bus, .other], "Directory follows the established mode order")
        expect(index.transportCounts == [.metro: 1, .rer: 1, .transilien: 1, .tram: 1, .bus: 5, .other: 1],
               "Mode counts classify by actual identity/type, never by matching printed numbers")
        expect(index.busGroups.reduce(0) { $0 + $1.count } == 5, "Other transport modes never appear in agency counts")
        expect(!index.busGroups.contains { $0.title == "Métro opérateur" }, "Rail-only agencies never enter the bus directory")
        let scoped = index.sections(search: "", selectedCategory: .bus, favoriteRouteIds: favorites, busGroupId: "agency:RATP")
        expect(scoped.map(\.id) == ["favorites-bus", "lines-bus"], "Favorites keep their section within an agency")
        expect(flattened(scoped) == [duplicate, bus], "Same-number buses keep exact identities; off-agency and metro favorites stay out")
        expect(flattened(scoped).filter { $0.routeId == duplicate.routeId }.count == 1, "A favorite is rendered once")

        let search = flattened(index.sections(search: "  ECOLE \n", selectedCategory: .bus, favoriteRouteIds: favorites, busGroupId: "agency:RATP"))
        expect(search == [distant, bus, named], "Destination search ignores the open agency, preserving accents and favorite ordering")
        expect(flattened(index.sections(search: "N31", selectedCategory: .bus, busGroupId: "agency:RATP")) == [night],
               "A bus in another agency can be found by number immediately")
        expect(flattened(index.sections(search: "  ILE DE FRANCE OUEST ", selectedCategory: .bus, busGroupId: "agency:RATP")) == [distant],
               "Human agency names are searchable without accents outside the currently open group")
        expect(flattened(index.sections(search: "IDFM:702", selectedCategory: .bus, busGroupId: "agency:RATP")) == [distant],
               "Exact technical agency IDs remain searchable for diagnostics without becoming visible titles")
        expect(flattened(index.sections(search: "RATP", selectedCategory: nil)) == [bus, duplicate],
               "Global agency search finds buses without changing rail search semantics")
        expect(index.sections(search: "metro operateur", selectedCategory: nil).isEmpty,
               "The agency search extension applies only to bus lines")
        expect(flattened(index.sections(search: "urbain", selectedCategory: .bus, busGroupId: "unassigned")) == [bus],
               "Route descriptions remain searchable")
        expect(flattened(index.sections(search: "chateau", selectedCategory: nil, busGroupId: "agency:RATP")) == [metro],
               "Global search is not restricted by a previously selected bus agency")
        expect(flattened(index.sections(search: "", selectedCategory: .metro, favoriteRouteIds: favorites, busGroupId: "agency:RATP")) == [metro],
               "A bus agency value must not hide another selected mode")
        expect(flattened(index.sections(search: "", selectedCategory: nil, busGroupId: "agency:RATP")) == routes,
               "The global catalogue contract ignores bus agency state")
        expect(index.sections(search: "missing", selectedCategory: .bus, busGroupId: "agency:RATP").isEmpty,
               "Empty search results remain empty instead of falling back to an agency")

        let picker = index.sections(search: "", selectedCategory: nil, favoriteRouteIds: favorites, groupingFavorites: false)
        expect(flattened(picker) == routes && !picker.contains { $0.id.hasPrefix("favorites") },
               "The existing favorite-trip picker remains complete without adopting the new directory")
        let plainScoped = index.sections(search: "", selectedCategory: .bus, favoriteRouteIds: favorites,
                                         groupingFavorites: false, busGroupId: "agency:RATP")
        expect(flattened(plainScoped) == [bus, duplicate], "Disabling favorite grouping preserves original route order")
        expect(flattened(scoped).first?.routeLongName == "Village ↔ Mairie", "Browsing leaves destinations unchanged")
    }

    private static func checkTransportPreviews() {
        let metro = (0..<4).map { route("PREVIEW:METRO:\($0)", "\($0 + 1)", type: 1) }
        let bus = (0..<5).map { route("PREVIEW:BUS:\($0)", "39", name: "Destination \($0)") }
        let rer = [route("C01742", "A", type: 2)]
        let other = [route("PREVIEW:CABLE", "C1", type: 6)]
        var input = [metro[0], bus[0], rer[0], bus[1], metro[1], other[0], bus[2], metro[2], bus[3], metro[3], bus[4]]
        let index = LinesCatalogueIndex(routes: input, isIDFM: true)
        expect(Set(index.transportPreviews.keys) == Set(index.transportCategories), "Mode previews only cover available transport categories")
        expect(index.transportPreviews[.metro] == Array(metro.prefix(3)), "Metro previews retain the first three provider-ordered identities")
        expect(index.transportPreviews[.bus] == Array(bus.prefix(3)), "Repeated bus numbers remain distinct exact identities in previews")
        expect(index.transportPreviews[.rer] == rer && index.transportPreviews[.other] == other,
               "Short categories show all available identities without fabricating a third preview")
        expect(index.transportPreviews[.tram] == nil, "Absent modes have no stale preview badges")
        input.removeAll()
        expect(index.transportPreviews[.bus] == Array(bus.prefix(3)), "Mode previews are an immutable snapshot independent of the input array")
        let replaced = LinesCatalogueIndex(routes: [bus[4]], isIDFM: true)
        expect(replaced.transportPreviews.count == 1 && replaced.transportPreviews[.bus] == [bus[4]],
               "A replacement catalogue rebuilds previews and removes obsolete transport modes")
        _ = index.sections(search: "Destination 4", selectedCategory: .bus, favoriteRouteIds: [bus[4].routeId])
        expect(index.transportPreviews[.bus] == Array(bus.prefix(3)), "Searching and favorite grouping cannot mutate overview previews")
    }

    private static func checkReplacementAndLegacy() {
        let bus = route("BUS:1000", "1000", name: "Old terminus", agency: "Alpha", agencyName: "Ancien opérateur")
        let updated = route("BUS:1000", "1000", name: "New terminus", agency: "Bravo", agencyName: "Nouvel opérateur")
        let obsolete = route("BUS:N31", "N31", agency: "Zulu", agencyName: "Zulu")
        let old = LinesCatalogueIndex(routes: [bus, obsolete], isIDFM: true)
        let replacement = LinesCatalogueIndex(routes: [updated], isIDFM: true)
        expect(old.busGroups.map(\.id) == ["agency:Alpha", "agency:Zulu"], "Fixture has old agencies to invalidate")
        expect(replacement.busGroups.map(\.id) == ["agency:Bravo"] && replacement.transportCounts[.bus] == 1,
               "Replacing the snapshot reflects agency reassignment and removes stale agencies/counts")
        let refreshed = flattened(replacement.sections(search: "", selectedCategory: .bus,
                                                       favoriteRouteIds: [bus.routeId, obsolete.routeId], busGroupId: "agency:Bravo"))
        expect(refreshed == [updated], "An exact favorite survives agency reassignment with its current destination")
        let empty = LinesCatalogueIndex(routes: [], isIDFM: true)
        expect(empty.busGroups.isEmpty && empty.transportCounts.isEmpty && empty.transportCategories.isEmpty && empty.transportPreviews.isEmpty,
               "An empty catalogue has no ghost directory entries")
        expect(empty.sections(search: "", selectedCategory: .bus, busGroupId: "all").isEmpty, "An empty catalogue does not synthesize routes")

        let metro = route("OTHER:METRO", "1", type: 1)
        let legacy = LinesCatalogueIndex(routes: [metro, bus], isIDFM: false)
        expect(legacy.busGroups.isEmpty && legacy.transportCounts.isEmpty && legacy.transportCategories.isEmpty && legacy.transportPreviews.isEmpty,
               "The IDFM directory does not alter another network")
        expect(flattened(legacy.sections(search: "", selectedCategory: .bus, favoriteRouteIds: [bus.routeId], busGroupId: "agency:Zulu")) == [bus, metro],
               "Legacy network ordering and favorite grouping are unchanged even with unused IDFM filter values")
        expect(legacy.sections(search: "Alpha", selectedCategory: nil).isEmpty,
               "The IDFM agency search extension does not alter another network")
    }

    private static func checkLargeCatalogue() {
        // Close to the real regional catalogue: repeated printed names and a
        // large set of agencies. No device-dependent time assertion.
        let busCount = 1967
        let buses = (0..<busCount).map { index in
            let label = index % 19 == 0 ? "TàD" : (index % 23 == 0 ? "N31" : "\(index % 9000)")
            let agency = index % 73 == 0 ? nil : String(format: "IDFM:%03d", index % 84)
            let agencyName = agency == nil ? nil : String(format: "Opérateur %03d", index % 84)
            return route("REGIONAL:\(index)", label, name: "Gare \(index) ↔ Destination \(index)", agency: agency, agencyName: agencyName)
        }
        let metros = (0..<16).map { route("METRO:\($0)", "\($0 + 1)", type: 1) }
        let start = Date()
        let index = LinesCatalogueIndex(routes: metros + buses, isIDFM: true)
        let buildMS = Date().timeIntervalSince(start) * 1000
        let groupStart = Date()
        let favorites = Set(buses.enumerated().filter { $0.offset % 37 == 0 }.map { $0.element.routeId })
        var seen: [String: Int] = [:]
        for group in index.busGroups {
            let routes = flattened(index.sections(search: "", selectedCategory: .bus, favoriteRouteIds: favorites, busGroupId: group.id))
            expect(routes.count == group.count, "Large catalogue agency \(group.id) matches its published count")
            for item in routes { seen[item.routeId, default: 0] += 1 }
        }
        expect(seen.count == busCount && seen.values.allSatisfy { $0 == 1 }, "All 1,967 bus identities occur once across the directory")
        expect(index.busGroups.reduce(0) { $0 + $1.count } == busCount, "Large catalogue overview count is exact")
        let target = buses[1701]
        let found = flattened(index.sections(search: target.routeLongName!, selectedCategory: .bus, busGroupId: "unassigned"))
        expect(found == [target], "A destination remains directly searchable without scrolling or choosing its agency")
        print(String(format: "Catalogue fixture: %d routes, build %.1f ms, browse all agencies %.1f ms", metros.count + buses.count,
                     buildMS, Date().timeIntervalSince(groupStart) * 1000))
    }
}
