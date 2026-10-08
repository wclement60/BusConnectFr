import SwiftUI

// MARK: - ViewModel

@MainActor
final class TrainItineraryViewModel: ObservableObject {
    @Published var date = Date()
    @Published var time = Date()

    // Onglet Departs
    @Published var departureStation = ""
    @Published var departures: [TrainDeparture] = []
    @Published var loadingDepartures = false
    @Published var departuresError: String?
    @Published var recentStations: [String] = []
    private var didSearchDepartures = false
    private var rawDepartures: [TrainDeparture] = []

    // Temps reel (uniquement pour aujourd'hui)
    @Published var realtime: TrainRealtimeSnapshot?
    private var resolvedDepartureStation = ""

    // Onglet Itineraire
    @Published var fromStation = ""
    @Published var toStation = ""
    @Published var directResults: [TrainItineraryResult] = []
    @Published var transferResults: [TrainItineraryResult] = []
    @Published var loadingItinerary = false
    @Published var didSearchItinerary = false

    private let recentsKey = "train_recent_stations"

    init() { recentStations = UserDefaults.standard.stringArray(forKey: recentsKey) ?? [] }

    var dateStr: String { TrainDateUtils.compact(date) }
    var timeStr: String { TrainDateUtils.hhmm(time) }

    var hasDepartureResults: Bool { didSearchDepartures }

    // MARK: Departs

    func selectDeparture(_ name: String) {
        departureStation = name
        Task { await loadDepartures() }
    }

    func loadDepartures() async {
        let station = departureStation.trimmingCharacters(in: .whitespaces)
        guard !station.isEmpty else { return }
        loadingDepartures = true
        departuresError = nil
        didSearchDepartures = true
        let results = await TrainSchedulesService.shared.getStationDepartures(
            station: station, dateStr: dateStr, timeStr: timeStr)
        rawDepartures = results
        resolvedDepartureStation = station
        departures = filterVisibleDepartures(results)
        loadingDepartures = false
        addRecent(station)
        if isToday {
            Task { await refreshRealtimeIfToday() }
        } else {
            realtime = nil
        }
    }

    var isToday: Bool { Calendar.current.isDateInToday(date) }
    var departureStationName: String { resolvedDepartureStation }

    private var lastRealtimeFetch: Date?

    func refreshRealtimeIfToday() async {
        guard isToday, !rawDepartures.isEmpty else {
            if !rawDepartures.isEmpty { departures = filterVisibleDepartures(rawDepartures) }
            return
        }

        // Affiche tout de suite un cache recent pendant le rafraichissement reseau.
        if let stale = await TrainRealtimeService.shared.cachedSnapshot() {
            realtime = stale
            departures = filterVisibleDepartures(rawDepartures)
        }

        lastRealtimeFetch = Date()
        realtime = await TrainRealtimeService.shared.snapshot()
        departures = filterVisibleDepartures(rawDepartures)
    }

    /// Rafraichit le tableau : filtre horaire a chaque tick, temps reel max 1x/min.
    func refreshDepartureBoard() async {
        guard !rawDepartures.isEmpty else { return }
        departures = filterVisibleDepartures(rawDepartures)
        guard isToday else { return }
        let now = Date()
        if let last = lastRealtimeFetch, now.timeIntervalSince(last) < 60 { return }
        await refreshRealtimeIfToday()
    }

    /// Filtre les departs deja passes (comme le web) ; conserve retards et suppressions.
    private func filterVisibleDepartures(_ deps: [TrainDeparture]) -> [TrainDeparture] {
        let filterTime = isToday ? TrainDateUtils.hhmm(Date()) : timeStr
        guard let filterMin = TrainSchedulesService.minutes(filterTime) else { return deps }

        return deps.filter { dep in
            guard let depMin = TrainSchedulesService.minutes(dep.time) else { return false }
            if depMin >= filterMin { return true }

            // Train annule : on le garde pour afficher l'info
            if realtime?.tripRealtime(tripId: dep.tripId)?.cancelled == true { return true }
            if realtime?.status(trainNumber: dep.headsign, station: resolvedDepartureStation, depTime: dep.time)?.status == "cancelled" {
                return true
            }

            // Retard : garder si le depart effectif n'est pas encore passe
            let delaySec = realtime?.status(trainNumber: dep.headsign, station: resolvedDepartureStation, depTime: dep.time)?.delaySec
                ?? realtime?.tripRealtime(tripId: dep.tripId)?.delaySec
            if let delaySec, delaySec > 0 {
                let realMin = depMin + Int((Double(delaySec) / 60).rounded())
                return realMin >= filterMin
            }
            return false
        }
    }

    private func addRecent(_ name: String) {
        var list = recentStations.filter { $0.caseInsensitiveCompare(name) != .orderedSame }
        list.insert(name, at: 0)
        list = Array(list.prefix(6))
        recentStations = list
        UserDefaults.standard.set(list, forKey: recentsKey)
    }

    // MARK: Itineraire

    func swap() {
        let tmp = fromStation
        fromStation = toStation
        toStation = tmp
        Task { await searchItineraryIfReady() }
    }

    func searchItineraryIfReady() async {
        let from = fromStation.trimmingCharacters(in: .whitespaces)
        let to = toStation.trimmingCharacters(in: .whitespaces)
        guard !from.isEmpty, !to.isEmpty else { return }
        loadingItinerary = true
        didSearchItinerary = true
        let res = await TrainSchedulesService.shared.findItinerary(
            from: from, to: to, dateStr: dateStr, timeStr: timeStr)
        directResults = res.direct
        transferResults = res.withTransfer
        loadingItinerary = false
        if isToday, !(directResults.isEmpty && transferResults.isEmpty) {
            if let stale = await TrainRealtimeService.shared.cachedSnapshot() {
                realtime = stale
            }
            Task {
                lastRealtimeFetch = Date()
                realtime = await TrainRealtimeService.shared.snapshot()
            }
        }
    }

    func refreshItineraryRealtime() async {
        guard isToday, didSearchItinerary else { return }
        guard !(directResults.isEmpty && transferResults.isEmpty) else { return }
        let now = Date()
        if let last = lastRealtimeFetch, now.timeIntervalSince(last) < 60 { return }

        if let stale = await TrainRealtimeService.shared.cachedSnapshot() {
            realtime = stale
        }
        lastRealtimeFetch = now
        realtime = await TrainRealtimeService.shared.snapshot()
    }

    func refreshAfterDateTimeChange(tab: Int) {
        if tab == 0, !departureStation.isEmpty {
            Task { await loadDepartures() }
        } else if tab == 1 {
            Task { await searchItineraryIfReady() }
        }
    }
}

// MARK: - Vue principale

struct TrainItineraryView: View {
    @StateObject private var vm = TrainItineraryViewModel()
    @State private var tab = 0
    @State private var visibleDepartureCount = 5
    @State private var showDatePicker = false
    @State private var showTimePicker = false

    private let sncfBlue = trainHexColor("0749FF")
    private let pageSize = 5
    private let realtimeTimer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                modePicker
                searchCard
                scheduleBar
                if tab == 0 { departuresTab } else { itineraryTab }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("Horaires de train")
        .navigationBarTitleDisplayMode(.large)
        .scrollDismissesKeyboard(.interactively)
        .task {
            _ = try? await TrainDataService.shared.warmup()
            if Calendar.current.isDateInToday(vm.date) {
                TrainRealtimeService.shared.preloadIfNeeded()
            }
        }
        .onChange(of: vm.date) { _ in vm.refreshAfterDateTimeChange(tab: tab) }
        .onChange(of: vm.time) { _ in vm.refreshAfterDateTimeChange(tab: tab) }
        .onReceive(realtimeTimer) { _ in
            Task {
                if tab == 0 {
                    await vm.refreshDepartureBoard()
                } else {
                    await vm.refreshItineraryRealtime()
                }
            }
        }
        .sheet(isPresented: $showDatePicker) { datePickerSheet }
        .sheet(isPresented: $showTimePicker) { timePickerSheet }
    }

    // MARK: Mode

    private var modePicker: some View {
        Picker("Mode", selection: $tab) {
            Text("Départs").tag(0)
            Text("Itinéraire").tag(1)
        }
        .pickerStyle(.segmented)
    }

    // MARK: Carte recherche

    @ViewBuilder
    private var searchCard: some View {
        if tab == 0 {
            departureSearchCard
        } else {
            itinerarySearchCard
        }
    }

    private var departureSearchCard: some View {
        TrainSurfaceCard {
            VStack(alignment: .leading, spacing: 0) {
                TrainStationSearchField(
                    placeholder: "Rechercher une gare",
                    systemIcon: "magnifyingglass",
                    text: $vm.departureStation,
                    onSelect: { vm.selectDeparture($0) },
                    style: .embedded
                )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
    }

    private var itinerarySearchCard: some View {
        TrainSurfaceCard {
            HStack(alignment: .center, spacing: 12) {
                VStack(spacing: 0) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 9, height: 9)
                    ForEach(0..<3, id: \.self) { _ in
                        Circle()
                            .fill(Color(.tertiaryLabel))
                            .frame(width: 2, height: 2)
                            .padding(.vertical, 2)
                    }
                    Image(systemName: "mappin.circle.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.red)
                }
                .frame(width: 14)

                VStack(spacing: 0) {
                    TrainStationSearchField(
                        placeholder: "Gare de départ",
                        systemIcon: "circle",
                        text: $vm.fromStation,
                        onSelect: { _ in Task { await vm.searchItineraryIfReady() } },
                        style: .embedded,
                        showBottomDivider: true
                    )

                    TrainStationSearchField(
                        placeholder: "Gare d'arrivée",
                        systemIcon: "mappin.circle",
                        text: $vm.toStation,
                        onSelect: { _ in Task { await vm.searchItineraryIfReady() } },
                        style: .embedded
                    )
                }

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    vm.swap()
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 36, height: 36)
                        .background(Color(.tertiarySystemFill), in: Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
    }

    // MARK: Date & heure

    private var scheduleBar: some View {
        HStack(spacing: 10) {
            Button { showDatePicker = true } label: {
                schedulePill(icon: "calendar", label: TrainDateUtils.displayDate(vm.date))
            }
            .buttonStyle(.plain)

            Button { showTimePicker = true } label: {
                schedulePill(icon: "clock", label: TrainDateUtils.hhmm(vm.time))
            }
            .buttonStyle(.plain)

            Spacer(minLength: 0)
        }
    }

    private var datePickerSheet: some View {
        NavigationStack {
            VStack {
                DatePicker("Date", selection: $vm.date, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                    .padding()
                Spacer(minLength: 0)
            }
            .navigationTitle("Choisir une date")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("OK") { showDatePicker = false }
                        .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var timePickerSheet: some View {
        NavigationStack {
            VStack {
                DatePicker("Heure", selection: $vm.time, displayedComponents: .hourAndMinute)
                    .datePickerStyle(.wheel)
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                    .padding()
                Spacer(minLength: 0)
            }
            .navigationTitle("Choisir une heure")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("OK") { showTimePicker = false }
                        .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.height(320)])
    }

    private func schedulePill(icon: String, label: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(label)
                .font(.subheadline.weight(.medium))
                .monospacedDigit()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color(.separator).opacity(0.3), lineWidth: 0.5)
        )
    }

    // MARK: Onglet Departs

    private var departuresTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            if vm.departureStation.isEmpty && !vm.recentStations.isEmpty {
                recentStationsView
            }

            if vm.loadingDepartures {
                loadingState
            } else if let err = vm.departuresError {
                emptyState(icon: "exclamationmark.triangle", text: err)
            } else if vm.hasDepartureResults {
                if vm.departures.isEmpty {
                    emptyState(icon: "tram", text: "Aucun train trouvé à partir de cette heure.")
                } else {
                    resultsHeader(count: vm.departures.count, label: "départs")
                    let visible = Array(vm.departures.prefix(visibleDepartureCount))
                    LazyVStack(spacing: 10) {
                        ForEach(visible) { dep in
                            TrainDepartureRow(departure: dep,
                                              realtime: vm.realtime,
                                              stationName: vm.departureStationName)
                        }
                    }
                    if vm.departures.count > visibleDepartureCount {
                        seeMoreButton { visibleDepartureCount += pageSize }
                    }
                }
            }
        }
        .onChange(of: vm.departureStationName) { _ in
            visibleDepartureCount = pageSize
        }
    }

    private var recentStationsView: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Récentes")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .tracking(0.4)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(vm.recentStations, id: \.self) { name in
                        Button { vm.selectDeparture(name) } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.caption2)
                                Text(name)
                                    .lineLimit(1)
                            }
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(.background, in: Capsule())
                            .overlay(Capsule().stroke(Color(.separator).opacity(0.35), lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: Onglet Itineraire

    private var itineraryTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            if vm.loadingItinerary {
                loadingState
            } else if vm.didSearchItinerary {
                ItineraryResultsView(direct: vm.directResults,
                                     transfer: vm.transferResults,
                                     realtime: vm.realtime)
            }
        }
    }

    private func resultsHeader(count: Int, label: String) -> some View {
        HStack {
            Text("\(count) \(label)")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
            if vm.isToday {
                HStack(spacing: 4) {
                    Circle().fill(Color.green).frame(width: 6, height: 6)
                    Text("Temps réel")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 2)
    }

    private var loadingState: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text("Recherche…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    private func emptyState(icon: String, text: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(.tertiary)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    private func seeMoreButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text("Voir plus")
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(sncfBlue)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Resultats itineraire (avec filtres)

private struct ItineraryResultsView: View {
    let direct: [TrainItineraryResult]
    let transfer: [TrainItineraryResult]
    var realtime: TrainRealtimeSnapshot?
    @State private var filter = 0
    @State private var visibleCount = 5

    private let pageSize = 5

    private var all: [TrainItineraryResult] {
        switch filter {
        case 1:
            return directFilterResults
        case 2:
            return (direct + transfer).sorted { durationMin($0) < durationMin($1) }
        default:
            return directFilterResults + directWithManyStops + sortedTransfers
        }
    }

    /// Sans correspondance, 0 arrêt — triés par départ.
    private var directFilterResults: [TrainItineraryResult] {
        direct.filter(\.isDirectRoute).sorted { $0.departure < $1.departure }
    }

    /// Même train mais avec au moins 1 arrêt entre A et B.
    private var directWithManyStops: [TrainItineraryResult] {
        direct.filter { !$0.isDirectRoute }.sorted { $0.departure < $1.departure }
    }

    private var sortedTransfers: [TrainItineraryResult] {
        transfer.sorted { $0.departure < $1.departure }
    }

    private func durationMin(_ r: TrainItineraryResult) -> Int {
        guard let d = TrainSchedulesService.minutes(r.departure),
              let a = TrainSchedulesService.minutes(r.arrival) else { return 9999 }
        var m = a - d
        if m < 0 { m += 24 * 60 }
        return m
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Filtre", selection: $filter) {
                Text("Tous").tag(0)
                Text("Direct").tag(1)
                Text("Le + rapide").tag(2)
            }
            .pickerStyle(.segmented)

            if all.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "tram")
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                    Text("Aucun trajet trouvé.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else {
                Text("\(all.count) trajet\(all.count > 1 ? "s" : "")")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .tracking(0.4)
                    .padding(.horizontal, 2)

                let visible = Array(all.prefix(visibleCount))
                LazyVStack(spacing: 10) {
                    ForEach(visible) { result in
                        TrainItineraryRow(result: result, realtime: realtime)
                    }
                }
                if all.count > visibleCount {
                    Button {
                        visibleCount += pageSize
                    } label: {
                        HStack(spacing: 5) {
                            Text("Voir plus")
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.bold))
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(trainHexColor("0749FF"))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .onChange(of: filter) { _ in visibleCount = pageSize }
        .onChange(of: direct.count + transfer.count) { _ in visibleCount = pageSize }
    }
}
