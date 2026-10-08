import SwiftUI

// MARK: - Statistiques ponctualité (VehicleMonitoring.js → renderStatsTab)

struct AdminMonitoringStatsView: View {
    @ObservedObject var vm: AdminVehicleMonitoringViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerBar

                if vm.statsLoading && vm.punctualityStats == nil {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.top, 48)
                } else if let stats = vm.punctualityStats {
                    kpiGrid(stats)

                    if (stats.tripsWithData ?? 0) > 0 || (stats.totalTrips ?? 0) > 0 {
                        chartsSection(stats)
                    }
                } else {
                    emptyState
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 16)
        }
        .refreshable { await vm.reloadStats() }
    }

    private var headerBar: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Ponctualité du jour")
                    .font(.subheadline.weight(.semibold))
                Text("Statistiques calculées sur les courses de la journée en cours.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Task { await vm.reloadStats() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.subheadline)
            }
            .disabled(vm.statsLoading)
        }
        .padding(.top, 8)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "clock")
                .font(.title2)
                .foregroundStyle(.secondary)
            Text("Aucune donnée pour aujourd'hui")
                .font(.subheadline.weight(.medium))
            Text("Les courses seront enregistrées dès qu'elles circulent.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private func kpiGrid(_ stats: AdminPunctualityStats) -> some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
            kpiCard(
                icon: "bus.fill",
                title: "Courses",
                value: "\(stats.totalTrips ?? 0)",
                subtitle: "\(stats.completedTrips ?? 0) terminées",
                tint: .secondary
            )
            kpiCard(
                icon: "checkmark.circle.fill",
                title: "À l'heure",
                value: String(format: "%.0f%%", stats.onTimePctDisplay),
                subtitle: "\(stats.tripsOnTime ?? 0) / \(stats.tripsWithData ?? 0)",
                tint: .green
            )
            kpiCard(
                icon: "exclamationmark.triangle.fill",
                title: "En retard",
                value: String(format: "%.0f%%", stats.latePctDisplay),
                subtitle: "\(stats.tripsLate ?? 0) / \(stats.tripsWithData ?? 0)",
                tint: .red
            )
            kpiCard(
                icon: (stats.averageDelaySeconds ?? 0) >= 0 ? "arrow.down.circle" : "arrow.up.circle",
                title: (stats.averageDelaySeconds ?? 0) >= 0 ? "Retard moy." : "Avance moy.",
                value: AdminVehicleMonitoringAPI.formatDelay(seconds: stats.averageDelaySeconds),
                subtitle: "\(stats.tripsLate ?? 0) retard · \(stats.tripsEarly ?? 0) avance",
                tint: .secondary
            )
        }
    }

    private func kpiCard(icon: String, title: String, value: String, subtitle: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.medium))
                .foregroundStyle(tint)
            Text(value)
                .font(.title2.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private func chartsSection(_ stats: AdminPunctualityStats) -> some View {
        VStack(spacing: 10) {
            if (stats.tripsWithData ?? 0) > 0 {
                scoreCard(stats)
                tripDistributionCard(stats)
            }
            if (stats.totalTrips ?? 0) > 0 {
                tripStatusCard(stats)
            }
        }
    }

    private func scoreCard(_ stats: AdminPunctualityStats) -> some View {
        let score = stats.punctualityScore
        let color = scoreColor(score)

        return VStack(alignment: .leading, spacing: 8) {
            Text("Score de ponctualité")
                .font(.caption.weight(.semibold))
            Text("% de courses non en retard")
                .font(.caption2)
                .foregroundStyle(.secondary)

            HStack(spacing: 16) {
                ZStack {
                    Circle()
                        .stroke(Color(.systemGray5), lineWidth: 7)
                    Circle()
                        .trim(from: 0, to: min(max(score / 100, 0), 1))
                        .stroke(color, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text(String(format: "%.0f%%", score))
                        .font(.title3.weight(.bold))
                }
                .frame(width: 96, height: 96)

                VStack(alignment: .leading, spacing: 6) {
                    Text(scoreBadge(score))
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(color.opacity(0.15), in: Capsule())
                        .foregroundStyle(color)
                    Text(scoreDescription(score))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private func tripDistributionCard(_ stats: AdminPunctualityStats) -> some View {
        let onTime = stats.tripsOnTime ?? 0
        let late = stats.tripsLate ?? 0
        let early = stats.tripsEarly ?? 0
        let total = max(onTime + late + early, 1)

        return VStack(alignment: .leading, spacing: 10) {
            Text("Répartition des courses")
                .font(.caption.weight(.semibold))
            Text("À l'heure / retard / avance")
                .font(.caption2)
                .foregroundStyle(.secondary)

            GeometryReader { geo in
                HStack(spacing: 0) {
                    if onTime > 0 {
                        Rectangle()
                            .fill(Color.green)
                            .frame(width: geo.size.width * CGFloat(onTime) / CGFloat(total))
                    }
                    if late > 0 {
                        Rectangle()
                            .fill(Color.red)
                            .frame(width: geo.size.width * CGFloat(late) / CGFloat(total))
                    }
                    if early > 0 {
                        Rectangle()
                            .fill(Color.blue)
                            .frame(width: geo.size.width * CGFloat(early) / CGFloat(total))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .frame(height: 20)

            HStack(spacing: 12) {
                legendDot(color: .green, label: "À l'heure", count: onTime)
                legendDot(color: .red, label: "Retard", count: late)
                legendDot(color: .blue, label: "Avance", count: early)
            }
            .font(.caption2)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private func tripStatusCard(_ stats: AdminPunctualityStats) -> some View {
        let completed = stats.completedTrips ?? 0
        let active = stats.activeTrips
        let total = max(stats.totalTrips ?? 0, 1)

        return VStack(alignment: .leading, spacing: 10) {
            Text("Courses du jour")
                .font(.caption.weight(.semibold))
            Text("Terminées / en cours")
                .font(.caption2)
                .foregroundStyle(.secondary)

            GeometryReader { geo in
                HStack(spacing: 0) {
                    if completed > 0 {
                        Rectangle()
                            .fill(Color.green)
                            .frame(width: geo.size.width * CGFloat(completed) / CGFloat(total))
                    }
                    if active > 0 {
                        Rectangle()
                            .fill(Color.blue)
                            .frame(width: geo.size.width * CGFloat(active) / CGFloat(total))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .frame(height: 20)

            HStack(spacing: 12) {
                legendDot(color: .green, label: "Terminées", count: completed)
                legendDot(color: .blue, label: "En cours", count: active)
            }
            .font(.caption2)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private func legendDot(color: Color, label: String, count: Int) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text("\(label) (\(count))")
                .foregroundStyle(.secondary)
        }
    }

    private func scoreColor(_ score: Double) -> Color {
        if score >= 80 { return .green }
        if score >= 50 { return .orange }
        return .red
    }

    private func scoreBadge(_ score: Double) -> String {
        if score >= 80 { return "Excellent" }
        if score >= 50 { return "Correct" }
        return "À améliorer"
    }

    private func scoreDescription(_ score: Double) -> String {
        if score >= 80 { return "La majorité des courses n'est pas en retard." }
        if score >= 50 { return "Quelques retards à surveiller." }
        if score > 0 { return "De nombreux retards détectés." }
        return "Toutes les courses sont en retard."
    }
}
