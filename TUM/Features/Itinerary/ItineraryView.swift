import SwiftUI

struct ItineraryView: View {
    @StateObject private var vm = ItineraryViewModel()
    @ObservedObject private var auth = AuthStore.shared
    @FocusState private var focusedField: Field?
    @State private var mapPresentation: ItineraryMapPresentation?
    @State private var showSchedulePicker = false

    private enum Field: Hashable {
        case origin, destination
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                heroSearchCard
                inlineSuggestions
                if let error = vm.errorMessage, !vm.hasSearched {
                    Text(error).font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding()
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
                if focusedField == nil {
                    scheduleBar
                    if vm.selectedNetwork != nil, !vm.canSearch {
                        hintBanner
                    }
                    if vm.hasSearched || vm.isSearchingRoutes || vm.hasAnyResults {
                        resultsBlock
                    }
                }
                Color.clear.frame(height: 12)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .animation(.spring(response: 0.32, dampingFraction: 0.85), value: focusedField)
            .animation(.spring(response: 0.32, dampingFraction: 0.85), value: vm.hasSearched)
            .animation(.spring(response: 0.32, dampingFraction: 0.85), value: vm.isSearchingRoutes)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("Itinéraire")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            if vm.hasSearched || vm.canSearch {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Effacer", action: vm.reset)
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: vm.originQuery) { _ in vm.onOriginQueryChanged() }
        .onChange(of: vm.destinationQuery) { _ in vm.onDestinationQueryChanged() }
        .onChange(of: vm.selectedDate) { _ in vm.onScheduleChanged() }
        .onChange(of: vm.selectedTime) { _ in vm.onScheduleChanged() }
        .task {
            var favoriteIds = Set<String>()
            if auth.isAuthenticated, let userId = auth.currentUser?.id,
               let ids = try? await SupabaseService.shared.fetchFavoriteNetworkIds(userId: userId) {
                favoriteIds = Set(ids)
            }
            await vm.loadNetworks(favoriteIds: favoriteIds)
        }
        .sheet(isPresented: $vm.showNetworkPicker) {
            networkPickerSheet
        }
        .sheet(isPresented: $showSchedulePicker) {
            scheduleSheet
        }
        .fullScreenCover(item: $mapPresentation) { presentation in
            ItineraryMapView(
                network: presentation.network,
                result: presentation.result,
                origin: presentation.origin,
                destination: presentation.destination
            )
        }
        .trackNativeScreen(NativeAppScreen.itinerary.path)
    }

    // MARK: - Hero search card

    private var heroSearchCard: some View {
        VStack(spacing: 0) {
            networkSelectorRow
            Divider().padding(.horizontal, 16)
            stopsRow
        }
        .background(.background, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color(.separator).opacity(0.4), lineWidth: 0.5)
        )
        .shadow(color: Color.black.opacity(0.05), radius: 8, y: 3)
    }

    private var networkSelectorRow: some View {
        Button {
            focusedField = nil
            vm.showNetworkPicker = true
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Color.accentColor.opacity(0.12))
                        .frame(width: 32, height: 32)
                    Image(systemName: "bus.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
                VStack(alignment: .leading, spacing: 1) {
                    if let network = vm.selectedNetwork {
                        Text(network.networkName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(network.regionDisplay)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text("Choisir un réseau")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                        Text("Indispensable pour démarrer")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .buttonStyle(.plain)
    }

    private var stopsRow: some View {
        HStack(spacing: 12) {
            VStack(spacing: 0) {
                Circle()
                    .fill(Color.green)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().stroke(Color.white, lineWidth: 2))
                ForEach(0..<3, id: \.self) { _ in
                    Circle()
                        .fill(Color(.tertiaryLabel))
                        .frame(width: 2, height: 2)
                        .padding(.vertical, 2)
                }
                Image(systemName: "mappin.circle.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color.red)
            }
            .frame(width: 16)

            VStack(spacing: 0) {
                stopField(
                    placeholder: "Départ",
                    text: $vm.originQuery,
                    selectedStop: vm.selectedOrigin,
                    isSearching: vm.isSearchingOrigin,
                    field: .origin
                )
                Divider().padding(.leading, 4)
                stopField(
                    placeholder: "Arrivée",
                    text: $vm.destinationQuery,
                    selectedStop: vm.selectedDestination,
                    isSearching: vm.isSearchingDestination,
                    field: .destination
                )
            }

            swapButton
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var swapButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            vm.swapStops()
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.body.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 38, height: 38)
                .background(Color(.tertiarySystemFill), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(vm.selectedNetwork == nil)
        .opacity(vm.selectedNetwork == nil ? 0.4 : 1)
    }

    private func stopField(
        placeholder: String,
        text: Binding<String>,
        selectedStop: ItinerarySearchStop?,
        isSearching: Bool,
        field: Field
    ) -> some View {
        HStack(spacing: 8) {
            TextField(placeholder, text: text)
                .focused($focusedField, equals: field)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .disabled(vm.selectedNetwork == nil)
                .font(.body)
                .padding(.vertical, 10)

            if isSearching {
                ProgressView()
                    .controlSize(.small)
                    .padding(.trailing, 4)
            } else if !text.wrappedValue.isEmpty, focusedField == field {
                Button {
                    text.wrappedValue = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .transition(.opacity)
            } else if selectedStop != nil {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.green)
            }
        }
    }

    // MARK: - Inline suggestions

    @ViewBuilder
    private var inlineSuggestions: some View {
        if let field = focusedField {
            let query = (field == .origin ? vm.originQuery : vm.destinationQuery)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if vm.selectedNetwork == nil {
                suggestionCard {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("Sélectionnez d'abord un réseau.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                }
            } else if query.count < 2 {
                suggestionCard {
                    HStack(spacing: 10) {
                        Image(systemName: "keyboard")
                            .foregroundStyle(.tertiary)
                        Text("Tapez au moins 2 caractères pour trouver un arrêt.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                }
            } else {
                let (results, loading): ([ItinerarySearchStop], Bool) = (field == .origin)
                    ? (vm.originResults, vm.isSearchingOrigin)
                    : (vm.destinationResults, vm.isSearchingDestination)
                suggestionCard {
                    if loading && results.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("Recherche…").font(.callout).foregroundStyle(.secondary)
                        }
                        .padding(16)
                    } else if results.isEmpty {
                        HStack(spacing: 10) {
                            Image(systemName: "magnifyingglass")
                                .foregroundStyle(.tertiary)
                            Text("Aucun arrêt trouvé pour « \(query) ».")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .padding(16)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(results.prefix(8).enumerated()), id: \.element.id) { index, stop in
                                Button {
                                    if field == .origin {
                                        vm.selectOrigin(stop)
                                        if vm.selectedDestination == nil {
                                            focusedField = .destination
                                        }
                                    } else {
                                        vm.selectDestination(stop)
                                        focusedField = nil
                                    }
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "mappin.and.ellipse")
                                            .font(.system(size: 14))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 22)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(stop.stopName)
                                                .font(.callout)
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            if !stop.subtitle.isEmpty {
                                                Text(stop.subtitle)
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer()
                                        Image(systemName: "arrow.up.left")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 11)
                                }
                                .buttonStyle(.plain)
                                if index < min(results.count, 8) - 1 {
                                    Divider().padding(.leading, 48)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func suggestionCard<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color(.separator).opacity(0.4), lineWidth: 0.5)
            )
            .transition(.opacity.combined(with: .move(edge: .top)))
    }

    // MARK: - Schedule bar

    private var scheduleBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Quand ?", systemImage: "clock")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                Button {
                    showSchedulePicker = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.caption.weight(.semibold))
                        Text(formattedScheduleSummary)
                            .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    timeChip(label: "Maintenant", systemImage: "bolt.fill") {
                        vm.applyTimeShortcut(minutesFromNow: 0)
                    }
                    timeChip(label: "+15 min", systemImage: "plus") {
                        vm.applyTimeShortcut(minutesFromNow: 15)
                    }
                    timeChip(label: "+30 min", systemImage: "plus") {
                        vm.applyTimeShortcut(minutesFromNow: 30)
                    }
                    timeChip(label: "+1 h", systemImage: "plus") {
                        vm.applyTimeShortcut(minutesFromNow: 60)
                    }
                }
            }
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color(.separator).opacity(0.4), lineWidth: 0.5)
        )
    }

    private var formattedScheduleSummary: String {
        let cal = Calendar.current
        let dateFmt = DateFormatter()
        dateFmt.locale = Locale(identifier: "fr_FR")
        let dayStr: String
        if cal.isDateInToday(vm.selectedDate) {
            dayStr = "Aujourd'hui"
        } else if cal.isDateInTomorrow(vm.selectedDate) {
            dayStr = "Demain"
        } else {
            dateFmt.setLocalizedDateFormatFromTemplate("EEE d MMM")
            dayStr = dateFmt.string(from: vm.selectedDate)
        }
        dateFmt.dateFormat = "HH:mm"
        let timeStr = dateFmt.string(from: vm.selectedTime)
        return "\(dayStr) · \(timeStr)"
    }

    private func timeChip(label: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
                Text(label)
                    .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color(.tertiarySystemFill), in: Capsule())
            .foregroundStyle(.primary)
        }
        .buttonStyle(.plain)
    }

    private var hintBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.tap.fill")
                .foregroundStyle(.secondary)
            Text("Choisissez le départ, puis l'arrivée dans la liste — la recherche se lance automatiquement.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Results

    private var resultsBlock: some View {
        VStack(spacing: 12) {
            if vm.hasSearched, !vm.isSearchingRoutes {
                filterChips
            }
            resultsContent
        }
    }

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ItineraryResultFilter.allCases) { filter in
                    filterChip(filter)
                }
            }
            .padding(.horizontal, 2)
        }
    }

    private func filterChip(_ filter: ItineraryResultFilter) -> some View {
        let selected = vm.activeFilter == filter
        let count = vm.filterCounts[filter] ?? 0
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            vm.setFilter(filter)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: filter.icon)
                    .font(.caption2.weight(.bold))
                Text(count > 0 ? filter.label(count: count) : filter.label)
                    .font(.caption.weight(selected ? .bold : .semibold))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(selected ? Color.accentColor : Color(.tertiarySystemFill), in: Capsule())
            .foregroundStyle(selected ? .white : .primary)
        }
        .buttonStyle(.plain)
        .disabled(count == 0 && vm.hasSearched && !vm.isSearchingRoutes)
        .opacity(count == 0 && vm.hasSearched && !vm.isSearchingRoutes ? 0.45 : 1)
    }

    @ViewBuilder
    private var resultsContent: some View {
        if vm.isSearchingRoutes && !vm.hasAnyResults {
            VStack(spacing: 10) {
                Text("Recherche en cours…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                ForEach(0..<2, id: \.self) { _ in
                    ItineraryResultSkeleton()
                }
            }
        } else if !vm.hasAnyResults && vm.isSearchComplete {
            VStack(spacing: 12) {
                Image(systemName: "tram.fill.tunnel")
                    .font(.system(size: 38))
                    .foregroundStyle(.tertiary)
                Text(vm.isResultUnavailable ? "Recherche indisponible" : "Aucun trajet trouvé")
                    .font(.headline)
                Text(vm.errorMessage ?? "Essayez un autre horaire ou un autre arrêt.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 30)
        } else if vm.hasAnyResults {
            VStack(alignment: .leading, spacing: 14) {
                if let summary = vm.routeSummary {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(summary)
                            .font(.headline)
                        Text(formattedScheduleSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                }

                if let hint = vm.noDirectHint {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(.orange)
                        Text(hint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                if vm.activeFilter == .recommended {
                    sectionedResults
                } else {
                    ForEach(vm.paginatedFlatResults) { result in
                        ItineraryResultCard(result: result) {
                            openMap(for: result)
                        }
                    }
                }

                if vm.canLoadMore {
                    loadMoreButton
                }

                if vm.isSearchingMoreTransfers {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Recherche des trajets à 2 correspondances…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
            }
        }
    }

    private var loadMoreButton: some View {
        Button {
            vm.loadMoreResults()
        } label: {
            HStack {
                Spacer()
                Text(vm.remainingResultsCount > Self.resultsPageSize
                     ? "Voir plus (\(Self.resultsPageSize) suivants)"
                     : "Voir plus (\(vm.remainingResultsCount))")
                    .font(.subheadline.weight(.semibold))
                Spacer()
            }
            .padding(.vertical, 12)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private static let resultsPageSize = ItineraryViewModel.resultsPageSize

    @ViewBuilder
    private var sectionedResults: some View {
        if !vm.paginatedDirect.isEmpty {
            resultSection(title: "Sans correspondance", icon: "arrow.right.circle.fill", color: .green, results: vm.paginatedDirect)
        }
        if !vm.paginatedTransfer.isEmpty {
            resultSection(title: "1 correspondance", icon: "arrow.triangle.swap", color: .orange, results: vm.paginatedTransfer)
        }
        if !vm.paginatedTransfer2.isEmpty {
            resultSection(title: "2 correspondances", icon: "arrow.triangle.branch", color: .purple, results: vm.paginatedTransfer2)
        }
    }

    private func resultSection(
        title: String,
        icon: String,
        color: Color,
        results: [ItineraryResult]
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(color)
                Text("\(title) · \(results.count)")
                    .font(.subheadline.weight(.semibold))
            }
            .padding(.horizontal, 4)

            ForEach(results) { result in
                ItineraryResultCard(result: result) {
                    openMap(for: result)
                }
            }
        }
    }

    // MARK: - Sheets

    private var scheduleSheet: some View {
        NavigationStack {
            Form {
                Section("Date") {
                    DatePicker("Date", selection: $vm.selectedDate, displayedComponents: .date)
                        .datePickerStyle(.graphical)
                }
                Section("Heure") {
                    DatePicker("Heure", selection: $vm.selectedTime, displayedComponents: .hourAndMinute)
                        .datePickerStyle(.wheel)
                        .frame(maxWidth: .infinity)
                        .labelsHidden()
                }
            }
            .navigationTitle("Date et heure")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("OK") { showSchedulePicker = false }
                        .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.large])
    }

    private var networkPickerSheet: some View {
        NavigationStack {
            List(vm.networks) { network in
                Button {
                    vm.selectNetwork(network)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(network.networkName)
                                    .foregroundStyle(.primary)
                                if vm.favoriteNetworkIds.contains(network.networkId) {
                                    Image(systemName: "star.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.yellow)
                                }
                            }
                            Text(network.regionDisplay)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if vm.selectedNetwork?.networkId == network.networkId {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }
            }
            .navigationTitle("Réseau")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fermer") { vm.showNetworkPicker = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func openMap(for result: ItineraryResult) {
        guard let network = vm.selectedNetwork,
              let origin = vm.selectedOrigin,
              let destination = vm.selectedDestination else { return }
        mapPresentation = ItineraryMapPresentation(
            network: network,
            result: result,
            origin: origin,
            destination: destination
        )
    }
}

// MARK: - Result card

private struct ItineraryResultCard: View {
    let result: ItineraryResult
    let onMap: () -> Void

    var body: some View {
        Button(action: onMap) {
            VStack(alignment: .leading, spacing: 12) {
                timesRow
                segmentsTimeline
                footerRow
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color(.separator).opacity(0.4), lineWidth: 0.5)
            )
            .shadow(color: Color.black.opacity(0.04), radius: 4, y: 2)
        }
        .buttonStyle(.plain)
    }

    private var timesRow: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(ItineraryFormatting.formatTime(result.departureTime))
                .font(.title3.weight(.bold).monospacedDigit())
            Image(systemName: "arrow.right")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.tertiary)
            Text(ItineraryFormatting.formatTime(result.arrivalTime))
                .font(.title3.weight(.bold).monospacedDigit())
            Spacer()
            HStack(spacing: 4) {
                Image(systemName: durationIcon)
                    .font(.caption2.weight(.bold))
                Text(ItineraryFormatting.formatDuration(result.duration))
                    .font(.subheadline.weight(.semibold))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(durationColor.opacity(0.14), in: Capsule())
            .foregroundStyle(durationColor)
        }
    }

    private var durationColor: Color {
        switch result.kind {
        case .direct: return .green
        case .transfer: return .orange
        case .transfer2: return .purple
        }
    }

    private var durationIcon: String {
        switch result.kind {
        case .direct: return "bolt.fill"
        case .transfer: return "arrow.triangle.swap"
        case .transfer2: return "arrow.triangle.branch"
        }
    }

    @ViewBuilder
    private var segmentsTimeline: some View {
        switch result.kind {
        case .direct:
            HStack(spacing: 8) {
                if let name = result.routeName {
                    ItineraryLineBadge(name: name, color: result.routeColor)
                }
                if let headsign = result.headsign, !headsign.isEmpty {
                    Image(systemName: "arrow.right")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Text(headsign)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
        case .transfer, .transfer2:
            HStack(spacing: 6) {
                ForEach(Array(result.segments.enumerated()), id: \.offset) { index, segment in
                    if index > 0 {
                        Image(systemName: "arrow.triangle.swap")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.orange)
                    }
                    ItineraryLineBadge(name: segment.routeName, color: segment.routeColor)
                }
                Spacer(minLength: 4)
            }
        }
    }

    @ViewBuilder
    private var footerRow: some View {
        HStack(spacing: 10) {
            switch result.kind {
            case .direct:
                Label("Direct", systemImage: "arrow.right.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
            case .transfer:
                if let xfer = result.transferStop {
                    Label("via \(xfer.name)", systemImage: "arrow.triangle.swap")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            case .transfer2:
                Label("\(result.transferCount) correspondances", systemImage: "arrow.triangle.branch")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 4) {
                Image(systemName: "map.fill")
                    .font(.caption2.weight(.semibold))
                Text("Plan")
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(Color.accentColor)
        }
    }
}

private struct ItineraryLineBadge: View {
    let name: String
    let color: String?

    var body: some View {
        let bg = (Color(hex: color ?? "") ?? .blue).darken(by: 0.12)
        Text(name)
            .font(.caption.weight(.bold))
            .foregroundStyle(bg.readableTextColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(bg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

// MARK: - Loading skeleton

private struct ItineraryResultSkeleton: View {
    @State private var pulse = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                RoundedRectangle(cornerRadius: 4).fill(Color(.tertiarySystemFill)).frame(width: 70, height: 18)
                RoundedRectangle(cornerRadius: 4).fill(Color(.tertiarySystemFill)).frame(width: 70, height: 18)
                Spacer()
                RoundedRectangle(cornerRadius: 12).fill(Color(.tertiarySystemFill)).frame(width: 64, height: 20)
            }
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 6).fill(Color(.tertiarySystemFill)).frame(width: 36, height: 18)
                RoundedRectangle(cornerRadius: 6).fill(Color(.tertiarySystemFill)).frame(width: 36, height: 18)
            }
            RoundedRectangle(cornerRadius: 4).fill(Color(.tertiarySystemFill)).frame(maxWidth: .infinity).frame(height: 14)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color(.separator).opacity(0.4), lineWidth: 0.5)
        )
        .opacity(pulse ? 0.6 : 1)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                pulse.toggle()
            }
        }
    }
}

struct ItineraryMapPresentation: Identifiable {
    let id = UUID()
    let network: BusNetwork
    let result: ItineraryResult
    let origin: ItinerarySearchStop
    let destination: ItinerarySearchStop
}
