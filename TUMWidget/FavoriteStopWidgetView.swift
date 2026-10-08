import SwiftUI
import WidgetKit
#if canImport(UIKit)
import UIKit
#endif

struct FavoriteStopEntry: TimelineEntry, Codable {
    let date: Date
    let stopName: String
    let city: String?
    let networkId: String?
    let networkLogoURL: URL?
    let departures: [WidgetDeparture]
    let isConfigured: Bool
    let isLoading: Bool
    var isMultiNetwork: Bool = false
    /// Tous les réseaux du hub (header), indépendamment des départs affichés.
    var hubNetworkIds: [String] = []
    /// Logos pré-chargés (même rendu header + lignes).
    var networkLogoData: [String: Data] = [:]
    /// Message affiché quand il n'y a aucun départ (ex. pas de service ce jour).
    var statusMessage: String? = nil
    var deepLink: URL? = nil
    /// Alternance horaire barré ↔ raison (texte rouge).
    var showNonServedReason: Bool = false
    /// Bloque le widget si l'utilisateur n'est pas connecté ou pas CONNECT+.
    var accessDenial: WidgetAccessDenial? = nil
}

// MARK: - Main widget view

struct FavoriteStopWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: FavoriteStopEntry

    var body: some View {
        switch family {
        case .accessoryCircular:    accessoryCircularView
        case .accessoryRectangular: accessoryRectangularView
        case .accessoryInline:      accessoryInlineView
        case .systemSmall:          systemView(maxRows: 3)
        case .systemMedium:         systemView(maxRows: 3)
        case .systemLarge:          systemView(maxRows: 10)
        case .systemExtraLarge:     systemView(maxRows: 14)
        default:                    systemView(maxRows: 5)
        }
    }

    private var headerTitle: String {
        if entry.isConfigured, !entry.stopName.isEmpty {
            return entry.stopName
        }
        if entry.accessDenial != nil {
            return "Bus Connect"
        }
        return "Arrêt favori"
    }

    // MARK: System sizes

    private func systemView(maxRows: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            headerView
            Divider().padding(.vertical, 7)
            departuresView(maxRows: maxRows)
            Spacer(minLength: 0)
        }
        // contentMarginsDisabled() is set on the Widget config → we own all padding
        .padding(.horizontal, 16)
        .padding(.top, 26)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(entry.deepLink)
        .onAppear {
            WidgetLogger.log("view appear — configured=\(entry.isConfigured) deps=\(entry.departures.count) stop=\(entry.stopName)")
        }
    }

    private var headerView: some View {
        HStack(alignment: .center, spacing: 0) {
            // Bus Connect logo
            Image("busconnect-logo")
                .renderingMode(.original)
                .resizable()
                .scaledToFit()
                .frame(height: 15)
                .padding(.trailing, 8)

            VStack(alignment: .leading, spacing: 1) {
                Text(headerTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let denial = entry.accessDenial {
                    Text(denial.shortTitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if let city = entry.city, !city.isEmpty, entry.isConfigured {
                    Text(city)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if entry.isMultiNetwork {
                    Text("Multi-réseaux")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if entry.isConfigured {
                if entry.isMultiNetwork {
                    multiNetworkHeaderLogos
                } else {
                    networkLogoView
                }
            }
        }
    }

    @ViewBuilder
    private var multiNetworkHeaderLogos: some View {
        let networkIds = headerNetworkIds
        HStack(spacing: 4) {
            ForEach(networkIds, id: \.self) { netId in
                NetworkLogoView(
                    networkId: netId,
                    logoData: entry.networkLogoData[netId],
                    maxWidth: 28,
                    maxHeight: 14
                )
            }
        }
        .widgetAccentable(false)
    }

    /// Réseaux du hub (pas seulement ceux avec un départ visible).
    private var headerNetworkIds: [String] {
        if !entry.hubNetworkIds.isEmpty { return entry.hubNetworkIds }
        var ids = Set(entry.departures.map(\.networkId))
        if let networkId = entry.networkId, !networkId.isEmpty { ids.insert(networkId) }
        return ids.sorted()
    }

    @ViewBuilder
    private var networkLogoView: some View {
        if let networkId = entry.networkId, !networkId.isEmpty {
            NetworkLogoView(
                networkId: networkId,
                logoData: entry.networkLogoData[networkId]
            )
        }
    }

    private var emptyDeparturesMessage: String {
        if let denial = entry.accessDenial { return denial.title }
        if let networkId = entry.networkId, IDFMTransportSource.matches(networkId) {
            return "Touchez pour consulter les horaires IDFM dans l’app"
        }
        return entry.statusMessage ?? "Aucun départ à venir"
    }

    @ViewBuilder
    private var accessDeniedView: some View {
        if let denial = entry.accessDenial {
            VStack(alignment: .leading, spacing: 4) {
                Label(denial.title, systemImage: denial == .notAuthenticated ? "person.crop.circle.badge.exclamationmark" : "star.circle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .labelStyle(.titleAndIcon)
                Text(denial.subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var emptyDeparturesView: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(emptyDeparturesMessage)
                .font(.caption)
                .foregroundStyle(.secondary)
            if entry.statusMessage != nil {
                Text("Ouvrez l'app pour l'horaire complet")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func departuresView(maxRows: Int) -> some View {
        if entry.accessDenial != nil {
            accessDeniedView
        } else if !entry.isConfigured {
            Text("Appui long → Modifier\npuis choisir un arrêt favori")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
        } else if entry.departures.isEmpty {
            emptyDeparturesView
        } else {
            VStack(spacing: 0) {
                ForEach(Array(entry.departures.prefix(maxRows).enumerated()), id: \.element.id) { idx, dep in
                    if idx > 0 { Divider().opacity(0.35) }
                    DepartureRow(
                        dep: dep,
                        showNetworkLogo: entry.isMultiNetwork,
                        logoData: entry.networkLogoData[dep.networkId],
                        showNonServedReason: entry.showNonServedReason
                    )
                    .widgetAccentable(false)
                }
            }
        }
    }

    // MARK: Accessory sizes

    private var accessoryCircularView: some View {
        ZStack {
            AccessoryWidgetBackground()
            if let denial = entry.accessDenial {
                VStack(spacing: 1) {
                    Image(systemName: denial == .notAuthenticated ? "person.crop.circle.badge.exclamationmark" : "star.circle")
                        .font(.system(size: 14, weight: .semibold))
                    Text(denial == .notAuthenticated ? "Compte" : "CONNECT+")
                        .font(.system(size: 9, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            } else if let first = entry.departures.first {
                VStack(spacing: 1) {
                    Image(systemName: "bus.fill").font(.system(size: 14, weight: .bold))
                    Text(first.lineName).font(.system(size: 11, weight: .bold)).lineLimit(1)
                    shortTimeText(first).font(.system(size: 10, weight: .semibold, design: .rounded)).monospacedDigit()
                }
            } else if entry.isConfigured {
                VStack(spacing: 1) {
                    Image(systemName: "calendar").font(.system(size: 13, weight: .semibold))
                    Text("—").font(.system(size: 11, weight: .bold))
                }
            } else {
                VStack(spacing: 1) {
                    Image(systemName: "bus.fill").font(.system(size: 14, weight: .bold))
                    Text("…").font(.system(size: 11, weight: .bold))
                }
            }
        }
    }

    private var accessoryRectangularView: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.accessDenial != nil ? "Bus Connect" : (entry.isConfigured ? entry.stopName : "Arrêt favori"))
                .font(.system(size: 11, weight: .semibold)).lineLimit(1)
            if let denial = entry.accessDenial {
                Text(denial.shortTitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            } else if entry.departures.isEmpty {
                Text(emptyDeparturesMessage)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            } else {
                ForEach(entry.departures.prefix(3)) { dep in
                    HStack(spacing: 4) {
                        if entry.isMultiNetwork {
                            NetworkLogoView(
                                networkId: dep.networkId,
                                logoData: entry.networkLogoData[dep.networkId],
                                maxWidth: 24,
                                maxHeight: 10
                            )
                            .widgetAccentable(false)
                        }
                        Text(dep.lineName).font(.system(size: 10, weight: .bold)).lineLimit(1)
                        Text(dep.directionLabel).font(.system(size: 10)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        shortTimeText(dep).font(.system(size: 10, weight: .semibold, design: .rounded)).monospacedDigit()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var accessoryInlineView: some View {
        HStack(spacing: 4) {
            if let denial = entry.accessDenial {
                Image(systemName: denial == .notAuthenticated ? "person.crop.circle.badge.exclamationmark" : "star.circle")
                Text(denial.shortTitle)
            } else {
                Image(systemName: entry.departures.isEmpty ? "calendar" : "bus.fill")
                if let first = entry.departures.first {
                    Text(first.lineName)
                    shortTimeText(first)
                } else if entry.isConfigured {
                    Text(emptyDeparturesMessage)
                } else {
                    Text("Arrêt favori")
                }
            }
        }
    }

    @ViewBuilder
    private func shortTimeText(_ dep: WidgetDeparture) -> some View {
        switch dep.timeDisplay {
        case .atStop:          Text("À quai")
        case .approaching:     Text("Imminent")
        case .cancelled:       Text("Annulé")
        case .skipped(let t, _): strikethroughTime(t)
        case .minutes(let m):  Text(m == 0 ? "<1 min" : "\(m) min")
        case .clock(let t):    Text(t)
        }
    }
}

// MARK: - Departure row

@ViewBuilder
private func strikethroughTime(_ time: String, fontSize: CGFloat = 10) -> some View {
    Text(time)
        .font(.system(size: fontSize, weight: .semibold, design: .rounded))
        .foregroundStyle(.red)
        .monospacedDigit()
        .overlay(alignment: .center) {
            Rectangle()
                .fill(Color.red)
                .frame(height: 1.5)
        }
}

private struct DepartureRow: View {
    let dep: WidgetDeparture
    var showNetworkLogo: Bool = false
    var logoData: Data? = nil
    /// true = affiche la raison en rouge ; false = horaire barré
    var showNonServedReason: Bool = false

    private static let nonServedRed = Color(red: 1, green: 59 / 255, blue: 48 / 255)

    private var isNonServed: Bool {
        if case .cancelled = dep.timeDisplay { return true }
        if case .skipped = dep.timeDisplay { return true }
        return false
    }

    private var scheduledTime: String {
        switch dep.timeDisplay {
        case .cancelled(let t, _), .skipped(let t, _): return t
        default: return dep.clockString
        }
    }

    /// Raison réelle, sinon Annulé / Supprimé.
    private var nonServedLabel: String {
        let reason: String? = {
            switch dep.timeDisplay {
            case .cancelled(_, let reason): return reason
            case .skipped(_, let reason): return reason
            default: return nil
            }
        }()
        if let reason, !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return reason
        }
        if case .cancelled = dep.timeDisplay { return "Annulé" }
        return "Supprimé"
    }

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            if showNetworkLogo {
                NetworkLogoView(
                    networkId: dep.networkId,
                    logoData: logoData,
                    maxWidth: 28,
                    maxHeight: 14
                )
                .frame(width: 28, height: 14, alignment: .leading)
                .layoutPriority(1)
            }

            // Line badge
            Text(dep.lineName)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(dep.lineTextColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(dep.lineColor, in: Rectangle())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .fixedSize()

            Text(dep.directionLabel)
                .font(.system(size: 11))
                .foregroundStyle(isNonServed ? Color.secondary : Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)

            if isNonServed {
                nonServedTrailing
            } else {
                timeWithDelay
            }
        }
        .padding(.vertical, 6)
    }

    /// Alternance : horaire barré ↔ raison (texte rouge, pas de bandeau).
    @ViewBuilder
    private var nonServedTrailing: some View {
        if showNonServedReason {
            Text(nonServedLabel)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Self.nonServedRed)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        } else {
            Text(scheduledTime)
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .overlay(alignment: .center) {
                    Rectangle()
                        .fill(Self.nonServedRed)
                        .frame(height: 1.5)
                }
        }
    }

    @ViewBuilder
    private var timeWithDelay: some View {
        switch dep.timeDisplay {
        case .atStop:
            Text("À quai")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(Color.green, in: Rectangle())

        case .approaching:
            Text("Imminent")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.orange)

        case .cancelled, .skipped:
            EmptyView()

        case .minutes(let min):
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text(min == 0 ? "<1" : "\(min)")
                        .font(.system(size: 15, weight: .black, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(timeColor)
                    Text("min")
                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                }
                delayBadge
            }

        case .clock(let t):
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(t)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(timeColor)
                delayBadge
            }
        }
    }

    /// `(-4')` orange (avance) ou `(+4')` rouge (retard) ou `•` vert (à l'heure)
    @ViewBuilder
    private var delayBadge: some View {
        if dep.delayMinutes > 0 {
            Text("(+\(dep.delayMinutes)')")
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .foregroundStyle(.red)
        } else if dep.delayMinutes < 0 {
            Text("(\(dep.delayMinutes)')")
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .foregroundStyle(.orange)
        } else if dep.isOnTime {
            Circle().fill(Color.green).frame(width: 5, height: 5).offset(y: -1)
        } else if dep.realtimeObservedAt != nil {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 8)).foregroundStyle(.green)
                .accessibilityLabel("Prévision Île-de-France Mobilités")
        }
    }

    private var timeColor: Color {
        if dep.delayMinutes > 0 { return .red }
        if dep.delayMinutes < 0 { return .orange }
        if dep.isOnTime          { return .green }
        return .primary
    }
}

// MARK: - Network logo

private struct NetworkLogoView: View {
    let networkId: String
    var logoData: Data? = nil
    var maxWidth: CGFloat = 60
    var maxHeight: CGFloat = 22

    @Environment(\.displayScale) private var displayScale

    private var uiImage: UIImage? {
        if let logoData, let cached = UIImage(data: logoData) {
            return cached
        }
        // Miniature ImageIO nette (2× retina) — pas de decode 4K ni de knockingOut
        return WidgetLogoResolver.networkLogoImage(
            for: networkId,
            maxPointSize: max(maxHeight, 14),
            displayScale: displayScale,
            darkMode: false
        )
    }

    var body: some View {
        #if canImport(UIKit)
        if let uiImage {
            Image(uiImage: uiImage)
                .renderingMode(.original)
                .resizable()
                .interpolation(.high)
                .antialiased(true)
                .scaledToFit()
                .frame(maxWidth: maxWidth, maxHeight: maxHeight, alignment: .leading)
                .widgetAccentable(false)
        } else {
            NetworkBadge(networkId: networkId)
                .widgetAccentable(false)
        }
        #else
        NetworkBadge(networkId: networkId)
        #endif
    }
}

// MARK: - Network badge (fallback)

private struct NetworkBadge: View {
    let networkId: String

    private let gradient = LinearGradient(
        colors: [Color(red: 6/255, green: 182/255, blue: 212/255),
                 Color(red: 236/255, green: 72/255, blue: 153/255)],
        startPoint: .leading, endPoint: .trailing
    )

    var body: some View {
        Text(badgeText)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(gradient, in: RoundedRectangle(cornerRadius: 4))
    }

    private var badgeText: String {
        // Use up to 4 uppercase chars of networkId
        let clean = networkId.uppercased().filter { $0.isLetter || $0.isNumber }
        return String(clean.prefix(5))
    }
}

// MARK: - Extensions

private extension WidgetDeparture {
    var lineColor: Color { Color(widgetHex: routeColorHex) ?? .blue }
    var lineTextColor: Color { Color.widgetContrastingText(forHex: routeColorHex) }
    var isTripCancelled: Bool {
        if case .cancelled = timeDisplay { return true }
        return false
    }

    var isStopSkipped: Bool {
        if case .skipped = timeDisplay { return true }
        return false
    }
}

private extension Color {
    init?(widgetHex: String?) {
        guard var hex = widgetHex?.trimmingCharacters(in: .whitespacesAndNewlines), !hex.isEmpty else { return nil }
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, let value = UInt64(hex, radix: 16) else { return nil }
        self.init(
            red:   Double((value >> 16) & 0xFF) / 255,
            green: Double((value >>  8) & 0xFF) / 255,
            blue:  Double( value        & 0xFF) / 255
        )
    }

    static func widgetContrastingText(forHex hex: String?) -> Color {
        guard var h = hex?.trimmingCharacters(in: .whitespacesAndNewlines), !h.isEmpty else { return .white }
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count == 6, let value = UInt64(h, radix: 16) else { return .white }
        let r = Double((value >> 16) & 0xFF) / 255
        let g = Double((value >>  8) & 0xFF) / 255
        let b = Double( value        & 0xFF) / 255
        return (0.299 * r + 0.587 * g + 0.114 * b) > 0.62 ? .black : .white
    }
}

// MARK: - Previews

#if DEBUG
private func makeDate(minutesFromNow: Double) -> Date { Date().addingTimeInterval(minutesFromNow * 60) }

private let previewDepartures: [WidgetDeparture] = [
    WidgetDeparture(networkId: "senlis60", tripId: "1", lineName: "640", direction: "PONT SAINTE MAXENCE - Gare",       routeColorHex: "8B7355", timeDisplay: .clock("17:49"), sortKey: 0, delayMinutes: -4, isOnTime: false, effectiveDate: makeDate(minutesFromNow: -4),  clockString: "17:49"),
    WidgetDeparture(networkId: "senlis60", tripId: "2", lineName: "640", direction: "PONTPOINT - Philippe Le Bel",       routeColorHex: "8B7355", timeDisplay: .clock("17:52"), sortKey: 1, delayMinutes: -1, isOnTime: false, effectiveDate: makeDate(minutesFromNow: -1),  clockString: "17:52"),
    WidgetDeparture(networkId: "senlis60", tripId: "3", lineName: "636", direction: "LE PLESSIS BELLEVILLE",             routeColorHex: "4CAF50", timeDisplay: .clock("17:56"), sortKey: 2, delayMinutes: 0,  isOnTime: true,  effectiveDate: makeDate(minutesFromNow: 3),   clockString: "17:56"),
    WidgetDeparture(networkId: "senlis60", tripId: "4", lineName: "640", direction: "VERBERIE - Mairie",                 routeColorHex: "8B7355", timeDisplay: .clock("17:57"), sortKey: 3, delayMinutes: 4,  isOnTime: false, effectiveDate: makeDate(minutesFromNow: 4),   clockString: "17:57"),
    WidgetDeparture(networkId: "senlis60", tripId: "5", lineName: "645", direction: "CHANTILLY - Gare",                  routeColorHex: "00BCD4", timeDisplay: .minutes(1),    sortKey: 4, delayMinutes: 1,  isOnTime: false, effectiveDate: makeDate(minutesFromNow: 1),   clockString: "18:02"),
    WidgetDeparture(networkId: "senlis60", tripId: "6", lineName: "636", direction: "LAGNY LE SEC - Château d'eau",      routeColorHex: "4CAF50", timeDisplay: .atStop,        sortKey: 5, delayMinutes: 0,  isOnTime: true,  effectiveDate: makeDate(minutesFromNow: 0),   clockString: "18:03"),
    WidgetDeparture(networkId: "senlis60", tripId: "7", lineName: "636", direction: "SILLY LE LONG - Peupliers",         routeColorHex: "4CAF50", timeDisplay: .minutes(3),    sortKey: 6, delayMinutes: 0,  isOnTime: true,  effectiveDate: makeDate(minutesFromNow: 3),   clockString: "18:05"),
    WidgetDeparture(networkId: "senlis60", tripId: "8", lineName: "643", direction: "SENLIS - Valois",                   routeColorHex: "9C27B0", timeDisplay: .minutes(4),    sortKey: 7, delayMinutes: -2, isOnTime: false, effectiveDate: makeDate(minutesFromNow: 4),   clockString: "18:06"),
    WidgetDeparture(networkId: "senlis60", tripId: "9", lineName: "643", direction: "SENLIS - Valois",                   routeColorHex: "9C27B0", timeDisplay: .minutes(14),   sortKey: 8, delayMinutes: 0,  isOnTime: true,  effectiveDate: makeDate(minutesFromNow: 14),  clockString: "18:16"),
    WidgetDeparture(networkId: "senlis60", tripId:"10", lineName: "636", direction: "NANTEUIL - Croix d'Andolle",       routeColorHex: "4CAF50", timeDisplay: .minutes(24),   sortKey: 9, delayMinutes: 0,  isOnTime: true,  effectiveDate: makeDate(minutesFromNow: 24),  clockString: "18:26"),
]

private let previewEntry = FavoriteStopEntry(
    date: .now,
    stopName: "SENLIS - Gare routière",
    city: "Senlis",
    networkId: "senlis60",
    networkLogoURL: WidgetLogoResolver.networkLogoURL(for: "senlis60"),
    departures: previewDepartures,
    isConfigured: true,
    isLoading: false
)

#Preview("Large",  as: .systemLarge)  { FavoriteStopWidget() } timeline: { previewEntry }
#Preview("Medium", as: .systemMedium) { FavoriteStopWidget() } timeline: { previewEntry }
#Preview("Small",  as: .systemSmall)  { FavoriteStopWidget() } timeline: { previewEntry }
#Preview("Lock screen rect",   as: .accessoryRectangular) { FavoriteStopWidget() } timeline: { previewEntry }
#Preview("Lock screen circle", as: .accessoryCircular)    { FavoriteStopWidget() } timeline: { previewEntry }
#endif
