import SwiftUI

/// Parcours d'enregistrement autonome. Il consulte les horaires, sans ouvrir
/// les écrans d'exploration d'une ligne ni démarrer le suivi d'un véhicule.
struct AddFavoriteTripView: View {
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var networks: [BusNetwork] = []
    @State private var search = ""
    @State private var selectedKind: FavoriteTripNetworkKind?
    @State private var selectedRegionID: String?
    @State private var isLoading = true
    @State private var errorMessage: String?

    private var filteredNetworks: [BusNetwork] {
        networks.filter { network in
            (selectedKind == nil || FavoriteTripNetworkKind.kind(for: network) == selectedKind)
                && (selectedRegionID == nil || FavoriteTripNetworkRegion.id(for: network) == selectedRegionID)
                && FavoriteTripAddFormatting.matches(search, values: [network.networkName, network.agencyName, network.region ?? ""])
        }
        .sorted { lhs, rhs in
            let order = lhs.networkName.compare(rhs.networkName, options: [.caseInsensitive, .diacriticInsensitive, .numeric], locale: Locale(identifier: "fr_FR"))
            return order == .orderedSame ? lhs.networkId < rhs.networkId : order == .orderedAscending
        }
    }

    private var regions: [FavoriteTripNetworkRegion] {
        FavoriteTripNetworkRegion.regions(in: networks)
    }

    private var selectedRegionTitle: String {
        regions.first { $0.id == selectedRegionID }?.title ?? "Toutes les régions"
    }

    private var networkSections: [FavoriteTripNetworkSection] {
        let grouped = Dictionary(grouping: filteredNetworks, by: FavoriteTripNetworkRegion.id(for:))
        return regions.compactMap { region in
            guard let networks = grouped[region.id], !networks.isEmpty else { return nil }
            return FavoriteTripNetworkSection(region: region, networks: networks)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    Text("Choisir un réseau")
                        .font(.title2.weight(.bold))
                    if isLoading {
                        FavoriteTripAddLoading(title: "Chargement des réseaux…")
                    } else if let errorMessage {
                        FavoriteTripAddError(message: errorMessage) { Task { await loadNetworks() } }
                    } else {
                        networkFilters
                        if filteredNetworks.isEmpty {
                            FavoriteTripAddEmpty(title: "Aucun réseau trouvé", subtitle: "Essayez un autre nom ou modifiez les filtres.")
                        } else {
                            ForEach(networkSections) { section in
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(section.region.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 4)
                                        .accessibilityAddTraits(.isHeader)
                                    VStack(spacing: 0) {
                                        ForEach(Array(section.networks.enumerated()), id: \.element.networkId) { index, network in
                                            if index > 0 { Divider().padding(.leading, 104) }
                                            NavigationLink(value: FavoriteTripAddDestination.network(network)) {
                                                FavoriteTripNetworkRow(network: network, showsRegion: false, isGrouped: true)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                                }
                            }
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Ajouter un trajet")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "Réseau, ville ou région")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fermer") { dismiss() } } }
            .navigationDestination(for: FavoriteTripAddDestination.self) { destination in
                switch destination {
                case .network(let network):
                    FavoriteTripLinePicker(network: network, onClose: { dismiss() })
                case .line(let network, let route):
                    FavoriteTripDeparturePicker(network: network, route: route, onClose: { dismiss() }, onSaved: onSaved)
                }
            }
            .task { await loadNetworks() }
        }
    }

    private var networkFilters: some View {
        VStack(spacing: 14) {
            Menu {
                Picker("Région", selection: $selectedRegionID) {
                    Text("Toutes les régions").tag(String?.none)
                    ForEach(regions) { region in
                        Text(region.title).tag(Optional(region.id))
                    }
                }
            } label: {
                HStack(spacing: 12) {
                    Text("Région").foregroundStyle(Color.secondary)
                    Spacer(minLength: 0)
                    Text(selectedRegionTitle)
                        .foregroundStyle(Color.primary)
                        .multilineTextAlignment(.trailing)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.secondary)
                }
                .font(.subheadline)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(minHeight: 44)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            }
            .accessibilityLabel("Région")
            .accessibilityValue(selectedRegionTitle)

            Picker("Type de réseau", selection: $selectedKind) {
                Text("Tous").tag(FavoriteTripNetworkKind?.none)
                Text("Urbain").tag(Optional(FavoriteTripNetworkKind.urban))
                Text("Interurbain").tag(Optional(FavoriteTripNetworkKind.interurban))
            }
            .pickerStyle(.segmented)
        }
    }

    @MainActor private func loadNetworks() async {
        guard networks.isEmpty else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let loaded = try await FavoriteTripCatalogService.shared.networks()
            guard !Task.isCancelled else { return }
            networks = loaded
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = "Les réseaux ne sont pas disponibles pour le moment. Réessayez."
        }
    }
}

private struct FavoriteTripNetworkSection: Identifiable {
    let region: FavoriteTripNetworkRegion
    let networks: [BusNetwork]
    var id: String { region.id }
}

private enum FavoriteTripAddDestination: Hashable {
    case network(BusNetwork)
    case line(BusNetwork, BusRoute)
}

private struct FavoriteTripLinePicker: View {
    let network: BusNetwork
    let onClose: () -> Void
    @State private var routes: [BusRoute] = []
    @State private var search = ""
    @State private var selectedTransportCategory: IDFMTransportCategory?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var idfmCatalogueIndex = LinesCatalogueIndex()
    @State private var idfmRouteSections: [LinesRouteSection] = []

    private var isIDFM: Bool { IDFMTransportSource.matches(network.networkId) }

    private var transportCategories: [IDFMTransportCategory] {
        idfmCatalogueIndex.transportCategories
    }

    private var filteredRoutes: [BusRoute] {
        routes.filter {
            FavoriteTripAddFormatting.matches(search, values: [$0.displayName, $0.routeShortName ?? "", $0.routeLongName ?? "", $0.routeDesc ?? ""])
                && (!isIDFM || selectedTransportCategory == nil || IDFMTransportSource.category(for: $0) == selectedTransportCategory)
        }
    }

    private var routeSections: [LinesRouteSection] {
        guard isIDFM else { return [LinesRouteSection(id: "lines", title: "", routes: filteredRoutes)] }
        return idfmRouteSections
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                FavoriteTripNetworkRow(network: network, showsChevron: false)
                FavoriteTripAddHeading(title: "Quelle ligne prenez-vous ?", subtitle: "Sélectionnez la ligne de votre trajet habituel.")
                if isIDFM, !isLoading {
                    IDFMTransportFilter(categories: transportCategories, selection: $selectedTransportCategory)
                        .padding(.horizontal, -16)
                }
                if isLoading {
                    FavoriteTripAddLoading(title: "Chargement des lignes…")
                } else if let errorMessage {
                    FavoriteTripAddError(message: errorMessage) { Task { await loadRoutes() } }
                } else if isIDFM ? idfmRouteSections.isEmpty : filteredRoutes.isEmpty {
                    FavoriteTripAddEmpty(
                        title: routes.isEmpty ? "Aucune ligne disponible" : "Aucune ligne trouvée",
                        subtitle: routes.isEmpty ? "Les lignes de ce réseau ne sont pas disponibles pour le moment." : "Essayez le numéro, la destination ou un autre mode de transport."
                    )
                } else {
                    ForEach(routeSections) { section in
                        if !section.title.isEmpty {
                            Text(section.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityAddTraits(.isHeader)
                        }
                        ForEach(section.routes) { route in
                            NavigationLink(value: FavoriteTripAddDestination.line(network, route)) {
                                FavoriteTripAddRouteRow(route: route)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Choisir une ligne")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "Numéro ou destination")
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Fermer", action: onClose) } }
        .task { await loadRoutes() }
        .onChange(of: search) { _ in rebuildIDFMSections() }
        .onChange(of: selectedTransportCategory) { _ in rebuildIDFMSections() }
    }

    private func rebuildIDFMSections() {
        guard isIDFM else { return }
        idfmRouteSections = idfmCatalogueIndex.sections(
            search: search, selectedCategory: selectedTransportCategory, groupingFavorites: false
        )
    }

    private func publishRoutes(_ loaded: [BusRoute]) {
        if isIDFM, routes != loaded {
            idfmCatalogueIndex = LinesCatalogueIndex(routes: loaded, isIDFM: true)
            rebuildIDFMSections()
        }
        routes = loaded
    }

    @MainActor private func loadRoutes() async {
        guard routes.isEmpty else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let loaded: [BusRoute]
            if try await GTFSAppSource.resolve(networkId: network.networkId) {
                loaded = try await FavoriteTripCatalogService.shared.routes(for: network)
            } else if isIDFM {
                if let cached = await IDFMTransportService.shared.cachedRoutes(), !cached.isEmpty {
                    guard !Task.isCancelled else { return }
                    publishRoutes(cached)
                    isLoading = false
                }
                loaded = try await IDFMTransportService.shared.routes()
            } else {
                loaded = try await FavoriteTripCatalogService.shared.routes(for: network)
            }
            guard !Task.isCancelled else { return }
            publishRoutes(loaded)
        } catch {
            guard !Task.isCancelled else { return }
            if !isIDFM || routes.isEmpty {
                errorMessage = "Impossible de charger les lignes de ce réseau. Réessayez."
            }
        }
    }
}

private struct FavoriteTripDeparturePicker: View {
    let network: BusNetwork
    let route: BusRoute
    let onClose: () -> Void
    let onSaved: () -> Void
    @State private var selectedDate = Date()
    @State private var schedule: FavoriteTripCreationSchedule?
    @State private var selectedDirectionID: Int?
    @State private var isLoading = true
    @State private var loadingDepartureID: String?
    @State private var errorMessage: String?
    @State private var form: FavoriteTripCreationForm?
    @State private var saveError: String?
    @State private var isSaving = false
    @State private var didSave = false
    @State private var requestGeneration = 0

    private var dateKey: String { FavoriteTripAddFormatting.dateKey(selectedDate) }
    private var direction: FavoriteTripCreationDirection? {
        schedule?.directions.first { $0.id == selectedDirectionID } ?? schedule?.directions.first
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                FavoriteTripNetworkRow(network: network, showsChevron: false)
                FavoriteTripAddRouteRow(route: route, showsChevron: false)
                FavoriteTripAddHeading(title: "Quel départ souhaitez-vous garder ?", subtitle: "Choisissez un jour où vous prenez cette ligne, puis votre départ.")
                DatePicker("Jour du trajet", selection: $selectedDate, displayedComponents: [.date])
                    .disabled(loadingDepartureID != nil)
                    .environment(\.locale, Locale(identifier: "fr_FR"))
                    .environment(\.timeZone, FavoriteTripAddFormatting.calendar.timeZone)
                    .padding(16)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                if isLoading {
                    FavoriteTripAddLoading(title: "Recherche des départs…")
                } else {
                    if let errorMessage {
                        FavoriteTripAddError(message: errorMessage) { Task { await loadSchedule() } }
                    }
                    if let schedule, !schedule.directions.isEmpty {
                        directionSelector(schedule.directions)
                        departureList
                    } else if errorMessage == nil {
                        FavoriteTripAddEmpty(title: "Aucun départ pour ce jour", subtitle: "Choisissez une autre date pour retrouver les horaires de cette ligne.")
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Choisir un départ")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Fermer", action: onClose) } }
        .task(id: dateKey) { await loadSchedule() }
        .onDisappear { requestGeneration &+= 1; loadingDepartureID = nil }
        .sheet(item: $form, onDismiss: {
            saveError = nil
            if didSave { didSave = false; onSaved() }
        }) { selection in
            FavoriteTripModal(
                route: route, stopTimes: selection.details.stopTimes, existingFavorite: selection.existing,
                isTripCancelled: false, isLoading: isSaving, errorMessage: saveError,
                network: network,
                onConfirm: { departure, arrival, preferences in
                    Task { await save(selection, departure: departure, arrival: arrival, preferences: preferences) }
                },
                onClose: { form = nil }
            )
        }
    }

    private func directionSelector(_ directions: [FavoriteTripCreationDirection]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Direction").font(.subheadline.weight(.semibold))
            Menu {
                ForEach(directions, id: \.id) { item in
                    Button {
                        selectedDirectionID = item.id
                        requestGeneration &+= 1
                        loadingDepartureID = nil
                    } label: {
                        if item.id == direction?.id { Label(item.name, systemImage: "checkmark") }
                        else { Text(item.name) }
                    }
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.right")
                    Text(direction?.name ?? "Choisir une direction")
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold))
                }
                .font(.body.weight(.medium))
                .padding(16)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            }
            .disabled(directions.count < 2 || loadingDepartureID != nil)
            .foregroundStyle(.primary)
            .accessibilityLabel("Direction : \(direction?.name ?? "non choisie")")
        }
    }

    @ViewBuilder private var departureList: some View {
        if let direction, !direction.departures.isEmpty {
            Text("Horaires au premier arrêt de la ligne. Vous choisirez vos arrêts à l’étape suivante.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            ForEach(direction.departures, id: \.id) { departure in
                Button { Task { await prepare(departure) } } label: {
                    HStack(spacing: 14) {
                        Text(FavoriteTripAddFormatting.clock(departure.departureTime))
                            .font(.title3.weight(.bold).monospacedDigit())
                            .foregroundStyle(.primary)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(departure.headsign.isEmpty ? direction.name : departure.headsign)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("Choisir mes arrêts")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        if loadingDepartureID == departure.id { ProgressView() }
                        else { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary) }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain)
                .disabled(loadingDepartureID != nil)
                .accessibilityElement(children: .combine)
            }
        } else {
            FavoriteTripAddEmpty(title: "Aucun départ dans cette direction", subtitle: "Essayez une autre date ou l’autre sens de la ligne.")
        }
    }

    @MainActor private func loadSchedule() async {
        requestGeneration &+= 1
        let generation = requestGeneration
        let date = selectedDate
        isLoading = true
        errorMessage = nil
        loadingDepartureID = nil
        schedule = nil
        do {
            let loaded = try await FavoriteTripCreationService.shared.load(route: route, date: date, networkType: network.networkType)
            guard !Task.isCancelled, generation == requestGeneration else { return }
            schedule = loaded
            if !loaded.directions.contains(where: { $0.id == selectedDirectionID }) { selectedDirectionID = loaded.directions.first?.id }
        } catch {
            guard !Task.isCancelled, generation == requestGeneration else { return }
            errorMessage = "Les horaires de cette ligne ne sont pas disponibles pour ce jour. Réessayez ou choisissez une autre date."
        }
        if generation == requestGeneration { isLoading = false }
    }

    @MainActor private func prepare(_ departure: FavoriteTripCreationDeparture) async {
        guard loadingDepartureID == nil else { return }
        guard let userID = AuthStore.shared.currentUser?.id else {
            errorMessage = "Connectez-vous à votre compte pour enregistrer ce trajet."
            return
        }
        let generation = requestGeneration
        let date = selectedDate
        loadingDepartureID = departure.id
        errorMessage = nil
        defer { if generation == requestGeneration { loadingDepartureID = nil } }
        do {
            let details = try await FavoriteTripCreationService.shared.loadStopTimes(for: departure, route: route, date: date)
            guard generation == requestGeneration, AuthStore.shared.currentUser?.id == userID, !Task.isCancelled else { return }
            let existing = try await FavoriteTripCreationPersistence.findExisting(
                userId: userID, networkId: network.networkId, routeId: route.routeId, details: details
            )
            guard generation == requestGeneration, AuthStore.shared.currentUser?.id == userID, !Task.isCancelled else { return }
            saveError = nil
            form = FavoriteTripCreationForm(ownerID: userID, departure: departure, details: details, existing: existing)
        } catch {
            guard generation == requestGeneration else { return }
            errorMessage = (error as? FavoriteTripCreationPersistence.Error)?.errorDescription
                ?? "Ce départ n’a pas pu être préparé. Réessayez avant de choisir vos arrêts."
        }
    }

    @MainActor private func save(_ selection: FavoriteTripCreationForm, departure: StopTimeEntry, arrival: StopTimeEntry, preferences: FavoriteTripAlertPreferences) async {
        guard !isSaving else { return }
        guard AuthStore.shared.currentUser?.id == selection.ownerID else {
            saveError = "Votre connexion a changé. Fermez ce formulaire puis sélectionnez à nouveau votre départ."
            return
        }
        guard let departureID = departure.stopId, let arrivalID = arrival.stopId,
              let departureSequence = departure.stopSequence, let arrivalSequence = arrival.stopSequence,
              arrivalSequence > departureSequence,
              selection.details.stopTimes.contains(where: { $0.id == departure.id }),
              selection.details.stopTimes.contains(where: { $0.id == arrival.id }) else {
            saveError = "Vérifiez votre arrêt de départ et votre arrêt d’arrivée."
            return
        }
        isSaving = true
        saveError = nil
        defer { isSaving = false }
        do {
            let desired = FavoriteTrip(
                networkId: network.networkId, tripId: selection.existing?.tripId ?? selection.details.tripId,
                // Le PATCH n'efface pas une ancienne valeur lorsqu'un champ
                // optionnel est absent du catalogue. Comparer le même état réel.
                routeId: route.routeId,
                routeShortName: route.routeShortName ?? selection.existing?.routeShortName,
                routeColor: route.routeColor ?? selection.existing?.routeColor,
                routeTextColor: route.routeTextColor ?? selection.existing?.routeTextColor,
                tripHeadsign: selection.departure.headsign,
                departureStopId: departureID, departureStopName: departure.displayName,
                arrivalStopId: arrivalID, arrivalStopName: arrival.displayName,
                directionId: selection.details.directionId,
                citywayVjourneyId: selection.details.citywayVjourneyId ?? selection.existing?.citywayVjourneyId,
                scheduledDepartureTime: departure.departureTime ?? departure.arrivalTime ?? selection.existing?.scheduledDepartureTime,
                scheduledArrivalTime: arrival.arrivalTime ?? arrival.departureTime ?? selection.existing?.scheduledArrivalTime,
                createdAt: nil,
                alertPreferences: preferences
            )
            // Relire uniquement au moment d'enregistrer permet de reconnaître une
            // tentative réussie dont la réponse a été perdue, et les anciens IDs Cityway.
            let latest = try await FavoriteTripCreationPersistence.findExisting(
                userId: selection.ownerID, networkId: network.networkId,
                routeId: route.routeId, details: selection.details
            )
            guard AuthStore.shared.currentUser?.id == selection.ownerID else {
                saveError = "Votre connexion a changé. Fermez ce formulaire puis sélectionnez à nouveau votre départ."
                return
            }
            let decision = try FavoriteTripCreationPersistence.decision(
                original: selection.existing, latest: latest, desired: desired
            )
            switch decision {
            case .alreadySaved:
                break
            case .insert, .replace:
                let replacing: FavoriteTrip?
                if case .replace(let existing) = decision { replacing = existing }
                else { replacing = nil }
                try await SupabaseService.shared.addFavoriteTrip(
                    userId: selection.ownerID, networkId: desired.networkId, tripId: desired.tripId,
                    routeId: route.routeId, routeShortName: desired.routeShortName, routeColor: desired.routeColor,
                    routeTextColor: desired.routeTextColor, tripHeadsign: desired.tripHeadsign,
                    departureStopId: desired.departureStopId, departureStopName: desired.departureStopName,
                    arrivalStopId: desired.arrivalStopId, arrivalStopName: desired.arrivalStopName,
                    directionId: desired.directionId, citywayVjourneyId: desired.citywayVjourneyId,
                    scheduledDepartureTime: desired.scheduledDepartureTime,
                    scheduledArrivalTime: desired.scheduledArrivalTime,
                    alertPreferences: preferences, replacing: replacing
                )
            }
            guard AuthStore.shared.currentUser?.id == selection.ownerID else { return }
            NotificationCenter.default.post(name: .favoriteNetworksDidChange, object: nil)
            didSave = true
            form = nil
        } catch { saveError = error.localizedDescription }
    }
}

private struct FavoriteTripCreationForm: Identifiable {
    let id = UUID()
    let ownerID: String
    let departure: FavoriteTripCreationDeparture
    let details: FavoriteTripCreationDetails
    let existing: FavoriteTrip?
}

private struct FavoriteTripNetworkRow: View {
    let network: BusNetwork
    var showsChevron = true
    var showsRegion = true
    var isGrouped = false

    var body: some View {
        HStack(spacing: 14) {
            FavoriteTripNetworkIdentity(networkId: network.networkId, network: network, showsRegion: showsRegion)
            if showsChevron { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
        .contentShape(Rectangle())
        .background(isGrouped ? Color.clear : Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }
}

/// Une même identité visuelle dans le catalogue, les cartes et les réglages.
/// Les métadonnées sont fournies par l'écran : aucune requête par carte.
struct FavoriteTripNetworkIdentity: View {
    let networkId: String
    var network: BusNetwork? = nil
    var compact = false
    var showsRegion = false

    private var logoURL: URL? { network?.logoURL ?? BusNetwork.logoURL(for: networkId) }

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let logoURL {
                    BundleLogoImage(url: logoURL, maxHeight: compact ? 28 : 34,
                                    horizontalPadding: 6, verticalPadding: 4, forceWhiteInDarkMode: false)
                } else {
                    Image(systemName: "bus.fill")
                        .font(compact ? .body : .title2)
                        .foregroundStyle(Color(.systemGray))
                }
            }
            .frame(width: compact ? 64 : 76, height: compact ? 42 : 48)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                Text(network?.networkName ?? networkId)
                    .font(compact ? .subheadline.weight(.semibold) : .body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let network {
                    FavoriteTripNetworkKindBadge(kind: FavoriteTripNetworkKind.kind(for: network))
                    if showsRegion, let region = network.region, !region.isEmpty {
                        Text(region).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

struct FavoriteTripNetworkKindBadge: View {
    let kind: FavoriteTripNetworkKind

    var body: some View {
        // Une catégorie inconnue n'ajoute aucun badge au réseau.
        if kind != .other {
            NetworkTypeBadge(type: kind.title, style: .category)
        }
    }
}

private struct FavoriteTripAddRouteRow: View {
    let route: BusRoute
    var showsChevron = true

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 5) {
                if let mode = IDFMTransportSource.badgeMode(for: route),
                   let symbol = IDFMTransportSource.badgeSymbol(forMode: mode) {
                    Image(systemName: symbol).accessibilityLabel(mode)
                }
                Text(route.routeShortName ?? route.displayName)
            }
                .font(.headline.weight(.bold))
                .foregroundStyle(route.badgeTextColor)
                .padding(.horizontal, 12)
                .frame(minWidth: 50, minHeight: 42)
                .background(route.badgeColor, in: RoundedRectangle(cornerRadius: 10))
            Text(route.routeLongName ?? route.routeDesc ?? "Ligne \(route.displayName)")
                .font(.body.weight(.medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if showsChevron { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }
}

private struct FavoriteTripAddHeading: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.title2.weight(.bold))
            Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

private struct FavoriteTripAddLoading: View {
    let title: String
    var body: some View { ProgressView(title).font(.subheadline).frame(maxWidth: .infinity, minHeight: 140) }
}

private struct FavoriteTripAddEmpty: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity)
    }
}

private struct FavoriteTripAddError: View {
    let message: String
    let onRetry: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(message, systemImage: "exclamationmark.circle").font(.subheadline)
            Button("Réessayer", action: onRetry).font(.subheadline.weight(.semibold)).frame(minHeight: 44)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }
}

enum FavoriteTripAddFormatting {
    static var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Europe/Paris")!
        return value
    }

    static func dateKey(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func clock(_ time: String) -> String {
        let parts = time.split(separator: ":")
        guard parts.count >= 2, let hour = Int(parts[0]), let minute = Int(parts[1]) else { return time }
        return String(format: "%02d:%02d", hour % 24, minute) + (hour >= 24 ? " (+\(hour / 24) j)" : "")
    }

    static func matches(_ search: String, values: [String]) -> Bool {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR"))
        return query.isEmpty || values.contains {
            $0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR")).contains(query)
        }
    }
}
