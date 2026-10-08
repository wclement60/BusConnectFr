import SwiftUI
import UserNotifications
import UIKit

/// Ajout ou modification d'un favori, en conservant les choix pendant l'édition.
struct FavoriteTripModal: View {
    let route: BusRoute
    let stopTimes: [StopTimeEntry]
    let existingFavorite: FavoriteTrip?
    let isTripCancelled: Bool
    let isLoading: Bool
    var errorMessage: String? = nil
    var network: BusNetwork? = nil
    let onConfirm: (StopTimeEntry, StopTimeEntry, FavoriteTripAlertPreferences) -> Void
    let onClose: () -> Void

    @State private var step = 1
    @State private var departureStop: StopTimeEntry?
    @State private var arrivalStop: StopTimeEntry?
    @State private var preferences = FavoriteTripAlertPreferences()
    @State private var previousAlertSelection: FavoriteTripAlertPreferences?
    @State private var didSeedSelection = false
    @State private var initialDepartureID: String?
    @State private var initialArrivalID: String?
    @State private var initialPreferences = FavoriteTripAlertPreferences()
    @State private var showDiscardConfirmation = false
    @State private var resolvedNetwork: BusNetwork?

    private var availableStops: [StopTimeEntry] {
        FavoriteTripStopSelection.orderedStops(stopTimes)
    }

    private var availableDepartureStops: [StopTimeEntry] {
        FavoriteTripStopSelection.departureStops(in: availableStops)
    }

    private var availableArrivalStops: [StopTimeEntry] {
        FavoriteTripStopSelection.arrivalStops(in: availableStops, after: departureStop)
    }

    private var hasValidDeparture: Bool {
        guard let departureStop else { return false }
        return availableDepartureStops.contains { $0.id == departureStop.id }
    }

    private var hasValidSegment: Bool {
        guard hasValidDeparture, let arrivalStop else { return false }
        return availableArrivalStops.contains { $0.id == arrivalStop.id }
    }

    private var hasUnsavedChanges: Bool {
        departureStop?.id != initialDepartureID || arrivalStop?.id != initialArrivalID
            || preferences != initialPreferences
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    stepIndicator
                    FavoriteTripNetworkIdentity(networkId: route.networkId, network: network ?? resolvedNetwork, compact: true)
                    if step == 1 {
                        departureStep
                    } else if step == 2 {
                        arrivalStep
                    } else {
                        tripSummary
                        FavoriteTripPreferencesEditor(preferences: $preferences, previousAlertSelection: $previousAlertSelection,
                            supportsAlerts: !IDFMTransportSource.matches(route.networkId))
                    }
                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.circle")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .accessibilityLabel("Erreur : \(errorMessage)")
                    }
                }
                .padding(20)
                .disabled(isLoading)
            }
            .background(Color(.systemGroupedBackground))
            .safeAreaInset(edge: .bottom, spacing: 0) { footer }
            .navigationTitle(existingFavorite == nil ? "Ajouter un favori" : "Modifier le favori")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler", action: requestClose).disabled(isLoading)
                }
            }
            .tint(.blue)
            .interactiveDismissDisabled(isLoading || hasUnsavedChanges)
            .confirmationDialog("Abandonner les modifications ?", isPresented: $showDiscardConfirmation, titleVisibility: .visible) {
                Button("Abandonner", role: .destructive) { onClose() }
                Button("Continuer à modifier", role: .cancel) { }
            } message: {
                Text("Vos modifications de ce favori ne seront pas enregistrées.")
            }
            .onAppear { seedSelectionIfNeeded() }
            .task(id: route.networkId) {
                guard network == nil,
                      let networks = try? await FavoriteTripCatalogService.shared.networks(), !Task.isCancelled else { return }
                resolvedNetwork = networks.first { $0.networkId == route.networkId }
            }
            .onChange(of: stopTimesIdentity) { _ in refreshSelectedStops() }
        }
    }

    private var stopTimesIdentity: String {
        stopTimes.map { "\($0.id)|\($0.departureTime ?? "")|\($0.arrivalTime ?? "")" }.joined(separator: ";")
    }

    private var stepIndicator: some View {
        HStack(alignment: .top, spacing: 8) {
            stepLabel(1, title: "Départ")
            stepLabel(2, title: "Arrivée")
            stepLabel(3, title: "Jours et alertes")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Étape \(step) sur 3 : \(step == 1 ? "Départ" : step == 2 ? "Arrivée" : "Jours et alertes")")
    }

    private func stepLabel(_ number: Int, title: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Capsule()
                .fill(number <= step ? Color.blue : Color(.systemGray4))
                .frame(height: 3)
            Text(title)
                .font(.caption.weight(number == step ? .semibold : .regular))
                .foregroundStyle(number == step ? .primary : .secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var departureStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepHeading("Où montez-vous ?", subtitle: "Choisissez votre arrêt de départ sur cette course.")
            lineIdentity
            if availableStops.count < 2 {
                emptyStops("Les arrêts de cette course ne sont pas disponibles pour le moment.")
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(availableStops.enumerated()), id: \.element.id) { index, stop in
                        let canDepart = availableDepartureStops.contains { $0.id == stop.id }
                        stopButton(stop, isSelected: departureStop?.id == stop.id,
                                   detail: canDepart ? nil : "Arrivée uniquement · fin de cette course",
                                   isSelectable: canDepart) {
                            departureStop = stop
                            if !availableArrivalStops.contains(where: { $0.id == arrivalStop?.id }) { arrivalStop = nil }
                        }
                        if index < availableStops.count - 1 { Divider().padding(.leading, 52) }
                    }
                }
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                Text("Pour monter au dernier arrêt, choisissez une course qui part de cet arrêt, dans l’autre sens par exemple.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var arrivalStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepHeading("Où descendez-vous ?", subtitle: "Choisissez un arrêt après votre départ.")
            if let departureStop {
                HStack(spacing: 12) {
                    Image(systemName: "circle.fill").font(.caption).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Au départ de").font(.caption).foregroundStyle(.secondary)
                        Text(departureStop.displayName).font(.subheadline.weight(.semibold))
                    }
                    Spacer(minLength: 8)
                    Text(departureStop.displayTime).font(.subheadline.monospacedDigit())
                }
                .padding(16)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
            }
            if availableArrivalStops.isEmpty {
                emptyStops("Aucun arrêt d'arrivée disponible. Choisissez un autre départ.")
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(availableArrivalStops.enumerated()), id: \.element.id) { index, stop in
                        stopButton(stop, isSelected: arrivalStop?.id == stop.id) { arrivalStop = stop }
                        if index < availableArrivalStops.count - 1 { Divider().padding(.leading, 52) }
                    }
                }
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
            }
        }
    }

    private func stepHeading(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title2.weight(.bold))
            Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private var lineIdentity: some View {
        HStack(spacing: 10) {
            FavoriteTripLineBadge(title: IDFMTransportSource.matches(route.networkId)
                                 ? IDFMTransportSource.badgeLabel(for: route) : (route.routeShortName ?? route.routeId),
                                 color: route.badgeColor, textColor: route.badgeTextColor,
                                 mode: IDFMTransportSource.badgeMode(for: route))
            Text(existingFavorite?.tripHeadsign ?? route.routeLongName ?? "Votre course")
                .font(.subheadline).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
    }

    private func emptyStops(_ message: String) -> some View {
        Label(message, systemImage: "info.circle")
            .font(.subheadline).foregroundStyle(.secondary)
            .padding(20).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private func stopButton(_ stop: StopTimeEntry, isSelected: Bool, detail: String? = nil,
                            isSelectable: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: !isSelectable ? "flag.checkered" : isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.blue : Color(.systemGray3))
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 4) {
                    Text(stop.displayName).font(.body.weight(.medium)).foregroundStyle(.primary)
                    if let city = stop.stops?.city, !city.isEmpty {
                        Text(city).font(.caption).foregroundStyle(.secondary)
                    }
                    if let detail {
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                Text(stop.displayTime)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .strikethrough(isTripCancelled)
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isSelectable)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var tripSummary: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Votre trajet").font(.title2.weight(.bold))
            FavoriteTripSummaryCard(
                line: IDFMTransportSource.matches(route.networkId)
                    ? IDFMTransportSource.badgeLabel(for: route) : (route.routeShortName ?? route.routeId),
                color: route.badgeColor, textColor: route.badgeTextColor,
                departure: departureStop?.displayName ?? "Départ", departureTime: departureStop?.displayTime,
                arrival: arrivalStop?.displayName ?? "Arrivée", arrivalTime: arrivalStop?.displayTime,
                mode: IDFMTransportSource.badgeMode(for: route)
            )
            Button {
                step = 1
            } label: {
                Label("Modifier les arrêts", systemImage: "pencil")
                    .font(.subheadline.weight(.medium))
                    .frame(minHeight: 44)
            }
            if !hasValidSegment {
                Label("Les horaires ont été actualisés. Vérifiez les arrêts avant d'enregistrer.", systemImage: "info.circle")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if isTripCancelled {
                Label("Cette course est supprimée pour la date affichée. Le favori reste disponible pour les autres jours.", systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if step == 2 || (step == 3 && existingFavorite == nil) {
                Button("Retour") { step -= 1 }
                    .font(.body.weight(.medium)).frame(minWidth: 64, minHeight: 50)
                    .disabled(isLoading)
            }
            Button {
                guard !isLoading else { return }
                if step < 3 { step += 1 }
                else if let departureStop, let arrivalStop {
                    onConfirm(departureStop, arrivalStop,
                              preferences.withScheduleCapabilities(networkId: route.networkId)
                                .availableAlerts(hasConnectPlus: ConnectPlusStore.shared.hasConnectPlusAccess))
                }
            } label: {
                Group {
                    if isLoading { ProgressView().tint(.white) }
                    else { Text(step == 1 ? "Choisir l'arrivée" : step == 2 ? "Choisir les jours et alertes" : "Enregistrer le favori") }
                }
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 42)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.roundedRectangle(radius: 14))
            .disabled(isLoading || (step == 1 ? !hasValidDeparture : !hasValidSegment)
                      || (step == 3 && existingFavorite != nil && !hasUnsavedChanges))
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.bar)
    }

    private func requestClose() {
        if hasUnsavedChanges { showDiscardConfirmation = true } else { onClose() }
    }

    private func seedSelectionIfNeeded() {
        guard !didSeedSelection else { return }
        didSeedSelection = true
        if let existingFavorite {
            preferences = existingFavorite.effectiveAlertPreferences
            departureStop = matchingStop(in: availableDepartureStops, id: existingFavorite.departureStopId,
                                         time: existingFavorite.scheduledDepartureTime, isDeparture: true)
            arrivalStop = matchingStop(in: availableArrivalStops, id: existingFavorite.arrivalStopId,
                                       time: existingFavorite.scheduledArrivalTime, isDeparture: false)
            step = hasValidSegment ? 3 : 1
        }
        initialDepartureID = departureStop?.id
        initialArrivalID = arrivalStop?.id
        preferences = preferences.withScheduleCapabilities(networkId: route.networkId)
        initialPreferences = preferences
    }

    private func matchingStop(in stops: [StopTimeEntry], id: String, time: String?, isDeparture: Bool) -> StopTimeEntry? {
        let candidates = stops.filter { $0.stopId == id }
        if let time, let savedMinutes = Self.clockMinutes(time) {
            let matches = candidates.filter { stop in
                let candidate = isDeparture ? stop.departureTime ?? stop.arrivalTime : stop.arrivalTime ?? stop.departureTime
                return Self.clockMinutes(candidate) == savedMinutes
            }
            if matches.count == 1 { return matches[0] }
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    private static func clockMinutes(_ value: String?) -> Int? {
        guard let value else { return nil }
        let parts = value.split(separator: ":")
        guard parts.count >= 2, let hour = Int(parts[0]), let minute = Int(parts[1]) else { return nil }
        return hour * 60 + minute
    }

    private func refreshSelectedStops() {
        // Un rafraîchissement d'horaires ne réinitialise jamais les jours, alertes
        // ou l'étape. Une sélection disparue reste visible, mais n'est plus validable.
        if let departureStop, let updated = availableStops.first(where: { $0.id == departureStop.id }) {
            self.departureStop = updated
        }
        if let arrivalStop, let updated = availableArrivalStops.first(where: { $0.id == arrivalStop.id }) {
            self.arrivalStop = updated
        }
        // Le cas où les horaires arrivent après l'ouverture ne doit pas obliger
        // à refaire les choix d'un ancien favori qui n'a pas encore été modifié.
        if !hasUnsavedChanges, departureStop == nil, arrivalStop == nil,
           let existingFavorite {
            departureStop = matchingStop(in: availableDepartureStops, id: existingFavorite.departureStopId,
                                         time: existingFavorite.scheduledDepartureTime, isDeparture: true)
            arrivalStop = matchingStop(in: availableArrivalStops, id: existingFavorite.arrivalStopId,
                                       time: existingFavorite.scheduledArrivalTime, isDeparture: false)
            initialDepartureID = departureStop?.id
            initialArrivalID = arrivalStop?.id
            if hasValidSegment { step = 3 }
        }
    }
}

/// La position dans une réponse API n'est pas l'ordre de passage de la course.
/// Conserver aussi l'arrivée seule et chaque passage d'une ligne en boucle.
enum FavoriteTripStopSelection {
    static func orderedStops(_ stops: [StopTimeEntry]) -> [StopTimeEntry] {
        stops.filter {
            guard let id = $0.stopId, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            return $0.stopSequence != nil
        }.sorted {
            if $0.stopSequence != $1.stopSequence { return ($0.stopSequence ?? 0) < ($1.stopSequence ?? 0) }
            return $0.id < $1.id
        }
    }

    static func departureStops(in stops: [StopTimeEntry]) -> [StopTimeEntry] {
        let ordered = orderedStops(stops)
        guard let lastSequence = ordered.last?.stopSequence else { return [] }
        return ordered.filter { ($0.stopSequence ?? lastSequence) < lastSequence }
    }

    static func arrivalStops(in stops: [StopTimeEntry], after departure: StopTimeEntry?) -> [StopTimeEntry] {
        let ordered = orderedStops(stops)
        guard let departure, let sequence = departure.stopSequence,
              ordered.contains(where: { $0.id == departure.id }) else { return [] }
        return ordered.filter { ($0.stopSequence ?? sequence) > sequence }
    }
}

private struct FavoriteTripLineBadge: View {
    let title: String
    let color: Color
    let textColor: Color
    var mode: String? = nil

    var body: some View {
        HStack(spacing: 5) {
            if let symbol = IDFMTransportSource.badgeSymbol(forMode: mode) {
                Image(systemName: symbol).accessibilityHidden(true)
            }
            Text(title)
        }
            .font(.subheadline.weight(.bold))
            .foregroundStyle(textColor)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(color, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([mode, title].compactMap { $0 }.joined(separator: " "))
    }
}

private struct FavoriteTripSummaryCard: View {
    let line: String
    let color: Color
    let textColor: Color
    let departure: String
    let departureTime: String?
    let arrival: String
    let arrivalTime: String?
    var mode: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                FavoriteTripLineBadge(title: line, color: color, textColor: textColor, mode: mode)
                Text("Mon trajet favori").font(.subheadline).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 0) {
                endpoint(departure, time: departureTime, caption: "Départ", symbol: "circle.fill")
                Rectangle().fill(Color(.systemGray4)).frame(width: 1, height: 20).padding(.leading, 6)
                endpoint(arrival, time: arrivalTime, caption: "Arrivée", symbol: "mappin.circle.fill")
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private func endpoint(_ name: String, time: String?, caption: String, symbol: String) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol).font(.caption).foregroundStyle(.secondary).frame(width: 14)
            VStack(alignment: .leading, spacing: 4) {
                Text(caption).font(.caption).foregroundStyle(.secondary)
                Text(name).font(.body.weight(.semibold))
            }
            Spacer(minLength: 8)
            if let time, !time.isEmpty {
                Text(time).font(.subheadline.weight(.medium).monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Les actions sur les autorisations du compte sont toujours explicites.
struct FavoriteTripPreferencesEditor: View {
    @Binding var preferences: FavoriteTripAlertPreferences
    @Binding var previousAlertSelection: FavoriteTripAlertPreferences?
    var supportsAlerts = true
    @ObservedObject private var notificationPrefs = NotificationPreferencesStore.shared
    @ObservedObject private var connectPlus = ConnectPlusStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var authorization: UNAuthorizationStatus?
    @State private var permissionError: String?
    @State private var showAlertDetails = false

    private let weekdays = [(1, "Lun", "Lundi"), (2, "Mar", "Mardi"), (3, "Mer", "Mercredi"),
                            (4, "Jeu", "Jeudi"), (5, "Ven", "Vendredi"), (6, "Sam", "Samedi"), (7, "Dim", "Dimanche")]

    private var availablePreferences: FavoriteTripAlertPreferences {
        preferences.availableAlerts(hasConnectPlus: connectPlus.hasConnectPlusAccess)
    }

    private var alertsEnabled: Bool { availablePreferences.hasEnabledAlerts }

    private var alertsBinding: Binding<Bool> {
        Binding(get: { alertsEnabled }, set: { enabled in
            if enabled {
                var saved = (previousAlertSelection ?? FavoriteTripAlertPreferences())
                    .availableAlerts(hasConnectPlus: connectPlus.hasConnectPlusAccess)
                // Un ancien choix limité à CONNECT+ ne doit pas rendre le
                // bouton général inopérant après la fin de l'abonnement.
                if !saved.hasEnabledAlerts {
                    saved = FavoriteTripAlertPreferences()
                        .availableAlerts(hasConnectPlus: connectPlus.hasConnectPlusAccess)
                }
                preferences.approaching = saved.approaching
                preferences.liveStarted = saved.liveStarted
                preferences.delay = saved.delay
                preferences.cancellation = saved.cancellation
                showAlertDetails = true
            } else {
                previousAlertSelection = preferences
                preferences.approaching = false
                preferences.liveStarted = false
                preferences.delay = false
                preferences.cancellation = false
            }
        })
    }

    private var wantsBusAlerts: Bool { availablePreferences.approaching || availablePreferences.liveStarted }

    private func connectPlusBinding(_ keyPath: WritableKeyPath<FavoriteTripAlertPreferences, Bool>) -> Binding<Bool> {
        Binding(get: { availablePreferences[keyPath: keyPath] }, set: { enabled in
            guard connectPlus.hasConnectPlusAccess else { return }
            preferences[keyPath: keyPath] = enabled
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            preferenceCard {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Quels jours prenez-vous ce trajet ?").font(.headline)
                    Text("Il apparaît ces jours-là, si la course circule.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 60))], spacing: 8) {
                    ForEach(weekdays, id: \.0) { day, shortName, fullName in
                        let selected = preferences.weekdays.contains(day)
                        Button {
                            if selected { preferences.weekdays.removeAll { $0 == day } }
                            else { preferences.weekdays = (preferences.weekdays + [day]).sorted() }
                        } label: {
                            VStack(spacing: 6) {
                                Text(shortName).font(.subheadline.weight(.semibold))
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle").font(.body)
                            }
                            .frame(maxWidth: .infinity, minHeight: 64)
                            .foregroundStyle(selected ? Color.blue : Color.secondary)
                            .background(selected ? Color.blue.opacity(0.09) : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(fullName)
                        .accessibilityValue(selected ? "Sélectionné" : "Non sélectionné")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 20) { dayShortcuts }
                    VStack(alignment: .leading, spacing: 0) { dayShortcuts }
                }
                .font(.subheadline.weight(.medium))
                if preferences.weekdays.isEmpty {
                    Label("Favori en pause. Il reste enregistré, sans suivi ni alerte.", systemImage: "pause.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    Text(supportsAlerts ? "Les notifications suivent les jours sélectionnés." : "Le favori apparaît les jours sélectionnés.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }

            if supportsAlerts {
            preferenceCard {
                Toggle(isOn: alertsBinding) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Me prévenir pour ce trajet").font(.headline)
                        Text(alertsEnabled ? "Choisissez les nouvelles qui vous intéressent." : "Le favori reste visible, sans notification de trajet.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if alertsEnabled {
                    Divider()
                    DisclosureGroup("Personnaliser les alertes", isExpanded: $showAlertDetails) {
                        VStack(alignment: .leading, spacing: 16) {
                            Toggle("Quand le bus approche", isOn: connectPlusBinding(\.approaching))
                                .disabled(!connectPlus.hasConnectPlusAccess)
                                .foregroundStyle(connectPlus.hasConnectPlusAccess ? Color.primary : Color.secondary)
                                .accessibilityHint(connectPlus.hasConnectPlusAccess ? "" : "Disponible avec CONNECT+.")
                            if availablePreferences.approaching {
                                VStack(spacing: 10) {
                                    Picker("Me prévenir avant", selection: $preferences.leadMinutes) {
                                        ForEach(Array(Set([2, 5, 10, 15, preferences.leadMinutes])).sorted(), id: \.self) { value in
                                            Text("\(value) min").tag(value)
                                        }
                                    }
                                    Picker("Ou à", selection: $preferences.stopsBefore) {
                                        ForEach(1...5, id: \.self) { value in
                                            Text("\(value) arrêt\(value > 1 ? "s" : "")").tag(value)
                                        }
                                    }
                                }
                                .font(.subheadline)
                                Text("Une seule alerte, au premier seuil atteint, selon les informations du réseau.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Toggle("Quand le suivi du bus commence", isOn: connectPlusBinding(\.liveStarted))
                                .disabled(!connectPlus.hasConnectPlusAccess)
                                .foregroundStyle(connectPlus.hasConnectPlusAccess ? Color.primary : Color.secondary)
                                .accessibilityHint(connectPlus.hasConnectPlusAccess ? "" : "Disponible avec CONNECT+.")
                            Divider()
                            Toggle("En cas de retard", isOn: $preferences.delay)
                            Toggle("Si la course est supprimée", isOn: $preferences.cancellation)
                        }
                        .padding(.top, 14)
                        .font(.subheadline)
                    }
                    .font(.subheadline.weight(.medium))
                }
                if !connectPlus.hasConnectPlusAccess {
                    Label("Approche et début du suivi : disponibles avec CONNECT+.", systemImage: "lock.fill")
                        .font(.footnote).foregroundStyle(.secondary)
                    NavigationLink("Découvrir CONNECT+") { ConnectPlusView() }
                        .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                }
                if alertsEnabled {
                    Divider()
                    notificationAccess
                }
                Text("Les notifications des lignes suivies se règlent séparément.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            } else {
                Label("Les alertes de trajet ne sont pas encore disponibles pour ce réseau.", systemImage: "bell.slash")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .tint(.blue)
        .task { if supportsAlerts { await refreshAuthorization() } }
        .onChange(of: scenePhase) { phase in
            if supportsAlerts, phase == .active { Task { await refreshAuthorization() } }
        }
    }

    @ViewBuilder private var dayShortcuts: some View {
        Button("En semaine") { preferences.weekdays = [1, 2, 3, 4, 5] }.frame(minHeight: 44)
        Button("Tous les jours") { preferences.weekdays = Array(1...7) }.frame(minHeight: 44)
        Button("Pause") { preferences.weekdays = [] }
            .frame(minHeight: 44)
            .accessibilityLabel("Mettre ce trajet en pause")
            .accessibilityHint("Conserve le favori sans l’afficher au calendrier ni demander d’alertes de trajet.")
    }

    private var notificationAccess: some View {
        VStack(alignment: .leading, spacing: 12) {
            if wantsBusAlerts && !notificationPrefs.busApproaching {
                Text("Les alertes de bus sont désactivées sur votre compte.")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("Activer les alertes de bus") { notificationPrefs.setBusApproaching(true) }
                    .font(.subheadline.weight(.medium)).frame(minHeight: 44)
            }
            if preferences.delay && !notificationPrefs.tripDelay {
                Button("Autoriser les alertes de retard sur mon compte") { notificationPrefs.setTripDelay(true) }
                    .font(.footnote).frame(minHeight: 44, alignment: .leading)
            }
            if preferences.cancellation && !notificationPrefs.tripCancelled {
                Button("Autoriser les alertes de suppression sur mon compte") { notificationPrefs.setTripCancelled(true) }
                    .font(.footnote).frame(minHeight: 44, alignment: .leading)
            }
            if authorization == .denied {
                Label("Notifications désactivées sur cet iPhone", systemImage: "bell.slash")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("Ouvrir les réglages de l'iPhone") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .font(.subheadline.weight(.medium)).frame(minHeight: 44)
            } else if authorization == .notDetermined {
                Button("Autoriser les notifications sur cet iPhone") { Task { await requestNotifications() } }
                    .font(.subheadline.weight(.medium)).frame(minHeight: 44)
            } else if authorization != nil {
                Label("Notifications autorisées sur cet iPhone", systemImage: "checkmark.circle")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let permissionError {
                Text(permissionError).font(.footnote).foregroundStyle(.red)
            }
        }
    }

    private func preferenceCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 16, content: content)
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    @MainActor private func refreshAuthorization() async {
        authorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    @MainActor private func requestNotifications() async {
        permissionError = nil
        do {
            if try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) {
                await DeviceTokenService.shared.uploadCurrentToken()
            }
            await refreshAuthorization()
        } catch {
            permissionError = "L'autorisation n'a pas pu être demandée. Réessayez depuis les réglages."
        }
    }
}

struct FavoriteTripAlertsSheet: View {
    let trip: FavoriteTrip
    var network: BusNetwork? = nil
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var preferences: FavoriteTripAlertPreferences
    @State private var previousAlertSelection: FavoriteTripAlertPreferences?
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var showDiscardConfirmation = false
    @State private var resolvedNetwork: BusNetwork?

    init(trip: FavoriteTrip, network: BusNetwork? = nil, onSaved: @escaping () -> Void) {
        self.trip = trip
        self.network = network
        self.onSaved = onSaved
        _preferences = State(initialValue: trip.effectiveAlertPreferences.withScheduleCapabilities(networkId: trip.networkId))
    }

    private var hasUnsavedChanges: Bool { preferences != trip.effectiveAlertPreferences }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    FavoriteTripNetworkIdentity(networkId: trip.networkId, network: network ?? resolvedNetwork, compact: true)
                    FavoriteTripSummaryCard(
                        line: trip.lineDisplayName, color: trip.badgeColor, textColor: trip.badgeTextColor,
                        departure: trip.departureStopName, departureTime: displayTime(trip.scheduledDepartureTime),
                        arrival: trip.arrivalStopName, arrivalTime: displayTime(trip.scheduledArrivalTime)
                    )
                    FavoriteTripPreferencesEditor(preferences: $preferences, previousAlertSelection: $previousAlertSelection,
                        supportsAlerts: !IDFMTransportSource.matches(trip.networkId))
                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.circle")
                            .font(.footnote).foregroundStyle(.red)
                    }
                }
                .padding(20)
                .disabled(isSaving)
            }
            .background(Color(.systemGroupedBackground))
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button { Task { await save() } } label: {
                    Group {
                        if isSaving { ProgressView().tint(.white) }
                        else { Text("Enregistrer les modifications") }
                    }
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 42)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: 14))
                .disabled(isSaving || !hasUnsavedChanges)
                .padding(.horizontal, 20).padding(.vertical, 12)
                .background(.bar)
            }
            .navigationTitle("Modifier le favori")
            .task(id: trip.networkId) {
                guard network == nil,
                      let networks = try? await FavoriteTripCatalogService.shared.networks(), !Task.isCancelled else { return }
                resolvedNetwork = networks.first { $0.networkId == trip.networkId }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") {
                        if hasUnsavedChanges { showDiscardConfirmation = true } else { dismiss() }
                    }
                    .disabled(isSaving)
                }
            }
            .tint(.blue)
            .interactiveDismissDisabled(isSaving || hasUnsavedChanges)
            .confirmationDialog("Abandonner les modifications ?", isPresented: $showDiscardConfirmation, titleVisibility: .visible) {
                Button("Abandonner", role: .destructive) { dismiss() }
                Button("Continuer à modifier", role: .cancel) { }
            } message: {
                Text("Vos modifications de ce favori ne seront pas enregistrées.")
            }
        }
    }

    private func displayTime(_ value: String?) -> String? {
        guard let value else { return nil }
        let parts = value.split(separator: ":")
        guard parts.count >= 2, let hour = Int(parts[0]), let minute = Int(parts[1]) else { return value }
        return String(format: "%02d:%02d", hour % 24, minute) + (hour >= 24 ? " (+\(hour / 24) j)" : "")
    }

    @MainActor private func save() async {
        guard !isSaving, hasUnsavedChanges else { return }
        guard let userId = AuthStore.shared.currentUser?.id else {
            errorMessage = "Connectez-vous pour modifier votre favori."
            return
        }
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            let available = preferences.withScheduleCapabilities(networkId: trip.networkId)
                .availableAlerts(hasConnectPlus: ConnectPlusStore.shared.hasConnectPlusAccess)
            try await SupabaseService.shared.updateFavoriteTripAlertPreferences(userId: userId, trip: trip, preferences: available)
            guard AuthStore.shared.currentUser?.id == userId else { return }
            NotificationCenter.default.post(name: .favoriteNetworksDidChange, object: nil)
            onSaved()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private extension FavoriteTripAlertPreferences {
    func withScheduleCapabilities(networkId: String) -> Self {
        guard IDFMTransportSource.matches(networkId) else { return self }
        var copy = self
        copy.approaching = false
        copy.liveStarted = false
        copy.delay = false
        copy.cancellation = false
        return copy
    }
}
