import WidgetKit
import SwiftUI

struct FavoriteStopTimelineProvider: AppIntentTimelineProvider {
    typealias Entry = FavoriteStopEntry
    typealias Intent = FavoriteStopWidgetConfig

    func placeholder(in context: Context) -> FavoriteStopEntry {
        FavoriteStopEntry(
            date: .now,
            stopName: "Mon arrêt",
            city: nil,
            networkId: nil,
            networkLogoURL: nil,
            departures: sampleDepartures,
            isConfigured: true,
            isLoading: false
        )
    }

    func snapshot(for configuration: FavoriteStopWidgetConfig, in context: Context) async -> FavoriteStopEntry {
        if context.isPreview {
            guard let stop = FavoriteStopWidgetResolver.resolve(from: configuration) else {
                return unconfiguredEntry
            }
            return FavoriteStopEntry(
                date: .now,
                stopName: stop.stopName,
                city: stop.city,
                networkId: stop.networkId,
                networkLogoURL: WidgetLogoResolver.networkLogoURL(for: stop.networkId),
                departures: sampleDepartures,
                isConfigured: true,
                isLoading: false
            )
        }
        return (await makeEntriesWithTimeout(for: configuration)).first ?? unconfiguredEntry
    }

    func timeline(for configuration: FavoriteStopWidgetConfig, in context: Context) async -> Timeline<FavoriteStopEntry> {
        WidgetLogger.log("timeline() called — label: \(configuration.stopLabel ?? "nil")")
        let entries = await makeEntriesWithTimeout(for: configuration)
        if entries.isEmpty {
            WidgetLogger.log("timeline() → 0 entries → unconfigured fallback")
            return Timeline(entries: [unconfiguredEntry], policy: .after(Date().addingTimeInterval(60)))
        }
        WidgetLogger.log("timeline() → \(entries.count) entries, \(entries.first?.departures.count ?? 0) departures in first")
        let now = Date()
        let isIDFM = entries.first?.networkId.map(IDFMTransportSource.matches) == true
        let nextFetch: Date
        if isIDFM {
            let expiry = entries.first?.departures.compactMap(\.realtimeValidUntil).min()
            // WidgetKit decides the actual refresh time; expired entries already
            // hide the predictions even if the OS postpones this request.
            nextFetch = max(now.addingTimeInterval(15), expiry ?? now.addingTimeInterval(60))
        } else {
            nextFetch = now.addingTimeInterval(3 * 60)
        }
        return Timeline(entries: entries, policy: .after(nextFetch))
    }

    // MARK: - Private

    private var unconfiguredEntry: FavoriteStopEntry {
        FavoriteStopEntry(date: .now, stopName: "", city: nil, networkId: nil,
                          networkLogoURL: nil, departures: [], isConfigured: false, isLoading: false)
    }

    private var sampleDepartures: [WidgetDeparture] {
        let ref = Date().addingTimeInterval(4 * 60)
        return [
            WidgetDeparture(networkId: "demo", tripId: "1", lineName: "L1", direction: "Centre-ville", routeColorHex: "E30613",
                            timeDisplay: .minutes(4), sortKey: 0, delayMinutes: 0, isOnTime: true,
                            effectiveDate: ref, clockString: "12:45"),
            WidgetDeparture(networkId: "demo", tripId: "2", lineName: "L2", direction: "Université", routeColorHex: "009FE3",
                            timeDisplay: .minutes(12), sortKey: 1, delayMinutes: 0, isOnTime: false,
                            effectiveDate: ref.addingTimeInterval(8 * 60), clockString: "12:53")
        ]
    }

    /// Wraps makeEntries with a 25-second timeout so the widget never gets killed
    /// by the system before returning entries. Shows a "loading" fallback on timeout.
    private func makeEntriesWithTimeout(for configuration: FavoriteStopWidgetConfig) async -> [FavoriteStopEntry] {
        await withTaskGroup(of: [FavoriteStopEntry]?.self) { group in
            group.addTask {
                await makeEntries(for: configuration)
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                return nil
            }
            for await result in group {
                group.cancelAll()
                if let entries = result {
                    return entries
                }
                WidgetLogger.log("⚠️ TIMEOUT 25s — makeEntries n'a pas répondu")
                guard let stop = FavoriteStopWidgetResolver.resolve(from: configuration) else {
                    return []
                }
                let deepLink = Self.makeDeepLink(for: stop)
                return [FavoriteStopEntry(
                    date: .now,
                    stopName: stop.stopName,
                    city: stop.city,
                    networkId: stop.networkId,
                    networkLogoURL: WidgetLogoResolver.networkLogoURL(for: stop.networkId),
                    departures: [],
                    isConfigured: true,
                    isLoading: false,
                    statusMessage: "Chargement en cours…",
                    deepLink: deepLink
                )]
            }
            return []
        }
    }

    private func makeEntries(for configuration: FavoriteStopWidgetConfig) async -> [FavoriteStopEntry] {
        let favCount = SharedFavoritesStorage.load().count
        WidgetLogger.log("makeEntries() — favoris en App Group: \(favCount)")

        if let denial = WidgetAccessGate.currentDenial() {
            WidgetLogger.log("⛔ accès refusé — \(denial.rawValue)")
            return [accessDeniedEntry(denial, configuration: configuration)]
        }

        guard let stop = FavoriteStopWidgetResolver.resolve(from: configuration) else {
            WidgetLogger.log("❌ resolve() → nil (label: \(configuration.stopLabel ?? "nil"))")
            return []
        }
        WidgetLogger.log("✅ resolve() → \(stop.stopName) (\(stop.networkId)/\(stop.stopId))")

        WidgetLogger.log("fetchDeparturesWithHub start…")
        let fetchResult = await WidgetScheduleFetcher.fetchDeparturesWithHub(
            networkId: stop.networkId,
            stopId: stop.stopId,
            stopName: stop.stopName,
            limit: 10
        )
        WidgetLogger.log("fetchDeparturesWithHub done → \(fetchResult.departures.count) départs, hub: \(fetchResult.hubNetworkIds)")
        let now = Date()
        let allDepartures = fetchResult.departures
        let hubNetworkIds = fetchResult.hubNetworkIds
        let isMultiNetwork = hubNetworkIds.count > 1
            || Set(allDepartures.map(\.networkId)).count > 1
        let sortedHubNetworkIds = Self.sortedNetworkIds(Array(hubNetworkIds.isEmpty ? [stop.networkId] : hubNetworkIds))
        // Résout + warm cache disque App Group (logo_url Supabase) pour l’affichage.
        for netId in sortedHubNetworkIds {
            _ = WidgetLogoResolver.networkLogoURL(for: netId)
            _ = WidgetLogoResolver.networkLogoImage(for: netId, maxPointSize: 22, displayScale: 3)
        }
        let logoURL = isMultiNetwork ? nil : WidgetLogoResolver.networkLogoURL(for: stop.networkId)
        let deepLink = Self.makeDeepLink(for: stop)
        // Ne PAS embarquer de PNG dans les entries : WidgetKit archive toute la timeline.
        // Sur device, des Data logos × 15 entries font échouer l'archive → placeholder.
        // Les logos sont chargés à l'affichage via WidgetLogoResolver (App Group / Supabase).

        WidgetLogger.log("build entries… (hub: \(sortedHubNetworkIds))")
        var entries: [FavoriteStopEntry] = []
        let hadDeparturesAtFetch = !allDepartures.isEmpty
        let hasNonServed = allDepartures.contains { dep in
            if case .cancelled = dep.timeDisplay { return true }
            if case .skipped = dep.timeDisplay { return true }
            return false
        }
        // Alternance horaire barré ↔ raison : entries toutes les 2 s (WidgetKit).
        let step: TimeInterval = hasNonServed ? 2.0 : 60
        let entryCount = hasNonServed ? 150 : 15 // ~5 min d'alternance
        var entryDates = (0..<entryCount).map { now.addingTimeInterval(Double($0) * step) }
        // End PRIM indicators exactly when they expire, even between minute entries.
        entryDates += allDepartures.compactMap(\.realtimeValidUntil).filter { $0 > now }
        for (offset, entryDate) in Array(Set(entryDates)).sorted().enumerated() {
            let filtered = allDepartures.compactMap { $0.recomputed(at: entryDate) }.prefix(10)
            let statusMessage = fetchResult.statusMessage ?? Self.statusMessage(
                for: entryDate,
                hadDeparturesAtFetch: hadDeparturesAtFetch,
                visibleCount: filtered.count
            )
            entries.append(FavoriteStopEntry(
                date: entryDate,
                stopName: stop.stopName,
                city: stop.city,
                networkId: stop.networkId,
                networkLogoURL: logoURL,
                departures: Array(filtered),
                isConfigured: true,
                isLoading: false,
                isMultiNetwork: isMultiNetwork,
                hubNetworkIds: sortedHubNetworkIds,
                networkLogoData: [:],
                statusMessage: statusMessage,
                deepLink: deepLink,
                showNonServedReason: hasNonServed && (offset % 2 == 1)
            ))
        }
        WidgetLogger.log("makeEntries OK → \(entries.count) entries, \(entries.first?.departures.count ?? 0) départs, nonServed=\(hasNonServed)")
        return entries
    }

    private func accessDeniedEntry(
        _ denial: WidgetAccessDenial,
        configuration: FavoriteStopWidgetConfig
    ) -> FavoriteStopEntry {
        let stop = FavoriteStopWidgetResolver.resolve(from: configuration)
        let deepLink: URL? = {
            var comps = URLComponents()
            comps.scheme = "busconnect"
            comps.host = denial == .notAuthenticated ? "auth" : "connectplus"
            return comps.url
        }()
        return FavoriteStopEntry(
            date: .now,
            stopName: stop?.stopName ?? "",
            city: stop?.city,
            networkId: stop?.networkId,
            networkLogoURL: stop.flatMap { WidgetLogoResolver.networkLogoURL(for: $0.networkId) },
            departures: [],
            isConfigured: stop != nil,
            isLoading: false,
            statusMessage: denial.title,
            deepLink: deepLink,
            accessDenial: denial
        )
    }

    private static func statusMessage(
        for date: Date,
        hadDeparturesAtFetch: Bool,
        visibleCount: Int
    ) -> String? {
        guard visibleCount == 0 else { return nil }
        if !hadDeparturesAtFetch {
            return Calendar.current.isDateInToday(date)
                ? "Pas de passage prévu aujourd'hui"
                : "Aucun départ ce jour"
        }
        return "Plus de départ imminent"
    }

    private static func sortedNetworkIds(_ networkIds: [String]) -> [String] {
        networkIds.sorted {
            SupabaseService.normalizedNetworkId($0) < SupabaseService.normalizedNetworkId($1)
        }
    }

    private static func makeDeepLink(for stop: FavoriteStop) -> URL? {
        var comps = URLComponents()
        comps.scheme = "busconnect"
        comps.host = "stop"
        comps.queryItems = [
            URLQueryItem(name: "networkId", value: stop.networkId),
            URLQueryItem(name: "stopId",    value: stop.stopId),
            URLQueryItem(name: "stopName",  value: stop.stopName),
            URLQueryItem(name: "city",      value: stop.city ?? "")
        ]
        return comps.url
    }
}

struct FavoriteStopWidget: Widget {
    let kind = "FavoriteStopWidgetV2"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: FavoriteStopWidgetConfig.self,
            provider: FavoriteStopTimelineProvider()
        ) { entry in
            FavoriteStopWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    Color(.systemBackground)
                }
        }
        .configurationDisplayName("Prochains départs")
        .description("Horaires à votre arrêt favori.")
        .supportedFamilies([
            .systemMedium, .systemLarge,
            .accessoryCircular, .accessoryRectangular, .accessoryInline
        ])
        .contentMarginsDisabled()
    }
}
