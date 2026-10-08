import SwiftUI

// MARK: - UserReportView

/// Feuille SwiftUI en 2-3 étapes pour signaler un problème sur un trajet.
/// Accessible à tout utilisateur connecté.
struct UserReportView: View {
    let route: BusRoute
    let tripId: String
    let stopTimes: [StopTimeEntry]
    var onReportSubmitted: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var auth = AuthStore.shared

    @State private var step: Int = 1
    @State private var selectedStop: StopTimeEntry? = nil
    @State private var reportType: ReportType? = nil
    @State private var delayMinutes: String = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String? = nil
    @State private var showSuccess = false

    private var totalSteps: Int { (reportType?.needsMinutes ?? false) ? 3 : 2 }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Progress bar
                progressBar
                    .padding(.horizontal, 20)
                    .padding(.top, 12)

                // Trip summary header
                if !stopTimes.isEmpty {
                    tripSummaryBanner
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                }

                Divider().padding(.top, 10)

                // Steps
                Group {
                    if step == 1 {
                        stopSelectionStep
                    } else if step == 2 {
                        reportTypeStep
                    } else {
                        minutesStep
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: step)

                Spacer(minLength: 0)

                // Error
                if let err = errorMessage {
                    Text(err)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 4)
                }

                // Navigation buttons
                navigationButtons
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
            }
            .navigationTitle("Signaler un problème")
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
    }

    // MARK: - Progress bar

    private var progressBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color(.systemFill))
                        .frame(height: 4)
                    Capsule()
                        .fill(Color.orange)
                        .frame(width: geo.size.width * CGFloat(step) / CGFloat(totalSteps), height: 4)
                        .animation(.easeInOut(duration: 0.3), value: step)
                }
            }
            .frame(height: 4)
            Text("Étape \(step) / \(totalSteps)")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Trip summary

    private var tripSummaryBanner: some View {
        let first = stopTimes.first
        let last  = stopTimes.last
        return HStack(spacing: 8) {
            // Line badge
            Text(route.routeShortName ?? route.routeId)
                .font(.caption.bold())
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color(hex: route.routeColor ?? "FF6B00") ?? .orange)
                .foregroundStyle(Color(hex: route.routeTextColor ?? "FFFFFF") ?? .white)
                .clipShape(RoundedRectangle(cornerRadius: 6))

            if let f = first, let l = last {
                Text(f.displayName)
                    .font(.caption.bold())
                    .lineLimit(1)
                Image(systemName: "arrow.right")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(l.displayName)
                    .font(.caption.bold())
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Step 1: Stop selection

    private var stopSelectionStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Sélectionnez l'arrêt concerné")
                .font(.subheadline.bold())
                .padding(.horizontal, 20)
                .padding(.vertical, 14)

            List(stopTimes, id: \.id) { stop in
                Button {
                    selectedStop = stop
                    withAnimation { errorMessage = nil }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(stop.displayName)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                            if let city = stop.stops?.city {
                                Text(city)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Text(stop.displayTime)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        if selectedStop?.id == stop.id {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.orange)
                                .font(.body)
                        }
                    }
                }
                .listRowBackground(selectedStop?.id == stop.id
                    ? Color.orange.opacity(0.08)
                    : Color(.secondarySystemGroupedBackground))
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
        }
    }

    // MARK: - Step 2: Report type

    private var reportTypeStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Type de problème")
                    .font(.subheadline.bold())
                    .padding(.horizontal, 20)
                    .padding(.top, 14)

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    ForEach(ReportType.allCases, id: \.rawValue) { type in
                        reportTypeCard(type)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }
        }
    }

    private func reportTypeCard(_ type: ReportType) -> some View {
        let selected = reportType == type
        return Button {
            reportType = type
            if !type.needsMinutes { delayMinutes = "" }
            withAnimation { errorMessage = nil }
        } label: {
            VStack(spacing: 8) {
                Image(systemName: type.iconSystemName)
                    .font(.title2)
                    .foregroundStyle(selected ? .white : .orange)
                Text(type.label)
                    .font(.subheadline.bold())
                    .foregroundStyle(selected ? .white : .primary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(selected ? Color.orange : Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(selected ? Color.clear : Color(.separator).opacity(0.5), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.15), value: reportType)
    }

    // MARK: - Step 3: Minutes

    private var minutesStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            let isDelay = reportType == .delay
            Text(isDelay ? "Retard estimé (minutes)" : "Avance estimée (minutes)")
                .font(.subheadline.bold())
                .padding(.horizontal, 20)
                .padding(.top, 14)

            HStack {
                TextField("Ex : 10", text: $delayMinutes)
                    .keyboardType(.numberPad)
                    .font(.title2.monospacedDigit())
                    .multilineTextAlignment(.center)
                    .frame(width: 120)
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                Text("min")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)

            Spacer()
        }
        .padding(.horizontal, 20)
    }

    // MARK: - Navigation buttons

    private var navigationButtons: some View {
        HStack(spacing: 12) {
            // Back / Cancel
            Button {
                if step == 1 { dismiss() }
                else { withAnimation { step -= 1; errorMessage = nil } }
            } label: {
                Text(step == 1 ? "Annuler" : "Retour")
                    .font(.subheadline.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color(.systemFill))
                    .foregroundStyle(.primary)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)

            // Next / Submit
            if step < totalSteps {
                Button {
                    withAnimation { advanceStep() }
                } label: {
                    Text("Suivant")
                        .font(.subheadline.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(canAdvance ? Color.orange : Color(.systemFill))
                        .foregroundStyle(canAdvance ? .white : Color(.tertiaryLabel))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .disabled(!canAdvance)
            } else {
                Button {
                    Task { await submit() }
                } label: {
                    Group {
                        if isSubmitting {
                            ProgressView()
                                .tint(.white)
                        } else {
                            Text("Envoyer")
                                .font(.subheadline.bold())
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(canSubmit ? Color.orange : Color(.systemFill))
                    .foregroundStyle(canSubmit ? .white : Color(.tertiaryLabel))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .disabled(!canSubmit || isSubmitting)
            }
        }
    }

    // MARK: - Success overlay

    private var successOverlay: some View {
        ZStack {
            Color(.systemBackground).opacity(0.92)
                .ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(.orange)
                Text("Merci pour votre signalement !")
                    .font(.headline)
                    .multilineTextAlignment(.center)
            }
        }
        .transition(.opacity)
    }

    // MARK: - Logic

    private var canAdvance: Bool {
        switch step {
        case 1: return selectedStop != nil
        case 2: return reportType != nil
        default: return true
        }
    }

    private var canSubmit: Bool {
        guard selectedStop != nil, let type = reportType else { return false }
        if type.needsMinutes {
            return Int(delayMinutes) ?? 0 > 0
        }
        return true
    }

    private func advanceStep() {
        guard canAdvance else {
            errorMessage = step == 1 ? "Sélectionnez un arrêt." : "Sélectionnez un type."
            return
        }
        errorMessage = nil
        step = min(totalSteps, step + 1)
    }

    private func submit() async {
        guard canSubmit,
              let stop = selectedStop,
              let type = reportType,
              let stopId = stop.stopId,
              let stopSequence = stop.stopSequence,
              let userId = auth.currentUser?.id
        else { return }

        isSubmitting = true
        errorMessage = nil
        do {
            try await UserReportService.submit(
                networkId: route.networkId,
                tripId: tripId,
                stopId: stopId,
                stopSequence: stopSequence,
                routeId: route.routeId,
                reportType: type,
                delayMinutes: type.needsMinutes ? Int(delayMinutes) : nil,
                userId: userId
            )
            withAnimation { showSuccess = true }
            try? await Task.sleep(for: .milliseconds(1400))
            onReportSubmitted?()
            dismiss()
        } catch {
            errorMessage = "Erreur : \(error.localizedDescription)"
        }
        isSubmitting = false
    }
}

// MARK: - Timeline badge (équivalent UserReportsTicker.js)

struct UserReportTimelineBadge: View {
    let summary: TripStopReportSummary

    private var accent: (border: Color, background: Color, text: Color) {
        switch summary.mostCommonReportType ?? summary.reports.first?.reportType {
        case .delay, .cancelled:
            return (Color.red.opacity(0.55), Color.red.opacity(0.08), Color.red.opacity(0.85))
        case .crowded, .early:
            return (Color.orange.opacity(0.55), Color.orange.opacity(0.10), Color.orange.opacity(0.9))
        case .onTime:
            return (Color.green.opacity(0.55), Color.green.opacity(0.10), Color.green.opacity(0.85))
        case .notArrived, .none:
            return (Color.gray.opacity(0.45), Color(.systemGray6), Color(.secondaryLabel))
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Un usager a indiqué :")
                    .font(.caption2)
                    .foregroundStyle(accent.text.opacity(0.85))
                Text(summary.primaryDetailText ?? "problème signalé")
                    .font(.caption.bold())
                    .foregroundStyle(accent.text)
            }
            Spacer(minLength: 0)
            Image(systemName: "person.2.fill")
                .font(.caption)
                .foregroundStyle(accent.text)
                .padding(6)
                .background(Color(.systemBackground).opacity(0.65), in: Circle())
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(accent.background, in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(accent.border, lineWidth: 1)
        )
        .accessibilityLabel("Signalements utilisateurs : \(summary.totalReports)")
    }
}

