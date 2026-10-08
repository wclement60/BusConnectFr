import SwiftUI

// MARK: - Badge voie/quai (style SNCF)

enum TrainPlatformBadgeStyle {
    case regular
    case compact
}

struct TrainPlatformBadge: View {
    let platform: String
    var style: TrainPlatformBadgeStyle = .regular

    var body: some View {
        switch style {
        case .regular:
            regularBadge
        case .compact:
            compactBadge
        }
    }

    private var regularBadge: some View {
        VStack(spacing: 2) {
            Text("VOIE")
                .font(.system(size: 8, weight: .semibold))
                .tracking(0.6)
                .foregroundColor(Color(.systemGray))
            Text(platform)
                .font(.title3.weight(.bold))
                .foregroundColor(.primary)
                .minimumScaleFactor(0.8)
                .lineLimit(1)
        }
        .frame(minWidth: 44)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color(.systemGray4), lineWidth: 1)
        )
    }

    private var compactBadge: some View {
        VStack(spacing: 0) {
            Text("VOIE")
                .font(.system(size: 6, weight: .semibold))
                .tracking(0.4)
                .foregroundColor(Color(.systemGray))
            Text(platform)
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(.primary)
                .minimumScaleFactor(0.75)
                .lineLimit(1)
        }
        .frame(minWidth: 28)
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(Color(.systemGray4), lineWidth: 0.75)
        )
    }
}

// MARK: - Badge coin carte (retard / suppression)

struct TrainCornerStatusBadge: View {
    let text: String
    let color: Color
    var straddleCorner: Bool = true

    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .bold))
            .foregroundColor(trainContrastingTextColor(on: color))
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(color)
            )
            .modifier(TrainCornerBadgeOffset(straddleCorner: straddleCorner))
    }
}

private struct TrainCornerBadgeOffset: ViewModifier {
    let straddleCorner: Bool

    func body(content: Content) -> some View {
        if straddleCorner {
            content.offset(x: 5, y: -7)
        } else {
            content
        }
    }
}

/// Texte blanc ou noir selon la luminosité du fond.
func trainContrastingTextColor(on background: Color) -> Color {
    let ui = UIColor(background)
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    guard ui.getRed(&r, green: &g, blue: &b, alpha: &a) else { return .white }
    let luminance = 0.299 * r + 0.587 * g + 0.114 * b
    return luminance > 0.58 ? .black : .white
}

// MARK: - Badge type / ligne de train

struct TrainLineBadge: View {
    let name: String
    let colorHex: String
    let textColorHex: String

    var body: some View {
        Text(name.isEmpty ? "TRAIN" : name)
            .font(.caption.weight(.bold))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(trainHexColor(colorHex))
            .foregroundColor(trainHexColor(textColorHex, fallback: .white))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

// MARK: - Format horaires timeline (depart / arrivee / temps d'arret)

enum TrainStopTimelineFormat {
    struct RowTimes {
        let mainTime: String
        let dwellLabel: String?
    }

    static func rowTimes(stop: SncfStop, isFirst: Bool, isLast: Bool) -> RowTimes {
        if isFirst {
            return RowTimes(mainTime: stop.d ?? stop.a ?? "--:--", dwellLabel: nil)
        }
        if isLast {
            return RowTimes(mainTime: stop.a ?? stop.d ?? "--:--", dwellLabel: nil)
        }
        let departure = stop.d ?? stop.a ?? "--:--"
        let dwell = dwellMinutes(arrival: stop.a, departure: stop.d)
        let dwellLabel = dwell.map { "\($0) min d'arrêt" }
        return RowTimes(mainTime: departure, dwellLabel: dwellLabel)
    }

    /// Duree d'arret entre arrivee et depart (minutes).
    static func dwellMinutes(arrival: String?, departure: String?) -> Int? {
        guard let a = arrival, let d = departure,
              let aMin = TrainSchedulesService.minutes(a),
              let dMin = TrainSchedulesService.minutes(d) else { return nil }
        var diff = dMin - aMin
        if diff < 0 { diff += 24 * 60 }
        guard diff > 0 else { return nil }
        return diff
    }
}

// MARK: - Colonne horaire timeline (largeur fixe, pas de retour a la ligne)

private enum TrainTimelineMetrics {
    static let timeWidth: CGFloat = 54
    static let railWidth: CGFloat = 10
    static let spacing: CGFloat = 8
    static let dotCenter: CGFloat = 11
    static let mainTimeFont = Font.system(size: 13, weight: .semibold).monospacedDigit()
    static let oldTimeFont = Font.system(size: 10, weight: .regular).monospacedDigit()

    static func dotSize(isTerminal: Bool, muted: Bool) -> CGFloat {
        if muted { return isTerminal ? 9 : 7 }
        return isTerminal ? 12 : 9
    }
}

private struct TrainTimelineTimeCell: View {
    let mainTime: String
    var delayMin: Int? = nil
    var showDelay: Bool = false
    var isCancelled: Bool = false
    var muted: Bool = false
    let rowHeight: CGFloat

    var body: some View {
        VStack(alignment: .trailing, spacing: 1) {
            if isCancelled && !muted {
                timeText(mainTime, font: TrainTimelineMetrics.mainTimeFont, color: .secondary, struck: true)
            } else if showDelay, let dm = delayMin {
                timeText(TrainSchedulesService.addMinutes(mainTime, dm),
                         font: TrainTimelineMetrics.mainTimeFont,
                         color: .orange,
                         struck: false)
                timeText(mainTime, font: TrainTimelineMetrics.oldTimeFont, color: .secondary, struck: true)
            } else {
                timeText(mainTime,
                         font: TrainTimelineMetrics.mainTimeFont,
                         color: muted ? Color(.systemGray) : .primary,
                         struck: false)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .frame(width: TrainTimelineMetrics.timeWidth, height: rowHeight, alignment: .topTrailing)
        .padding(.top, TrainTimelineMetrics.dotCenter - 9)
    }

    private func timeText(_ value: String, font: Font, color: Color, struck: Bool) -> some View {
        Text(value)
            .font(font)
            .foregroundColor(color)
            .strikethrough(struck, color: .secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.92)
    }
}

// MARK: - Nom d'arrêt timeline (voie + duree sous le nom)

struct TrainTimelineStopName: View {
    let stop: SncfStop
    let platform: String?
    let dwellLabel: String?
    var emphasized: Bool = false
    var muted: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(stop.n)
                .font(emphasized ? .subheadline.weight(.semibold) : .subheadline)
                .foregroundColor(muted ? Color(.systemGray) : .primary)
                .fixedSize(horizontal: false, vertical: true)
                .lineLimit(2)

            if subtitle != nil {
                Text(subtitle!)
                    .font(.caption2)
                    .foregroundColor(muted ? Color(.systemGray) : .secondary)
                    .lineLimit(1)
            }
        }
    }

    private var subtitle: String? {
        var parts: [String] = []
        if let platform, !platform.isEmpty { parts.append("VOIE \(platform)") }
        if let dwell = dwellLabel { parts.append(dwell) }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Colonne rail timeline (trait + point)

private struct TrainTimelineRailColumn: View {
    let rowHeight: CGFloat
    let isFirst: Bool
    let isLast: Bool
    let accent: Color
    var muted: Bool = false
    var lineAboveColor: Color? = nil
    var lineBelowColor: Color? = nil

    var body: some View {
        let dotCenter = TrainTimelineMetrics.dotCenter
        let isTerminal = isFirst || isLast
        let dotSize = TrainTimelineMetrics.dotSize(isTerminal: isTerminal, muted: muted)
        let dotRadius = dotSize / 2
        let lineBelow = lineBelowColor ?? (muted ? Color(.systemGray3) : accent.opacity(0.35))
        let lineAbove = lineAboveColor ?? lineBelow
        let dotColor = muted ? Color(.systemGray3) : accent

        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                Rectangle()
                    .fill(isFirst ? Color.clear : lineAbove)
                    .frame(width: 2, height: dotCenter)
                Rectangle()
                    .fill(isLast ? Color.clear : lineBelow)
                    .frame(width: 2)
                    .frame(maxHeight: .infinity)
            }

            Circle()
                .fill(dotColor)
                .frame(width: dotSize, height: dotSize)
                .padding(.top, dotCenter - dotRadius)
        }
        .frame(width: TrainTimelineMetrics.railWidth, height: rowHeight)
    }
}

private extension View {
    /// Rail dessiné en fond pour suivre la hauteur réelle de la rangée (noms sur 2 lignes, etc.).
    func trainTimelineRailBackground<Content: View>(
        @ViewBuilder rail: @escaping (CGFloat) -> Content
    ) -> some View {
        background(alignment: .topLeading) {
            GeometryReader { geo in
                rail(geo.size.height)
                    .offset(x: TrainTimelineMetrics.timeWidth + TrainTimelineMetrics.spacing)
            }
        }
    }
}

// MARK: - Timeline verticale des arrets

struct TrainStopTimeline: View {
    let stops: [SncfStop]
    let accent: Color
    /// Conserve pour compatibilite ; la timeline affiche toujours depart + duree d'arret.
    var showArrival: Bool = false
    var delayMin: Int? = nil
    var isCancelled: Bool = false
    var muted: Bool = false
    var trainNumber: String? = nil
    var realtime: TrainRealtimeSnapshot? = nil

    private var hasAnyDelay: Bool {
        !isCancelled && !muted && (delayMin ?? 0) > 0
    }

    private func rowHeight(for stop: SncfStop, isFirst: Bool, isLast: Bool) -> CGFloat {
        let times = TrainStopTimelineFormat.rowTimes(stop: stop, isFirst: isFirst, isLast: isLast)
        let showDelay = hasAnyDelay && times.mainTime != "--:--"
        let hasSubtitle = times.dwellLabel != nil
            || platform(for: stop, isFirst: isFirst, isLast: isLast) != nil
        if showDelay && hasSubtitle { return 56 }
        if showDelay || hasSubtitle { return 46 }
        return 38
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(stops.enumerated()), id: \.offset) { idx, stop in
                let isFirst = idx == 0
                let isLast = idx == stops.count - 1
                let h = rowHeight(for: stop, isFirst: isFirst, isLast: isLast)
                HStack(alignment: .top, spacing: TrainTimelineMetrics.spacing) {
                    timeColumn(stop, isFirst: isFirst, isLast: isLast, rowHeight: h)
                    Color.clear.frame(width: TrainTimelineMetrics.railWidth)
                    stopNameColumn(
                        stop: stop,
                        isFirst: isFirst,
                        isLast: isLast,
                        rowHeight: h,
                        emphasized: isFirst || isLast
                    )
                    Spacer(minLength: 0)
                }
                .frame(minHeight: h)
                .trainTimelineRailBackground { measuredHeight in
                    TrainTimelineRailColumn(
                        rowHeight: measuredHeight,
                        isFirst: isFirst,
                        isLast: isLast,
                        accent: accent,
                        muted: muted
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func timeColumn(_ stop: SncfStop, isFirst: Bool, isLast: Bool, rowHeight: CGFloat) -> some View {
        let times = TrainStopTimelineFormat.rowTimes(stop: stop, isFirst: isFirst, isLast: isLast)
        let showDelay = hasAnyDelay && times.mainTime != "--:--"
        TrainTimelineTimeCell(
            mainTime: times.mainTime,
            delayMin: delayMin,
            showDelay: showDelay,
            isCancelled: isCancelled,
            muted: muted,
            rowHeight: rowHeight
        )
    }

    @ViewBuilder
    private func stopNameColumn(stop: SncfStop, isFirst: Bool, isLast: Bool, rowHeight: CGFloat, emphasized: Bool) -> some View {
        let times = TrainStopTimelineFormat.rowTimes(stop: stop, isFirst: isFirst, isLast: isLast)
        TrainTimelineStopName(
            stop: stop,
            platform: platform(for: stop, isFirst: isFirst, isLast: isLast),
            dwellLabel: times.dwellLabel,
            emphasized: emphasized,
            muted: muted
        )
        .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .topLeading)
        .padding(.top, TrainTimelineMetrics.dotCenter - 9)
    }

    private func platform(for stop: SncfStop, isFirst: Bool, isLast: Bool) -> String? {
        guard !muted, let rt = realtime, let tn = trainNumber else { return nil }
        let time = isLast ? (stop.a ?? stop.d) : (stop.d ?? stop.a)
        guard let time else { return nil }
        return rt.platform(trainNumber: tn, station: stop.n, depTime: time)
    }

}

// MARK: - Timeline depart (arrets precedents + suite, une seule ligne continue)

struct TrainDepartureStopTimeline: View {
    let prevStops: [SncfStop]
    let stops: [SncfStop]
    let showPrevious: Bool
    let accent: Color
    var delayMin: Int? = nil
    var isCancelled: Bool = false
    var trainNumber: String? = nil
    var realtime: TrainRealtimeSnapshot? = nil

    private static let mutedText = Color(.systemGray)
    private static let mutedRail = Color(.systemGray3)

    private struct RowItem: Identifiable {
        let id: Int
        let stop: SncfStop
        let muted: Bool
    }

    private var rows: [RowItem] {
        var list: [RowItem] = []
        var idx = 0
        if showPrevious {
            for s in prevStops {
                list.append(RowItem(id: idx, stop: s, muted: true))
                idx += 1
            }
        }
        for s in stops {
            list.append(RowItem(id: idx, stop: s, muted: false))
            idx += 1
        }
        return list
    }

    private var hasAnyDelay: Bool {
        !isCancelled && (delayMin ?? 0) > 0
    }

    private func rowHeight(for stop: SncfStop, isFirst: Bool, isLast: Bool, muted: Bool) -> CGFloat {
        let times = TrainStopTimelineFormat.rowTimes(stop: stop, isFirst: isFirst, isLast: isLast)
        let showDelay = hasAnyDelay && !muted && times.mainTime != "--:--"
        let hasSubtitle = times.dwellLabel != nil
            || (!muted && platform(for: stop, isFirst: isFirst, isLast: isLast, muted: muted) != nil)
        if showDelay && hasSubtitle { return 56 }
        if showDelay || hasSubtitle { return 46 }
        return 38
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                let flags = timeFlags(index: index)
                let h = rowHeight(for: item.stop, isFirst: flags.isOrigin, isLast: flags.isTerminus, muted: item.muted)
                HStack(alignment: .top, spacing: TrainTimelineMetrics.spacing) {
                    timeColumn(item.stop, isFirst: flags.isOrigin, isLast: flags.isTerminus, muted: item.muted, rowHeight: h)
                    Color.clear.frame(width: TrainTimelineMetrics.railWidth)
                    stopNameColumn(
                        stop: item.stop,
                        isFirst: flags.isOrigin,
                        isLast: flags.isTerminus,
                        muted: item.muted,
                        rowHeight: h,
                        emphasized: flags.isOrigin || flags.isTerminus
                    )
                    Spacer(minLength: 0)
                }
                .frame(minHeight: h)
                .trainTimelineRailBackground { measuredHeight in
                    TrainTimelineRailColumn(
                        rowHeight: measuredHeight,
                        isFirst: index == 0,
                        isLast: index == rows.count - 1,
                        accent: accent,
                        muted: item.muted,
                        lineAboveColor: lineColor(
                            fromMuted: index > 0 ? rows[index - 1].muted : false,
                            toMuted: item.muted,
                            isFirst: index == 0
                        ),
                        lineBelowColor: item.muted ? Self.mutedRail : accent.opacity(0.35)
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func timeColumn(_ stop: SncfStop, isFirst: Bool, isLast: Bool, muted: Bool, rowHeight: CGFloat) -> some View {
        let times = TrainStopTimelineFormat.rowTimes(stop: stop, isFirst: isFirst, isLast: isLast)
        let showDelay = hasAnyDelay && !muted && times.mainTime != "--:--"
        TrainTimelineTimeCell(
            mainTime: times.mainTime,
            delayMin: delayMin,
            showDelay: showDelay,
            isCancelled: isCancelled,
            muted: muted,
            rowHeight: rowHeight
        )
    }

    @ViewBuilder
    private func stopNameColumn(
        stop: SncfStop,
        isFirst: Bool,
        isLast: Bool,
        muted: Bool,
        rowHeight: CGFloat,
        emphasized: Bool
    ) -> some View {
        let times = TrainStopTimelineFormat.rowTimes(stop: stop, isFirst: isFirst, isLast: isLast)
        TrainTimelineStopName(
            stop: stop,
            platform: platform(for: stop, isFirst: isFirst, isLast: isLast, muted: muted),
            dwellLabel: times.dwellLabel,
            emphasized: emphasized,
            muted: muted
        )
        .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .topLeading)
        .padding(.top, TrainTimelineMetrics.dotCenter - 9)
    }

    private func platform(for stop: SncfStop, isFirst: Bool, isLast: Bool, muted: Bool) -> String? {
        guard !muted, let rt = realtime, let tn = trainNumber else { return nil }
        let time = isLast ? (stop.a ?? stop.d) : (stop.d ?? stop.a)
        guard let time else { return nil }
        return rt.platform(trainNumber: tn, station: stop.n, depTime: time)
    }

    /// Origine = 1er arret du trajet (section precedents visible). Terminus = dernier arret.
    private func timeFlags(index: Int) -> (isOrigin: Bool, isTerminus: Bool) {
        let isTerminus = index == rows.count - 1
        let isOrigin = showPrevious && index == 0 && !prevStops.isEmpty
        return (isOrigin, isTerminus)
    }

    /// Segment au-dessus d'un point : gris si section precedente ou transition depuis les arrets precedents.
    private func lineColor(fromMuted: Bool, toMuted: Bool, isFirst: Bool) -> Color {
        if isFirst { return .clear }
        if toMuted || fromMuted { return Self.mutedRail }
        return accent.opacity(0.35)
    }
}

// MARK: - Champ de recherche de gare avec autocomplete

enum TrainStationFieldStyle {
    case card
    case embedded
}

struct TrainStationSearchField: View {
    let placeholder: String
    let systemIcon: String
    @Binding var text: String
    var onSelect: (String) -> Void
    var style: TrainStationFieldStyle = .card
    var showBottomDivider: Bool = false

    @State private var suggestions: [TrainStationSuggestion] = []
    @State private var showSuggestions = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: systemIcon)
                    .font(.system(size: style == .embedded ? 13 : 15, weight: .medium))
                    .foregroundStyle(iconColor)
                    .frame(width: 18)

                TextField(placeholder, text: $text)
                    .focused($focused)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.words)
                    .submitLabel(.search)
                    .font(.body)

                if !text.isEmpty {
                    Button {
                        text = ""
                        suggestions = []
                        showSuggestions = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, style == .embedded ? 0 : 14)
            .padding(.vertical, style == .embedded ? 11 : 13)
            .background {
                if style == .card {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(.secondarySystemGroupedBackground))
                }
            }

            if showBottomDivider {
                Divider().padding(.leading, 28)
            }

            if showSuggestions && !suggestions.isEmpty {
                suggestionsList
            }
        }
        .task(id: text) {
            await runSearch()
        }
        .onChange(of: focused) { isFocused in
            if isFocused && !text.isEmpty { showSuggestions = true }
            if !isFocused { showSuggestions = false }
        }
    }

    private var iconColor: Color {
        switch systemIcon {
        case "circle.fill", "circle": return .green
        case "mappin.circle.fill", "mappin.circle": return .red
        default: return .secondary
        }
    }

    @ViewBuilder
    private var suggestionsList: some View {
        VStack(spacing: 0) {
            ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, s in
                Button { select(s.name) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "tram.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(s.name)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, style == .embedded ? 0 : 14)
                    .padding(.vertical, 11)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if index < suggestions.count - 1 {
                    Divider().padding(.leading, style == .embedded ? 28 : 42)
                }
            }
        }
        .background {
            if style == .card {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
            }
        }
        .padding(.top, style == .card ? 6 : 0)
    }

    private func select(_ name: String) {
        text = name
        suggestions = []
        showSuggestions = false
        focused = false
        onSelect(name)
    }

    private func runSearch() async {
        let query = text
        try? await Task.sleep(nanoseconds: 200_000_000)
        if Task.isCancelled || query != text { return }
        guard query.count >= 2 else {
            suggestions = []
            showSuggestions = false
            return
        }
        let results = await TrainSchedulesService.shared.searchStations(query)
        if results.count == 1 && results[0].name == query {
            suggestions = []
            showSuggestions = false
            return
        }
        suggestions = results
        showSuggestions = focused && !results.isEmpty
    }
}

// MARK: - Conteneur carte (style unifie)

struct TrainSurfaceCard<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .background(.background, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color(.separator).opacity(0.35), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.04), radius: 10, y: 3)
    }
}

// MARK: - Helpers date/heure

enum TrainDateUtils {
    static let dateCompactFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd"
        return f
    }()

    static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f
    }()

    static func compact(_ date: Date) -> String { dateCompactFormatter.string(from: date) }
    static func hhmm(_ date: Date) -> String { timeFormatter.string(from: date) }

    /// Date courte pour les pills (ex. « 29 mai », « Aujourd'hui »).
    static func displayDate(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Aujourd'hui" }
        if cal.isDateInTomorrow(date) { return "Demain" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.setLocalizedDateFormatFromTemplate("d MMM")
        return f.string(from: date)
    }

    /// "Aujourd'hui", "Demain" ou date courte.
    static func relativeLabel(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Aujourd'hui" }
        if cal.isDateInTomorrow(date) { return "Demain" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "EEE d MMM"
        return f.string(from: date).capitalized
    }
}
