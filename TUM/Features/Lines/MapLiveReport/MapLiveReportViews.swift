import SwiftUI
import MapKit
import UIKit

// MARK: - Composer

struct MapLiveReportComposerView: View {
    let route: BusRoute
    let tripId: String?
    let citywayTripId: Int?
    let directionId: Int?
    let tripHeadsign: String?
    let tripSnapshot: MapLiveReportTripSnapshot
    let coordinate: CLLocationCoordinate2D
    var resolveCoordinate: () -> CLLocationCoordinate2D?
    var onSubmitted: () -> Void
    @ObservedObject var banStore: MapLiveReportBanStore

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var auth = AuthStore.shared

    @State private var selectedType: MapLiveReportType?
    @State private var delayMinutes = 5
    @State private var crowdingLevel: MapLiveCrowdingLevel = .medium
    @State private var note = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var showSuccess = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    headerBanner
                    if hasTripContext {
                        tripContextCard
                    }
                    typeGrid
                    extraFields
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    submitButton
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Signaler")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
            }
        }
        .overlay {
            if showSuccess {
                successOverlay
            }
        }
        .onChange(of: banStore.isRestricted) { restricted in
            guard restricted else { return }
            isSubmitting = false
            dismiss()
        }
    }

    private var headerBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(route.routeShortName ?? route.routeId)
                    .font(.caption.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(route.badgeColor)
                    .foregroundStyle(route.badgeTextColor)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                if let tripHeadsign, !tripHeadsign.isEmpty {
                    Text(tripHeadsign)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "person.crop.circle.badge.location")
                    .foregroundStyle(.orange)
                Text("Votre avatar sera visible sur la carte, à la position actuelle. Compte et localisation obligatoires.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var typeGrid: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Que se passe-t-il ?")
                .font(.subheadline.weight(.semibold))
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(MapLiveReportType.allCases) { type in
                    typeCard(type)
                }
            }
        }
    }

    private func typeCard(_ type: MapLiveReportType) -> some View {
        let selected = selectedType == type
        return Button {
            selectedType = type
            errorMessage = nil
        } label: {
            VStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(selected ? Color.white.opacity(0.2) : type.tint.opacity(0.14))
                        .frame(width: 42, height: 42)
                    Image(systemName: type.iconSystemName)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(selected ? .white : type.tint)
                }
                Text(type.label)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(selected ? .white : .primary)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.85)
                Text(type.subtitle)
                    .font(.caption2)
                    .foregroundStyle(selected ? .white.opacity(0.82) : .secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 118)
            .padding(.vertical, 12)
            .padding(.horizontal, 8)
            .background(selected ? type.tint : Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(selected ? Color.clear : Color(.separator).opacity(0.45), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var liveCoordinate: CLLocationCoordinate2D {
        resolveCoordinate() ?? coordinate
    }

    private var nearbyStop: (name: String, meters: Int)? {
        tripSnapshot.nearest(to: liveCoordinate)
    }

    private var hasTripContext: Bool {
        let hasDeparture = !(tripSnapshot.departureName?.isEmpty ?? true)
        let hasArrival = !(tripSnapshot.arrivalName?.isEmpty ?? true)
        return hasDeparture || hasArrival || nearbyStop != nil
    }

    private var tripContextCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let departure = tripSnapshot.departureName, !departure.isEmpty {
                contextRow(
                    icon: "figure.walk.departure",
                    title: "Départ prévu",
                    value: labeledStop(name: departure, time: tripSnapshot.departureTime)
                )
            }
            if let arrival = tripSnapshot.arrivalName, !arrival.isEmpty {
                contextRow(
                    icon: "flag.checkered",
                    title: "Arrivée prévue",
                    value: labeledStop(name: arrival, time: tripSnapshot.arrivalTime)
                )
            }
            if let nearbyStop {
                contextRow(
                    icon: "mappin.and.ellipse",
                    title: "Arrêt proche",
                    value: "\(nearbyStop.name) · \(MapLiveReportFormatting.distance(nearbyStop.meters))"
                )
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func labeledStop(name: String, time: String?) -> String {
        if let time, !time.isEmpty {
            return "\(time)  \(name)"
        }
        return name
    }

    private func contextRow(icon: String, title: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.orange)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var extraFields: some View {
        if let selectedType {
            if selectedType.needsMinutes {
                VStack(alignment: .leading, spacing: 10) {
                    Text(selectedType == .delay ? "Retard estimé" : "Avance estimée")
                        .font(.subheadline.weight(.semibold))
                    HStack {
                        Button {
                            delayMinutes = max(1, delayMinutes - 1)
                        } label: {
                            Image(systemName: "minus")
                                .font(.headline)
                                .frame(width: 44, height: 44)
                                .background(Color(.secondarySystemGroupedBackground), in: Circle())
                        }
                        .buttonStyle(.plain)
                        Text("\(delayMinutes) min")
                            .font(.title2.monospacedDigit().weight(.bold))
                            .frame(maxWidth: .infinity)
                        Button {
                            delayMinutes = min(90, delayMinutes + 1)
                        } label: {
                            Image(systemName: "plus")
                                .font(.headline)
                                .frame(width: 44, height: 44)
                                .background(Color(.secondarySystemGroupedBackground), in: Circle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(14)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }

            if selectedType.needsCrowdingLevel {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Niveau d'affluence")
                        .font(.subheadline.weight(.semibold))
                    HStack(spacing: 8) {
                        ForEach(MapLiveCrowdingLevel.allCases) { level in
                            Button {
                                crowdingLevel = level
                            } label: {
                                VStack(spacing: 6) {
                                    Image(systemName: level.iconSystemName)
                                    Text(level.label)
                                        .font(.caption.weight(.semibold))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .foregroundStyle(crowdingLevel == level ? .white : .primary)
                                .background(
                                    crowdingLevel == level ? selectedType.tint : Color(.tertiarySystemFill),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(14)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }

            if selectedType.allowsNote {
                VStack(alignment: .leading, spacing: 8) {
                    Text(selectedType == .help ? "Précisez votre besoin (optionnel)" : "Détail (optionnel)")
                        .font(.subheadline.weight(.semibold))
                    TextField(
                        selectedType == .help ? "Ex. personne à mobilité réduite…" : "Ex. bus à l'arrêt, incident…",
                        text: $note,
                        axis: .vertical
                    )
                    .lineLimit(3...5)
                    .textFieldStyle(.roundedBorder)
                }
            }
        }
    }

    private var submitButton: some View {
        Button {
            Task { await submit() }
        } label: {
            Group {
                if isSubmitting {
                    ProgressView().tint(.white)
                } else {
                    Text("Publier sur la carte")
                        .font(.headline)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(canSubmit ? Color.orange : Color(.systemFill), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .foregroundStyle(canSubmit ? .white : Color(.tertiaryLabel))
        }
        .buttonStyle(.plain)
        .disabled(!canSubmit || isSubmitting)
        .padding(.top, 4)
    }

    private var successOverlay: some View {
        ZStack {
            Color(.systemBackground).opacity(0.92).ignoresSafeArea()
            VStack(spacing: 14) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 58))
                    .foregroundStyle(.orange)
                Text("Signalement publié")
                    .font(.headline)
                Text("Les autres usagers voient votre avatar sur la carte.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
        }
        .transition(.opacity)
    }

    private var canSubmit: Bool {
        guard selectedType != nil else { return false }
        return CLLocationCoordinate2DIsValid(coordinate)
    }

    private func submit() async {
        guard let selectedType,
              let userId = auth.currentUser?.id
        else { return }
        if !selectedType.isGlobal, (tripId == nil || tripId?.isEmpty == true), citywayTripId == nil {
            errorMessage = "Sélectionnez un trajet pour ce type de signalement."
            return
        }
        if banStore.isRestricted {
            errorMessage = banStore.ban?.blockedMessage
                ?? "Votre accès aux signalements a été restreint."
            return
        }
        let coord = resolveCoordinate() ?? coordinate
        guard CLLocationCoordinate2DIsValid(coord) else {
            errorMessage = "Activez la localisation pour placer votre avatar sur la carte."
            return
        }

        isSubmitting = true
        errorMessage = nil
        do {
            try await MapLiveReportService.submit(
                userId: userId,
                networkId: route.networkId,
                routeId: route.routeId,
                tripId: tripId,
                citywayVjId: citywayTripId,
                directionId: directionId,
                reportType: selectedType,
                delayMinutes: selectedType.needsMinutes ? delayMinutes : nil,
                crowdingLevel: selectedType.needsCrowdingLevel ? crowdingLevel : nil,
                note: note,
                coordinate: coord,
                authorFirstName: auth.profile?.firstName,
                authorLastName: auth.profile?.lastName,
                authorAvatarUrl: auth.profile?.avatarUrl,
                lineShortName: route.routeShortName,
                tripHeadsign: tripHeadsign,
                tripSnapshot: tripSnapshot
            )
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            withAnimation { showSuccess = true }
            try? await Task.sleep(for: .milliseconds(1100))
            onSubmitted()
            dismiss()
        } catch {
            errorMessage = "Impossible d'envoyer le signalement. Réessayez."
        }
        isSubmitting = false
    }
}

// MARK: - Detail

struct MapLiveReportDetailView: View {
    let report: MapLiveReport
    var onDeleted: () -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var auth = AuthStore.shared
    @State private var isDeleting = false
    @State private var errorMessage: String?

    private var isOwn: Bool {
        auth.currentUser?.id == report.userId
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    avatarBlock
                    typeCard
                    infoRows
                    if let note = report.note, !note.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Détail")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(note)
                                .font(.body)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(14)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    remainingBlock
                    if isOwn {
                        Button(role: .destructive) {
                            Task { await deleteOwn() }
                        } label: {
                            if isDeleting {
                                ProgressView()
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                            } else {
                                Text("Retirer mon signalement")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                            }
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.red)
                    }
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Signalement")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
            }
        }
    }

    private var avatarBlock: some View {
        VStack(spacing: 10) {
            MapLiveReportAvatarView(url: report.avatarURL, initials: report.initials, tint: report.reportType.tint, size: 76)
            Text(report.publicDisplayName)
                .font(.title3.weight(.bold))
            if isOwn {
                Text("Vous")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.orange.opacity(0.14), in: Capsule())
                    .foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }

    private var typeCard: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(report.reportType.tint.opacity(0.16))
                    .frame(width: 44, height: 44)
                Image(systemName: report.reportType.iconSystemName)
                    .foregroundStyle(report.reportType.tint)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(report.detailHeadline)
                    .font(.headline)
                Text("Visible sur tous les trajets et dans les deux sens de la ligne")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var infoRows: some View {
        VStack(spacing: 0) {
            infoRow(icon: "clock", title: "Signalé", value: MapLiveReportFormatting.relativeTime(since: report.createdAt))
            Divider().padding(.leading, 44)
            if let line = report.lineShortName, !line.isEmpty {
                infoRow(icon: "bus.fill", title: "Ligne", value: line)
                Divider().padding(.leading, 44)
            }
            if let nearby = report.nearbyStopText {
                infoRow(icon: "mappin.and.ellipse", title: "Arrêt proche", value: nearby)
                Divider().padding(.leading, 44)
            }
            if let direction = report.directionText {
                infoRow(icon: "arrow.triangle.turn.up.right.diamond", title: "Direction", value: direction)
                Divider().padding(.leading, 44)
            }
            if let departure = report.departureStopName, !departure.isEmpty {
                infoRow(
                    icon: "figure.walk.departure",
                    title: "Départ prévu",
                    value: labeledStop(name: departure, time: report.departureTime)
                )
                Divider().padding(.leading, 44)
            }
            if let arrival = report.arrivalStopName, !arrival.isEmpty {
                infoRow(
                    icon: "flag.checkered",
                    title: "Arrivée prévue",
                    value: labeledStop(name: arrival, time: report.arrivalTime)
                )
                Divider().padding(.leading, 44)
            }
        }
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func labeledStop(name: String, time: String?) -> String {
        if let time, !time.isEmpty {
            return "\(time)  \(name)"
        }
        return name
    }

    private func infoRow(icon: String, title: String, value: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(width: 22)
            Text(title)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var remainingBlock: some View {
        let total = MapLiveReportService.lifetime
        let remaining = report.remainingTime
        let progress = total > 0 ? remaining / total : 0
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Visible encore")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(MapLiveReportFormatting.remaining(remaining))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(report.reportType.tint)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(.tertiarySystemFill))
                    Capsule()
                        .fill(report.reportType.tint)
                        .frame(width: max(6, geo.size.width * progress))
                }
            }
            .frame(height: 6)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func deleteOwn() async {
        isDeleting = true
        errorMessage = nil
        do {
            try await MapLiveReportService.delete(id: report.id)
            onDeleted()
            dismiss()
        } catch {
            errorMessage = "Suppression impossible. Réessayez."
        }
        isDeleting = false
    }
}

// MARK: - Avatar (SwiftUI)

struct MapLiveReportAvatarView: View {
    let url: URL?
    let initials: String
    let tint: Color
    var size: CGFloat = 40

    var body: some View {
        ZStack {
            Circle().fill(tint.gradient)
            Text(initials)
                .font(.system(size: size * 0.36, weight: .bold))
                .foregroundStyle(.white)
            if let url {
                AsyncImage(url: url) { phase in
                    if case .success(let image) = phase {
                        image.resizable().scaledToFill()
                    }
                }
                .clipShape(Circle())
            }
        }
        .frame(width: size, height: size)
        .overlay(Circle().stroke(.white, lineWidth: max(2, size * 0.04)))
        .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
    }
}

enum MapLiveReportFormatting {
    static func relativeTime(since date: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 45 { return "à l'instant" }
        if seconds < 3600 { return "il y a \(seconds / 60) min" }
        let hours = seconds / 3600
        return hours == 1 ? "il y a 1 h" : "il y a \(hours) h"
    }

    static func remaining(_ interval: TimeInterval) -> String {
        let minutes = max(0, Int(interval / 60))
        if minutes < 1 { return "moins d'1 min" }
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        let rest = minutes % 60
        if rest == 0 { return hours == 1 ? "1 h" : "\(hours) h" }
        return "\(hours) h \(rest) min"
    }

    static func distance(_ meters: Int) -> String {
        if meters < 30 { return "à l'arrêt" }
        if meters < 1000 { return "\(meters) m" }
        let km = Double(meters) / 1000.0
        if km < 10 {
            return String(format: "%.1f km", km).replacingOccurrences(of: ".", with: ",")
        }
        return "\(Int(km.rounded())) km"
    }
}

// MARK: - Map annotations

final class MapLiveReportAnnotation: NSObject, MKAnnotation {
    var report: MapLiveReport
    var coordinate: CLLocationCoordinate2D
    var title: String? { report.publicDisplayName }
    var subtitle: String? {
        [report.nearbyStopText, report.tripSpanText].compactMap { $0 }.joined(separator: " · ")
    }

    init(report: MapLiveReport) {
        self.report = report
        self.coordinate = report.coordinate
        super.init()
    }
}

final class MapLiveReportAnnotationView: MKAnnotationView {
    static let reuseId = "map-live-report"

    private let rippleHost = UIView()
    private let glowView = UIView()
    private let ringView = UIView()
    private let avatarView = UIImageView()
    private let initialsLabel = UILabel()
    private let badgeView = UIImageView()
    private var loadToken = UUID()
    private var isPlayingArrival = false
    private let canvasSize: CGFloat = 148
    private var avatarSize: CGFloat = 44
    private var badgeSymbolName = "flag.fill"

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = false
        displayPriority = .required
        collisionMode = .none
        zPriority = MKAnnotationViewZPriority(rawValue: 750)
        layer.zPosition = 16_000
        clipsToBounds = false
        frame = CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize)
        centerOffset = .zero

        rippleHost.frame = bounds
        rippleHost.isUserInteractionEnabled = false
        rippleHost.clipsToBounds = false
        addSubview(rippleHost)

        let origin = (canvasSize - avatarSize) / 2
        glowView.frame = CGRect(x: origin - 10, y: origin - 10, width: avatarSize + 20, height: avatarSize + 20)
        glowView.isUserInteractionEnabled = false
        glowView.layer.cornerRadius = (avatarSize + 20) / 2
        glowView.alpha = 0
        addSubview(glowView)

        ringView.frame = CGRect(x: origin, y: origin, width: avatarSize, height: avatarSize)
        ringView.layer.cornerRadius = avatarSize / 2
        ringView.layer.borderWidth = 2.5
        ringView.layer.borderColor = UIColor.white.cgColor
        ringView.layer.shadowColor = UIColor.black.cgColor
        ringView.layer.shadowOpacity = 0.22
        ringView.layer.shadowRadius = 3
        ringView.layer.shadowOffset = CGSize(width: 0, height: 1)
        ringView.clipsToBounds = false
        addSubview(ringView)

        avatarView.frame = ringView.bounds
        avatarView.contentMode = .scaleAspectFill
        avatarView.clipsToBounds = true
        avatarView.layer.cornerRadius = avatarSize / 2
        ringView.addSubview(avatarView)

        initialsLabel.frame = ringView.bounds
        initialsLabel.textAlignment = .center
        initialsLabel.font = .systemFont(ofSize: 14, weight: .bold)
        initialsLabel.textColor = .white
        ringView.addSubview(initialsLabel)

        badgeView.frame = CGRect(x: origin + avatarSize - 16, y: origin + avatarSize - 16, width: 20, height: 20)
        badgeView.contentMode = .center
        badgeView.layer.cornerRadius = 10
        badgeView.clipsToBounds = true
        badgeView.tintColor = .white
        addSubview(badgeView)
    }

    required init?(coder: NSCoder) { nil }

    /// Ajuste le marqueur à l’échelle affichée : compact lorsque la ligne est
    /// vue en entier, plus grand et plus facile à toucher près des arrêts.
    func updateMarkerSize(latitudeDelta: CLLocationDegrees) {
        guard latitudeDelta.isFinite, latitudeDelta > 0 else { return }
        let size = min(max(38 + 6 * log2(0.025 / latitudeDelta), 30), 54)
        let target = CGFloat(size.rounded())
        guard abs(target - avatarSize) >= 1 else { return }
        avatarSize = target
        layoutMarker()
    }

    private func layoutMarker() {
        let origin = (canvasSize - avatarSize) / 2
        let glowInset = max(7, avatarSize * 0.23)
        glowView.frame = CGRect(
            x: origin - glowInset,
            y: origin - glowInset,
            width: avatarSize + 2 * glowInset,
            height: avatarSize + 2 * glowInset
        )
        glowView.layer.cornerRadius = glowView.bounds.width / 2

        ringView.frame = CGRect(x: origin, y: origin, width: avatarSize, height: avatarSize)
        ringView.layer.cornerRadius = avatarSize / 2
        ringView.layer.borderWidth = max(2, avatarSize * 0.057)
        avatarView.frame = ringView.bounds
        avatarView.layer.cornerRadius = avatarSize / 2
        initialsLabel.frame = ringView.bounds
        initialsLabel.font = .systemFont(ofSize: max(10, avatarSize * 0.32), weight: .bold)

        let badgeSize = min(max(16, avatarSize * 0.46), 22)
        badgeView.frame = CGRect(
            x: origin + avatarSize - badgeSize * 0.72,
            y: origin + avatarSize - badgeSize * 0.72,
            width: badgeSize,
            height: badgeSize
        )
        badgeView.layer.cornerRadius = badgeSize / 2
        applyBadgeSymbol()
    }

    private func applyBadgeSymbol() {
        let config = UIImage.SymbolConfiguration(pointSize: max(7, avatarSize * 0.19), weight: .bold)
        badgeView.image = UIImage(systemName: badgeSymbolName, withConfiguration: config)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        stopArrivalEffect()
        avatarView.image = nil
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let origin = (canvasSize - avatarSize) / 2
        let hit = CGRect(x: origin, y: origin, width: avatarSize, height: avatarSize).insetBy(dx: -10, dy: -10)
        return hit.contains(point)
    }

    func configure(with report: MapLiveReport) {
        let tint = UIColor(report.reportType.tint)
        ringView.backgroundColor = tint
        glowView.backgroundColor = tint.withAlphaComponent(0.45)
        initialsLabel.text = report.initials
        avatarView.image = nil
        badgeView.backgroundColor = tint
        badgeSymbolName = report.reportType.iconSystemName
        applyBadgeSymbol()

        let token = UUID()
        loadToken = token
        guard let url = report.avatarURL else { return }
        if let cached = MapLiveReportImageCache.shared.image(for: url) {
            avatarView.image = cached
            return
        }
        Task { [weak self] in
            guard let data = try? await URLSession.shared.data(from: url).0,
                  let image = UIImage(data: data)
            else { return }
            MapLiveReportImageCache.shared.store(image, for: url)
            await MainActor.run {
                guard self?.loadToken == token else { return }
                self?.avatarView.image = image
            }
        }
    }

    func playArrivalEffect() {
        guard !isPlayingArrival else { return }
        isPlayingArrival = true
        let impact = UIImpactFeedbackGenerator(style: .heavy)
        impact.prepare()
        impact.impactOccurred(intensity: 1.0)

        rippleHost.subviews.forEach { $0.removeFromSuperview() }
        let tint = ringView.backgroundColor ?? .systemOrange
        spawnRipples(tint: tint)

        glowView.layer.removeAllAnimations()
        glowView.transform = CGAffineTransform(scaleX: 0.4, y: 0.4)
        glowView.alpha = 0.95
        UIView.animate(
            withDuration: 0.85,
            delay: 0,
            options: [.curveEaseOut, .allowUserInteraction]
        ) {
            self.glowView.transform = CGAffineTransform(scaleX: 1.85, y: 1.85)
            self.glowView.alpha = 0
        }

        ringView.transform = CGAffineTransform(scaleX: 0.05, y: 0.05)
        ringView.alpha = 0
        badgeView.transform = CGAffineTransform(scaleX: 0.05, y: 0.05)
        badgeView.alpha = 0
        UIView.animate(
            withDuration: 0.72,
            delay: 0.04,
            usingSpringWithDamping: 0.42,
            initialSpringVelocity: 1.35,
            options: [.allowUserInteraction]
        ) {
            self.ringView.transform = .identity
            self.ringView.alpha = 1
            self.badgeView.transform = .identity
            self.badgeView.alpha = 1
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.9) { [weak self] in
            self?.isPlayingArrival = false
        }
    }

    private func spawnRipples(tint: UIColor) {
        let origin = (canvasSize - avatarSize) / 2
        for index in 0..<4 {
            let ring = UIView(frame: CGRect(x: origin, y: origin, width: avatarSize, height: avatarSize))
            ring.isUserInteractionEnabled = false
            ring.layer.cornerRadius = avatarSize / 2
            ring.layer.borderWidth = index == 0 ? 5 : (index == 1 ? 3.5 : 2.5)
            ring.layer.borderColor = (index == 0 ? UIColor.white : tint).cgColor
            ring.backgroundColor = tint.withAlphaComponent(index == 0 ? 0.32 : 0.12)
            ring.transform = CGAffineTransform(scaleX: 0.42, y: 0.42)
            ring.alpha = 1
            rippleHost.addSubview(ring)

            UIView.animate(
                withDuration: 1.25,
                delay: 0.05 + Double(index) * 0.16,
                options: [.curveEaseOut, .allowUserInteraction]
            ) {
                ring.transform = CGAffineTransform(scaleX: 3.15, y: 3.15)
                ring.alpha = 0
            } completion: { _ in
                ring.removeFromSuperview()
            }
        }
    }

    private func stopArrivalEffect() {
        rippleHost.subviews.forEach { $0.removeFromSuperview() }
        glowView.layer.removeAllAnimations()
        ringView.layer.removeAllAnimations()
        badgeView.layer.removeAllAnimations()
        glowView.transform = .identity
        glowView.alpha = 0
        ringView.transform = .identity
        ringView.alpha = 1
        badgeView.transform = .identity
        badgeView.alpha = 1
        isPlayingArrival = false
    }
}

private final class MapLiveReportImageCache {
    static let shared = MapLiveReportImageCache()
    private let cache = NSCache<NSURL, UIImage>()

    func image(for url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }

    func store(_ image: UIImage, for url: URL) {
        cache.setObject(image, forKey: url as NSURL)
    }
}
