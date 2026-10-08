import SwiftUI

struct TrainLineDetailView: View {
    let hash: String
    let lineName: String
    let colorHex: String
    let textColorHex: String

    @State private var detail: SncfLineDetail?
    @State private var loading = true
    @State private var errorText: String?

    @State private var selectedDate: String = TrainDateUtils.compact(Date())
    @State private var directionFilter: Int? = nil
    @State private var tripIndex = 0

    private var accent: Color { trainHexColor(colorHex) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if loading {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                } else if let detail {
                    headerCard(detail)
                    datePickerSection(detail)
                    directionSection(detail)
                    tripSection(detail)
                } else {
                    Text(errorText ?? "Ligne indisponible.")
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(lineName)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        loading = true
        do {
            let d = try await TrainDataService.shared.loadLineDetail(hash: hash)
            detail = d
            // Si aujourd'hui n'a pas de circulation, prendre la 1ere date disponible.
            let dates = availableDates(d)
            if !dates.contains(selectedDate), let first = dates.first(where: { $0 >= selectedDate }) ?? dates.first {
                selectedDate = first
            }
        } catch {
            errorText = error.localizedDescription
        }
        loading = false
    }

    // MARK: Sections

    private func headerCard(_ d: SncfLineDetail) -> some View {
        HStack(spacing: 12) {
            TrainLineBadge(name: d.shortName, colorHex: colorHex, textColorHex: textColorHex)
            VStack(alignment: .leading, spacing: 2) {
                Text(d.longName).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text("\(d.type) · \(d.region ?? "")")
                    .font(.caption).foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func datePickerSection(_ d: SncfLineDetail) -> some View {
        let dates = upcomingDates(d)
        return VStack(alignment: .leading, spacing: 8) {
            Text("Dates de circulation").font(.caption.weight(.semibold)).foregroundColor(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(dates, id: \.self) { date in
                        let isSel = date == selectedDate
                        Button {
                            selectedDate = date
                            tripIndex = 0
                        } label: {
                            Text(dateLabel(date))
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .background(isSel ? accent : Color(.secondarySystemBackground))
                                .foregroundColor(isSel ? .white : .primary)
                                .clipShape(Capsule())
                        }
                    }
                }
            }
            if dates.isEmpty {
                Text("Aucune date de circulation à venir.").font(.caption).foregroundColor(.secondary)
            }
        }
    }

    @ViewBuilder
    private func directionSection(_ d: SncfLineDetail) -> some View {
        let dirs = directions(d, date: selectedDate)
        if dirs.count > 1 {
            Picker("Direction", selection: Binding(
                get: { directionFilter ?? dirs.first ?? 0 },
                set: { directionFilter = $0; tripIndex = 0 }
            )) {
                ForEach(dirs, id: \.self) { dir in
                    Text(directionLabel(d, dir: dir)).tag(dir)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    @ViewBuilder
    private func tripSection(_ d: SncfLineDetail) -> some View {
        let trips = filteredTrips(d)
        if trips.isEmpty {
            Text("Aucun train à cette date.").foregroundColor(.secondary).padding(.top, 8)
        } else {
            let idx = min(max(tripIndex, 0), trips.count - 1)
            let trip = trips[idx]
            VStack(spacing: 12) {
                HStack {
                    Button { tripIndex = max(0, idx - 1) } label: {
                        Image(systemName: "chevron.left").font(.body.weight(.semibold))
                    }
                    .disabled(idx == 0)
                    Spacer()
                    VStack(spacing: 2) {
                        Text("Train n° \(trip.headsign.isEmpty ? trip.id : trip.headsign)")
                            .font(.subheadline.weight(.semibold))
                        Text("\(idx + 1) / \(trips.count)")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    Spacer()
                    Button { tripIndex = min(trips.count - 1, idx + 1) } label: {
                        Image(systemName: "chevron.right").font(.body.weight(.semibold))
                    }
                    .disabled(idx == trips.count - 1)
                }
                .foregroundColor(accent)

                Divider()
                TrainStopTimeline(
                    stops: trip.stops.map { SncfStop(n: $0.n,
                                                     a: TrainSchedulesService.normalizeTime($0.a),
                                                     d: TrainSchedulesService.normalizeTime($0.d)) },
                    accent: accent,
                    showArrival: true
                )
            }
            .padding(12)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    // MARK: Helpers

    private func availableDates(_ d: SncfLineDetail) -> [String] {
        var set = Set<String>()
        for trip in d.trips { for date in trip.dates { set.insert(date) } }
        return set.sorted()
    }

    private func upcomingDates(_ d: SncfLineDetail) -> [String] {
        let today = TrainDateUtils.compact(Date())
        return availableDates(d).filter { $0 >= today }.prefix(60).map { $0 }
    }

    private func directions(_ d: SncfLineDetail, date: String) -> [Int] {
        var set = Set<Int>()
        for trip in d.trips where trip.dates.contains(date) { set.insert(trip.dir) }
        return set.sorted()
    }

    private func directionLabel(_ d: SncfLineDetail, dir: Int) -> String {
        if let trip = d.trips.first(where: { $0.dir == dir && !$0.stops.isEmpty }) {
            return "→ \(trip.stops.last?.n ?? "Direction \(dir)")"
        }
        return "Direction \(dir)"
    }

    private func filteredTrips(_ d: SncfLineDetail) -> [SncfTrip] {
        let dirs = directions(d, date: selectedDate)
        let activeDir = directionFilter ?? dirs.first
        return d.trips
            .filter { $0.dates.contains(selectedDate) && (dirs.count <= 1 || $0.dir == activeDir) }
            .sorted { ($0.stops.first?.d ?? "99:99") < ($1.stops.first?.d ?? "99:99") }
    }

    private func dateLabel(_ compact: String) -> String {
        guard let date = TrainDateUtils.dateCompactFormatter.date(from: compact) else { return compact }
        return TrainDateUtils.relativeLabel(date)
    }
}
