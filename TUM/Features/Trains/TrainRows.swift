import SwiftUI

// MARK: - Ligne de depart (onglet Departs)

struct TrainDepartureRow: View {
    let departure: TrainDeparture
    var realtime: TrainRealtimeSnapshot?
    var stationName: String = ""
    @State private var expanded = false
    @State private var showPreviousStops = false

    private var accent: Color { trainHexColor(departure.lineColor) }
    private var hasPreviousStops: Bool { !departure.prevStops.isEmpty }

    private var tripRT: TrainRealtimeSnapshot.TripRealtime? {
        realtime?.tripRealtime(tripId: departure.tripId)
    }
    private var status: TrainRealtimeSnapshot.StatusResult? {
        realtime?.status(trainNumber: departure.headsign, station: stationName, depTime: departure.time)
    }
    private var platform: String? {
        realtime?.platform(trainNumber: departure.headsign, station: stationName, depTime: departure.time)
    }
    private var isCancelled: Bool {
        (tripRT?.cancelled ?? false) || status?.status == "cancelled"
    }
    private var delayMin: Int? {
        guard let sec = status?.delaySec ?? tripRT?.delaySec, sec != 0 else { return nil }
        return Int((Double(sec) / 60).rounded())
    }

    private var hasCornerBadge: Bool {
        isCancelled || (delayMin ?? 0) > 0
    }

    private func realTime(_ hhmm: String, plusMin: Int) -> String {
        TrainSchedulesService.addMinutes(hhmm, plusMin)
    }

    var body: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack(alignment: .center, spacing: 8) {
                    departureTimeColumn
                        .frame(width: 46, alignment: .leading)
                        .layoutPriority(1)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            TrainLineBadge(name: departure.lineName,
                                           colorHex: departure.lineColor,
                                           textColorHex: departure.lineTextColor)
                            Text(departure.terminus)
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        Text("\(departure.lineType) · n° \(departure.headsign)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 4) {
                        if let platform, !platform.isEmpty {
                            TrainPlatformBadge(platform: platform, style: .compact)
                        }

                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.bold))
                            .foregroundColor(.secondary)
                            .frame(width: 12)
                    }
                    .layoutPriority(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
                .padding(.top, hasCornerBadge ? 4 : 0)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 12) {
                    Divider()
                    if let reason = tripRT?.reason, !reason.isEmpty {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                            Text(reason).font(.caption).foregroundColor(.secondary)
                        }
                    }

                    if hasPreviousStops {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) { showPreviousStops.toggle() }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: showPreviousStops ? "chevron.up" : "chevron.down")
                                    .font(.caption.weight(.bold))
                                Text(showPreviousStops ? "Masquer les arrêts précédents" : "Voir les arrêts précédents")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                            }
                            .foregroundColor(accent)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    TrainDepartureStopTimeline(prevStops: departure.prevStops,
                                               stops: departure.stops,
                                               showPrevious: showPreviousStops,
                                               accent: accent,
                                               delayMin: isCancelled ? nil : delayMin,
                                               isCancelled: isCancelled,
                                               trainNumber: departure.headsign,
                                               realtime: realtime)
                }
                .padding(10)
            }
        }
        .background(.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(accent.opacity(0.14), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.03), radius: 4, y: 2)
        .overlay(alignment: .topTrailing) {
            if isCancelled {
                TrainCornerStatusBadge(text: "Supprimé", color: .red)
            } else if let dm = delayMin, dm > 0 {
                TrainCornerStatusBadge(text: "+\(dm) min", color: .orange)
            }
        }
        .onChange(of: expanded) { isExpanded in
            if !isExpanded { showPreviousStops = false }
        }
    }

    @ViewBuilder
    private var departureTimeColumn: some View {
        if let dm = delayMin, dm > 0, !isCancelled {
            VStack(alignment: .leading, spacing: 0) {
                Text(realTime(departure.time, plusMin: dm))
                    .font(.system(size: 16, weight: .bold).monospacedDigit())
                    .foregroundColor(.orange)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Text(departure.time)
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundColor(.secondary)
                    .strikethrough(true, color: .secondary)
                    .lineLimit(1)
            }
        } else {
            Text(departure.time)
                .font(.system(size: 16, weight: .bold).monospacedDigit())
                .foregroundColor(isCancelled ? .secondary : .primary)
                .strikethrough(isCancelled, color: .secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }
}

// MARK: - Ligne de resultat d'itineraire

struct TrainItineraryRow: View {
    let result: TrainItineraryResult
    var realtime: TrainRealtimeSnapshot?
    @State private var expanded = false

    private var firstLeg: TrainLeg? { result.legs.first }
    private var lastLeg: TrainLeg? { result.legs.last }

    private var firstLegStatus: TrainRealtimeSnapshot.StatusResult? {
        guard let leg = firstLeg else { return nil }
        return realtime?.status(trainNumber: leg.headsign, station: leg.from, depTime: leg.departure)
    }
    private var firstLegTripRT: TrainRealtimeSnapshot.TripRealtime? {
        guard let leg = firstLeg else { return nil }
        return realtime?.tripRealtime(tripId: leg.tripId)
    }
    private var firstLegCancelled: Bool {
        guard let leg = firstLeg else { return false }
        let tripCancelled = realtime?.tripRealtime(tripId: leg.tripId)?.cancelled ?? false
        return tripCancelled || firstLegStatus?.status == "cancelled"
    }
    private var firstLegDelayMin: Int? {
        guard let leg = firstLeg else { return nil }
        return delayMin(for: leg, station: leg.from, time: leg.departure)
    }
    private var lastLegArrivalDelayMin: Int? {
        guard let leg = lastLeg else { return nil }
        if result.legs.count == 1 {
            return firstLegDelayMin
        }
        return delayMin(for: leg, station: leg.to, time: leg.arrival) ?? delayMin(for: leg, station: leg.from, time: leg.departure)
    }
    private var lastLegCancelled: Bool {
        guard let leg = lastLeg else { return false }
        return legIsCancelled(leg)
    }
    private var firstLegPlatform: String? {
        guard let leg = firstLeg else { return nil }
        return legPlatform(leg)
    }

    private var hasCornerBadge: Bool {
        firstLegCancelled || (firstLegDelayMin ?? 0) > 0
    }

    var body: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 6) {
                        timeView(original: result.departure,
                                 delayedMin: firstLegCancelled ? nil : firstLegDelayMin,
                                 cancelled: firstLegCancelled)
                        Image(systemName: "arrow.right")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        timeView(original: result.arrival,
                                 delayedMin: lastLegCancelled ? nil : lastLegArrivalDelayMin,
                                 cancelled: lastLegCancelled)
                        Spacer(minLength: 0)
                        if let platform = firstLegPlatform, !platform.isEmpty {
                            TrainPlatformBadge(platform: platform, style: .compact)
                        }
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.bold))
                            .foregroundColor(.secondary)
                            .frame(width: 12)
                    }
                    HStack(spacing: 6) {
                        ForEach(Array(result.legs.enumerated()), id: \.offset) { idx, leg in
                            if idx > 0 {
                                Image(systemName: "arrow.right")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            TrainLineBadge(name: leg.lineName,
                                           colorHex: leg.lineColor,
                                           textColorHex: leg.lineTextColor)
                        }
                        if let transfer = result.transferStation {
                            Text("via \(transfer)")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        } else {
                            Text(result.routeLabel)
                                .font(.caption2.weight(.medium))
                                .foregroundColor(result.isNonStopDirect ? .green : .secondary)
                        }
                        Spacer(minLength: 0)
                        Text(result.duration)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
                .padding(.top, hasCornerBadge ? 4 : 0)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 14) {
                    Divider()
                    if let reason = firstLegTripRT?.reason, !reason.isEmpty {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                            Text(reason).font(.caption).foregroundColor(.secondary)
                        }
                    }
                    ForEach(Array(result.legs.enumerated()), id: \.offset) { idx, leg in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                TrainLineBadge(name: leg.lineName,
                                               colorHex: leg.lineColor,
                                               textColorHex: leg.lineTextColor)
                                Text(leg.headsign.isEmpty ? leg.to : leg.headsign)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                Spacer()
                                if let dm = legDelayMin(leg), dm > 0, !legIsCancelled(leg) {
                                    Text("+\(dm) min")
                                        .font(.caption2.weight(.bold))
                                        .foregroundColor(.orange)
                                } else if legIsCancelled(leg) {
                                    Text("Supprimé")
                                        .font(.caption2.weight(.bold))
                                        .foregroundColor(.red)
                                }
                                if let platform = legPlatform(leg), !platform.isEmpty {
                                    TrainPlatformBadge(platform: platform, style: .compact)
                                }
                                Text(leg.duration)
                                    .font(.caption.weight(.medium))
                                    .foregroundColor(.secondary)
                            }
                            TrainStopTimeline(stops: leg.stops,
                                              accent: trainHexColor(leg.lineColor),
                                              showArrival: true,
                                              delayMin: legDelayMin(leg),
                                              isCancelled: legIsCancelled(leg),
                                              trainNumber: leg.headsign,
                                              realtime: realtime)
                        }
                        if idx < result.legs.count - 1, let transfer = result.transferStation {
                            HStack(spacing: 6) {
                                Image(systemName: "figure.walk")
                                Text("Correspondance à \(transfer)")
                            }
                            .font(.caption.weight(.medium))
                            .foregroundColor(.orange)
                            .padding(.vertical, 4)
                        }
                    }
                }
                .padding(12)
            }
        }
        .background(.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color(.separator).opacity(0.35), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.03), radius: 4, y: 2)
        .overlay(alignment: .topTrailing) {
            if firstLegCancelled {
                TrainCornerStatusBadge(text: "Supprimé", color: .red)
            } else if let dm = firstLegDelayMin, dm > 0 {
                TrainCornerStatusBadge(text: "+\(dm) min", color: .orange)
            }
        }
    }

    private func legPlatform(_ leg: TrainLeg) -> String? {
        realtime?.platform(trainNumber: leg.headsign, station: leg.from, depTime: leg.departure)
    }

    private func delayMin(for leg: TrainLeg, station: String, time: String) -> Int? {
        let status = realtime?.status(trainNumber: leg.headsign, station: station, depTime: time)
        let tripDelay = realtime?.tripRealtime(tripId: leg.tripId)?.delaySec
        guard let sec = status?.delaySec ?? tripDelay, sec != 0 else { return nil }
        return Int((Double(sec) / 60).rounded())
    }

    private func legDelayMin(_ leg: TrainLeg) -> Int? {
        delayMin(for: leg, station: leg.from, time: leg.departure)
    }

    private func legIsCancelled(_ leg: TrainLeg) -> Bool {
        let tripCancelled = realtime?.tripRealtime(tripId: leg.tripId)?.cancelled ?? false
        let siriCancelled = realtime?.status(trainNumber: leg.headsign, station: leg.from, depTime: leg.departure)?.status == "cancelled"
        return tripCancelled || siriCancelled
    }

    /// Horaire avec, si retard, l'horaire prevu barre + le nouvel horaire en orange.
    @ViewBuilder
    private func timeView(original: String, delayedMin: Int?, cancelled: Bool) -> some View {
        if let dm = delayedMin, dm > 0, !cancelled {
            VStack(alignment: .leading, spacing: 0) {
                Text(TrainSchedulesService.addMinutes(original, dm))
                    .font(.system(size: 15, weight: .bold).monospacedDigit())
                    .foregroundColor(.orange)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Text(original)
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundColor(.secondary)
                    .strikethrough(true, color: .secondary)
                    .lineLimit(1)
            }
        } else {
            Text(original)
                .font(.system(size: 15, weight: .bold).monospacedDigit())
                .foregroundColor(cancelled ? .secondary : .primary)
                .strikethrough(cancelled, color: .secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }
}
