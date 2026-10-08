import SwiftUI

// MARK: - Toolbar button

/// Bouton admin compact pour la barre de navigation (style iOS natif).
struct TimetableAdminToolbarButton: View {
    let hasActiveStatus: Bool
    let foregroundColor: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(foregroundColor)

                if hasActiveStatus {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 7, height: 7)
                        .offset(x: 3, y: -3)
                }
            }
        }
        .accessibilityLabel("Gestion admin")
        .help("Gérer retard, suppression ou notification")
    }
}

// MARK: - Admin sheet

/// Feuille de gestion admin : retards, suppressions et notifications pour la course courante.
struct TimetableAdminSheet: View {
    let networkId: String
    let tripId: String
    let selectedDate: Date
    let isCancelled: Bool
    let cancellationReason: String
    let delayInfo: DelayedTrip?
    let firstStopName: String?
    let departureTime: String?
    let directionName: String?
    var routeId: String = ""
    var routeShortName: String = ""
    var routeColorHex: String = ""
    var routeTextColorHex: String = ""
    var directionId: Int = 0
    var citywayTripId: Int? = nil
    var lastStopName: String? = nil
    let onStatusChanged: () async -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @ObservedObject private var liveGps = AdminTripLiveGpsStore.shared

    @State private var existingNotification: AdminTripNotificationRecord?
    @State private var adminMessage: (type: String, text: String)?
    @State private var isLoading = false

    private enum AdminSheet: String, Identifiable {
        case delay
        case cancel
        case info
        var id: String { rawValue }
    }

    @State private var activeSheet: AdminSheet?
    @State private var infoSheetError: String?

    @State private var delayMinutes: Int?
    @State private var selectedDelayReason = TripAdminReasons.cancellationAndDelay[0]
    @State private var selectedCancelReason = TripAdminReasons.cancellationAndDelay[0]

    @State private var notificationType: TripAdminNotificationType = .riskDelay
    @State private var notificationReason = TripAdminReasons.notification[0]
    @State private var customGPSMessage = "Ce bus ne sera pas géolocalisé, suite à un problème technique, nous sommes désolé pour la gêne occasionée."

    private var isoDate: String { DateFormatter.shortDate.string(from: selectedDate) }
    private var isDelayed: Bool { delayInfo != nil && !isCancelled }
    private var isLiveGpsConnected: Bool {
        liveGps.isBroadcasting(networkId: networkId, tripId: tripId, citywayTripId: citywayTripId)
    }
    private var canUseLiveGps: Bool { !routeId.isEmpty && Calendar.current.isDateInToday(selectedDate) }
    private var hasActiveStatus: Bool {
        isCancelled || isDelayed || existingNotification != nil || isLiveGpsConnected
    }

    var body: some View {
        NavigationStack {
            List {
                if let adminMessage {
                    Section {
                        Label(adminMessage.text, systemImage: adminMessage.type == "success" ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .foregroundStyle(adminMessage.type == "success" ? Color.green : Color.red)
                            .font(.subheadline)
                    }
                }

                Section {
                    LabeledContent("Course", value: "n°\(tripId)")
                    if let firstStopName, let departureTime {
                        LabeledContent("Départ", value: "\(firstStopName) · \(departureTime)")
                    }
                    if let directionName, !directionName.isEmpty {
                        LabeledContent("Direction", value: directionName)
                    }
                    LabeledContent("Date", value: DateFormatter.displayDate.string(from: selectedDate))
                }

                if hasActiveStatus {
                    Section("Statut actuel") {
                        if isDelayed, let delay = delayInfo {
                            statusRow(
                                icon: "clock.fill",
                                title: "Retardé de \(delay.delayMinutes) min",
                                subtitle: delay.reason,
                                color: .orange
                            )
                        }
                        if isCancelled {
                            statusRow(
                                icon: "xmark.circle.fill",
                                title: "Trajet supprimé",
                                subtitle: cancellationReason.isEmpty ? nil : cancellationReason,
                                color: .red
                            )
                        }
                        if let notification = existingNotification {
                            statusRow(
                                icon: "info.circle.fill",
                                title: notificationStatusLabel(notification),
                                subtitle: nil,
                                color: notificationColor(notification)
                            )
                        }
                        if isLiveGpsConnected {
                            statusRow(
                                icon: "location.fill",
                                title: "Position instantanée active",
                                subtitle: "Le GPS de ce téléphone remplace GTFS-RT, SIRI et Cityway.",
                                color: .green
                            )
                        }
                    }
                }

                if canUseLiveGps, !isCancelled {
                    Section {
                        if isLiveGpsConnected {
                            actionRow(title: "Se déconnecter", icon: "location.slash.fill", color: .red) {
                                await disconnectLiveGps()
                            }
                        } else {
                            actionRow(title: "Se connecter", icon: "location.fill", color: .green) {
                                await connectLiveGps()
                            }
                        }
                    } header: {
                        Text("Géolocalisation live")
                    } footer: {
                        Text(isLiveGpsConnected
                             ? "Les voyageurs voient la position de ce téléphone et un badge « mis à jour instantanément ». Les horaires suivent les points de passage."
                             : "Prend la place du bus sur le trajet sélectionné. Coupe GTFS-RT, SIRI ou Cityway Server R et diffuse le GPS de ce téléphone.")
                    }
                }

                Section("Actions") {
                    if isCancelled {
                        actionRow(title: "Restaurer le trajet", icon: "arrow.uturn.backward", color: .green) {
                            await restoreTrip()
                        }
                        notificationActionRow
                    } else if isDelayed {
                        actionRow(title: "Modifier le retard", icon: "clock", color: .orange) {
                            delayMinutes = delayInfo?.delayMinutes
                            selectedDelayReason = delayInfo?.reason ?? TripAdminReasons.cancellationAndDelay[0]
                            activeSheet = .delay
                        }
                        actionRow(title: "Annuler le retard", icon: "arrow.uturn.backward", color: .secondary) {
                            await removeDelay()
                        }
                        notificationActionRow
                    } else {
                        actionRow(title: "Retarder le trajet", icon: "clock", color: .orange) {
                            delayMinutes = nil
                            selectedDelayReason = TripAdminReasons.cancellationAndDelay[0]
                            activeSheet = .delay
                        }
                        actionRow(title: "Supprimer le trajet", icon: "xmark.circle", color: .red) {
                            selectedCancelReason = TripAdminReasons.cancellationAndDelay[0]
                            activeSheet = .cancel
                        }
                        notificationActionRow
                    }
                }
            }
            .navigationTitle("Gestion admin")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
            }
            .disabled(isLoading)
            .overlay {
                if isLoading {
                    ProgressView()
                        .padding(16)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
        .task(id: "\(tripId)-\(isoDate)") {
            existingNotification = await TripAdminAPI.fetchNotification(
                networkId: networkId,
                tripId: tripId,
                date: isoDate
            )
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .delay: delaySheet
            case .cancel: cancelSheet
            case .info: infoSheet
            }
        }
    }

    private var notificationActionRow: some View {
        actionRow(
            title: existingNotification == nil ? "Notification info" : "Modifier la notification",
            icon: "info.circle",
            color: existingNotification.map { notificationColor($0) } ?? .blue
        ) {
            prepareInfoForm()
            infoSheetError = nil
            activeSheet = .info
        }
    }

    @ViewBuilder
    private func statusRow(icon: String, title: String, subtitle: String?, color: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(color)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func actionRow(
        title: String,
        icon: String,
        color: Color,
        action: @escaping () async -> Void
    ) -> some View {
        Button {
            Task { await action() }
        } label: {
            Label {
                Text(title)
            } icon: {
                Image(systemName: icon)
                    .foregroundStyle(color)
            }
        }
        .disabled(isLoading)
    }

    private func actionRow(
        title: String,
        icon: String,
        color: Color,
        syncAction: @escaping () -> Void
    ) -> some View {
        Button(action: syncAction) {
            Label {
                Text(title)
            } icon: {
                Image(systemName: icon)
                    .foregroundStyle(color)
            }
        }
        .disabled(isLoading)
    }

    private func prepareInfoForm() {
        if let existing = existingNotification {
            notificationType = TripAdminNotificationType(rawValue: existing.notificationType ?? "") ?? .riskDelay
            notificationReason = existing.reason ?? TripAdminReasons.notification[0]
            if notificationType == .gpsAbsence {
                customGPSMessage = existing.customMessage ?? customGPSMessage
            }
        } else {
            notificationType = .riskDelay
            notificationReason = TripAdminReasons.notification[0]
        }
    }

    // MARK: - Sub-sheets

    private var delaySheet: some View {
        NavigationStack {
            Form {
                Section("Sélection rapide") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 8)], spacing: 8) {
                        ForEach([5, 10, 15, 20, 30, 45, 60], id: \.self) { min in
                            Button("\(min) min") { delayMinutes = min }
                                .font(.caption.bold())
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(
                                    delayMinutes == min ? Color.orange : Color(.tertiarySystemFill),
                                    in: RoundedRectangle(cornerRadius: 8)
                                )
                                .foregroundStyle(delayMinutes == min ? Color.white : Color.primary)
                                .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Retard personnalisé") {
                    Stepper(
                        value: Binding(
                            get: { delayMinutes ?? 1 },
                            set: { delayMinutes = max(1, $0) }
                        ),
                        in: 1...180,
                        step: 1
                    ) {
                        Text("\(delayMinutes ?? 1) minutes")
                    }
                }

                Section("Raison") {
                    Picker("Raison", selection: $selectedDelayReason) {
                        ForEach(TripAdminReasons.cancellationAndDelay, id: \.self) { reason in
                            Text(reason).tag(reason)
                        }
                    }
                }

                if isDelayed, let delay = delayInfo {
                    Section {
                        Text("Retard actuel : \(delay.delayMinutes) min (\(delay.reason ?? "—"))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(isDelayed ? "Modifier le retard" : "Retarder le trajet")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { activeSheet = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isDelayed ? "Modifier" : "Confirmer") {
                        Task { await applyDelay() }
                    }
                    .disabled(isLoading)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var cancelSheet: some View {
        NavigationStack {
            Form {
                if let adminMessage, adminMessage.type == "error" {
                    Section {
                        Label(adminMessage.text, systemImage: "exclamationmark.circle.fill")
                            .foregroundStyle(.red)
                    }
                }
                Section("Raison de l'annulation") {
                    Picker("Raison", selection: $selectedCancelReason) {
                        ForEach(TripAdminReasons.cancellationAndDelay, id: \.self) { reason in
                            Text(reason).tag(reason)
                        }
                    }
                }
                Section {
                    Text("La course sera indiquée comme supprimée pour la date sélectionnée.")
                        .foregroundStyle(.secondary)
                        .font(.footnote)
                }
            }
            .navigationTitle("Supprimer le trajet")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { activeSheet = nil }
                }
                ToolbarItem(placement: .destructiveAction) {
                    Button("Supprimer") {
                        Task { await cancelTrip() }
                    }
                    .disabled(isLoading)
                }
            }
        }
        .presentationDetents([.medium])
    }

    private var infoSheet: some View {
        NavigationStack {
            Form {
                Section("Informations du trajet") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(firstStopName ?? "Arrêt") : \(departureTime ?? "--:--")")
                            .font(.headline)
                        if let directionName, !directionName.isEmpty {
                            Text("à destination de \(directionName)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Type de notification") {
                    ForEach(TripAdminNotificationType.allCases) { type in
                        Button {
                            notificationType = type
                            if type == .gpsAbsence,
                               customGPSMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                customGPSMessage = "Ce bus ne sera pas géolocalisé, suite à un problème technique, nous sommes désolé pour la gêne occasionée."
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: notificationTypeIcon(type))
                                    .foregroundStyle(notificationTypeAccent(type))
                                    .frame(width: 22)
                                Text(type.label)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if notificationType == type {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(notificationTypeAccent(type))
                                }
                            }
                        }
                    }
                }

                if notificationType != .gpsAbsence {
                    Section("Raison") {
                        Picker("Raison", selection: $notificationReason) {
                            ForEach(TripAdminReasons.notification, id: \.self) { reason in
                                Text(reason).tag(reason)
                            }
                        }
                        .pickerStyle(.menu)
                    }
                } else {
                    Section("Message") {
                        TextEditor(text: $customGPSMessage)
                            .frame(minHeight: 100)
                    }
                }

                Section("Prévisualisation") {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(notificationTypeAccent(notificationType))
                        Text(previewMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    Text("Cette notification sera affichée une seule fois aux utilisateurs consultant ce trajet à cette date.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let infoSheetError {
                    Section {
                        Text(infoSheetError)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                if existingNotification != nil {
                    Section {
                        Button("Supprimer la notification", role: .destructive) {
                            Task { await deleteNotification() }
                        }
                    }
                }
            }
            .navigationTitle(existingNotification == nil ? "Notification info" : "Modifier la notification")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { activeSheet = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(existingNotification == nil ? "Créer" : "Enregistrer") {
                        Task { await saveNotification() }
                    }
                    .disabled(isLoading)
                }
            }
        }
        .presentationDetents([.large])
    }

    private func notificationTypeIcon(_ type: TripAdminNotificationType) -> String {
        switch type {
        case .riskDelay: return "exclamationmark.triangle.fill"
        case .riskCancellation: return "xmark.circle.fill"
        case .gpsAbsence: return "wifi.slash"
        }
    }

    private func notificationTypeAccent(_ type: TripAdminNotificationType) -> Color {
        switch type {
        case .riskDelay: return .orange
        case .riskCancellation: return .red
        case .gpsAbsence: return .gray
        }
    }

    private var previewMessage: String {
        TripAdminAPI.previewNotificationMessage(
            type: notificationType,
            reason: notificationReason,
            stopName: firstStopName ?? "cet arrêt",
            departureTime: departureTime ?? "--:--",
            directionName: directionName,
            customMessage: customGPSMessage
        )
    }

    // MARK: - Actions

    @MainActor
    private func connectLiveGps() async {
        isLoading = true
        defer { isLoading = false }
        do {
            try await liveGps.connect(
                networkId: networkId,
                tripId: tripId,
                routeId: routeId,
                directionId: directionId,
                citywayTripId: citywayTripId,
                serviceDate: selectedDate,
                caption: directionName,
                lineNumber: routeShortName.isEmpty ? routeId : routeShortName,
                originName: firstStopName,
                destinationName: lastStopName ?? directionName,
                lineColorHex: routeColorHex,
                lineTextColorHex: routeTextColorHex
            )
            adminMessage = ("success", "Vous pilotez la position de ce trajet")
            await onStatusChanged()
        } catch AdminTripLiveGpsError.locationDenied {
            adminMessage = ("error", AdminTripLiveGpsError.locationDenied.localizedDescription)
            if let url = URL(string: UIApplication.openSettingsURLString) {
                openURL(url)
            }
        } catch {
            adminMessage = ("error", error.localizedDescription)
        }
    }

    @MainActor
    private func disconnectLiveGps() async {
        isLoading = true
        defer { isLoading = false }
        await liveGps.disconnect()
        adminMessage = ("success", "Position instantanée arrêtée")
        await onStatusChanged()
    }

    @MainActor
    private func applyDelay() async {
        guard let minutes = delayMinutes, minutes >= 1 else {
            adminMessage = ("error", "Veuillez sélectionner un retard d'au moins 1 minute")
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            try await TripAdminAPI.markTripDelayed(
                networkId: networkId,
                tripId: tripId,
                date: isoDate,
                delayMinutes: minutes,
                reason: selectedDelayReason,
                replaceExisting: isDelayed
            )
            adminMessage = ("success", isDelayed ? "Retard modifié à \(minutes) minutes" : "Trajet retardé de \(minutes) minutes")
            activeSheet = nil
            await onStatusChanged()
        } catch {
            adminMessage = ("error", error.localizedDescription)
        }
    }

    @MainActor
    private func cancelTrip() async {
        guard !isLoading else { return }
        isLoading = true
        adminMessage = nil
        defer { isLoading = false }
        do {
            try await TripAdminAPI.markTripCancelled(
                networkId: networkId,
                tripId: tripId,
                date: isoDate,
                reason: selectedCancelReason
            )
            adminMessage = ("success", "Trajet supprimé avec succès")
            activeSheet = nil
            await onStatusChanged()
        } catch {
            adminMessage = ("error", error.localizedDescription)
        }
    }

    @MainActor
    private func restoreTrip() async {
        isLoading = true
        defer { isLoading = false }
        do {
            try await TripAdminAPI.restoreCancelledTrip(
                networkId: networkId,
                tripId: tripId,
                date: isoDate
            )
            adminMessage = ("success", "Trajet restauré avec succès")
            await onStatusChanged()
        } catch {
            adminMessage = ("error", error.localizedDescription)
        }
    }

    @MainActor
    private func removeDelay() async {
        isLoading = true
        defer { isLoading = false }
        do {
            try await TripAdminAPI.removeTripDelay(
                networkId: networkId,
                tripId: tripId,
                date: isoDate
            )
            adminMessage = ("success", "Retard annulé avec succès")
            await onStatusChanged()
        } catch {
            adminMessage = ("error", error.localizedDescription)
        }
    }

    @MainActor
    private func saveNotification() async {
        isLoading = true
        infoSheetError = nil
        defer { isLoading = false }
        do {
            let message = previewMessage
            let wasEditing = existingNotification != nil
            if let existing = existingNotification {
                try await TripAdminAPI.replaceNotification(
                    existingId: existing.id,
                    networkId: networkId,
                    tripId: tripId,
                    date: isoDate,
                    type: notificationType,
                    reason: notificationType == .gpsAbsence ? nil : notificationReason,
                    customMessage: message
                )
            } else {
                try await TripAdminAPI.createNotification(
                    networkId: networkId,
                    tripId: tripId,
                    date: isoDate,
                    type: notificationType,
                    reason: notificationType == .gpsAbsence ? nil : notificationReason,
                    customMessage: message
                )
            }
            existingNotification = await TripAdminAPI.fetchNotification(
                networkId: networkId,
                tripId: tripId,
                date: isoDate
            )
            adminMessage = ("success", wasEditing ? "Notification enregistrée" : "Notification créée")
            activeSheet = nil
            await onStatusChanged()
        } catch {
            infoSheetError = error.localizedDescription
        }
    }

    @MainActor
    private func deleteNotification() async {
        guard let existing = existingNotification else { return }
        isLoading = true
        infoSheetError = nil
        defer { isLoading = false }
        do {
            try await TripAdminAPI.deleteNotification(id: existing.id)
            existingNotification = nil
            adminMessage = ("success", "Notification supprimée")
            activeSheet = nil
            await onStatusChanged()
        } catch {
            infoSheetError = error.localizedDescription
        }
    }

    private func notificationStatusLabel(_ notification: AdminTripNotificationRecord) -> String {
        switch notification.notificationType {
        case "risk_delay": return "Information : Risque de retard actif"
        case "risk_cancellation": return "Information : Risque de suppression actif"
        default: return "Information : Absence signal GPS"
        }
    }

    private func notificationColor(_ notification: AdminTripNotificationRecord) -> Color {
        switch notification.notificationType {
        case "risk_delay": return .orange
        case "risk_cancellation": return .red
        default: return .gray
        }
    }
}
