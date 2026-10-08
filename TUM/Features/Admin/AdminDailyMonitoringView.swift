import SwiftUI

// MARK: - Surveillance journalière (VehicleDailyMonitoring.js)

struct AdminDailyMonitoringView: View {
    @ObservedObject var vm: AdminVehicleMonitoringViewModel

    @State private var expandedTripId: String?
    @State private var tripDetails: [String: [AdminTripMonitoringStopDetail]] = [:]
    @State private var loadingTripIds: Set<String> = []
    @State private var upcomingPage = 1
    @State private var pastPage = 1

    private let tripsPerPage = 10

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            if vm.dailyLoading && vm.dailyBundle == nil {
                Spacer()
                ProgressView()
                Spacer()
            } else if let bundle = vm.dailyBundle {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        statsBar(bundle.stats)

                        if !bundle.activeTrips.isEmpty {
                            sectionHeader("Courses en cours", count: bundle.activeTrips.count, color: .green)
                            tripsWithHourSeparators(bundle.activeTrips, isActive: true, isPast: false)
                        }

                        if !bundle.upcomingTrips.isEmpty {
                            sectionHeader("Courses à venir", count: bundle.upcomingTrips.count, color: .blue)
                            tripsWithHourSeparators(paged(bundle.upcomingTrips, page: upcomingPage), isActive: false, isPast: false)
                            paginationControls(
                                currentPage: upcomingPage,
                                totalItems: bundle.upcomingTrips.count,
                                onChange: { upcomingPage = $0 }
                            )
                        }

                        if !bundle.pastTrips.isEmpty {
                            sectionHeader("Courses passées", count: bundle.pastTrips.count, color: .secondary)
                            tripsWithHourSeparators(paged(bundle.pastTrips, page: pastPage), isActive: false, isPast: true)
                            paginationControls(
                                currentPage: pastPage,
                                totalItems: bundle.pastTrips.count,
                                onChange: { pastPage = $0 }
                            )
                        }

                        if bundle.activeTrips.isEmpty && bundle.upcomingTrips.isEmpty && bundle.pastTrips.isEmpty {
                            EmptyStateView(
                                icon: "calendar",
                                title: "Aucune course",
                                subtitle: "Pas de course planifiée pour cette date."
                            )
                            .padding(.top, 32)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 16)
                }
            } else {
                Spacer()
                EmptyStateView(
                    icon: "calendar",
                    title: "Aucune course",
                    subtitle: "Pas de données de surveillance pour cette date."
                )
                Spacer()
            }
        }
        .refreshable { await vm.reloadDaily() }
        .onChange(of: vm.dailyDate) { _ in
            expandedTripId = nil
            tripDetails = [:]
            upcomingPage = 1
            pastPage = 1
        }
    }

    private var headerBar: some View {
        HStack {
            Label("Surveillance journalière", systemImage: "calendar")
                .font(.subheadline.weight(.semibold))

            Spacer()

            Picker("Date", selection: $vm.dailyDate) {
                ForEach(AdminVehicleMonitoringAPI.dailyDateOptions(), id: \.self) { date in
                    Text(AdminVehicleMonitoringAPI.dailyDateLabel(date)).tag(date)
                }
            }
            .pickerStyle(.menu)

            Button {
                Task { await vm.reloadDaily() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.subheadline)
            }
            .disabled(vm.dailyLoading)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
    }

    private func statsBar(_ stats: AdminDailyMonitoringStats) -> some View {
        HStack(spacing: 12) {
            Text("\(stats.totalTrips) courses")
                .font(.caption)
                .foregroundStyle(.secondary)
            if stats.activeTrips > 0 {
                Text("·")
                    .foregroundStyle(.tertiary)
                Text("\(stats.activeTrips) en cours")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
            }
            if stats.activeTrips > 0, stats.avgDelayMinutes != 0 {
                Text("·")
                    .foregroundStyle(.tertiary)
                Text("Retard moy. \(stats.avgDelayMinutes > 0 ? "+" : "")\(stats.avgDelayMinutes) min")
                    .font(.caption)
                    .foregroundStyle(stats.avgDelayMinutes > 0 ? .red : .orange)
            }
            Spacer()
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
    }

    private func sectionHeader(_ title: String, count: Int, color: Color) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(color)
            Text("(\(count))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func tripsWithHourSeparators(_ trips: [AdminDailyMonitoringTrip], isActive: Bool, isPast: Bool) -> some View {
        let grouped = Dictionary(grouping: trips, by: \.departureHour)
        let hours = grouped.keys.sorted(by: >)

        VStack(alignment: .leading, spacing: 8) {
            ForEach(hours, id: \.self) { hour in
                HStack(spacing: 8) {
                    Text("\(hour)h")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Rectangle()
                        .fill(Color(.separator))
                        .frame(height: 1)
                        .overlay {
                            GeometryReader { geo in
                                Path { path in
                                    path.move(to: .zero)
                                    path.addLine(to: CGPoint(x: geo.size.width, y: 0))
                                }
                                .stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                .foregroundStyle(Color(.separator))
                            }
                        }
                }
                .padding(.top, 4)

                ForEach(grouped[hour] ?? []) { trip in
                    tripAccordion(trip, isActive: isActive, isPast: isPast)
                }
            }
        }
    }

    private func tripAccordion(_ trip: AdminDailyMonitoringTrip, isActive: Bool, isPast: Bool) -> some View {
        let isExpanded = expandedTripId == trip.tripId
        let details = tripDetails[trip.tripId]
        let isLoading = loadingTripIds.contains(trip.tripId)
        let style = tripRowStyle(trip: trip, isActive: isActive, isPast: isPast)

        return VStack(spacing: 0) {
            Button {
                Task { await toggleTrip(trip) }
            } label: {
                HStack(spacing: 10) {
                    RouteLineBadge(label: trip.lineLabel, routeColor: trip.routeColor)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            Text(AdminVehicleMonitoringAPI.tripDestinationLabel(trip.tripHeadsign))
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                        }
                        Text("\(AdminVehicleMonitoringAPI.formatGTFSTimeShort(trip.departureTime)) → \(AdminVehicleMonitoringAPI.formatGTFSTimeShort(trip.arrivalTime))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 0)

                    if let badge = trip.delayBadgeText {
                        Text(badge)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(delayBadgeBackground(trip.avgDelayMinutes), in: Capsule())
                            .foregroundStyle(delayBadgeForeground(trip.avgDelayMinutes))
                    }

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .padding(12)
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider()
                Group {
                    if isLoading {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 20)
                    } else if let details, !details.isEmpty {
                        VStack(spacing: 6) {
                            ForEach(details) { stop in
                                stopDetailRow(stop)
                            }
                        }
                        .padding(10)
                    } else {
                        Text("Aucune donnée disponible")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                    }
                }
                .background(Color(.tertiarySystemGroupedBackground))
            }
        }
        .background(style.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .leading) {
            if let accent = style.accent {
                RoundedRectangle(cornerRadius: 2)
                    .fill(accent)
                    .frame(width: 4)
                    .padding(.vertical, 4)
            }
        }
        .opacity(isPast ? 0.78 : 1)
    }

    private func stopDetailRow(_ stop: AdminTripMonitoringStopDetail) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(stop.stopName)
                    .font(.caption.weight(.medium))
                    .lineLimit(2)
                AdminTripStopTimesView(
                    scheduledTime: stop.scheduledTime,
                    actualTime: stop.actualTime,
                    delayMinutes: stop.delayMinutes,
                    hasRealtime: stop.hasRealtime
                )
            }
            Spacer(minLength: 0)
            if stop.hasRealtime, let delay = stop.delayMinutes {
                AdminTripStopDelayBadge(delayMinutes: delay)
            }
        }
        .padding(8)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 8))
    }

    private func toggleTrip(_ trip: AdminDailyMonitoringTrip) async {
        if expandedTripId == trip.tripId {
            expandedTripId = nil
            return
        }
        expandedTripId = trip.tripId
        guard tripDetails[trip.tripId] == nil,
              let networkId = vm.selectedNetworkId else { return }

        loadingTripIds.insert(trip.tripId)
        defer { loadingTripIds.remove(trip.tripId) }

        let details = await AdminVehicleMonitoringAPI.fetchTripMonitoringDetails(
            trip: trip,
            networkId: networkId,
            date: vm.dailyDate
        )
        tripDetails[trip.tripId] = details
    }

    private func paged(_ trips: [AdminDailyMonitoringTrip], page: Int) -> [AdminDailyMonitoringTrip] {
        let start = (page - 1) * tripsPerPage
        guard start < trips.count else { return [] }
        return Array(trips[start..<min(start + tripsPerPage, trips.count)])
    }

    @ViewBuilder
    private func paginationControls(currentPage: Int, totalItems: Int, onChange: @escaping (Int) -> Void) -> some View {
        let totalPages = max(1, Int(ceil(Double(totalItems) / Double(tripsPerPage))))
        if totalPages > 1 {
            HStack {
                Button {
                    onChange(max(1, currentPage - 1))
                } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(currentPage <= 1)

                Text("\(currentPage) / \(totalPages)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button {
                    onChange(min(totalPages, currentPage + 1))
                } label: {
                    Image(systemName: "chevron.right")
                }
                .disabled(currentPage >= totalPages)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        }
    }

    private struct TripRowStyle {
        let background: Color
        let accent: Color?
    }

    private func tripRowStyle(trip: AdminDailyMonitoringTrip, isActive: Bool, isPast: Bool) -> TripRowStyle {
        if isPast {
            return TripRowStyle(background: Color(.tertiarySystemGroupedBackground), accent: nil)
        }
        if let delay = trip.avgDelayMinutes {
            if delay == 0 {
                return TripRowStyle(background: Color.green.opacity(0.08), accent: .green)
            }
            if delay > 0 {
                return TripRowStyle(background: Color.red.opacity(0.08), accent: .red)
            }
            return TripRowStyle(background: Color.orange.opacity(0.08), accent: .orange)
        }
        if isActive {
            return TripRowStyle(background: Color.green.opacity(0.08), accent: .green)
        }
        return TripRowStyle(background: Color(.secondarySystemGroupedBackground), accent: nil)
    }

    private func delayColor(_ delay: Int) -> Color {
        if delay == 0 { return .green }
        if delay > 0 { return .red }
        return .orange
    }

    private func delayBadgeBackground(_ delay: Int?) -> Color {
        guard let delay else { return Color.gray.opacity(0.15) }
        if delay == 0 { return Color.green.opacity(0.15) }
        if delay > 0 { return Color.red.opacity(0.15) }
        return Color.orange.opacity(0.15)
    }

    private func delayBadgeForeground(_ delay: Int?) -> Color {
        guard let delay else { return .secondary }
        if delay == 0 { return .green }
        if delay > 0 { return .red }
        return .orange
    }
}
